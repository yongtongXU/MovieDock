import WebKit
import AVFoundation
import SwiftUI

// --selftest never reads the user's library, accesses websites or connects to a NAS.
@MainActor func selfTest(_ delegate: Application) {
    let w = delegate.store
    Task { @MainActor in
        do {
            if ProcessInfo.processInfo.environment["MOVIEDOCK_KEYCHAIN_TEST"] == "1" {
                try testSSHCredentials()
            }
            try await exercise(w, delegate.window)
            w.media.stop()
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? ""
            let build = info?["CFBundleVersion"] as? String ?? ""
            print("PASS MovieDock \(version) (\(build))")
            try? fm.removeItem(at: runDir)
            exit(0)
        } catch {
            print("FAIL:", error.localizedDescription)
            try? fm.removeItem(at: runDir)
            exit(1)
        }
    }
}
@MainActor func exercise(_ w: Workspace, _ window: NSWindow) async throws {
    func delay(_ ms: Int) async throws { try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    func wait(_ label: String, _ test: () -> Bool) async throws {
        let end = Date().addingTimeInterval(25)
        while !test() {
            try check(Date() < end, "超时 " + label + " " + w.message + " " + w.media.error)
            try await delay(40)
        }
    }
    func screenshot(_ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["MOVIEDOCK_REPORT"],
            let view = window.contentView
        else { return }
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: path.url.file(name + ".png"))
    }
    func multiSelection(_ name: String) async throws {
        w.chooseStudios(["FC2", "HEYZO"])
        w.chooseActors(["演员甲", "演员乙"])
        try check(w.checked.count == 25 && Set(w.checked.map { $0.id }).count == 25, "多人同片重复计数")
        w.chooseActors(["演员乙","演员丙"])
        try check(w.checked.count == 6 && w.selection.count == 30 &&
            Set(w.checked.map { $0.studio }) == Set(["FC2","HEYZO"]), "两类多选交集错误")
        try await delay(200)
        try screenshot("multi-" + name)
        if let path = ProcessInfo.processInfo.environment["MOVIEDOCK_REPORT"], let parent = window.contentView {
            let panel = NSHostingView(rootView: HStack(alignment: .top, spacing: 10) {
                FilterChoices(w: w, kind: .studio, close: {}).background(Color(nsColor: .windowBackgroundColor))
                FilterChoices(w: w, kind: .actor, close: {}).background(Color(nsColor: .windowBackgroundColor))
            }.padding(10))
            panel.frame = NSRect(origin: .zero, size: panel.fittingSize)
            parent.addSubview(panel)
            defer { panel.removeFromSuperview() }
            try await delay(240)
            if let image = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
                panel.cacheDisplay(in: panel.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: path.url.file("options-" + name + ".png"))
            }
        }
        w.chooseActors([])
        w.chooseStudios([])
        try check(w.checked.count == 30, "清空多选失败")
        print("Multi-selection", name, "combined, dedup, clear OK")
    }
    func metric(_ name: String, _ date: Date) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var task = proc_taskinfo()
        let sz = Int32(MemoryLayout.size(ofValue: task))
        _ = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &task, sz)
        print(
            name, "seconds", String(format: "%.3f", Date().timeIntervalSince(date)), "RSS MiB",
            Int(task.pti_resident_size) / MiB, "peak", usage.ru_maxrss / MiB)
    }
    func cpu() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec)
            / 1e6
    }
    let root = w.root
    let src = root.file("ToDo")
    let nas = runDir.file("nas")
    try src.folder()
    try nas.folder()
    try check(testing && root.path.hasPrefix(runDir.path + "/"), "测试目录越界")
    let t = Token()
    let file = runDir.file("demo.mp4")
    let cover = runDir.file("test.jpg")
    try check(
        identify("FC2-PPV-1234567").0 == "FC2-PPV-1234567" && identify("MD-0080-2 片名").0 == "MD-0080-2"
            && identify("1Pondo 010520 955").0 == "010520_955", "番号识别")
    try check(
        parseHit("MD-0080-2 Film", "MD-0080", "国产", "") == nil
            && parseHit("ABC MD-0080 片名", "MD-0080", "国产", "")?.0 == "MD-0080", "番号边界")
    try check(
        !allowed("https://img.jvid.com@localhost/file", true) && !allowed("file:///tmp/fake", false)
            && allowed("https://img.jvid.com/ok", true), "站点边界")
    let query = try Search("FC2-PPV-123456", "FC2", "FC2", false, allSites)
    let hits = try query.lookup("FC2", t) { link, _, _ in
        try check(link == "https://adult.contents.fc2.com/article/123456/", "FC2 官方地址只使用数字")
        return Data("<title>FC2-PPV-123456 测试片 | 本机</title>販売日 2022/03/04".utf8)
    }
    try check(hits.first?.code == "FC2-PPV-123456" && hits.first?.title == "测试片" &&
        hits.first?.date == "2022-03-04", "FC2 解析")
    try check(try Search("010520_955", "日本", "", false, allSites).providers.count == 5, "片商候选")
    let markers = try Search("MD-0080-2", "国产", "麻豆传媒", false, allSites)
    let seven = try markers.lookup("7mmtv", t) { u, _, _ in
        Data(
            (u.contains("_search")
                ? "<h3 class='video-title'><a href='/zh/amateur_content/20'>MD-0080-2 测试影片-小明</a></h3>"
                : "<h1>MD-0080-2 测试影片</h1>").utf8)
    }
    try check(seven.first?.actor == "小明", "国产候选解析")
    var sampleRow = Film(file: file, shelf: .todo)
    sampleRow.code = "HEYZO-1001"
    sampleRow.studio = "HEYZO"
    sampleRow.title = "测试"
    sampleRow.assess(root)
    try check(sampleRow.target.hasSuffix("HEYZO-1001-/HEYZO-1001"), "HEYZO 号段")
    let first = try Search("010520_955", "日本", "", false, allSites).lookup("1pondo", t) { _, _, _ in
        try encoded([
            "MovieID": "010520_955", "Title": "测试名 甲", "ActressesJa": ["甲"], "Release": "2023-01-02",
        ])
    }
    try check(first.first?.actor == "甲" && first.first?.title == "测试名", "片商 JSON")
    let start = Date()
    w.rescan()
    try await wait("空目录") { !w.busy }
    metric("empty", start)
    _ = try run(
        tool("ffmpeg"),
        [
            "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=30", "-t", "13",
            "-c:v", "libx264", "-threads", "4", "-preset", "veryfast", "-crf", "26", "-pix_fmt", "yuv420p",
            file.path,
        ])
    _ = try run(tool("ffmpeg"), ["-v", "error", "-i", file.path, "-frames:v", "1", "-q:v", "2", cover.path])
    let system = try systemProbe(file, token: Token())
    try check(system.width == 1920 && system.height == 1080 && system.vc == "h264" &&
        abs(system.seconds - 13) < 0.1 && !nasReady, "系统媒体探测或配置隔离失败")
    print("System-only H.264 probe and private configuration isolation OK")
    try await testMissAV(cover)
    try testFC2Variants(file, cover)
    for i in 0..<30 {
        let k = ["FC2-PPV-1234567", "IPZZ-310", "HEYZO-0341", "MD-0080-2", "SONE-332", "Caribbeancom 071522-002"][
            i % 6]
        let code = i < 6 ? k : "FC2-\(850000+i)"
        let title = ["海边假日", "初春的旅行", "城市印象", "深夜电影", "光与影", "周末假期"][i % 6]
        let cast = i % 6 == 0 ? "演员甲、演员乙" : (i == 2 || i == 3 ? "演员丙" : "演员甲")
        let u = src.file(code + " " + title + " #" + cast + ".mp4")
        try fm.copyItem(at: file, to: u)
        try fm.copyItem(at: cover, to: u.deletingPathExtension().appendingPathExtension("jpg"))
    }
    for name in ["first30", "repeat30"] {
        let began = Date()
        w.rescan()
        try await wait(name) { !w.busy }
        metric(name, began)
        try check(
            w.rows.count == 30 && w.rows.allSatisfy { $0.problem.isEmpty },
            "扫描异常 \(w.rows.filter{!$0.problem.isEmpty}.map{$0.problem}) " + w.message)
    }
    try testSorting()
    try testStudioFilter()
    try testActorFilter()
    try check(w.studioCounts["FC2"] == 25 && w.studioCounts["HEYZO"] == 1, "ToDo 片商数目错误")
    w.chooseStudios(["FC2"])
    try check(w.checked.count == 25 && w.visible.allSatisfy { $0.studio == "FC2" }, "ToDo 片商筛选错误")
    try await delay(240)
    try screenshot("studio-todo")
    w.chooseActors(["演员乙"])
    try check(w.actorIndex.count == 25 && w.visible.count == 5 && w.checked.count == 5 && w.selection.count == 30, "ToDo 多人筛选失败")
    try await delay(260)
    try screenshot("actor-todo")
    try await multiSelection("todo")
    try check(w.rows.allSatisfy { $0.added != nil }, "添加日期读取失败")
    try await delay(220)
    let marked = w.selection
    let current = w.focus
    w.sort(ListOrder(.added))
    try check(w.visible.map { $0.added! } == w.rows.map { $0.added! }.sorted(by: >), "添加日期排序异常")
    try check(w.focus == current && w.selection == marked, "预览或勾选丢失")
    try await delay(300)
    try screenshot("sort-date")
    w.sort(ListOrder(.code))
    guard let row = w.rows.first(where: { $0.code == "FC2-PPV-1234567" }) else { throw Failure("未识别 FC2") }
    w.focus = row.id
    try await delay(400)
    try screenshot("inventory")
    try await delay(600)
    let idle = cpu()
    let at = Date()
    try await delay(2400)
    print("idle CPU %", (cpu() - idle) / Date().timeIntervalSince(at) * 100)
    metric("idle", at)
    let play = Date()
    w.media.play(row)
    try await wait("视频") { w.media.player.timeControlStatus == .playing && w.media.current > 0.04 }
    metric("first play", play)
    try await delay(450)
    let played = cpu()
    let pstart = Date()
    try await delay(6200)
    print("play CPU %", (cpu() - played) / Date().timeIntervalSince(pstart) * 100)
    metric("play", pstart)
    w.media.player.pause()
    w.media.seek(4.2)
    try await wait("定位") { abs(w.media.current - 4.2) < 0.09 }
    var captured: Picture?
    w.media.shoot { pic, _ in captured = pic }
    try await wait("截图") { captured != nil }
    guard let pic = captured else { throw Failure("空截图") }
    try check(pic.width == 1920 && pic.height == 1080 && pic.hash != row.picture?.hash, "原尺寸截图")
    w.media.stop()
    try await testBatchScrape(pic, try Picture(cover))
    try testManualReview(pic)
    // A challenge on film #2 must preserve film #1 and all other providers.
    let sample = Array(w.rows.prefix(3))
    let batchReview = Review(w, sample.map(\.id))
    batchReview.showBatch()
    let jobs = try sample.map { ($0.id, try Search($0.code, $0.group, $0.studio, false, allSites)) }
    let firstKey = jobs[0].1.key, blockedKey = jobs[1].1.key
    batchReview.runQueries(jobs) { query, site, _ in
        if site == MissAV.name && query.key == blockedKey { throw Failure(MissAV.blocked) }
        if site == MissAV.name || site == query.providers.first {
            return [Hit(site: site, code: query.key, studio: query.studio, title: "保留", link: "")]
        }
        return []
    }
    try await wait("MissAV 暂停") { !batchReview.busy }
    try check(batchReview.pendingMissAV.map { $0.0 } == Array(sample.dropFirst().map(\.id)), "MissAV 待验证队列")
    let idsBefore = batchReview.results.mapValues { $0.map(\.id) }
    try check(sample.map { idsBefore[$0.id]?.count } == [2, 1, 1], "MissAV 暂停时保留其他站点")
    try check(batchReview.batchRows.allSatisfy { $0.finished && $0.proposal == nil }, "没有新增资料不应改动预览")
    if let path = ProcessInfo.processInfo.environment["MOVIEDOCK_REPORT"] {
        batchReview.inspect(batchReview.batchRows[1])
        w.review = batchReview
        try await delay(400)
        if let v = window.attachedSheet?.contentView, let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: path.url.file("resume.png"))
        }
    }
    batchReview.showBatch()
    batchReview.resumeMissAV { query, site, _ in
        try check(query.key != firstKey && site == MissAV.name, "不重复请求")
        return [Hit(site: site, code: query.key, studio: query.studio, title: "继续", link: "", date: "2023-01-02")]
    }
    try await wait("MissAV 继续") { !batchReview.busy }
    try check(batchReview.pendingMissAV.isEmpty && sample.allSatisfy {
        guard let before = idsBefore[$0.id], let after = batchReview.results[$0.id] else { return false }
        return after.count == 2 && after.map(\.id).starts(with: before)
    }, "MissAV 续查覆盖已有结果")
    try check(batchReview.batchRows.compactMap(\.proposal).count == 2, "续查后批量建议未更新")
    if w.review === batchReview {
        if let path = ProcessInfo.processInfo.environment["MOVIEDOCK_REPORT"] {
            try await delay(350)
            if let v = window.attachedSheet?.contentView, let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: path.url.file("batch.png"))
            }
            batchReview.manual = sample[0]
            try await delay(350)
            if let v = window.attachedSheet?.contentView, let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: path.url.file("manual.png"))
            }
            batchReview.closeManual()
        }
        w.review = nil
        try await delay(400)
    }
    print("MissAV batch pause, resume, preservation of selected results OK")
    let preview = Review(w, [row.id])
    preview.site = MissAV.name
    w.review = preview
    let hit = Hit(site: MissAV.name, code: row.code, studio: "FC2", title: "本机测试影片", link: "", art: pic)
    preview.results[row.id] = [hit]
    preview.select(hit)
    try await delay(300)
    try check(preview.canApply, "候选选择")
    if let attached = window.attachedSheet, let v = attached.contentView,
        let path = ProcessInfo.processInfo.environment["MOVIEDOCK_REPORT"],
        let image = v.bitmapImageRepForCachingDisplay(in: v.bounds)
    {
        v.cacheDisplay(in: v.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: path.url.file("review.png"))
    }
    w.review = nil
    try await delay(400)
    let began = Date()
    w.start(.organize, w.rows, false)
    try await wait("整理") { !w.busy }
    try check(
        w.rows.allSatisfy { $0.ready && $0.shelf == .done },
        "整理失败 " + w.message + " " + (w.rows.first { $0.status == "未完成" }?.reason ?? ""))
    metric("organize30", began)
    try check(w.shelf == .done && w.visible.count == 30, "整理后列表缓存失效")
    let added = Dictionary(uniqueKeysWithValues: w.visible.map { ($0.code, $0.added) })
    w.sort(ListOrder(.added))
    for name in ["complete30", "complete30hot"] {
        let d = Date()
        w.rescan()
        try await wait(name) { !w.busy }
        metric(name, d)
        try check(
            w.rows.count == 30 && w.rows.allSatisfy { $0.ready && $0.problem.isEmpty },
            "重扫失败 " + (w.rows.first { $0.problem != "" }?.problem ?? ""))
    }
    try check(w.order == ListOrder(.added) && w.rows.allSatisfy { added[$0.code] == $0.added }, "已整理日期或排序在重扫后变化")
    guard var ready = w.rows.first(where: { $0.code == row.code }) else { throw Failure("成套影片丢失") }
    w.chooseStudios(["HEYZO"])
    try check(w.visible.count == 1 && w.checked.first?.code == "HEYZO-0341" && w.selection.count == 30, "Complete 片商筛选错误")
    try await delay(240)
    try screenshot("studio-complete")
    w.chooseStudios([])
    w.chooseActors(["演员乙"])
    try check(w.actorIndex.count == 30 && w.checked.count == 5 && w.checked.allSatisfy { $0.actor == "演员甲、演员乙" }, "Complete NFO 演员读取失败")
    try await delay(260)
    try screenshot("actor-complete")
    try await multiSelection("complete")
    let original = try ready.file.stamp()
    let nf = try ready.file.nfo.bytes()
    ready = try ready.replaceCover(pic, root: root)
    try check(
        try ready.file.nfo.bytes() == nf && ready.file.stamp() == original && ready.picture?.hash == pic.hash,
        "同格式换图")
    let image = NSBitmapImageRep(data: try pic.url.bytes())!
    let png = try Picture.temporary(image.representation(using: .png, properties: [:])!)
    ready = try ready.replaceCover(png, root: root)
    try check(
        try ready.package().count == 5 && ready.file.nfo.bytes().string.contains("-poster.png")
            && home.file("配图备份").files().count == 2, "配图扩展名切换")
    w.replace(ready)
    w.focus = ready.id
    w.section = 2
    try await delay(220)
    try screenshot("complete")
    try testCompleteReview(file, pic, png)
    if let path = ProcessInfo.processInfo.environment["MOVIEDOCK_REPORT"] {
        w.reviewManually(ready)
        try await delay(400)
        if let v = window.attachedSheet?.contentView, let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: path.url.file("complete-review.png"))
        }
        w.review = nil
        try await delay(350)
    }
    let portrait = runDir.file("portrait.mp4")
    _ = try run(
        tool("ffmpeg"),
        ["-v", "error", "-display_rotation:v:0", "90", "-i", file.path, "-c", "copy", portrait.path])
    let rotated = try captureImage(portrait, 2.0, t)
    try check(rotated.width == 1080 && rotated.height == 1920, "旋转视频方向")
    let wmv = runDir.file("compat.wmv")
    _ = try run(
        tool("ffmpeg"),
        [
            "-nostdin", "-v", "error", "-i", file.path, "-t", "3", "-vf", "scale=640:360", "-c:v", "wmv2",
            wmv.path,
        ])
    let proxyURL = try proxy(wmv, 1, t)
    try check(try captureImage(wmv, 1.1, t).width == 640, "WMV 截帧")
    let unready = src.file("FC2-789991 Change.mp4")
    try fm.copyItem(at: file, to: unready)
    let pending = try scan(root, token: t) { _, _ in }.first { $0.file.path == unready.path }!
    try check(pending.problem == "待补原图" && pending.eligible(.compare) && !pending.eligible(.archive), "缺图不归档")
    var conflict = pending
    conflict.picture = pic
    conflict.assess(root)
    try conflict.destination(root).folder()
    do {
        _ = try conflict.organized(root)
        throw Failure("错误覆盖了同名目录")
    } catch {
        try check(unready.exists && conflict.destination(root).isFolder, "同名保护失败")
    }
    let sameName = src.file("FC2-789991 another.mp4")
    try fm.copyItem(at: file, to: sameName)
    let pairs = try scan(root, token: t) { _, _ in }.filter { $0.code == "FC2-789991" }
    try check(pairs.count == 2 && pairs.allSatisfy { !$0.fault.isEmpty }, "同目录冲突")
    print("rotation, WMV frame, missing pictures, conflict protection OK")
    try check(try proxyURL.stamp()[2] > 0, "兼容播放转码")
    try archiveTests(ready, root, nas)
}
func archiveTests(_ row: Film, _ root: URL, _ nas: URL) throws {
    let t = Token()
    func session(
        _ write: Bool, _ fast: Bool, _ token: Token = Token(), _ emit: @escaping ProgressSink = { _, _, _ in }
    ) throws -> ArchiveSession {
        try ArchiveSession(write: write, fast: fast, token: token, local: nas, emit: emit)
    }
    var r = row
    let h = try FileHandle(forWritingTo: r.file)
    try h.seekToEnd()
    try h.write(contentsOf: Data(repeating: 65, count: 16 * MiB))
    try h.close()
    r.stamp = try r.file.stamp()
    let cancelled = try session(true, false, t) { phase, n, _ in
        if phase == "顺序写入" && n >= 2 * MiB { t.cancel() }
    }
    do {
        _ = try cancelled.process(r, root, false)
        throw Failure("未能停止")
    } catch is CancellationError {}
    cancelled.close()
    cancelled.proc.waitUntilExit()
    var resumed = false
    let upload = try session(true, false, Token()) { phase, _, _ in if phase == "核对续传位置" { resumed = true } }
    let written = try upload.process(r, root, false)
    try check(written.status == "已归档" && resumed, "续传校验失败")
    try check(try upload.process(r, root, false).status == "重复跳过", "重复文件未跳过")
    try upload.finish()
    upload.close()
    let other = nas.file(written.existing).file(r.file.lastPathComponent)
    let out = try FileHandle(forWritingTo: other)
    try out.seek(toOffset: UInt64(5 * MiB))
    try out.write(contentsOf: Data("changed".utf8))
    try out.close()
    let quick = try session(false, true)
    try check(try quick.process(r, root, false).status == "疑似重复", "快检误判")
    try quick.finish()
    quick.close()
    let strict = try session(true, false)
    try check(try strict.process(r, root, false).status == "版本差异", "严格校验漏检")
    let version = try strict.process(r, root, true)
    try check(version.existing.contains("版本-") && other.exists, "版本冲突")
    try strict.finish()
    strict.close()
    let extra = try FileHandle(forWritingTo: r.file)
    try extra.seekToEnd()
    try extra.write(contentsOf: Data([0]))
    try extra.close()
    r.stamp = try r.file.stamp()
    let nul = try session(false, false)
    try check(try nul.process(r, root, false).status == "重复跳过", "尾部单个零字节识别")
    try nul.finish()
    nul.close()
    print("resume, cancel, cache, same samples, different files, keep versions, NUL OK")
}

@MainActor private func testFC2Variants(_ video: URL, _ cover: URL) throws {
    let root = runDir.file("fc2-variants")
    let todo = root.file("ToDo")
    try todo.folder()
    let long = "FC2-PPV-0123456", short = "FC2-0123456"
    for spelling in [long, "fc2ppv0123456", "FC2_PPV_0123456", "FC2 ppv 0123456"] {
        try check(canonical(spelling) == long, "FC2-PPV 格式化丢失标记或前导零")
    }
    try check(canonical(short) == short && matchesSearchCode(short, long) &&
        !matchesSearchCode(long, short + "7") && !matchesSearchCode(long, "FC2-123456"),
        "FC2 查询数字边界")
    for (code, alternative) in [(long, short), (short, long)] {
        let q = try Search(code, "FC2", "FC2", false, allSites)
        try check(q.query == code && q.key == code && q.lookupCodes == [code, alternative],
                  "查找顺序应保留输入的 FC2 番号")
        for site in ["JavMenu", MissAV.name] {
            var visited = [String]()
            let hits = try q.lookup(site, Token()) { address, image, _ in
                guard let slug = URL(string: address)?.lastPathComponent, !image else {
                    throw Failure("FC2 查询地址错误")
                }
                visited.append(slug.uppercased())
                if visited.count == 1 { throw Failure("未收录") }
                return Data("""
                    <h1 class="display-5">\(alternative) 旅行日记</h1>
                    <div>番号：\(code)</div>
                    """.utf8)
            }
            try check(visited == [code, alternative] && hits.first?.code == code && hits.first?.title == "旅行日记",
                      "\(site) FC2 别名查询错误")
        }
        let source = code == long ? "fc2ppv0123456" : short
        try fm.copyItem(at: video, to: todo.file(source + " 旅行日记.mp4"))
        try fm.copyItem(at: cover, to: todo.file(code + ".jpg"))
    }
    let w = Workspace()
    w.root = root
    w.rows = try scan(root, token: Token()) { _, _ in }
    try check(Set(w.rows.map(\.code)) == [long, short] && w.rows.allSatisfy { !$0.attention },
              "PPV 与非 PPV 的文件或配图被合并")
    for term in [long, short, "fc2ppv0123456"] {
        w.query = term
        try check(w.visible.count == 2, "片库别名搜索失败")
    }
    for film in w.rows {
        let code = film.code
        let other = code == long ? short : long
        let hit = Hit(site: MissAV.name, code: other, studio: "FC2", title: "旅行日记", link: "", actor: "甲")
        let query = try Search(code, "FC2", "FC2", false, allSites)
        let proposal = try BatchProposal.make(film, hits: [hit], query: query, root: root)
        try check(proposal?.preview.code == code, "批量刮削改写了 FC2 番号")
        let review = Review(w, [film.id])
        review.results[film.id] = [hit]
        review.select(hit)
        review.apply()
        guard let updated = w.rows.first(where: { $0.id == film.id }) else { throw Failure("未找到影片") }
        try check(updated.code == code && updated.actor == "甲" && updated.target == "FC2/" + code,
                  "单片刮削或归档路径改写了 FC2 番号")
        let ready = try updated.organized(root)
        let xml = try parseXML(ready.file.nfo.bytes()).rootElement()!
        try check(["id", "num", "uniqueid"].allSatisfy { xml.elements(forName: $0).first?.stringValue == code }
            && xml.elements(forName: "title").first?.stringValue == code + " 旅行日记"
            && xml.elements(forName: "sorttitle").first?.stringValue == code + " 旅行日记",
            "FC2 写入 NFO 时番号变化")
        let paths = try ready.package()
        try check(ready.file.parent.lastPathComponent.hasPrefix(code + "-") &&
            paths.allSatisfy { $0.lastPathComponent.hasPrefix(code + "-") }, "FC2 整理后命名错误")
    }
    let rows = try scan(root, token: Token()) { _, _ in }
    try check(Set(rows.map(\.code)) == [long, short] && rows.allSatisfy { $0.ready && !$0.attention },
              "重扫合并了两种 FC2 番号")
    print("FC2-PPV identity: parsing, provider fallback, library search, batch, filenames, NFO and rescan OK")
}

private func testCompleteReview(_ video: URL, _ cover: Picture, _ alternate: Picture) throws {
    let root = runDir.file("fc2-fixture")
    let id = "FC2-PPV-1234567"
    let name = id + "-样片-甲"
    let folder = root.file("Complete").file("FC2").file(name)
    try folder.folder()
    let file = folder.file(name + ".mp4")
    try fm.copyItem(at: video, to: file)
    let videoStamp = try file.stamp()
    let images = roles.map { folder.file(name + "-" + $0 + "." + cover.ext) }
    for image in images { try fm.copyItem(at: cover.url, to: image) }
    let stamps = try images.map { try $0.stamp() }
    let raw = """
        <movie><title>\(id) 样片</title><id>\(id)</id><num>\(id)</num><studio>FC2</studio>
        <uniqueid type="local">\(id)</uniqueid><actor><name>甲</name><role>主角</role></actor>
        <custom>保留</custom><thumb aspect="poster">\(name)-poster.\(cover.ext)</thumb>
        <thumb aspect="thumb">\(name)-thumb.\(cover.ext)</thumb>
        <fanart><thumb>\(name)-fanart.\(cover.ext)</thumb></fanart></movie>
        """
    func read() throws -> Film {
        guard let film = try scan(root, token: Token(), progress: { _, _ in }).first else {
            throw Failure("缺少 FC2 样片")
        }
        return film
    }
    for wrong in ["FC2-1234567", "FC2-PPV-12345678", "FC2-PPV-1234567-other"] {
        let xml = raw.replacingOccurrences(of: "<id>\(id)", with: "<id>\(wrong)")
        try Data(xml.utf8).write(to: file.nfo)
        let rejected = try read()
        try check(rejected.attention && !rejected.canChange, "近似番号不能自动放行")
    }
    let bytes = Data(raw.utf8)
    try bytes.write(to: file.nfo)
    let before = try read()
    try check(before.code == id && before.title == "样片" && !before.attention &&
        before.canEditNFO && !before.canEdit && before.nfoHash == bytes.digest, "FC2-PPV 成套影片误报")
    var draft = before
    draft.title = "春 & 夏"
    draft.actor = "乙、甲"
    draft.date = "2025-02-29"
    do {
        _ = try before.updatePackage(root: root, cover: nil, metadata: draft)
        throw Failure("无效日期被写入")
    } catch let error as Failure where error.text.contains("日期") {}
    draft.date = "2024-02-29"
    let edited = try before.updatePackage(root: root, cover: nil, metadata: draft)
    let after = try read()
    let xml = try file.nfo.bytes().string
    try check(edited.nfoHash == after.nfoHash && after.title == draft.title && after.actor == draft.actor &&
        after.date == draft.date && after.canEditNFO && !after.attention && xml.contains("<id>\(id)</id>") &&
        xml.contains("<custom>保留</custom>") && xml.contains("<role>主角</role>") &&
        xml.contains("<year>2024</year>"), "成套资料编辑未正确保留 NFO")
    try check(try file.stamp() == videoStamp && images.map { try $0.stamp() } == stamps &&
        home.file("配图备份").files().contains { (try? $0.file(file.nfo.lastPathComponent).bytes()) == bytes },
        "NFO 备份或视频配图保护失败")
    do {
        _ = try before.updatePackage(root: root, cover: nil, metadata: draft)
        throw Failure("旧预览覆盖了已更新的 NFO")
    } catch let error as Failure where error.text == "NFO 已变更" {}
    draft = after
    draft.date = ""
    _ = try after.updatePackage(root: root, cover: alternate, metadata: draft)
    let final = try read()
    try check(try final.date.isEmpty && final.picture?.hash == alternate.hash && final.package().count == 5 &&
        !final.attention && file.stamp() == videoStamp, "同时更新配图和资料后复查失败")
    print("Complete FC2-PPV identity, mismatch rejection, backed-up NFO edits, stale protection and rescan OK")
}

@MainActor private func testManualReview(_ cover: Picture) throws {
    let w = Workspace()
    var film = Film(file: w.root.file("ToDo").file("未识别样片.mp4"), shelf: .todo)
    film.assess(w.root)
    var blocked = Film(file: w.root.file("ToDo").file("文件冲突.mp4"), shelf: .todo)
    blocked.fault = "同目录内有相同番号"
    blocked.assess(w.root)
    w.rows = [film, blocked]
    w.filter = "待核对"
    w.reviewManually(film)
    guard let first = w.review else { throw Failure("主界面手动核对入口") }
    var draft = film
    draft.code = "SONE-723"
    draft.studio = "S1"
    draft.title = "  海上旅行  "
    draft.actor = "甲、乙"
    draft.date = "2025-02-29"
    try check(film.manualPreview(draft, root: w.root).attention, "不应放行无效日期")
    first.closeManual()
    try check(w.review == nil && !w.dirty && w.rows[0].code.isEmpty, "取消后草稿泄漏")
    w.reviewManually(film)
    draft.date = "2024-02-29"
    try w.review?.confirmManual(draft)
    let partial = w.rows[0]
    try check(partial.problem == "待补原图" && partial.title == "海上旅行" && partial.dirty &&
        w.visible.count == 2 && w.selection.isEmpty, "保存未完成的手动修改")
    w.selection = [film.id, blocked.id]
    w.reviewSelection(batch: true)
    guard let vm = w.review else { throw Failure("批量手动核对入口") }
    try check(vm.batchRows.filter(\.needsReview).count == 2, "待核对筛选遗漏")
    vm.manual = blocked
    do {
        try vm.confirmManual(blocked)
        throw Failure("文件冲突不能手动跳过")
    } catch let f as Failure where f.text.contains("不可修改") {}
    vm.manual = partial
    draft = partial
    draft.picture = cover
    draft.manualArt = true
    try vm.confirmManual(draft)
    let checked = w.rows[0]
    try check(vm.batchMode && vm.manual == nil && vm.done == [film.id] &&
        vm.batchRows.filter(\.needsReview).map(\.id) == [blocked.id] &&
        w.visible.map(\.id) == [blocked.id] && w.focus == blocked.id && w.selection.count == 2,
        "手动核对后筛选、焦点或勾选错误")
    try check(checked.eligible(.organize) && checked.manualArt && checked.labels == ["甲", "乙"] &&
        !checked.file.exists && !checked.file.nfo.exists, "手动核对不能立即写入文件")
    var remote = checked
    remote.manualArt = false
    remote.website = "https://example.invalid/original"
    draft.code = "SONE-724"
    draft.manualArt = false
    let replacement = remote.manualPreview(draft, root: w.root)
    try check(replacement.website.isEmpty && replacement.picture == nil, "更改番号后沿用旧站点配图")
    var warning = checked
    warning.status = "疑似重复"
    warning.reason = "请完整核验"
    var edit = warning
    edit.actor = "演员甲"
    try check(warning.manualPreview(edit, root: w.root).attention, "编辑不得解除归档警告")
    w.review = nil
    print("Manual review: cancel, partial edits, image choice, filter, fault and NAS protections OK")
}

@MainActor private func testBatchScrape(_ cover: Picture, _ manual: Picture) async throws {
    let store = Workspace()
    func film(_ code: String) -> Film {
        Film(file: store.root.file("ToDo").file(code + ".mp4"), shelf: .todo, code: code, studio: identify(code).1)
    }
    let first = film("SONE-201"), second = film("SONE-202"), third = film("SONE-203")
    var edited = second
    edited.title = "本机片名"
    edited.actor = "unknown"
    edited.picture = manual
    edited.manualArt = true
    edited.website = "https://example.invalid/original"
    let hidden = film("FC2-12345"), unchecked = film("SONE-204"), failed = film("SONE-205")
    var locked = film("SONE-206")
    locked.ready = true
    var fault = film("SONE-207")
    fault.fault = "同目录内有相同番号"
    store.rows = [first, edited, third, hidden, unchecked, failed, locked, fault]
    store.chooseStudios(["S1"])
    store.selection = Set(store.rows.map(\.id)).subtracting([unchecked.id])
    store.site = allSites
    store.focus = first.id
    store.reviewSelection(batch: true)
    guard let vm = store.review else { throw Failure("未创建批量刮削窗口") }
    try check(vm.batchMode && vm.batchRows.count == 6 &&
        Set(vm.batchRows.filter { $0.query != nil }.map(\.id)) == [first.id, second.id, third.id, failed.id],
        "批量刮削范围或成套影片保护错误")
    let lookup: Review.Lookup = { query, site, _ in
        if query.key == failed.code { throw Failure("模拟站点失败") }
        if site == "DMM 封面" {
            return [Hit(site: site, code: query.key, studio: query.studio, title: "", link: "", art: cover)]
        }
        guard site == "S1" || site == MissAV.name else { return [] }
        let rich = site == "S1"
        return [Hit(site: site, code: query.key, studio: query.studio,
                    title: rich ? "候选片名" : "备选片名", link: "https://s1s1s1.com/",
                    actor: rich ? "演员甲" : "", date: "2022-12-22")]
    }
    func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !predicate() {
            try check(Date() < deadline, "批量刮削超时")
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
    vm.searchBatch(using: lookup)
    vm.applyBatch()
    try await waitFor { vm.batchRows[0].finished }
    vm.stop()
    try check(!store.dirty && vm.batchRows.compactMap(\.proposal).count == 1, "停止后不应采用未完成的资料")
    let saved = vm.batchRows[0].proposal?.candidate.id
    vm.searchBatch(using: lookup)
    try await waitFor { !vm.busy }
    try check(saved == vm.batchRows[0].proposal?.candidate.id && vm.batchRows.compactMap(\.proposal).count == 3
        && vm.batchRows.filter(\.retryable).map(\.id) == [failed.id], "完成项重复查询或失败隔离错误")
    vm.inspect(vm.batchRows[0])
    try check(!vm.batchMode && vm.hit?.site == "S1" && vm.picture == cover, "逐部核对与批量建议不符")
    vm.site = "S1"
    vm.showBatch()
    try check(vm.site == allSites && vm.batchRows.compactMap(\.proposal).count == 3,
              "单部切换站点影响整批候选")
    vm.excluded.insert(third.id)
    vm.applyBatch()
    try check(vm.done == [first.id, second.id] && store.rows.filter(\.dirty).count == 2, "批量应用越界")
    let a = store.rows[0], b = store.rows[1]
    try check(a.title == "候选片名" && a.actor == "演员甲" && a.date == "2022-12-22" && a.picture == cover
        && a.problem.isEmpty && !a.file.exists && !a.file.nfo.exists && !a.destination(store.root).exists,
        "批量匹配或预览隔离错误")
    try check(b.title == edited.title && b.website == edited.website && b.picture == manual && b.manualArt
        && b.actor == "演员甲" && b.date == a.date, "覆盖了人工资料或配图")
    vm.searchBatch(retry: true) { query, site, _ in
        guard site == "S1" else { return [] }
        return [Hit(site: site, code: query.key, studio: query.studio, title: "补查", link: "")]
    }
    try await waitFor { !vm.busy }
    try check(vm.batchRows.first { $0.id == failed.id }?.proposal?.preview.title == "补查" &&
        vm.batchRows.first { $0.id == third.id }?.proposal?.preview.title == "候选片名", "重试影响其他结果")
    for h in [Hit(site: "S1", code: "SONE-2011", studio: "S1", title: "近似番号", link: "", art: cover),
              Hit(site: "S1", code: first.code, studio: "IPX", title: "片商冲突", link: "", art: cover)] {
        var item = BatchRow(first, site: allSites, applied: false)
        guard let query = item.query else { throw Failure("模拟查询创建失败") }
        item.finish(query, hits: [h], pending: false, root: store.root)
        try check(item.proposal == nil, "批量刮削错误采用了冲突候选")
    }
    store.review = nil
    print("Batch scraping: filters, cancellation, retry, matching, manual edits and preview isolation OK")
}

// Opt-in integration test. The only Keychain account is random and removed on exit.
private func testSSHCredentials() throws {
    let user = "test-" + UUID().uuidString + "@test.invalid"
    let vault = NASPassword(account: user)
    let secret = Data((UUID().uuidString + " 混合! $").utf8)
    let second = Data(UUID().uuidString.utf8)
    let question = user + "'s password: "
    try check(try vault.load() == nil, "测试记录已存在")
    defer { try? vault.forget() }
    func challenge(_ login: SSHLogin, _ text: String, _ parent: pid_t = getpid(),
                   _ prompt: @escaping (Bool) throws -> (Data, Bool)) throws -> Data {
        let task = Process(), out = Pipe()
        task.executableURL = SSHLogin.helper
        task.environment = [SSHChannel.variable: login.path]
        task.arguments = [text]
        task.standardOutput = out
        try task.run()
        defer { if task.isRunning { task.terminate() } }
        let until = Date().addingTimeInterval(4)
        while task.isRunning {
            try check(Date() < until, "密码助手通信超时")
            try login.handle(parent, prompt: prompt)
            usleep(5000)
        }
        return out.fileHandleForReading.readDataToEndOfFile()
    }
    let reference = secret + Data([10])
    let rejected = try challenge(SSHLogin(user), question, getpid()+1) { _ in
        throw Failure("未拦截其他进程")
    }
    try check(rejected.isEmpty, "密码助手未隔离会话")
    do {
        _ = try challenge(SSHLogin(user), "unexpected host's password: ") { _ in
            throw Failure("未拦截其他主机")
        }
        throw Failure("未知提示未被拒绝")
    } catch let failure as Failure where failure.text.hasPrefix("SSH 请求") {}
    let failed = try challenge(SSHLogin(user), question) { _ in (secret, true) }
    try check(failed == reference, "密码助手响应异常")
    try check(try vault.load() == nil, "不应在连接失败时保存")
    let ephemeral = try SSHLogin(user)
    _ = try challenge(ephemeral, question) { _ in (secret, false) }
    ephemeral.authenticated()
    try check(try vault.load() == nil, "未勾选却保存了记录")
    let first = try SSHLogin(user)
    let initial = try challenge(first, question) { _ in (secret, true) }
    try check(initial == reference, "首次输入不匹配")
    first.authenticated()
    try check(try vault.load() == secret, "钥匙串写入失败")
    let session = try SSHLogin(user)
    let repeatValue = try challenge(session, "Password: ") { _ in throw Failure("不应重复询问") }
    try check(repeatValue == reference && session.reused, "复用密码失败")
    try vault.save(second)
    let changed = try challenge(SSHLogin(user), question) { _ in throw Failure("更新未生效") }
    try check(changed == second + Data([10]), "保存替换失败")
    let key = try challenge(SSHLogin(user), "Enter passphrase for key 'example': ") { isKey in
        try check(isKey, "私钥提示识别错误")
        return (secret, false)
    }
    try check(key == reference, "错误复用了 NAS 密码")
    try vault.forget()
    try check(try vault.load() == nil, "忘记密码失败")
    print("SSH peer, prompt, transient, failed, save, reuse, update, key, forget OK")
}

@MainActor private func testSorting() throws {
    let store = Workspace()
    func film(_ n: Int, _ shelf: Shelf = .todo) -> Film {
        var r = Film(file: runDir.file("sample-\(n).mp4"), shelf: shelf)
        r.code = "TEST-\(n)"
        r.actor = "A\(n)"
        r.title = "T\(n)"
        r.studio = "S\(n)"
        r.status = "Item\(n)"
        r.added = Date(timeIntervalSince1970: Double(n))
        r.stamp = [0,0,n,n * 1_000_000_000,0]
        r.info.seconds = Double(n)
        r.date = String(format: "2026-01-%02d", n)
        return r
    }
    let a = film(2), b = film(10), c = film(3, .done)
    let blank = Film(file: runDir.file("other.mp4"), shelf: .todo)
    store.rows = [b, a, c]
    store.selection = [a.id,c.id]
    store.focus = b.id
    for field in SortField.allCases {
        for reverse in [false, true] {
            store.sort(ListOrder(field, descending: reverse))
            try check(store.visible.map { $0.id } == (reverse ? [b.id, a.id] : [a.id, b.id]), "排序异常 " + field.rawValue)
            try check(store.checked.map { $0.id } == [a.id] && store.focus == b.id, "改变勾选状态")
        }
    }
    store.rows.append(blank)
    for field in [SortField.code,.added,.released,.duration,.size] {
        for reverse in [false,true] {
            store.sort(ListOrder(field, descending: reverse))
            try check(store.visible.last?.id == blank.id, "缺失项应排在最后")
        }
    }
    store.query = "TEST-2"
    try check(store.visible.map { $0.id } == [a.id], "排序影响筛选")
    store.reset(.done)
    store.sort(ListOrder(.added))
    try check(store.visible.map { $0.id } == [c.id], "切换片库异常")
    let next = Workspace()
    try check(next.order == ListOrder(.size, descending: true), "ToDo 排序未保存")
    next.reset(.done)
    try check(next.order == ListOrder(.added), "Complete 排序未保存")
    store.reset(.todo)
    store.sort(ListOrder(.code))
    var edited = a
    edited.code = "TEST-22"
    store.replace(edited)
    try check(store.visible.first?.id == b.id, "修改后排序未刷新")
    print("11 sort fields, reverse, blank, natural order, focus, filters, edit and persistence OK")
}

@MainActor private func testStudioFilter() throws {
    let store = Workspace()
    func sample(_ name: String, _ studio: String, _ tab: Shelf = .todo) -> Film {
        var r = Film(file: runDir.file(name + ".mp4"), shelf: tab)
        r.code = name
        r.studio = studio
        return r
    }
    var a = sample("HEYZO-0001", "HEYZO")
    a.status = "已归档"
    let b = sample("HEYZO-0002", "HEYZO")
    let c = sample("FC2-12345", "FC2")
    let d = sample("film", "")
    let e = sample("SONE-123", "S1", .done)
    let f = sample("HEYZO-0003", "HEYZO", .done)
    store.rows = [b,c,a,d,e,f]
    store.selection = Set(store.rows.map { $0.id })
    store.focus = c.id
    try check(store.studioCounts == ["HEYZO":2,"FC2":1,"未识别片商":1], "目录片商数量混合")
    store.chooseStudios(["HEYZO"])
    store.sort(ListOrder(.code, descending: true))
    try check(store.checked.map { $0.id } == [b.id,a.id] && store.focus == a.id, "隐藏影片被选中")
    store.filter = "已归档"
    store.query = "0001"
    try check(store.checked.map { $0.id } == [a.id] && store.studioCounts["HEYZO"] == 2, "组合筛选错误")
    store.reset(.done)
    try check(store.studioFilter.isEmpty && store.studioCounts == ["HEYZO":1,"S1":1], "Complete 片商错误")
    store.chooseStudios(["S1"])
    try check(store.checked.map { $0.id } == [e.id], "Complete 批量范围错误")
    store.reset(.todo)
    try check(store.studioFilter == ["HEYZO"] && store.checked.count == 2, "ToDo 筛选丢失")
    store.chooseGroup("日本")
    try check(store.studioCounts == ["HEYZO":2] && store.studioFilter == ["HEYZO"], "同一片库未保留筛选")
    store.chooseGroup("FC2")
    try check(store.studioFilter.isEmpty && store.checked.first?.id == c.id, "冲突片库未清理")
    store.chooseGroup("全部片库")
    store.chooseStudios(["未识别片商"])
    try check(store.visible.map { $0.id } == [d.id], "无法筛选未识别片商")
    store.edit(d.id, \.studio).wrappedValue = "S1"
    try check(store.visible.isEmpty && store.checked.isEmpty && store.focus == nil, "改片商后错误扩大勾选范围")
    store.clearFilters()
    try check(store.checked.count == 4 && store.selection.count == 6, "清除筛选改变勾选")
    store.reset(.done)
    try check(store.studioFilter == ["S1"] && store.checked.count == 1, "Complete 筛选丢失")
    print("Studio counts, shelves, group, search, status, sort, hidden selection, unknown and edits OK")
}

@MainActor private func testActorFilter() throws {
    let store = Workspace()
    func film(_ code: String, _ studio: String, _ actor: String, _ shelf: Shelf = .todo) -> Film {
        var row = Film(file: runDir.file(code + ".mp4"), shelf: shelf)
        row.code = code
        row.actor = actor
        row.studio = studio
        return row
    }
    let a = film("HEYZO-1200", "HEYZO", "演员甲、演员乙，演员乙, Alice Lee")
    var b = film("FC2-34567", "FC2", "演员甲;Alice Lee / alice lee")
    b.status = "已归档"
    let c = film("HEYZO-1333", "HEYZO", "演员甲乙")
    let d = film("HEYZO-1334", "HEYZO", "UNKNOWN")
    let e = film("SONE-234", "S1", "")
    let f = film("HEYZO-0999", "HEYZO", "演员乙、演员丙", .done)
    let g = film("SONE-123", "S1", "演员甲", .done)
    store.rows = [a,b,c,d,e,f,g]
    store.selection = Set(store.rows.map { $0.id })
    store.focus = c.id
    let studio = FilterKind.studio, actor = FilterKind.actor
    studio.apply(["FC2","HEYZO"], to: store)
    actor.apply(["演员乙", Film.missingActor], to: store)
    try check(Set(store.checked.map { $0.id }) == [a.id,d.id], "选择未知演员错误")
    let extra = actor.options(store, search: "ALICE", selectedOnly: false)
    actor.apply(store.actorFilter.union(extra), to: store)
    try check(Set(store.checked.map { $0.id }) == [a.id,b.id,d.id] &&
              actor.options(store, search: "", selectedOnly: true).count == 3, "追加搜索结果错误")
    store.reset(.done)
    studio.apply(["S1","HEYZO"], to: store)
    actor.apply(["演员甲","演员丙"], to: store)
    try check(store.checked.count == 2 && store.actorIndex.count == 2, "Complete 多选范围错误")
    store.reset(.todo)
    try check(store.studioFilter == ["HEYZO","FC2"] && store.actorFilter.count == 3 &&
              store.checked.count == 3, "多选目录未隔离")
    store.chooseGroup("FC2")
    try check(store.studioFilter == ["FC2"] && store.actorFilter == ["Alice Lee"] &&
              store.checked.map { $0.id } == [b.id], "切换片库未保留兼容多选")
    store.clearFilters()
    store.reset(.done)
    try check(store.actorFilter == ["演员甲","演员丙"] && store.studioFilter == ["S1","HEYZO"], "切换丢失多选")
    store.clearFilters()
    store.reset(.todo)
    let first = store.actorIndex
    try check(first.count == 5 && first.ids("演员乙").count == 1 && first.ids("演员甲").count == 2, "重复或部分匹配")
    try check(first.ids("Alice Lee").count == 2 && first.search(" LEE ") == ["Alice Lee"], "外文姓名搜索")
    store.chooseActors(["演员甲"])
    try check(store.checked.count == 2 && store.selected?.id != c.id, "演员筛选范围")
    store.sort(ListOrder(.code, descending: true))
    store.filter = "已归档"
    store.query = "34567"
    try check(store.checked.map { $0.id } == [b.id] && store.actorIndex.count == 5, "组合搜索和状态筛选")
    store.reset(.done)
    try check(store.actorFilter.isEmpty && store.actorIndex.count == 2, "目录混合")
    store.chooseActors(["演员丙"])
    try check(store.checked.map { $0.id } == [f.id], "已整理演员筛选")
    store.reset(.todo)
    store.chooseStudios(["HEYZO"])
    try check(store.actorFilter == ["演员甲"] && store.actorIndex.count == 3 && store.checked.map { $0.id } == [a.id], "片商与演员组合")
    store.chooseActors(["演员乙"])
    store.chooseStudios(["FC2"])
    try check(store.actorFilter.isEmpty && store.checked.map { $0.id } == [b.id], "不兼容演员未清除")
    store.chooseActors(["Alice Lee"])
    store.chooseGroup("国产")
    try check(store.actorFilter.isEmpty && store.studioFilter.isEmpty, "片库联动失败")
    store.clearFilters()
    store.chooseActors([Film.missingActor])
    try check(Set(store.checked.map { $0.id }) == [d.id,e.id], "未知演员筛选错误")
    store.edit(d.id, \.actor).wrappedValue = "演员丁"
    store.sync()
    try check(store.actorIndex.ids("演员丁") == [d.id] && store.checked.map { $0.id } == [e.id], "演员修改后缓存错误")
    store.clearFilters()
    store.reset(.done)
    try check(store.actorFilter == ["演员丙"] && store.selection.count == 7, "选项隔离错误")
    print("Actors: multiple, unique, exact, search, unknown, shelves, studios, batch and edits OK")
}

@MainActor private func testMissAV(_ cover: URL) async throws {
    let t = Token()
    let direct = try Search("SSNI-001", "日本", "S1", false, MissAV.name)
    let url = "https://missav.ws/cn/ssni-001", art = "https://fourhoi.com/ssni-001/cover.jpg"
    let detail = """
        <html><head><meta property="og:url" content="\(url)">
        <meta content="\(art)" property="og:image"></head>
        <body><h1>SSNI-001 海边 &amp; 假日</h1>
        <div><span>发行日期：</span><time>2022/04/05</time></div>
        <div><span>番号:</span><span>SSNI-001</span></div>
        <a href="/cn/actresses/a">甲</a><a href="/cn/actresses/b">乙</a>
        <a href="/cn/actresses/a">甲</a><h2>推荐</h2><a href="/cn/actresses/c">丙</a></body></html>
        """
    let hits = try direct.lookup(MissAV.name, t) { address, image, _ in
        try check(address == url && !image, "MissAV 详情链接")
        return Data(detail.utf8)
    }
    try check(hits.count == 1 && hits[0].title == "海边 & 假日" && hits[0].actor == "甲、乙"
              && hits[0].date == "2022-04-05" && hits[0].images == [art] && hits[0].studio == "S1", "MissAV 资料解析")
    let raw = try cover.bytes()
    let result = try direct.withPictures(hits, t) { link, image, _ in
        try check(link == art && image, "MissAV 配图地址")
        return raw
    }
    try check(result.first?.art?.hash == raw.digest, "MissAV 保留完整配图")
    try check(try direct.missDetail(detail, url: url+"2") == nil, "MissAV 相近番号")
    try check(try direct.missDetail(detail.replacingOccurrences(of: "SSNI-001 海", with: "SSNI-002 海"), url: url) == nil, "MissAV 错误标题")
    try check(try direct.missDetail(detail.replacingOccurrences(of: ">SSNI-001</span>", with: ">SSNI-002</span>"), url: url) == nil, "MissAV 冲突番号")
    try check(try direct.missDetail(detail.replacingOccurrences(of: art, with: "https://fourhoi.com/ssni-002/cover.jpg"), url: url)?.images == [], "MissAV 错图")
    try check(!MissAV.page("https://missav.ws@other.test/") && !allowed("https://missav.ws.evil.test/",false)
              && !allowed(art,false) && !MissAV.page("http://missav.ws/") && !MissAV.page("file:///tmp/x"),"MissAV 网址限制")
    let keyword = try Search("海边", "日本", "", true, MissAV.name)
    let results = try keyword.lookup(MissAV.name,t) { link, _, _ in
        if link.contains("/search/") {
            return Data("<a href='https://example.org/cn/ssni-001'>海边</a><a href='/cn/ssni-001?ref=a'>SSNI-001 海边</a>".utf8)
        }
        try check(link == url, "MissAV 搜索结果来源")
        return Data(detail.utf8)
    }
    try check(results.count == 1 && results.first?.code == "SSNI-001", "MissAV 片名匹配")
    let other = try Search("ABC-129", "日本", "", false, MissAV.name)
    let brand = try other.missDetail("<h1>ABC-129 测试</h1><a href='/cn/makers/1'>S1 NO.1 STYLE</a>",url:other.missDirect)
    try check(brand?.studio == "S1", "MissAV 片商")
    try check(try other.missDetail("<h1>ABC-129-2 测试</h1>",url:other.missDirect) == nil, "MissAV 不混入其他分集")
    let fc = try Search("FC2-123456", "FC2", "FC2", false, MissAV.name)
    let ld = """
       <script type="application/ld+json">{"@type":"VideoObject","name":"FC2-PPV-123456 测试影片","actor":[{"name":"测试演员"}],"datePublished":"2020-01-02"}</script>
       """
    let fcHit = try fc.missDetail(ld, url: fc.missDirect)
    try check(fcHit?.actor == "测试演员" && fcHit?.title == "测试影片" && fcHit?.date == "2020-01-02", "MissAV FC2 结构化资料")
    let md = try Search("MD-0080-2","国产","麻豆传媒",false,allSites)
    try check(md.providers.contains(MissAV.name) && fc.providers == [MissAV.name], "MissAV 片库适用范围")
    try check(try md.missDetail("<h1>MD-0080-2 测试二</h1>", url: md.missDirect)?.code == md.key, "MissAV 分集")
    try check(try md.missDetail("<h1>MD-0080-3 测试三</h1>", url: md.missDirect) == nil, "MissAV 错集")
    do {
        _ = try direct.lookup(MissAV.name,t) { _,_,_ in Data("<title>Just a moment...</title>".utf8) }
        throw Failure("MissAV 未拦截验证页")
    } catch let error as Failure where error.text == MissAV.blocked {}
    let local = try MissAV.savedPage(Data(detail.utf8), archive: false)
    try check(local.0 == url && local.2.isEmpty, "MissAV HTML")
    let saved: Map = ["WebMainResource":["WebResourceURL":url, "WebResourceData":Data(detail.utf8)] as Map,
        "WebSubresources":[["WebResourceURL":art,"WebResourceData":raw] as Map]]
    let data = try PropertyListSerialization.data(fromPropertyList:saved,format:.binary,options:0)
    let offline = try MissAV.savedPage(data, archive:true)
    try check(offline.0 == url && offline.2[art] == raw, "MissAV Safari 网页归档")
    // Exercise the WebKit reader with a local HTML string, without an external request.
    var imported: Hit?
    let panel = MissAVBrowser(direct) { imported = $0 }
    defer { panel.stop() }
    panel.browser.loadHTMLString("<html><body><h1>SSNI-001 网页测试</h1></body></html>", baseURL: URL(string:url))
    let end = Date().addingTimeInterval(12)
    while panel.browser.isLoading && Date() < end { try await Task.sleep(nanoseconds:50_000_000) }
    panel.read()
    while panel.reading && Date() < end { try await Task.sleep(nanoseconds:50_000_000) }
    try check(imported?.title == "网页测试", "MissAV WebKit 读取 " + panel.message)
    try check(!MissAVSession.store.isPersistent && panel.browser.configuration.websiteDataStore === MissAVSession.store,
              "自测不能访问正式会话")
    let jar = panel.browser.configuration.websiteDataStore.httpCookieStore
    guard let marker = HTTPCookie(properties: [.name:"MovieDockTest", .value:"sample", .domain:"test.invalid",
             .path:"/", .expires:Date().addingTimeInterval(120)]) else { throw Failure("会话测试准备") }
    await jar.setCookie(marker)
    let otherJar = MissAVSession.configuration().websiteDataStore.httpCookieStore
    try check(await otherJar.allCookies().contains { $0.name == "MovieDockTest" }, "网页与批量会话未共享")
    await MissAVSession.clear()
    try check(await jar.allCookies().isEmpty, "清除登录状态失败")
    let pageURL = URL(string:url)!
    try check(MissAV.pageError(403, pageURL, challenge:false)?.text == MissAV.blocked &&
              MissAV.pageError(503, pageURL, challenge:true)?.text == MissAV.blocked &&
              MissAV.pageError(429, pageURL, challenge:false)?.text == MissAV.limited &&
              MissAV.pageError(200, URL(string:MissAV.base+"login")!, challenge:false)?.text == MissAV.blocked &&
              MissAV.pageError(404, pageURL, challenge:false)?.text == "未收录", "MissAV 验证状态")
    try await Task.detached {
        let page = try MissAV.loadPage(url, t, fixture: detail)
        let auto = try direct.missDetail(page.string, url:url)
        try check(auto?.actor == "甲、乙" && auto?.images == [art], "后台 WebKit 元数据")
        let test = try MissAV.loadPage(url, t, fixture:"<html><body><form id='challenge-form'></form></body></html>")
        try check(MissAV.challenge(test.string), "后台 WebKit 验证识别")
        let cancelled = Token()
        cancelled.cancel()
        do {
            _ = try MissAV.loadPage(url, cancelled, fixture:detail)
            throw Failure("应当取消")
        } catch is CancellationError {}
    }.value
    print("MissAV shared session, clear, background WebKit, verification, cancellation OK")
    print("MissAV search, details, conflicts, verification, cover, HTML, Safari archive and WebKit OK")
}
