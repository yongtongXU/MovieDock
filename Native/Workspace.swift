import SwiftUI
import UniformTypeIdentifiers

func notice(
    _ title: String, _ detail: String = "", action: String = "好", cancel: String? = nil, custom: NSView? = nil
) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: action)
    if let cancel { alert.addButton(withTitle: cancel) }
    alert.accessoryView = custom
    return alert.runModal() == .alertFirstButtonReturn
}
func warn(_ message: String) { _ = notice("MovieDock", message) }
func pathsView(_ text: String, _ option: NSButton?) -> NSView {
    let v = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 240))
    let sc = NSScrollView(frame: NSRect(x: 0, y: 32, width: 520, height: 208))
    sc.hasVerticalScroller = true
    sc.borderType = .bezelBorder
    let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 208))
    field.isEditable = false
    field.isVerticallyResizable = true
    field.textContainerInset = NSSize(width: 8, height: 8)
    field.font = NSFont.systemFont(ofSize: 12)
    field.string = text
    sc.documentView = field
    v.addSubview(sc)
    if let option {
        option.frame = NSRect(x: 0, y: 0, width: 510, height: 24)
        v.addSubview(option)
    }
    return v
}
final class Workspace: ObservableObject {
    @Published var root: URL
    @Published var rows = [Film]() { didSet { ranked = nil; studioCache = nil; actorCache = nil; castCache = nil } }
    @Published private var orders = [Shelf: ListOrder]()
    private var ranked: (Shelf, ListOrder, [Int])?
    var order: ListOrder { orders[shelf] ?? ListOrder() }
    func sort(_ value: ListOrder) {
        guard !busy, value != order else { return }
        orders[shelf] = value
        remember()
    }
    private var orderedIndices: [Int] {
        if let ranked, ranked.0 == shelf, ranked.1 == order { return ranked.2 }
        let indices = order.indices(rows, shelf)
        ranked = (shelf, order, indices)
        return indices
    }
    @Published var shelf = Shelf.todo
    @Published var filter = "全部"
    @Published var group = "全部片库"
    @Published private var studioFilters = [Shelf: Set<String>]()
    var studioFilter: Set<String> { studioFilters[shelf] ?? [] }
    // Count the selected library before status and text filters, so search never hides a choice.
    private var studioCache: (Shelf, String, [String: Int])?
    var studioCounts: [String: Int] {
        if let studioCache, studioCache.0 == shelf, studioCache.1 == group { return studioCache.2 }
        var counts = [String: Int]()
        for row in rows where row.shelf == shelf && (group == "全部片库" || group == row.group) {
            counts[row.studioLabel, default: 0] += 1
        }
        studioCache = (shelf, group, counts)
        return counts
    }
    @Published private var actorFilters = [Shelf: Set<String>]()
    var actorFilter: Set<String> { actorFilters[shelf] ?? [] }
    private var actorCache: (Shelf, String, Set<String>, ActorIndex)?
    private var castCache: (Set<String>, Set<UUID>)?
    var actorIndex: ActorIndex {
        if let cached = actorCache, cached.0 == shelf, cached.1 == group, cached.2 == studioFilter {
            return cached.3
        }
        let index = ActorIndex(rows, shelf: shelf, group: group, studio: studioFilter)
        actorCache = (shelf, group, studioFilter, index)
        castCache = nil
        return index
    }
    private var castMatches: Set<UUID>? {
        let names = actorFilter
        guard !names.isEmpty else { return nil }
        let index = actorIndex // Also invalidates castCache on shelf, group or studio changes.
        if let cached = castCache, cached.0 == names { return cached.1 }
        var ids = Set<UUID>()
        for name in names { ids.formUnion(index.ids(name)) }
        castCache = (names, ids)
        return ids
    }
    func chooseActors(_ names: Set<String>) {
        guard !busy, actorFilter != names else { return }
        actorFilters[shelf] = names
        sync()
    }
    private func reconcileActors() {
        guard !actorFilter.isEmpty else { return }
        let index = actorIndex
        let remaining = actorFilter.filter { !index.ids($0).isEmpty }
        if remaining != actorFilter { actorFilters[shelf] = remaining }
    }
    func chooseStudios(_ names: Set<String>) {
        guard !busy, names != studioFilter else { return }
        studioFilters[shelf] = names
        reconcileActors()
        sync()
    }
    func chooseGroup(_ value: String) {
        group = value
        if !studioFilter.isEmpty {
            studioFilters[shelf] = studioFilter.intersection(studioCounts.keys)
        }
        reconcileActors()
        sync()
    }
    var filtering: Bool {
        !actorFilter.isEmpty || !studioFilter.isEmpty || group != "全部片库" || filter != "全部" || !query.trim.isEmpty
    }
    func clearFilters() {
        actorFilters[shelf] = nil
        studioFilters[shelf] = nil
        group = "全部片库"
        query = ""
        filter = "全部"
        sync()
    }
    @Published var query = ""
    @Published var site = allSites
    @Published var focus: UUID? {
        didSet {
            if focus != oldValue {
                media.stop()
                cinema = false
                section = 0
            }
        }
    }
    @Published var selection = Set<UUID>()
    @Published var section = 0
    @Published var message = "等待扫描"
    @Published var reading = Readout()
    @Published var busy = false
    @Published var stopRequested = false
    @Published var review: Review?
    @Published var cinema = false
    let media = Playback()
    private var token = Token()
    var selected: Film? { rows.first { $0.id == focus } }
    var dirty: Bool { rows.contains { $0.dirty } }
    var visible: [Film] {
        let search = query.trim
        let fc2 = FC2Code(search.precomposedStringWithCompatibilityMapping)
        let studio = studioFilter
        let cast = castMatches
        return orderedIndices.lazy.map { self.rows[$0] }.filter { r in
            guard group == "全部片库" || group == r.group else { return false }
            if !studio.isEmpty && !studio.contains(r.studioLabel) { return false }
            if let cast, !cast.contains(r.id) { return false }
            switch filter {
            case "缺图": if r.picture != nil { return false }
            case "待核对": if !r.attention { return false }
            case "已归档": if !["已归档", "重复跳过"].contains(r.status) { return false }
            default: break
            }
            if let fc2, let code = FC2Code(r.code) { return code.number == fc2.number }
            return search.isEmpty
                || [r.code, r.title, r.actor, r.studio, r.file.lastPathComponent].joined(separator: " ")
                    .localizedCaseInsensitiveContains(search)
        }
    }
    var checked: [Film] { visible.filter { selection.contains($0.id) } }
    init() {
        let pref = home.file("native.json")
        let values = (try? json(pref.bytes())) ?? [:]
        let legacy =
            (try? String(contentsOf: home.file("preferences.ini"), encoding: .utf8))?.first(
                "(?m)^source=(.+)$") ?? ""
        let source =
            values["root"] as? String
            ?? (legacy.isEmpty || legacy.contains("\\") ? "~/Downloads/movie" : legacy)
        root = testing ? runDir.file("movie") : rootOf(source.url)
        let ordering = values["sorting"] as? Map
        for tab in Shelf.allCases {
            orders[tab] = ListOrder(ordering?[tab.rawValue] as? Map)
        }
        if let s = values["site"] as? String, sites.contains(s) { site = s }
    }
    func remember() {
        if !testing || home.path.hasPrefix(runDir.path + "/") {
            let settings = Dictionary(uniqueKeysWithValues: orders.map { ($0.key.rawValue, $0.value.settings) })
            try? encoded(["root": root.path, "site": site, "sorting": settings]).write(
                to: home.file("native.json"), options: .atomic)
        }
    }
    func reset(_ tab: Shelf) {
        media.stop()
        shelf = tab
        filter = "全部"
        group = "全部片库"
        query = ""
        focus = visible.first?.id
    }
    func sync() { if !visible.contains(where: { $0.id == focus }) { focus = visible.first?.id } }
    func allowDiscard() -> Bool {
        !dirty || notice("放弃未写入的预览修改？", "已保存的影片和配图不受影响。", action: "放弃修改", cancel: "取消")
    }
    func folder() {
        guard !busy else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = root
        p.prompt = "选择 movie 根目录"
        if p.runModal() == .OK, let url = p.url { rescan(url) }
    }
    func reveal() { if let row = selected { NSWorkspace.shared.activateFileViewerSelecting([row.file]) } }
    func openFolder(_ folder: String) {
        let p = home.file(folder)
        do {
            try p.folder()
            NSWorkspace.shared.open(p)
        } catch { warn(error.localizedDescription) }
    }
    func begin(_ phase: String) -> Token {
        media.stop()
        cinema = false
        stopRequested = false
        busy = true
        token = Token()
        reading = Readout(stage: phase)
        return token
    }
    func stop() {
        stopRequested = true
        token.cancel()
    }
    func rescan(_ url: URL? = nil) {
        guard !busy, allowDiscard() else { return }
        let folder = rootOf(url ?? root)
        let t = begin("正在读取目录")
        let start = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try scan(folder, token: t) { n, count in
                    if n == 1 || n == count || n % 8 == 0 {
                        DispatchQueue.main.async {
                            self.reading = Readout(
                                stage: "扫描影片", index: n, count: count, overall: Double(n) / Double(count),
                                start: start)
                        }
                    }
                }
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let rows):
                    if self.root != folder { self.studioFilters.removeAll(); self.actorFilters.removeAll() }
                    self.root = folder
                    self.rows = rows
                    self.selection = Set(rows.map { $0.id })
                    self.reset(rows.contains { $0.shelf == .todo } || rows.isEmpty ? .todo : .done)
                    self.remember()
                    self.message =
                        rows.isEmpty
                        ? "请在 movie 下的 ToDo 放入影片"
                        : "共 \(rows.count) 部   ·   扫描用时 "
                            + String(format: "%.2f 秒", Date().timeIntervalSince(start))
                case .failure(let e): self.message = t.stopped ? "已停止扫描" : e.localizedDescription
                }
            }
        }
    }
    func replace(_ r: Film) { if let i = rows.firstIndex(where: { $0.id == r.id }) { rows[i] = r } }
    func edit(_ id: UUID, _ field: WritableKeyPath<Film, String>) -> Binding<String> {
        Binding(
            get: { self.rows.first { $0.id == id }?[keyPath: field] ?? "" },
            set: { value in
                guard var row = self.rows.first(where: { $0.id == id }), row.canEdit, !self.busy else {
                    return
                }
                if field == \.code || field == \.studio {
                    row.website = ""
                    if !row.manualArt && row.picture?.url.path.hasPrefix(runDir.path + "/") == true {
                        row.picture = nil
                    }
                }
                row[keyPath: field] = value
                row.dirty = true
                row.status = ""
                row.existing = ""
                row.reason = ""
                row.source = "手动核对"
                row.assess(self.root)
                self.replace(row)
                if field == \.studio && (!self.studioFilter.isEmpty || !self.actorFilter.isEmpty) { self.sync() }
            })
    }
    func choosePicture(for row: Film) -> Picture? {
        guard row.canChange, !busy else { return nil }
        let p = NSOpenPanel()
        p.directoryURL = row.file.parent
        p.allowedContentTypes = [.jpeg, .png, .webP]
        if p.runModal() == .OK, let u = p.url {
            do { return try Picture.temporary(u.bytes()) }
            catch { warn(error.localizedDescription) }
        }
        return nil
    }
    func choose() {
        guard let row = selected, let pic = choosePicture(for: row) else { return }
        do { _ = try artwork(row, pic) } catch { warn(error.localizedDescription) }
    }
    func shot() {
        guard let row = selected, row.canChange, !busy, media.active else { return }
        media.shoot { pic, time in
            guard row.id == self.focus, let current = self.selected else { return }
            do {
                _ = try self.artwork(
                    current, pic, stamp: clock(time) + String(format: ".%03d", Int(time * 1000) % 1000))
            } catch { warn(error.localizedDescription) }
        }
    }
    func artwork(_ film: Film, _ pic: Picture, stamp: String = "") throws -> Bool {
        try check(film.canChange && !busy, "暂时无法更换配图")
        let v = NSImageView(frame: NSRect(x: 0, y: 0, width: 610, height: 342))
        v.imageScaling = .scaleProportionallyUpOrDown
        v.image = thumbnail(pic.url, 1440)
        try check(v.image != nil, "无法读取配图")
        let note = film.ready ? "立即更换本机封面、海报和缩略图。原图和 NFO 会先备份，HGST 保持不变。" : "先应用到预览，整理时使用同一张完整图片作为封面、海报和缩略图。"
        let details = [
            film.file.lastPathComponent, [stamp, pic.dim].filter { !$0.isEmpty }.joined(separator: "  ·  "),
            note,
        ].joined(separator: "\n")
        guard
            notice(
                film.ready ? "更换本机配图" : "确认完整画面", details, action: film.ready ? "备份并更换" : "用作封面和海报",
                cancel: stamp.isEmpty ? "取消" : "继续选帧", custom: v)
        else { return false }
        var row = film
        if row.ready {
            if !film.repair && film.picture?.hash == pic.hash {
                message = "所选配图相同，已保留原文件"
                return false
            }
            row = try film.replaceCover(pic, root: root)
            message = "本机配图已保存   ·   原图可在「文件 → 查看资料与配图备份」中找到"
        } else {
            row.picture = pic
            row.manualArt = true
            row.dirty = true
            row.status = ""
            row.reason = ""
            row.assess(root)
            message = "已更新配图预览，整理时写入"
        }
        media.stop()
        cinema = false
        replace(row)
        sync()
        return true
    }
    func reviewManually(_ film: Film) {
        guard !busy, review == nil, let row = rows.first(where: { $0.id == film.id }) else { return }
        media.stop()
        focus = row.id
        let sheet = Review(self, [row.id])
        sheet.manualOnly = true
        sheet.manual = row
        review = sheet
    }
    func reviewSelection(batch: Bool = false) {
        let items = checked
        guard !busy, review == nil, !items.isEmpty, !batch || shelf == .todo else { return }
        media.stop()
        let ids =
            items.filter { $0.id == focus }.map { $0.id } + items.filter { $0.id != focus }.map { $0.id }
        let sheet = Review(self, ids)
        if batch { sheet.showBatch() }
        review = sheet
    }
    func request(_ job: Job) {
        guard !busy else { return }
        if (job == .archive || job == .compare) && !nasReady {
            editNASConfig()
            return
        }
        let chosen = checked
        let items = chosen.filter { $0.eligible(job) }
        guard !items.isEmpty else { return }
        media.stop()
        let option = NSButton(
            checkboxWithTitle: job == .compare ? "完整确认疑似重复项（SHA-256，首次校验较慢）" : "同番号不同内容另存一版，保留原件",
            target: nil, action: nil)
        let note =
            job == .compare
            ? "只读比对。快速模式先核对番号、大小及三段抽样，抽样相同仅标记疑似重复。"
            : job == .organize
                ? "将视频与匹配的原图移入本机 \(complete(root).lastPathComponent)，写入 NFO 和完整配图。"
                : "先完成本机整理，再逐部严格查重、顺序复制到 HGST 并读回校验。保留本机副本，确认重复时跳过。"
        let details = items.map { r in
            r.file.path + "\n→ " + r.destination(root).path
                + (job == .organize ? "" : "\n→ " + archive + "/" + r.target)
        }.joined(separator: "\n\n")
        let view = pathsView(details, job == .organize ? nil : option)
        guard
            notice(
                "\(job.rawValue)   ·   \(items.count) 部   ·   \(human(items.reduce(0){$0+$1.size}))",
                note + "  另有 \(chosen.count-items.count) 部不符合条件。", action: "确认" + job.rawValue, cancel: "取消",
                custom: view)
        else { return }
        start(job, items, option.state == .on)
    }
    func start(_ job: Job, _ items: [Film], _ option: Bool) {
        let t = begin(job.rawValue)
        let folder = root
        DispatchQueue.global(qos: .userInitiated).async {
            let msg = perform(
                job, items, folder, job == .compare && !option, job == .archive && option, t,
                { p in DispatchQueue.main.async { self.reading = p } },
                { r in DispatchQueue.main.async { self.replace(r) } })
            DispatchQueue.main.async {
                self.busy = false
                self.message = msg
                if job != .compare && self.shelf == .todo {
                    let ids = Set(items.map { $0.id })
                    let moved = self.rows.filter { ids.contains($0.id) && $0.shelf == .done }
                    if moved.count == items.count {
                        // Keep the just-completed batch visible even after an earlier Complete filter.
                        if let names = self.studioFilters[.done], !names.isEmpty,
                           moved.contains(where: { !names.contains($0.studioLabel) }) {
                            self.studioFilters[.done] = nil
                        }
                        if let names = self.actorFilters[.done], !names.isEmpty {
                            let keys = Set(names.map { $0.lowercased() })
                            if moved.contains(where: { !$0.castNames.contains { keys.contains($0.lowercased()) } }) {
                                self.actorFilters[.done] = nil
                            }
                        }
                        self.reset(.done)
                        self.selection = ids
                        self.focus = moved.first?.id
                    }
                }
                self.sync()
            }
        }
    }
}
