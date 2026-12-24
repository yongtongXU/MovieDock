import AppKit
import Security

struct NASPassword {
    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.moviedock.library.ssh",
         kSecAttrAccount as String: account]
    }
    private func validate(_ status: OSStatus) throws {
        if status == errSecUserCanceled { throw CancellationError() }
        guard status == errSecSuccess else {
            throw Failure("无法访问登录钥匙串（\(status)），请检查钥匙串权限。")
        }
    }
    func load() throws -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try validate(status)
        guard let data = value as? Data, !data.isEmpty else { throw Failure("钥匙串中的 NAS 密码为空") }
        return data
    }
    func save(_ data: Data) throws {
        try check(!data.isEmpty, "密码不能为空")
        let attrs: [String: Any] = [
            kSecValueData as String: data, kSecAttrLabel as String: "MovieDock · NAS SSH · " + account
        ]
        let status = SecItemAdd(query.merging(attrs) { _, v in v } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try validate(SecItemUpdate(query as CFDictionary, attrs as CFDictionary))
        } else { try validate(status) }
    }
    func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try validate(status) }
    }

    static func prompt(_ account: String, managing: Bool = false, passphrase: Bool = false)
        throws -> (Data, Bool)
    {
        let alert = NSAlert()
        alert.messageText = managing ? "管理 NAS 密码" : passphrase ? "解锁 SSH 私钥" : "连接飞牛 NAS"
        alert.informativeText = account + "\n" + (managing
            ? "输入新密码可保存或替换本机钥匙串中的记录。不会修改 NAS 上的密码。"
            : passphrase ? "请输入私钥口令，仅本次使用。"
            : "连接成功后，比对 HGST 和归档可共用已保存的 SSH 密码。")
        alert.addButton(withTitle: managing ? "保存密码" : "连接")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        if managing { alert.addButton(withTitle: "忘记密码…") }
        let remember = NSButton(checkboxWithTitle: "在这台 Mac 的钥匙串中记住密码", target: nil, action: nil)
        remember.state = .on
        let offer = !managing && !passphrase
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 335, height: offer ? 65 : 32))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: offer ? 34 : 2, width: 335, height: 26))
        field.placeholderString = passphrase ? "私钥口令" : "NAS 的 SSH 密码"
        box.addSubview(field)
        if offer {
            remember.frame = NSRect(x: 0, y: 1, width: 330, height: 24)
            box.addSubview(remember)
        }
        alert.accessoryView = box
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        defer { field.stringValue = "" }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let bytes = Data(field.stringValue.utf8)
            try check(!bytes.isEmpty && bytes.count <= 1023 && !bytes.contains(where: { [0,10,13].contains($0) }),
                      "请输入有效密码，不能包含换行。")
            return (bytes, offer && remember.state == .on)
        case .alertThirdButtonReturn where managing:
            return (Data(), false)
        default: throw CancellationError()
        }
    }
    static func manage() {
        guard !testing, let ssh = config["ssh"] as? String, !ssh.isEmpty else { editNASConfig(); return }
        let entry = NASPassword(account: ssh)
        do {
            let (data, _) = try prompt(ssh, managing: true)
            if data.isEmpty {
                guard notice("忘记 NAS 密码？", "将从本机钥匙串移除 " + ssh + " 的记录。", action: "忘记密码", cancel: "取消")
                else { return }
                try entry.forget()
                warn("已清除 MovieDock 保存的 NAS 密码。")
            } else {
                try entry.save(data)
                warn("已保存到本机钥匙串。下次连接时自动使用。")
            }
        } catch is CancellationError {} catch { warn(error.localizedDescription) }
    }
}

// The SSH child can request an answer only during initial authentication.
// Verify its direct child and the bundled executable before consulting Keychain.
final class SSHLogin {
    private let directory = "/private/tmp/moviedock-" + UUID().uuidString
    private let listener: Int32
    private let entry: NASPassword
    private var pending: Data?
    private var answered = false
    private(set) var reused = false
    static let helper = Bundle.main.bundleURL.file("Contents/Helpers/MovieDockAskpass")
    var path: String { directory + "/auth" }
    init(_ account: String) throws {
        entry = NASPassword(account: account)
        try check(mkdir(directory, 0o700) == 0, "无法创建 SSH 临时通信目录")
        listener = SSHChannel.open(directory + "/auth", listener: true)
        if listener < 0 {
            unlink(directory + "/auth")
            rmdir(directory)
            throw Failure("无法启动 SSH 密码服务")
        }
    }
    deinit {
        Darwin.close(listener)
        unlink(path)
        rmdir(directory)
    }
    private func verified(_ fd: Int32, _ parent: pid_t) -> Bool {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue: pid))
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout.size(ofValue: info))
        var buf = [CChar](repeating: 0, count: 4096)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0,
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length,
            info.pbi_ppid == UInt32(parent), info.pbi_uid == getuid(),
            proc_pidpath(pid, &buf, UInt32(buf.count)) > 0
        else { return false }
        return String(cString: buf) == Self.helper.physical.path
    }
    func handle(_ parent: pid_t, prompt: ((Bool) throws -> (Data, Bool))? = nil) throws {
        var p = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 0) > 0 else { return }
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return }
        let channel = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? channel.close() }
        guard verified(fd, parent) else { return }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let question = try channel.readToEnd()?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = question.hasPrefix("Enter passphrase for key ")
        let normal = ["\(entry.account)'s password:", "Password:", "(\(entry.account)) Password:"]
        guard key || normal.contains(where: { $0.lowercased() == question.lowercased() }) else {
            throw Failure("SSH 请求了其他认证方式，请检查 NAS 登录设置。")
        }
        if !key && answered { throw Failure("SSH 密码未通过，请在「NAS 密码」中更新。") }
        let answer: Data
        if !key, let saved = try entry.load() {
            reused = true
            answer = saved
        } else {
            let (data, save): (Data, Bool)
            if let prompt, testing {
                (data, save) = try prompt(key)
            } else {
                (data, save) = try DispatchQueue.main.sync {
                    try NASPassword.prompt(entry.account, passphrase: key)
                }
            }
            answer = data
            if save && !key { pending = data }
        }
        if !key { answered = true }
        try channel.write(contentsOf: answer)
    }
    func authenticated() {
        guard let data = pending else { return }
        pending = nil
        do { try entry.save(data) } catch {
            DispatchQueue.main.async { warn("连接成功，但密码未保存。请检查登录钥匙串的权限。") }
        }
    }
}
