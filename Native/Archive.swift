import CryptoKit
import Darwin
import Foundation

typealias ProgressSink = (String, Int, Int) -> Void

func readChunks(_ h: FileHandle, _ amount: Int, _ token: Token, _ body: (Data, Int) throws -> Void) throws {
    var pos = 0
    while pos < amount {
        try token.test()
        guard let b = try h.read(upToCount: min(MiB, amount - pos)), !b.isEmpty else {
            throw Failure("文件读取中断")
        }
        pos += b.count
        try body(b, pos)
    }
}
func digest(_ p: URL, _ identity: [Int], _ n: Int, _ sample: Bool, _ token: Token, _ emit: ProgressSink)
    throws -> (String, Bool)
{
    try check(try p.stamp() == identity && n > 0 && (0...1).contains(identity[2] - n), "文件大小或修改时间已变")
    let file = try FileHandle(forReadingFrom: p)
    defer { try? file.close() }
    let b = 4 * MiB
    let partial = sample && n > 3 * b
    let len = partial ? b : n
    let total = partial ? 3 * b : n
    let phase = partial ? "本机抽样" : "本机全量校验"
    var sha = SHA256()
    emit(phase, 0, total)
    for (i, offset) in (partial ? [0, (n - b) / 2, n - b] : [0]).enumerated() {
        try file.seek(toOffset: UInt64(offset))
        try readChunks(file, len, token) { chunk, pos in
            sha.update(data: chunk)
            emit(phase, i * len + pos, total)
        }
    }
    let tail = try file.read(upToCount: 2) ?? Data()
    try check(try p.stamp() == identity && tail.count == identity[2] - n, "校验时视频已变更")
    return (hex(sha.finalize()), tail == Data([0]))
}
func fn(_ args: [String]) throws -> Map {
    guard let path = config["fnos_cli"] as? String, let profile = config["fnos_profile"] as? String else {
        throw Failure("找不到飞牛配置")
    }
    let flag = (config["fnos_use_saved_http"] as? Bool == true) ? ["--allow-insecure-http"] : []
    do { return try json(run(path.url, ["--profile", profile] + flag + ["file"] + args, limit: 70)) } catch {
        throw Failure("飞牛核对失败，请检查 fnos-cli 授权和网络")
    }
}
struct Side {
    let file: URL?, location: Any, stamp: [Int]
    func key(_ n: Int, _ kind: String) throws -> String {
        // Match the SHA cache's compact JSON including Python's ASCII escaping.
        let raw = try encoded(["v1", location, stamp, n, kind] as [Any]).string
        var ascii = [UInt8]()
        for c in raw.utf16 {
            if c < 127 {
                ascii.append(UInt8(c))
            } else {
                ascii.append(contentsOf: String(format: "\\u%04x", c).utf8)
            }
        }
        return Data(ascii).digest
    }
}
final class ArchiveSession {
    let write: Bool, fast: Bool, token: Token
    let proc = Process(), input = Pipe(), output = Pipe()
    let alias: String, host: [String], test: Bool
    private var login: SSHLogin?
    private var cancellation: DispatchSourceTimer?
    var emit: ProgressSink, buffer = Data(), hits = 0, hashLog = [String]()
    var target: String { host[1] }
    init(write: Bool, fast: Bool, token: Token, local: URL? = nil, emit: @escaping ProgressSink) throws {
        self.write = write
        self.fast = fast && !write
        self.token = token
        self.emit = emit
        test = local != nil
        let ssh = config["ssh"] as? String ?? ""
        host = local.map { ["test", $0.path] } ?? [ssh, archive]
        alias = local?.path ?? (config["fnos_alias"] as? String ?? "")
        let receiver = resources.file("receiver.py")
        if let local {
            try check(testing && local.path.hasPrefix(runDir.path + "/"), "测试路径无效")
            proc.executableURL = "/usr/bin/python3".url
            proc.arguments = ["-B", receiver.path]
        } else {
            try check(!testing && !alias.isEmpty && !archive.isEmpty && !ssh.isEmpty, "请检查飞牛归档配置")
            let parent = alias.url.parent.path
            let result = try fn(["is-mount-point", parent])["data"] as? Map
            let mounts = result?["mountPath"]
            try check(
                result?["hasMount"] as? Bool == true
                    && ((mounts as? [String])?.contains(parent) == true || (mounts as? String) == parent),
                "HGST 未挂载，未写入")
            try token.test()
            let script = try String(contentsOf: receiver, encoding: .utf8).replacingOccurrences(
                of: "'", with: "'\\''")
            proc.executableURL = "/usr/bin/ssh".url
            proc.arguments = [
                "-T", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=8", "-o",
                "NumberOfPasswordPrompts=1", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=5",
                "-o", "Compression=no", "--", ssh, "python3 -c '" + script + "'",
            ]
            var env = ProcessInfo.processInfo.environment
            let credentials = try SSHLogin(ssh)
            login = credentials
            env[SSHChannel.variable] = credentials.path
            env["SSH_ASKPASS"] = SSHLogin.helper.path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = ":0"
            proc.environment = env
        }
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = FileHandle.standardError
        try proc.run()
        // An SSH pipe may be blocked on a slow disk. Leave its partial file for verified resume.
        if !test {
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in
                if let s = self, s.token.stopped, s.proc.isRunning { s.proc.terminate() }
            }
            cancellation = timer
            timer.resume()
        }
        do {
            try send([
                "archive": target, "mount": test ? "/" : (config["mount"] as? String ?? ""),
                "fnos_alias": alias, "verify_disk": true, "write": write,
            ])
            guard let count = try read()["count"] as? Int else { throw Failure("存档索引不完整") }
            login?.authenticated()
            login = nil
            emit("HGST 索引完成", count, 0)
        } catch {
            close()
            throw error
        }
    }
    func send(_ map: Map) throws {
        try token.test()
        var data = try encoded(map)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }
    func read() throws -> Map {
        while true {
            try token.test()
            if let idx = buffer.firstIndex(of: 10) {
                let data = Data(buffer[..<idx])
                buffer.removeSubrange(...idx)
                let obj = try json(data)
                if let err = obj["error"] as? String { throw Failure(err) }
                if let phase = obj["progress"] as? String {
                    emit(phase, obj["done"] as? Int ?? 0, obj["total"] as? Int ?? 0)
                    continue
                }
                return obj
            }
            if let login, proc.isRunning { try login.handle(proc.processIdentifier) }
            let handle = output.fileHandleForReading
            var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            if poll(&fd, 1, 250) == 0 { continue }
            let data = handle.availableData
            if data.isEmpty, login != nil {
                try token.test()
                throw Failure(login?.reused == true
                    ? "NAS 连接失败，请检查网络。如 SSH 密码已更改，请在「NAS 密码」中更新或忘记。"
                    : "NAS 连接失败，请检查网络、SSH 主机密钥和登录密码。")
            }
            try check(!data.isEmpty && buffer.count < 4 * MiB, "NAS 连接中断，请核对 SSH 主机密钥和认证")
            buffer.append(data)
        }
    }
    func close() {
        login = nil
        cancellation?.cancel()
        try? input.fileHandleForWriting.close()
        if proc.isRunning { proc.terminate() }
        try? output.fileHandleForReading.close()
    }
    func finish() throws {
        try send(["finish": true])
        try check(try read()["finished"] as? Bool == true, "归档会话未完成")
    }
    func value(_ side: Side, _ n: Int, _ kind: String) throws -> (String, Bool) {
        let key = try side.key(n, kind)
        if let result = cache.get(key) {
            hits += 1
            return result
        }
        let v: (String, Bool)
        if let file = side.file {
            v = try digest(file, side.stamp, n, kind == "sample", token, emit)
        } else {
            try send(["digest": kind])
            guard let res = try read()["value"] as? Map, let sha = res["sha"] as? String,
                sha.has("^[0-9a-f]{64}$"), let zero = res["zero"] as? Bool
            else { throw Failure("校验结果无效") }
            v = (sha, zero)
        }
        cache.put(key, v.0, v.1)
        return v
    }
    func match(_ a: Side, _ b: Side) throws -> String {
        let x = a.stamp[2]
        let y = b.stamp[2]
        let n = min(x, y)
        try check(n > 0 && max(x, y) - n <= 1, "候选大小异常")
        func same(_ left: (String, Bool), _ right: (String, Bool)) -> Bool {
            left.0 == right.0 && (x == y || (x > y ? left.1 : right.1))
        }
        if let l = cache.get(try a.key(n, "full")), let r = cache.get(try b.key(n, "full")) {
            hits += 1
            return same(l, r) ? "confirmed" : "different"
        }
        if n > 12 * MiB {
            if try !same(value(a, n, "sample"), value(b, n, "sample")) { return "different" }
            if fast { return "probable" }
        }
        return try same(value(a, n, "full"), value(b, n, "full")) ? "confirmed" : "different"
    }
    func process(_ film: Film, _ root: URL, _ version: Bool) throws -> Film {
        var r = film
        let id = try r.file.stamp()
        try check(
            r.file.safe && r.file.path.hasPrefix(root.path + "/") && id == r.stamp && r.size > 0,
            "文件已变更或为空，请重新扫描")
        if write { try r.verify(root) }
        let local = Side(file: r.file, location: ["local", r.file.path], stamp: id)
        let before = hits
        emit("番号与大小筛选", 0, 0)
        try send(["code": r.code, "size": r.size, "target": r.target])
        var result = try read()
        while let candidate = result["candidate"] as? String {
            guard let identity = result["stamp"] as? [Int], identity.count == 5 else {
                throw Failure("存档文件信息无效")
            }
            let verdict = try match(
                local, Side(file: nil, location: ["nas", host, candidate] as [Any], stamp: identity))
            try check(try r.file.stamp() == id, "本机文件已变化")
            try send(["match": verdict])
            result = try read()
        }
        try check(try r.file.stamp() == id, "本机文件已变化")
        let state = result["status"] as? String ?? ""
        r.existing = result["existing"] as? String ?? ""
        r.status =
            ["duplicate": "重复跳过", "probable": "疑似重复", "conflict": "版本差异", "new": "未归档"][state] ?? "待核对"
        r.reason = (result["reason"] as? String ?? "") + (hits > before ? " · 已用缓存" : "")
        if !write || state == "duplicate" || (state == "conflict" && !version) {
            if let full = cache.get(try local.key(r.size, "full")) { hashLog.append(full.0 + "  " + r.code) }
            try send(["skip": true])
            return r
        }
        try check(state == "new" || (state == "conflict" && version), "不允许在未核实的情况下归档")
        let fp = try value(local, r.size, "full").0
        try r.verify(root)
        let paths = try r.package()
        let list: [[Any]] = try paths.enumerated().map { i, p in
            [p.lastPathComponent.nfc, try p.stamp()[2], i == 0 ? fp : try p.bytes().digest]
        }
        try send(["version": version, "files": list, "sha": fp])
        for (i, p) in paths.enumerated() {
            let req = try read()
            let size = list[i][1] as! Int
            guard let offset = req["offset"] as? Int, offset >= 0, offset <= size else {
                throw Failure("断点位置无效")
            }
            let file = try FileHandle(forReadingFrom: p)
            defer { try? file.close() }
            var prefix = SHA256()
            try readChunks(file, offset, token) { b, n in
                prefix.update(data: b)
                emit("核对续传位置", n, offset)
            }
            try check(hex(prefix.finalize()) == req["prefix"] as? String, "断点内容不符，保留原件")
            try send(["resume": true])
            if i == 0 { emit("顺序写入", offset, size) }
            try readChunks(file, size - offset, token) { b, n in
                try self.input.fileHandleForWriting.write(contentsOf: b)
                if i == 0 { self.emit("顺序写入", offset + n, size) }
            }
            try check(try read()["received"] as? Int == size, "接收大小不符")
        }
        var done = try read()
        if done["verifying"] as? Bool == true { done = try read() }
        guard let dest = done["done"] as? String, let stamp = done["stamp"] as? [Int], stamp.count == 5 else {
            throw Failure("存档确认失败，请重新比对")
        }
        let remote = Side(
            file: nil, location: ["nas", host, dest + "/" + (list[0][0] as! String)] as [Any], stamp: stamp)
        cache.put(try remote.key(r.size, "full"), fp)
        for file in list { hashLog.append((file[2] as! String) + "  " + dest + "/" + (file[0] as! String)) }
        r.existing = dest
        r.status = "已归档"
        r.reason = "已顺序写入并读回校验"
        if !test {
            let files = (try? fn(["ls", alias + "/" + dest]))?["data"] as? [Map] ?? []
            if !list.allSatisfy({ field in
                files.contains {
                    ($0["name"] as? String)?.nfc == field[0] as? String
                        && ($0["size"] as? Int) == field[1] as? Int
                }
            }) {
                r.status = "待核对"
                r.reason = "已写入，飞牛复核失败"
            }
        }
        return r
    }
}
