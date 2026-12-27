import AVFoundation
import Darwin
import Foundation

enum Shelf: String, CaseIterable {
    case todo = "ToDo"
    case done = "Complete"
}
enum Job: String {
    case scan = "扫描影片"
    case compare = "比对 HGST"
    case organize = "只整理本机"
    case archive = "归档到 HGST"
}
func complete(_ root: URL) -> URL {
    let a = root.file("Complete")
    let b = root.file("Complate")
    return !a.exists && b.exists ? b : a
}
func rootOf(_ url: URL) -> URL {
    ["todo", "complete", "complate"].contains(url.lastPathComponent.lowercased())
        ? url.parent.physical : url.physical
}
func validDate(_ s: String) -> Bool {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    f.isLenient = false
    guard let d = f.date(from: s) else { return false }
    return f.string(from: d) == s
}
struct Film: Identifiable {
    let id = UUID()
    var file: URL, shelf: Shelf
    var added: Date?, addedSource = "添加日期"
    var stamp = [Int](), info = Info()
    var code = "", studio = "", title = "", actor = "", date = "", website = "", source = "文件名及内嵌标签"
    var fault = "", ready = false, repair = false, dirty = false
    var manualArt = false
    var picture: Picture?, nfoHash = "", oldPictures = [String: String]()
    var base = "", target = "", problem = "", status = "", reason = "", existing = ""
    var size: Int { stamp.count > 2 ? stamp[2] : 0 }
    var group: String { region(code, studio) }
    var studioLabel: String {
        let name = studio.trim
        return name.isEmpty || name.lowercased() == "unknown" ? "未识别片商" : name
    }
    var labels: [String] {
        actor.replace("[,，]", "、").split(separator: "、").map { String($0).trim }.filter { !$0.isEmpty }
    }
    var canEdit: Bool { !ready && fault.isEmpty }
    var canChange: Bool {
        canEdit || (ready && (fault.isEmpty || repair) && file.parent.lastPathComponent.nfc == file.stem)
    }
    var canEditNFO: Bool { shelf == .done && ready && canChange && fault.isEmpty && !repair }
    var summary: String { status.isEmpty ? (!problem.isEmpty ? "待核对" : ready ? "已整理" : "待整理") : status }
    var attention: Bool { !problem.isEmpty || ["版本差异", "未完成", "待核对", "疑似重复"].contains(status) }
    func destination(_ root: URL) -> URL {
        shelf == .done ? file.parent : complete(root).file(studio).file(base)
    }
    func eligible(_ job: Job) -> Bool {
        switch job {
        case .scan: return true
        case .compare: return !target.isEmpty && fault.isEmpty
        case .organize: return shelf == .todo && problem.isEmpty
        case .archive: return problem.isEmpty
        }
    }
    mutating func assess(_ root: URL) {
        target = ""
        base = ""
        problem = fault
        if !fault.isEmpty { return }
        do {
            try check(code.has(#"^[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)*$"#) && code.count < 36, "请核对番号")
            guard var category = studios[studio] else { throw Failure("请选择片商") }
            let known = identify(code).1
            try check(known.isEmpty || studio == known, "片商与番号不一致")
            try check(date.isEmpty || validDate(date), "日期应为 YYYY-MM-DD")
            let tail = "-" + (labels.isEmpty ? "unknown" : labels.joined(separator: "、").safeName)
            try check(tail.utf8.count < 168, "演员名过长")
            var t = title.safeName
            if (code + t + tail).utf8.count > 237 {
                while (code + t + tail).utf8.count > 232 && !t.isEmpty { t.removeLast() }
                t += "…"
            }
            base = ready ? file.stem : code + (t.isEmpty ? "" : "-" + t) + tail
            try check(!base.isEmpty && !base.hasPrefix(".") && !base.contains("/"), "文件名不合法")
            if studio == "HEYZO" {
                try check(code.has("^HEYZO-[0-9]{4,5}$"), "HEYZO 番号格式不符")
                let n = Int(code.dropFirst(6)) ?? 0
                let lo = max(0, (n - 1) / 100) * 100
                category +=
                    "/"
                    + (n > 1000
                        ? "HEYZO-1001-" : String(format: "HEYZO-%04d-%04d", lo == 0 ? 0 : lo + 1, lo + 100))
            }
            target = category + "/" + (category.hasPrefix("国产/") ? base : code)
            try check(ready || !t.isEmpty, "待补片名")
            try check(shelf == .done || !destination(root).exists, "本机同名目录已存在")
            try check(picture != nil, "待补原图")
        } catch { problem = error.localizedDescription }
    }
    func nfoText() throws -> String {
        if ready { return try file.nfo.bytes(3_000_000).string }
        guard let pic = picture, !base.isEmpty else { throw Failure(problem) }
        let name = (code + " " + title).trim
        func tag(_ key: String, _ text: String) -> String { "<\(key)>\(text.escaped)</\(key)>" }
        var lines = [
            tag("title", name), tag("originaltitle", title.isEmpty ? code : title), tag("sorttitle", name),
            tag("id", code), tag("num", code),
            "<uniqueid type=\"local\" default=\"true\">\(code.escaped)</uniqueid>",
        ]
        if !date.isEmpty {
            lines += [tag("premiered", date), tag("releasedate", date), tag("year", String(date.prefix(4)))]
        }
        lines += [
            tag("studio", studio == "S1" ? "S1 NO.1 STYLE" : studio),
            tag("runtime", String(Int((info.seconds / 60).rounded()))),
        ]
        if !website.isEmpty { lines.append(tag("website", website)) }
        for (i, a) in (labels.isEmpty ? ["unknown"] : labels).enumerated() {
            lines.append("<actor>" + tag("name", a) + tag("order", String(i)) + "</actor>")
        }
        for k in roles {
            let ref = (base + "-" + k + "." + pic.ext).escaped
            lines.append(
                k == "fanart"
                    ? "<fanart><thumb>\(ref)</thumb></fanart>" : "<thumb aspect=\"\(k)\">\(ref)</thumb>")
        }
        let v =
            tag("codec", info.vc) + tag("width", String(info.width)) + tag("height", String(info.height))
            + tag("durationinseconds", String(Int(info.seconds.rounded())))
        let a =
            info.ac.isEmpty
            ? "" : "<audio>" + tag("codec", info.ac) + tag("channels", String(info.channels)) + "</audio>"
        lines.append("<fileinfo><streamdetails><video>" + v + "</video>" + a + "</streamdetails></fileinfo>")
        let text =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<movie>\n  " + lines.joined(separator: "\n  ")
            + "\n</movie>\n"
        _ = try parseXML(Data(text.utf8))
        return text
    }
    func plan(_ root: URL) -> String {
        let extra = existing.isEmpty ? "" : "\n\nHGST 已有文件\n" + existing
        let list =
            [base + "." + file.pathExtension, base + ".nfo"]
            + roles.map { base + "-" + $0 + "." + (picture?.ext ?? "缺图") }
        return "原文件\n" + file.path + extra + "\n\n本机目录\n" + destination(root).path + "\n\nHGST 目录\n" + archive
            + "/" + (status == "已归档" ? existing : target) + "\n\n文件清单\n" + list.joined(separator: "\n")
    }
}
func parseXML(_ data: Data) throws -> XMLDocument {
    try check(!data.string.uppercased().contains("<!DOCTYPE"), "NFO 含不支持的文档定义")
    let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveAll])
    try check(doc.rootElement()?.name == "movie", "需要 movie 格式的 NFO")
    return doc
}
func refs(_ root: XMLElement) -> [XMLElement] {
    root.elements(forName: "thumb")
        + root.elements(forName: "fanart").flatMap { $0.elements(forName: "thumb") }
}
// Scan ordinary system-supported formats even when FFmpeg is not installed.
private func loadSystemMedia(_ file: URL) async throws -> Info {
    let asset = AVURLAsset(url: file)
    guard let video = try await asset.loadTracks(withMediaType: .video).first else {
        throw Failure("系统无法读取该视频，请安装 FFmpeg 后重新扫描")
    }
    let duration = try await asset.load(.duration).seconds
    try check(duration.isFinite && duration > 0 && duration < 1e9, "视频时长无效，请安装 FFmpeg 后重新扫描")
    let size = try await video.load(.naturalSize)
    func codec(_ description: CMFormatDescription?) -> String {
        guard let description else { return "" }
        var type = CMFormatDescriptionGetMediaSubType(description).bigEndian
        let raw = withUnsafeBytes(of: &type) { String(decoding: $0, as: UTF8.self).trim }
        return ["avc1":"h264", "hvc1":"hevc", "hev1":"hevc", "mp4a":"aac"][raw] ?? raw
    }
    let common = (try? await asset.load(.commonMetadata)) ?? []
    func metadata(_ key: AVMetadataKey) async -> String {
        guard let item = AVMetadataItem.metadataItems(from: common, withKey: key, keySpace: .common).first
        else { return "" }
        return (try? await item.load(.stringValue)) ?? ""
    }
    let audio = try await asset.loadTracks(withMediaType: .audio).first
    let vc = try await video.load(.formatDescriptions).first
    let ac = try await audio?.load(.formatDescriptions).first
    let channels = ac.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 0
    return Info(seconds: duration, width: Int(size.width), height: Int(size.height), vc: codec(vc),
                ac: codec(ac), channels: Int(channels), title: await metadata(.commonKeyTitle), artist: await metadata(.commonKeyArtist))
}
// One async reader per bounded scan worker. Do not block the UI or wait indefinitely.
private final class ProbeResponse: @unchecked Sendable {
    let ready = DispatchSemaphore(value: 0)
    var result: Result<Info, Error>?
}
func systemProbe(_ file: URL, token: Token) throws -> Info {
    let response = ProbeResponse()
    let task = Task.detached {
        defer { response.ready.signal() }
        do { response.result = .success(try await loadSystemMedia(file)) }
        catch { response.result = .failure(error) }
    }
    defer { task.cancel() }
    let end = DispatchTime.now() + 55
    while response.ready.wait(timeout: .now() + 0.2) != .success {
        try token.test()
        try check(DispatchTime.now() < end, "系统读取视频信息超时")
    }
    guard let result = response.result else { throw Failure("未读取到媒体信息") }
    return try result.get()
}
func probe(_ file: URL, _ stamp: [Int], _ token: Token) throws -> Info {
    let hasProbe = fm.isExecutableFile(atPath: tool("ffprobe").path)
    let key = Data(((hasProbe ? "media-v2" : "system-v1") + String(describing: stamp)).utf8).digest
    if let payload = cache.get(key, probe: true)?.0, let data = Data(base64Encoded: payload),
        let i = try? JSONDecoder().decode(Info.self, from: data)
    {
        return i
    }
    if !hasProbe {
        try token.test()
        let result = try systemProbe(file, token: token)
        try check(try file.stamp() == stamp, "读取时视频已变化")
        cache.put(key, try JSONEncoder().encode(result).base64EncodedString(), probe: true)
        return result
    }
    let b = try run(
        tool("ffprobe"),
        [
            "-v", "error", "-protocol_whitelist", "file,pipe", "-show_entries",
            "format=duration:format_tags=title,artist:stream=codec_type,codec_name,width,height,channels:stream_disposition=attached_pic",
            "-of", "json", file.path,
        ], limit: 55, token: token)
    let obj = try json(b)
    let streams = obj["streams"] as? [Map] ?? []
    guard
        let v = streams.first(where: {
            $0["codec_type"] as? String == "video"
                && (($0["disposition"] as? Map)?["attached_pic"] as? Int ?? 0) == 0
        }), let f = obj["format"] as? Map, let secs = Double(f["duration"] as? String ?? ""), secs.isFinite,
        secs > 0, secs < 1e9
    else { throw Failure("无法读取视频参数") }
    let a = streams.first { $0["codec_type"] as? String == "audio" } ?? [:]
    let tags = f["tags"] as? Map ?? [:]
    let i = Info(
        seconds: secs, width: v["width"] as? Int ?? 0, height: v["height"] as? Int ?? 0,
        vc: v["codec_name"] as? String ?? "", ac: a["codec_name"] as? String ?? "",
        channels: a["channels"] as? Int ?? 0, title: tags["title"] as? String ?? "",
        artist: tags["artist"] as? String ?? "")
    try check(try file.stamp() == stamp, "读取时视频已变化")
    cache.put(key, try JSONEncoder().encode(i).base64EncodedString(), probe: true)
    return i
}

struct FolderIndex {
    let all: Set<URL>, picturesByName: [String: [URL]], picturesByID: [String: [URL]], ids: Set<String>,
        videos: [URL], images: [URL], subtitles: [URL], nfos: [URL]
    init(_ files: [URL]) {
        all = Set(files)
        videos = files.filter { movies.contains($0.ext) }
        images = files.filter { pictures.contains($0.ext) }
        nfos = files.filter { $0.ext == "nfo" }
        subtitles = files.filter { ["srt", "ass", "vtt", "sub", "idx"].contains($0.ext) }
        picturesByName = Dictionary(grouping: images) { $0.stem.lowercased() }
        picturesByID = Dictionary(grouping: images) { identify($0.stem).0 }
        ids = Set(Dictionary(grouping: videos) { identify($0.stem).0 }.filter { $0.value.count > 1 }.keys)
    }
    func read(_ p: URL, _ shelf: Shelf, _ token: Token) -> Film {
        var r = Film(file: p, shelf: shelf)
        let (k, brand, n) = identify(p.stem)
        r.code = k
        r.studio = brand
        do {
            r.stamp = try p.stamp()
            r.readAddedDate()
            r.info = try probe(p, r.stamp, token)
            let split = String(p.stem.dropFirst(n)).trimmingCharacters(in: CharacterSet(charactersIn: " _-"))
                .components(separatedBy: "#")
            r.title = n > 0 ? split[0].trim : ""
            r.actor = split.dropFirst().map { $0.trim }.joined(separator: "、")
            if r.studio.isEmpty && !k.isEmpty {
                for name in [p.parent.lastPathComponent, p.parent.parent.lastPathComponent]
                where studios[name] != nil {
                    r.studio = name
                    break
                }
                for (frag, g) in [
                    ("1pon", "1pondo"), ("paco", "Pacopacomama"), ("mura", "MuraMura"), ("10mu", "10Musume"),
                ] where r.info.title.lowercased().contains(frag) {
                    r.studio = g
                    break
                }
            }
            if r.title.isEmpty && !r.info.title.has(#"(?i)@|https?:|\.com|\.mp4"#)
                && identify(r.info.title).0 != k
            {
                r.title = r.info.title.trim
            }
            if r.actor.isEmpty { r.actor = r.info.artist.trim }
            let only = videos.count == 1
            if all.contains(p.nfo) {
                let data = try p.nfo.bytes(3_000_000)
                let doc = try parseXML(data)
                let m = doc.rootElement()!
                func field(_ name: String) -> String {
                    m.elements(forName: name).first?.stringValue?.trim ?? ""
                }
                let id = field("id").isEmpty ? field("num") : field("id")
                if !id.isEmpty && p.stem.hasPrefix(id + "-") && (k.isEmpty || id.hasPrefix(k + "-")) {
                    r.code = id
                }
                // FC2 filenames are parsed as FC2-123 even when the NFO uses FC2-PPV-123.
                // Require a full match. A partial number or an extra suffix is not an alias.
                let fc2Alias = k.hasPrefix("FC2-") && canonical(id) == k
                try check(!r.code.isEmpty && (id.isEmpty || r.code == id || fc2Alias), "NFO 番号与文件名不一致")
                if fc2Alias && !field("num").isEmpty {
                    try check(canonical(field("num")) == k, "NFO 番号与文件名不一致")
                }
                if !field("studio").isEmpty {
                    r.studio = field("studio") == "S1 NO.1 STYLE" ? "S1" : field("studio")
                }
                let known = identify(r.code).1
                try check(known.isEmpty || known == r.studio, "NFO 片商与番号不一致")
                r.title = field("originaltitle").isEmpty ? field("title") : field("originaltitle")
                for prefix in [id, r.code] where !prefix.isEmpty {
                    if r.title == prefix { r.title = ""; break }
                    if r.title.hasPrefix(prefix + " ") {
                        r.title = String(r.title.dropFirst(prefix.count + 1))
                        break
                    }
                }
                r.actor = m.elements(forName: "actor").compactMap {
                    $0.elements(forName: "name").first?.stringValue
                }.joined(separator: "、")
                r.date = field("premiered").isEmpty ? field("releasedate") : field("premiered")
                r.website = field("website")
                r.source = "已有 NFO"
                r.nfoHash = data.digest
                try check(only && p.parent.lastPathComponent.nfc == p.stem, "成套影片需要独立同名文件夹")
                let allowed = Set(roles.map { p.stem + "-" + $0 })
                let others = all.subtracting([p, p.nfo])
                let links = refs(m).map { $0.stringValue?.nfc ?? "" }
                func standard(_ name: String) -> Bool {
                    let path = name as NSString
                    return !name.contains("/") && allowed.contains(path.deletingPathExtension)
                        && pictures.contains(path.pathExtension.lowercased())
                }
                try check(
                    others.allSatisfy { standard($0.lastPathComponent.nfc) } && links.allSatisfy(standard)
                        && Set(others.map { $0.stem }).count == others.count
                        && Set(links.map { ($0 as NSString).deletingPathExtension }).count == links.count,
                    "文件清单或 NFO 配图引用异常")
                r.ready = true
                for q in others.sorted(by: {
                    $0.lastPathComponent.contains("-poster.") && !$1.lastPathComponent.contains("-poster.")
                }) {
                    if r.picture == nil, let art = try? Picture(q) {
                        r.picture = art
                        r.oldPictures[q.lastPathComponent.nfc] = art.hash
                    } else {
                        r.oldPictures[q.lastPathComponent.nfc] = try q.bytes().digest
                    }
                }
                if let pic = r.picture, Set(r.oldPictures.values) == [pic.hash],
                    Set(links) == Set(allowed.map { $0 + "." + pic.ext }),
                    Set(links) == Set(r.oldPictures.keys)
                {
                } else {
                    r.repair = true
                    r.fault = "配图缺失或不一致，可手动更换"
                }
            } else {
                try check(shelf == .todo, "已整理目录缺少匹配的 NFO")
                try check(!nfos.contains(where: { only || identify($0.stem).0 == k }), "有未匹配的 NFO")
                try check(k.isEmpty || !ids.contains(k), "同目录内有相同番号，请先分开")
                try check(!subtitles.contains { only || $0.stem.hasPrefix(p.stem) }, "有外挂字幕，请先核对")
                var options = picturesByName[p.stem.lowercased()] ?? []
                if options.isEmpty && !k.isEmpty { options = picturesByName[k.lowercased()] ?? [] }
                if options.isEmpty && !k.isEmpty { options = picturesByID[k] ?? [] }
                if options.isEmpty && only {
                    options = images.filter {
                        ["poster", "fanart", "thumb", "cover", "folder"].contains($0.stem.lowercased())
                    }
                }
                if let first = options.first {
                    let pic = try Picture(first)
                    for other in options.dropFirst() {
                        try check(try other.bytes().digest == pic.hash, "存在多张不同配图")
                    }
                    r.picture = pic
                }
            }
        } catch { r.fault = error.localizedDescription }
        return r
    }
}

func scan(_ root: URL, token: Token, progress: @escaping (Int, Int) -> Void) throws -> [Film] {
    try check(root.isFolder && root.safe, "请选择可用的 movie 根目录")
    var pending = [(FolderIndex, URL, Shelf)]()
    func walk(_ folder: URL, _ shelf: Shelf) throws {
        try token.test()
        try check(folder.isFolder && folder.safe, "不能使用链接目录 \(folder.path)")
        let urls = try folder.files().sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let index = FolderIndex(urls.filter { (try? $0.stamp()) != nil })
        for v in index.videos { pending.append((index, v, shelf)) }
        for d in urls where d.isFolder { try walk(d, shelf) }
    }
    for (s, d) in [(Shelf.todo, root.file("ToDo")), (.done, complete(root))] where d.exists { try walk(d, s) }
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount =
        (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true ? 4 : 1
    let results = ScanResults()
    let count = pending.count
    for (i, item) in pending.enumerated() {
        queue.addOperation {
            if token.stopped { return }
            let r = autoreleasepool { item.0.read(item.1, item.2, token) }
            results.add(i, r) { done, _ in progress(done, count) }
        }
    }
    queue.waitUntilAllOperationsAreFinished()
    try token.test()
    var rows = results.values.sorted { $0.key < $1.key }.map { $0.value }
    let groups = Dictionary(grouping: rows.compactMap { $0.ready ? nil : $0.picture?.url }) { $0 }
    for i in rows.indices {
        if let u = rows[i].picture?.url, (groups[u]?.count ?? 0) > 1 { rows[i].fault = "多部影片共用同一源图" }
        rows[i].assess(root)
    }
    return rows
}
private final class ScanResults {
    var values = [Int: Film]()
    let lock = NSLock()
    func add(_ i: Int, _ row: Film, _ progress: (Int, Int) -> Void) {
        lock.withLock {
            values[i] = row
            progress(values.count, values.count)
        }
    }
}
