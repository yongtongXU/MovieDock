import AppKit
import CryptoKit
import Foundation
import ImageIO
import SQLite3

typealias Map = [String: Any]
let fm = FileManager.default
let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: fm.currentDirectoryPath)
let testing = CommandLine.arguments.contains("--selftest")
let runDir = fm.temporaryDirectory.physical.appendingPathComponent("MovieDock-" + UUID().uuidString)
let home =
    testing
    ? runDir.appendingPathComponent("Support")
    : fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MovieDock")
let configPath = home.file("config.json")
let config: Map = (try? json(configPath.bytes(64 * 1024))) ?? [:]
var nasReady: Bool {
    ["archive", "fnos_alias", "mount", "ssh", "fnos_cli", "fnos_profile"].allSatisfy {
        (config[$0] as? String)?.trim.isEmpty == false
    }
}
func editNASConfig() {
    guard !testing else { return }
    do {
        if !configPath.exists {
            try fm.copyItem(at: resources.file("config.example.json"), to: configPath)
        }
        try check(configPath.safe, "请使用本机配置文件")
        NSWorkspace.shared.activateFileViewerSelecting([configPath])
        warn("请编辑 config.json 后重新打开 MovieDock。密码请通过「NAS 密码」保存在钥匙串中。")
    } catch { warn(error.localizedDescription) }
}
let archive = config["archive"] as? String ?? ""
let brands = (try? json(Data(contentsOf: resources.file("brands.json")))) ?? [:]
let studios = brands["studios"] as? [String: String] ?? [:]
let prefixes = brands["prefix"] as? [String: String] ?? [:]
let pictures = Set(["jpg", "jpeg", "webp", "png"])
let movies = Set("mp4 mkv m4v ts wmv mov avi flv webm mpg mpeg m2ts rmvb".components(separatedBy: " "))
let roles = ["poster", "thumb", "fanart"]
let MiB = 1_048_576
struct Failure: LocalizedError {
    let text: String
    init(_ message: String) { text = message }
    var errorDescription: String? { text }
}
func check(_ valid: Bool, _ message: String) throws { if !valid { throw Failure(message) } }
func json(_ data: Data) throws -> Map {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? Map else { throw Failure("无效响应") }
    return obj
}
func encoded(_ obj: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
}
func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
}
extension Data {
    var digest: String { hex(SHA256.hash(data: self)) }
    var string: String { String(decoding: self, as: UTF8.self) }
}
extension URL {
    func file(_ name: String) -> URL { appendingPathComponent(name, isDirectory: false) }
    var parent: URL { deletingLastPathComponent() }
    var stem: String { deletingPathExtension().lastPathComponent.nfc }
    var ext: String { pathExtension.lowercased() }
    var nfo: URL { deletingPathExtension().appendingPathExtension("nfo") }
    var exists: Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }
    var physical: URL {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: isFolder)
        }
        if path == "/" { return self }
        return parent.physical.file(lastPathComponent)
    }
    var safe: Bool { path == physical.path }
    var isFolder: Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
    func folder() throws {
        try fm.createDirectory(
            at: self, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try check(isFolder && safe, "请检查目录或符号链接 \(path)")
    }
    func files() throws -> [URL] {
        try fm.contentsOfDirectory(at: self, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    }
    func stamp() throws -> [Int] {
        var st = stat()
        try check(lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG, "文件不存在或类型已改变 \(lastPathComponent)")
        func ns(_ t: timespec) -> Int { t.tv_sec * 1_000_000_000 + t.tv_nsec }
        return [
            Int(st.st_dev), Int(truncatingIfNeeded: st.st_ino), Int(st.st_size), ns(st.st_mtimespec),
            ns(st.st_ctimespec),
        ]
    }
    func bytes(_ max: Int = 80 * MiB) throws -> Data {
        try check(try stamp()[2] <= max, "文件过大 \(lastPathComponent)")
        return try Data(contentsOf: self)
    }
    func moveNew(to dest: URL) throws {
        if renamex_np(path, dest.path, UInt32(RENAME_EXCL)) != 0 {
            throw Failure("无法移动 \(lastPathComponent) · " + String(cString: strerror(errno)))
        }
    }
}
extension String {
    var trim: String { trimmingCharacters(in: .whitespacesAndNewlines).nfc }
    var nfc: String { precomposedStringWithCanonicalMapping }
    var url: URL { URL(fileURLWithPath: (self as NSString).expandingTildeInPath) }
    var safeName: String {
        replace(#"[\x00-\x1f\\/:*?"<>|]+"#, " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }
    func replace(_ re: String, _ with: String) -> String {
        replacingOccurrences(of: re, with: with, options: .regularExpression)
    }
    func matches(_ re: String) -> [[String]] {
        guard let rx = try? NSRegularExpression(pattern: re) else { return [] }
        let s = self as NSString
        return rx.matches(in: self, range: NSRange(location: 0, length: s.length)).map { m in
            (0..<m.numberOfRanges).map {
                let r = m.range(at: $0)
                return r.location == NSNotFound ? "" : s.substring(with: r)
            }
        }
    }
    func first(_ re: String, _ i: Int = 1) -> String {
        guard let m = matches(re).first, m.count > i else { return "" }
        return m[i]
    }
    func has(_ re: String) -> Bool { range(of: re, options: .regularExpression) != nil }
    var escaped: String {
        replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
func human(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
func clock(_ t: Double) -> String {
    let n = Int(t.isFinite ? max(0, t) : 0)
    return (n >= 3600 ? "\(n/3600):" : "") + String(format: "%02d:%02d", n / 60 % 60, n % 60)
}
func stampTime() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: Date()) + "-" + String(UUID().uuidString.prefix(6))
}
func tool(_ name: String) -> URL {
    let bundled = Bundle.main.bundleURL.file("Contents/Helpers/" + name)
    if bundled.exists { return bundled }
    return ["/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"].map { ($0 + name).url }.first(where: {
        $0.exists
    }) ?? bundled
}
final class Token: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    var stopped: Bool { lock.withLock { ended } }
    func cancel() { lock.withLock { ended = true } }
    func test() throws { if stopped { throw CancellationError() } }
}
func run(_ exe: URL, _ args: [String], limit: Double = 45, token: Token? = nil) throws -> Data {
    try token?.test()
    if ["ffmpeg", "ffprobe"].contains(exe.lastPathComponent), !fm.isExecutableFile(atPath: exe.path) {
        throw Failure("此格式需要本机安装 FFmpeg。可用 Homebrew 安装 ffmpeg 后重试。")
    }
    let p = Process()
    let o = Pipe()
    p.executableURL = exe
    p.arguments = args
    p.standardOutput = o
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let deadline = Date().addingTimeInterval(limit)
    let watch = DispatchSource.makeTimerSource(queue: .global())
    watch.schedule(deadline: .now() + 0.15, repeating: 0.2)
    watch.setEventHandler {
        if p.isRunning && (Date() > deadline || token?.stopped == true) { p.terminate() }
    }
    watch.resume()
    defer { watch.cancel() }
    let data = try o.fileHandleForReading.readToEnd() ?? Data()
    p.waitUntilExit()
    try token?.test()
    try check(p.terminationStatus == 0, "\(exe.lastPathComponent) 执行失败或超时 (\(p.terminationStatus))")
    return data
}
final class Cache {
    private var db: OpaquePointer?
    private let lock = NSLock()
    init(_ file: URL) {
        if sqlite3_open(file.path, &db) == SQLITE_OK {
            sqlite3_busy_timeout(db, 1000)
            sqlite3_exec(
                db,
                "CREATE TABLE IF NOT EXISTS digests (id TEXT PRIMARY KEY, digest TEXT NOT NULL, tail INTEGER NOT NULL); CREATE TABLE IF NOT EXISTS probes (id TEXT PRIMARY KEY, payload TEXT NOT NULL)",
                nil, nil, nil)
        }
    }
    deinit { sqlite3_close(db) }
    // Only SHA-256 keys, hex digests and base64 payloads enter the SQL.
    func get(_ id: String, probe: Bool = false) -> (String, Bool)? {
        lock.withLock {
            var q: OpaquePointer?
            defer { sqlite3_finalize(q) }
            let cols = probe ? "payload,0 FROM probes" : "digest,tail FROM digests"
            guard id.has(#"^[0-9a-f]{64}$"#),
                sqlite3_prepare_v2(db, "SELECT \(cols) WHERE id='\(id)'", -1, &q, nil) == SQLITE_OK,
                sqlite3_step(q) == SQLITE_ROW, let s = sqlite3_column_text(q, 0)
            else { return nil }
            let text = String(cString: s)
            guard probe || text.has(#"^[0-9a-f]{64}$"#) else { return nil }
            return (text, sqlite3_column_int(q, 1) == 1)
        }
    }
    func put(_ id: String, _ value: String, _ tail: Bool = false, probe: Bool = false) {
        guard id.has(#"^[0-9a-f]{64}$"#), value.has(probe ? #"^[A-Za-z0-9/+=]+$"# : #"^[0-9a-f]{64}$"#) else {
            return
        }
        lock.withLock {
            let sql =
                probe
                ? "probes VALUES ('\(id)','\(value)')" : "digests VALUES ('\(id)','\(value)',\(tail ? 1:0))"
            _ = sqlite3_exec(db, "INSERT OR REPLACE INTO " + sql, nil, nil, nil)
        }
    }
}
let cache = Cache(home.file("checksums-v1.sqlite3"))

struct FC2Code {
    let number: String
    let hasPPV: Bool
    let length: Int
    var code: String { (hasPPV ? "FC2-PPV-" : "FC2-") + number }
    var alternative: String { (hasPPV ? "FC2-" : "FC2-PPV-") + number }

    init?(_ text: String, prefix: Bool = false) {
        guard text.prefix(3).uppercased() == "FC2",
            let m = text.matches(#"(?i)^FC2[ _.-]*(?:(PPV)[ _.-]*)?([0-9]{2,9})(?![0-9])"#).first,
            prefix || m[0].count == text.count
        else { return nil }
        length = m[0].count
        hasPPV = !m[1].isEmpty
        number = m[2]
    }
}

// Only search results can use the other spelling. Stored identifiers keep their PPV marker.
func matchesSearchCode(_ a: String, _ b: String) -> Bool {
    if a == b { return !a.isEmpty }
    guard let left = FC2Code(a), let right = FC2Code(b) else { return false }
    return left.number == right.number
}

func identify(_ text: String) -> (String, String, Int) {
    let s = text.precomposedStringWithCompatibilityMapping.trim
    if let fc2 = FC2Code(s, prefix: true) { return (fc2.code, "FC2", fc2.length) }
    if let a = s.matches(
        #"(?i)^(?:(1pondo|caribbeancom|paco(?:pacomama)?|muramura|10musume)[ _.-]*)?(\d{6})([ _-])(\d{3})(?!\d)"#
    ).first {
        let b =
            [
                "1pondo": "1pondo", "caribbeancom": "Caribbeancom", "paco": "Pacopacomama",
                "pacopacomama": "Pacopacomama", "muramura": "MuraMura", "10musume": "10Musume",
            ][a[1].lowercased()] ?? ""
        let dash = b == "Caribbeancom" || (b.isEmpty && a[3] == "-")
        return (a[2] + (dash ? "-" : "_") + a[4], dash ? "Caribbeancom" : b, a[0].count)
    }
    if let a = s.matches(#"(?i)^(?:tokyo[- ]hot[ _-]*)?(n\d{4,5})(?!\d)"#).first {
        return (a[1].lowercased(), "Tokyo-Hot", a[0].count)
    }
    guard let a = s.matches(#"(?i)^(HEYZO|91CM|[a-z]{2,9})[ _-]*(\d{2,9})(?!\d)"#).first
    else { return ("", "", 0) }
    let p = a[1].uppercased()
    var k = p + "-" + (p == "HEYZO" ? String(repeating: "0", count: max(0, 4 - a[2].count)) : "") + a[2]
    var n = a[0].count
    if ["MDSR", "MD", "MDX", "MDL", "PMS"].contains(p) {
        let ep = String(s.dropFirst(n)).first(#"^-\d{1,2}(?!\d)"#, 0)
        k += ep
        n += ep.count
    }
    return (k, prefixes[p] ?? "", n)
}
func canonical(_ s: String) -> String {
    let v = s.precomposedStringWithCompatibilityMapping.trim
    let (k, _, n) = identify(v)
    return v.count == n ? k : ""
}
func region(_ code: String, _ studio: String = "") -> String {
    if let path = studios[studio] ?? studios[identify(code).1] {
        return String(path.split(separator: "/")[0])
    }
    if code.has(#"^\d{6}[-_]\d{3}$"#) { return "日本" }
    if code.has(#"^(MDHG|MDS|MDWP|MDL|HMP|JD|PMS|MTVQ|TM|XK|LAA|DD|XSJBW|麻豆|RS|PH)-"#) { return "国产" }
    return "未识别"
}
struct Info: Codable {
    var seconds = 0.0, width = 0, height = 0, vc = "", ac = "", channels = 0, title = "", artist = ""
}
struct Picture: Equatable {
    var url: URL
    let hash: String, ext: String, width: Int, height: Int
    func at(_ path: URL) -> Picture {
        var p = self
        p.url = path
        return p
    }
    var dim: String { "\(width) × \(height)" }
    init(_ path: URL, remote: Bool = false) throws {
        let data = try path.bytes()
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
            let t = CGImageSourceGetType(src) as String?,
            let suffix = ["public.jpeg": "jpg", "public.png": "png", "org.webmproject.webp": "webp"][t],
            let prop = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? Map,
            let w = prop[kCGImagePropertyPixelWidth as String] as? Int,
            let h = prop[kCGImagePropertyPixelHeight as String] as? Int
        else { throw Failure("需要 JPEG、PNG 或 WebP 图片") }
        try check(
            w > 0 && h > 0 && w <= 48_000_000 / max(h, 1) && CGImageSourceGetStatus(src) == .statusComplete,
            "图片过大或不完整")
        if remote { try check(min(w, h) >= 260 && max(w, h) >= 450, "仅有小缩略图") }
        url = path
        hash = data.digest
        ext = suffix
        width = w
        height = h
    }
    static func temporary(_ data: Data, remote: Bool = false) throws -> Picture {
        let u = runDir.file(UUID().uuidString)
        try data.write(to: u, options: .withoutOverwriting)
        return try Picture(u, remote: remote)
    }
}
func thumbnail(_ u: URL, _ limit: Int) -> NSImage? {
    guard let s = CGImageSourceCreateWithURL(u as CFURL, nil),
        let c = CGImageSourceCreateThumbnailAtIndex(
            s, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: limit, kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: c, size: .zero)
}
