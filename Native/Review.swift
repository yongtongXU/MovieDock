import SwiftUI

final class Review: ObservableObject, Identifiable {
    unowned let store: Workspace
    let ids: [UUID]
    @Published var index = 0
    @Published var term = ""
    @Published var group = "日本"
    @Published var keyword = false
    @Published var studio = ""
    @Published var policy = 0
    @Published var results = [UUID: [Hit]]()
    @Published var picked: UUID?
    @Published var cover: UUID?
    @Published var busy = false
    @Published var messages = [UUID: [String]]()
    @Published var done = Set<UUID>()
    @Published var site: String
    @Published var progress = ""
    @Published var batchMode = false
    @Published var manual: Film?
    var manualOnly = false
    @Published var pendingOnly = false
    var manuallyChecked = Set<UUID>()
    @Published var batchRows = [BatchRow]()
    @Published var excluded = Set<UUID>()
    @Published var currentQuery: UUID?
    var backToBatch = false
    var finishedQueries = [UUID: Search]()
    var failedQueries = Set<UUID>()
    @Published var browser: MissAVBrowser?
    typealias Request = (UUID, Search)
    @Published var pendingMissAV = [Request]()
    @Published var clearing = false
    @MainActor func clearMissAV() {
        guard !busy, browser == nil, !clearing,
              notice("清除 MissAV 登录状态？", "会移除 MovieDock 内的 MissAV 网站数据。Safari、其他站点及影片资料不受影响。",
                     action: "清除", cancel: "取消") else { return }
        clearing = true
        Task { @MainActor in
            await MissAVSession.clear()
            clearing = false
            progress = "已清除 MovieDock 的 MissAV 网站数据"
        }
    }
    @MainActor func verifyMissAV() {
        guard !busy, !clearing, let first = pendingMissAV.first else { return }
        browser = MissAVBrowser(first.1, resume: { [weak self] in
            guard let self else { return }
            self.browser = nil
            self.resumeMissAV()
        }) { _ in }
    }
    @MainActor func openMissAV() {
        guard !busy, !clearing else { return }
        let q = try? Search(term, group, row.studio, keyword, MissAV.name)
        let key = row.id
        browser = MissAVBrowser(q) { [weak self] candidate in
            guard let self, self.row.id == key else { return }
            self.browser = nil
            self.pendingMissAV.removeAll { $0.0 == key }
            self.results[key, default: []].removeAll { $0.site == MissAV.name && $0.link == candidate.link }
            self.results[key, default: []].insert(candidate, at: 0)
            self.select(candidate)
            self.messages[key, default: []].removeAll { $0.hasPrefix(MissAV.name + " ") }
            self.messages[key, default: []].append("MissAV 已读取网页资料")
            self.progress = "请核对候选资料与配图"
        }
    }
    var token = Token()
    init(_ store: Workspace, _ ids: [UUID]) {
        self.store = store
        self.ids = ids
        site = store.site
        load(0)
    }
    var row: Film { store.rows.first { $0.id == ids[index] }! }
    var hits: [Hit] { results[ids[index]] ?? [] }
    var hit: Hit? { hits.first { $0.id == picked } }
    var choices: [Hit] {
        guard let hit else { return [] }
        return hits.filter { $0.art != nil && matchesSearchCode($0.code, hit.code) && ($0.studio.isEmpty || $0.studio == studio) }
    }
    var picture: Picture? { choices.first { $0.id == cover }?.art }
    var canApply: Bool {
        guard let x = hit, !busy, row.canChange else { return false }
        if row.ready || policy == 2 {
            return matchesSearchCode(x.code, canonical(row.code)) && picture != nil && studio == row.studio
        }
        return !x.title.isEmpty && studios[studio] != nil
    }
    func load(_ n: Int) {
        index = n
        term = row.code
        group = row.group == "未识别" ? "日本" : row.group
        keyword = false
        select(hits.first)
    }
    func select(_ h: Hit?) {
        picked = h?.id
        studio = row.ready ? row.studio : ((h?.studio ?? "").isEmpty ? row.studio : (h?.studio ?? ""))
        policy = row.ready || h?.title.isEmpty == true ? 2 : 0
        cover =
            (row.picture == nil || policy == 2)
            ? choices.first(where: { $0.id == h?.id })?.id ?? choices.first?.id : nil
    }
    func reset() {
        results[row.id] = nil
        messages[row.id] = nil
        select(nil)
    }
    func search(_ batch: Bool) {
        guard !busy, !clearing else { return }
        if batch && row.shelf == .todo { showBatch(); return }
        var jobs = [(UUID, Search)]()
        for key in batch ? ids : [row.id] {
            guard let f = store.rows.first(where: { $0.id == key }),
                !batch || (!done.contains(key) && f.canChange)
            else {
                continue
            }
            do {
                let q = try Search(
                    batch ? f.code : term, batch ? f.group : group, f.studio, batch ? false : keyword, site)
                jobs.append((key, q))
            } catch {
                if !batch {
                    warn(error.localizedDescription)
                    return
                }
            }
        }
        if jobs.isEmpty {
            warn("当前站点没有适用的番号")
            return
        }
        if batch
            && !notice("搜索 \(jobs.count) 个番号？", "按番号查询，MissAV 会复用应用内登录状态。结果逐部确认，不自动写入。", action: "开始搜索", cancel: "取消")
        {
            return
        }
        runQueries(jobs)
    }
    typealias Lookup = @Sendable (Search, String, Token) throws -> [Hit]
    static let lookup: Lookup = { try $0.results($1, $2) }
    func resumeMissAV(using lookup: @escaping Lookup = Review.lookup) {
        guard !busy, !clearing else { return }
        let jobs = pendingMissAV.filter { id, _ in
            !done.contains(id) && store.rows.contains { $0.id == id && $0.canChange }
        }
        pendingMissAV = jobs
        guard !jobs.isEmpty else { progress = "没有待继续的查询"; return }
        runQueries(jobs, resume: true, using: lookup)
    }
    func runQueries(_ requests: [Request], resume: Bool = false, using lookup: @escaping Lookup = Review.lookup) {
        guard !busy, !requests.isEmpty else { return }
        let t = Token()
        token = t
        busy = true
        let active = Set(requests.map { $0.0 })
        if !resume { pendingMissAV.removeAll { active.contains($0.0) } }
        for (id, _) in requests {
            if resume {
                messages[id, default: []].removeAll { $0.hasPrefix(MissAV.name + " ") }
            } else {
                finishedQueries[id] = nil
                failedQueries.remove(id)
                results[id] = []
                messages[id] = []
            }
        }
        if batchMode && !resume { rebuildBatch() }
        let positions = Dictionary(uniqueKeysWithValues: batchRows.enumerated().map { ($1.id, $0) })
        if !resume && active.contains(row.id) { select(nil) }
        let blocked = Token(), limited = Token()
        DispatchQueue.global(qos: .utility).async {
            for (n, pair) in requests.enumerated() {
                if t.stopped { return }
                let (id, query) = pair
                DispatchQueue.main.async {
                    guard !t.stopped else { return }
                    self.currentQuery = id
                    self.progress = "正在查询 \(n+1) / \(requests.count)   ·   \(query.query)"
                }
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 4
                let providers = resume ? [MissAV.name] : query.providers
                for name in providers {
                    if name == MissAV.name && (blocked.stopped || limited.stopped) {
                        DispatchQueue.main.async {
                            guard !t.stopped else { return }
                            if limited.stopped { self.failedQueries.insert(id) }
                            let reason = blocked.stopped ? MissAV.blocked : MissAV.limited
                            self.messages[id, default: []].append("MissAV " + reason)
                        }
                        continue
                    }
                    queue.addOperation {
                        if t.stopped { return }
                        let res = Result { try lookup(query, name, t) }
                        if name == MissAV.name, case let .failure(error) = res {
                            if error.localizedDescription == MissAV.blocked { blocked.cancel() }
                            if error.localizedDescription == MissAV.limited { limited.cancel() }
                        }
                        DispatchQueue.main.async {
                            guard !t.stopped else { return }
                            let status: String
                            switch res {
                            case .success(let hits):
                                self.results[id, default: []] += hits
                                status = "\(hits.count) 条"
                                if id == self.row.id && self.picked == nil { self.select(hits.first) }
                            case .failure(let e):
                                status = e.localizedDescription
                                if status != "未收录" && status != MissAV.blocked {
                                    self.failedQueries.insert(id)
                                }
                            }
                            self.messages[id, default: []].append(name + " " + status)
                        }
                    }
                }
                queue.waitUntilAllOperationsAreFinished()
                // Enqueue completion after all provider callbacks. Cancelled rows stay out of the batch.
                let needsVerification = providers.contains(MissAV.name) && blocked.stopped
                DispatchQueue.main.async {
                    guard !t.stopped else { return }
                    if needsVerification && !resume { self.pendingMissAV.append(pair) }
                    if !needsVerification && resume { self.pendingMissAV.removeAll { $0.0 == id } }
                    self.finishedQueries[id] = query
                    self.currentQuery = nil
                    if self.batchMode, let i = positions[id] {
                        self.batchRows[i].finish(query, hits: self.results[id] ?? [], pending: needsVerification,
                                                 failed: self.failedQueries.contains(id), root: self.store.root)
                    }
                }
                if n + 1 < requests.count && !((blocked.stopped || limited.stopped) && providers == [MissAV.name]) {
                    Thread.sleep(forTimeInterval: 0.75)
                }
            }
            DispatchQueue.main.async {
                if !t.stopped {
                    self.busy = false
                    if !self.pendingMissAV.isEmpty { self.progress = "MissAV 等待验证" }
                    else if limited.stopped { self.progress = MissAV.limited }
                    else { self.progress = "查询完成" }
                }
            }
        }
    }
    func stop() {
        token.cancel()
        currentQuery = nil
        busy = false
        progress = "搜索已停止"
    }
    func apply() {
        guard let h = hit, canApply else { return }
        var r = row
        do {
            if r.ready {
                guard let pic = picture, try store.artwork(r, pic) else { return }
            } else {
                let diff = !r.code.isEmpty && !matchesSearchCode(canonical(r.code), h.code)
                if diff {
                    try check(policy == 1, "更改番号时请选择采用所选资料")
                    if !notice("番号不同", r.code + " → " + h.code, action: "确认更改", cancel: "取消") { return }
                }
                if policy != 2 {
                    let known = identify(h.code).1
                    try check(known.isEmpty || known == studio, "片商与番号不符")
                    if diff || FC2Code(r.code) == nil { r.code = h.code }
                    r.studio = studio
                    r.website = h.link
                    if policy == 1 || r.title.isEmpty { r.title = h.title }
                    if diff || (!h.actor.isEmpty && (r.actor.isEmpty || r.actor == "unknown" || policy == 1))
                    {
                        r.actor = h.actor
                    }
                    if diff || (!h.date.isEmpty && (r.date.isEmpty || policy == 1)) { r.date = h.date }
                }
                if let pic = picture {
                    r.picture = pic
                    r.manualArt = false
                } else if diff && !r.manualArt {
                    r.picture = nil
                }
                r.markScraped(h.site, root: store.root)
                store.replace(r)
                store.message = "已应用到预览，尚未整理"
            }
            pendingMissAV.removeAll { $0.0 == r.id }
            done.insert(r.id)
            store.focus = r.id
            if backToBatch { showBatch() }
            else if index + 1 < ids.count { load(index + 1) } else { store.review = nil }
        } catch { warn(error.localizedDescription) }
    }
}

struct ReviewSheet: View {
    @ObservedObject var vm: Review
    var body: some View {
        VStack(spacing: 0) {
            if let film = vm.manual { ManualReviewView(vm: vm, draft: film).id(film.id) }
            else if vm.batchMode { BatchScrapeView(vm: vm) }
            else { single }
        }.padding(20).frame(minWidth: 980, idealWidth: 1060, minHeight: 615, idealHeight: 670)
        .background(canvas)
        .sheet(item: $vm.browser) { session in MissAVSheet(session: session) }
        .onDisappear {
            vm.stop()
            vm.store.sync()
        }
    }
    private var single: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                if vm.backToBatch {
                    Button { vm.showBatch() } label: { Label("返回批量刮削", systemImage: "chevron.left") }
                        .disabled(vm.busy || vm.clearing)
                }
                Label("刮削匹配", systemImage: "rectangle.stack.badge.magnifyingglass").font(.title2.bold())
                Button("手动核对…") { vm.manual = vm.row }.disabled(vm.busy || vm.clearing)
                Spacer()
                Text("\(vm.index+1) / \(vm.ids.count)").foregroundStyle(.secondary).monospacedDigit()
                Button("上一部") { vm.load(vm.index - 1) }.disabled(vm.index == 0)
                Button("下一部") { vm.load(vm.index + 1) }.disabled(vm.index + 1 >= vm.ids.count)
                Button("完成") {
                    vm.stop()
                    vm.store.review = nil
                }.keyboardShortcut(.cancelAction)
            }
            Picker("当前影片", selection: Binding(get: { vm.index }, set: { vm.load($0) })) {
                ForEach(vm.ids.indices, id: \.self) { idx in
                    if let item = vm.store.rows.first(where: { $0.id == vm.ids[idx] }) {
                        Text((vm.done.contains(item.id) ? "✓  " : "") + item.file.lastPathComponent).tag(idx)
                    }
                }
            }.lineLimit(1)

            HStack {
                Picker("片库", selection: $vm.group) { ForEach(["日本", "国产", "FC2"], id: \.self) { Text($0) } }
                    .frame(width: 132).onChange(of: vm.group) { _, _ in
                        if vm.group == "FC2" { vm.keyword = false }
                    }
                Picker("", selection: $vm.keyword) {
                    Text("按番号").tag(false)
                    Text("按片名").tag(true)
                }.labelsHidden().frame(width: 98).disabled(vm.group == "FC2")
                TextField(vm.keyword ? "片名关键词" : "完整番号", text: $vm.term).onSubmit { vm.search(false) }
                Picker("网站", selection: $vm.site) { ForEach(sites, id: \.self) { Text($0) } }.frame(
                    width: 200
                ).onChange(of: vm.site) { _, s in
                    guard !vm.backToBatch else { return }
                    vm.store.site = s
                    vm.store.remember()
                }
                Button("搜索候选") { vm.search(false) }.buttonStyle(.borderedProminent)
                if vm.ids.count > 1 && !vm.backToBatch {
                    Button(vm.row.shelf == .todo ? "批量刮削" : "批量搜索") { vm.search(true) }
                }
            }.disabled(vm.busy || vm.clearing)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading) {
                    HStack {
                        Text("候选资料").font(.headline)
                        if vm.site == MissAV.name || vm.site == allSites {
                            Button("MissAV 登录与取资料") { vm.openMissAV() }
                                .disabled(vm.busy || vm.clearing).help("在应用内验证或登录，也可读取网页资料")
                            Button("清除登录状态") { vm.clearMissAV() }
                                .disabled(vm.busy || vm.clearing).help("清除 MovieDock 中的 MissAV 网站数据")
                        }
                        Spacer()
                        Text("\(vm.hits.count) 条").foregroundStyle(.secondary)
                    }
                    List(
                        vm.hits,
                        selection: Binding(
                            get: { vm.picked }, set: { id in vm.select(vm.hits.first { $0.id == id }) })
                    ) { hit in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(hit.site).fontWeight(.medium)
                                Text(hit.code).monospacedDigit()
                                Spacer()
                                Text(hit.art?.dim ?? hit.note).font(.caption)
                            }
                            Text(hit.title.isEmpty ? "仅提供封面" : hit.title).lineLimit(2).font(.callout)
                            Text(
                                [hit.studio, hit.actor, hit.date].filter { !$0.isEmpty }.joined(
                                    separator: "    ")
                            ).lineLimit(1).foregroundStyle(.secondary)
                        }.padding(.vertical, 5).tag(hit.id)
                    }.overlay {
                        if vm.hits.isEmpty {
                            Text(vm.busy ? "正在查找候选…" : "按番号或片名搜索，选择要采用的资料").foregroundStyle(.secondary)
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 9))
                    ScrollView {
                        Text((vm.messages[vm.row.id] ?? []).joined(separator: "   ·   ")).frame(
                            maxWidth: .infinity, alignment: .leading
                        ).foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
                    }.frame(height: 45)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text("完整配图").font(.headline)
                        Spacer()
                        if let hit = vm.hit, allowed(hit.link, true) {
                            Button("复制来源链接") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(hit.link, forType: .string)
                            }
                        }
                    }
                    ArtPane(pic: vm.picture ?? vm.row.picture)
                    Picker("配图", selection: $vm.cover) {
                        Text(vm.row.picture == nil ? "暂不补图" : "保留当前配图").tag(nil as UUID?)
                        ForEach(vm.choices) { x in
                            Text(x.site + "   " + (x.art?.dim ?? "")).tag(Optional(x.id))
                        }
                    }
                    HStack {
                        Picker("片商", selection: $vm.studio) {
                            Text("待确认").tag("")
                            ForEach(studios.keys.sorted().filter { region("", $0) == vm.group }, id: \.self) {
                                Text($0)
                            }
                        }.onChange(of: vm.studio) { _, _ in if vm.picture == nil { vm.cover = nil } }
                        Picker("", selection: $vm.policy) {
                            Text("只补空缺").tag(0)
                            Text("采用所选资料").tag(1)
                            Text("仅更新封面").tag(2)
                        }.labelsHidden()
                    }.disabled(vm.row.ready)
                    Text(vm.row.ready ? "刮削仅可更换同番号配图。修改已整理影片的文字资料请点「手动核对」。" : "片名与配图可来自不同站点，请核对番号和片商。").font(.caption)
                        .foregroundStyle(.secondary)
                }.frame(width: 415)
            }
            Divider()
            HStack {
                if vm.busy {
                    ProgressView().controlSize(.small)
                    Button("停止搜索") { vm.stop() }
                }
                if !vm.busy && !vm.pendingMissAV.isEmpty {
                    Button("验证并继续（\(vm.pendingMissAV.count)）") { vm.verifyMissAV() }
                        .disabled(vm.clearing).buttonStyle(.borderedProminent)
                }
                Text(vm.progress.isEmpty ? "搜索仅使用番号或关键词，不上传本机图片或影片。" : vm.progress).foregroundStyle(
                    .secondary)
                Spacer()
                Text("已处理 \(vm.done.count) 部")
                Button(vm.row.ready ? "更换本机配图…" : "应用到预览") { vm.apply() }.disabled(!vm.canApply).buttonStyle(
                    .borderedProminent
                ).controlSize(.large)
            }
        }
    }
}
