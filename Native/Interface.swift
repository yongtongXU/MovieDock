import SwiftUI
import UniformTypeIdentifiers

// Use the property wrapper with Command Line Tools builds that lack the SwiftUI macro plugin.
typealias LocalState<Value> = SwiftUI.State<Value>

let accent = Color(nsColor: .controlAccentColor)
let muted = Color.secondary
let tile = Color(nsColor: .controlBackgroundColor)
let canvas = Color(nsColor: .windowBackgroundColor)

private let artCache = NSCache<NSString, NSImage>()
func scaled(_ picture: Picture, _ dimension: Int) -> NSImage? {
    let key = (picture.hash + String(dimension)) as NSString
    if let i = artCache.object(forKey: key) { return i }
    guard let result = thumbnail(picture.url, dimension) else { return nil }
    artCache.totalCostLimit = 48 * MiB
    artCache.setObject(result, forKey: key, cost: Int(result.size.width * result.size.height) * 4)
    return result
}
struct ArtPane: View {
    let pic: Picture?
    var body: some View {
        ZStack {
            Color(red: 0.065, green: 0.095, blue: 0.145)
            if let pic, let img = scaled(pic, 1800) {
                Image(nsImage: img).resizable().scaledToFit().onTapGesture { showPicture(pic) }.help(
                    "点击放大，触控板捏合缩放")
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34, weight: .light))
                    Text("暂无封面").font(.headline)
                    Text("可选择本机图片、刮削匹配或从视频截帧").font(.caption)
                }.foregroundStyle(.white.opacity(0.74))
            }
        }.clipShape(RoundedRectangle(cornerRadius: 9))
    }
}
struct FilmLine: View {
    let r: Film
    @Binding var checked: Bool
    let active: Bool
    let sort: SortField
    let reviewManually: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Toggle("勾选", isOn: $checked).labelsHidden().toggleStyle(.checkbox)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.09))
                if let pic = r.picture, let i = scaled(pic, 200) {
                    Image(nsImage: i).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }.frame(width: 77, height: 51).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    Text(r.code.isEmpty ? "待识别" : r.code).font(
                        .system(size: 14, weight: .semibold, design: .rounded)
                    ).lineLimit(1)
                    Text(sort == .actor ? (r.actor.isEmpty ? "演员未知" : r.actor) : r.studio).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if r.dirty { Circle().fill(.orange).frame(width: 6, height: 6).help("有未写入的修改") }
                }
                Text(r.title.isEmpty ? r.file.lastPathComponent : r.title).font(.callout).foregroundStyle(
                    .secondary
                ).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: sort.showsDate ? 2 : 5) {
                if sort.showsDate {
                    Text(r.dateText(sort)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help(sort == .added ? r.addedSource : sort.rawValue)
                }
                Text(clock(r.info.seconds)).monospacedDigit()
                Text(human(r.size)).font(.caption).foregroundStyle(.secondary)
            }.frame(minWidth: sort.showsDate ? 102 : 64, alignment: .trailing)
            let color = r.attention ? Color.orange : r.ready ? Color(nsColor: .systemTeal) : accent
            Button(action: reviewManually) {
                HStack(spacing: 3) {
                    Text(r.summary)
                    if r.attention { Image(systemName: "chevron.right").font(.caption2) }
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(color)
                    .frame(width: 68, height: 23).background(color.opacity(0.11), in: Capsule())
            }.buttonStyle(.plain).help("手动核对 · " + (r.problem.nonEmpty ?? r.reason.nonEmpty ?? r.summary))
        }.padding(.horizontal, 11).padding(.vertical, 8).background(
            active ? accent.opacity(0.115) : Color.clear, in: RoundedRectangle(cornerRadius: 9)
        ).contentShape(Rectangle()).help(r.file.path + "\n" + r.addedSource + "  " + r.dateText(.added)
            + "    修改日期  " + r.dateText(.modified))
    }
}

private struct SortHeader: View {
    @ObservedObject var w: Workspace
    var body: some View {
        let order = w.order
        let field = order.field
        HStack(spacing: 8) {
            Menu {
                Picker("排序依据", selection: Binding(get: { field }, set: { w.sort(ListOrder($0)) })) {
                    ForEach(SortField.allCases, id: \.self) { key in Text(key.rawValue).tag(key) }
                }.pickerStyle(.inline)
            } label: {
                Label("排序 · " + field.rawValue, systemImage: "arrow.up.arrow.down")
            }.menuStyle(.borderlessButton).fixedSize().help("选择排序依据")
            Divider().frame(height: 14)
            Button {
                w.sort(ListOrder(field, descending: !order.descending))
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: order.descending ? "arrow.down" : "arrow.up")
                    Text(field.direction(order.descending))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(accent)
                .help("切换为" + field.direction(!order.descending))
            Spacer(minLength: 0)
            Group {
                Text(field.showsDate ? "日期 / 时长 / 大小" : "时长 / 大小")
                Text("状态").frame(width: 72)
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 12).frame(height: 30)
            .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct Inventory: View {
    @ObservedObject var w: Workspace
    var body: some View {
        let rows = w.visible
        let todo = w.rows.filter { $0.shelf == .todo }.count
        let chosen = rows.filter { w.selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("目录", selection: Binding(get: { w.shelf }, set: { w.reset($0) })) {
                    Text("ToDo 待整理  \(todo)").tag(Shelf.todo)
                    Text(complete(w.root).lastPathComponent + " 已整理  \(w.rows.count-todo)").tag(Shelf.done)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 327)
                MultiFilter(w: w, kind: .studio)
                MultiFilter(w: w, kind: .actor)
            }
            HStack(spacing: 9) {
                Picker("片库", selection: Binding(get: { w.group }, set: { w.chooseGroup($0) })) {
                    ForEach(["全部片库", "日本", "国产", "FC2", "未识别"], id: \.self) { Text($0) }
                }.labelsHidden().frame(width: 105)
                Picker("筛选", selection: $w.filter) {
                    ForEach(["全部", "缺图", "待核对", "已归档"], id: \.self) { Text($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 254)
                SearchField(value: $w.query).frame(minWidth: 145, maxWidth: .infinity).frame(height: 26)
            }
            HStack {
                Label("刮削网站", systemImage: "globe").foregroundStyle(accent).font(.callout.weight(.medium))
                Picker("刮削网站", selection: $w.site) { ForEach(sites, id: \.self) { Text($0) } }.labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading).onChange(of: w.site) { _, _ in
                        w.remember()
                    }
                Button {
                    w.reviewSelection()
                } label: {
                    Label("刮削匹配", systemImage: "magnifyingglass.circle")
                }.disabled(chosen.isEmpty)
                if w.shelf == .todo {
                    Button {
                        w.reviewSelection(batch: true)
                    } label: {
                        Label("批量刮削", systemImage: "rectangle.stack.badge.plus")
                    }.disabled(chosen.isEmpty).help("按番号查询当前勾选的 \(chosen.count) 部影片，批量补齐预览")
                }
            }
            SortHeader(w: w)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { r in
                            FilmLine(
                                r: r,
                                checked: Binding(
                                    get: { w.selection.contains(r.id) },
                                    set: { b in
                                        if b { w.selection.insert(r.id) } else { w.selection.remove(r.id) }
                                    }), active: r.id == w.focus, sort: w.order.field,
                                reviewManually: { w.reviewManually(r) }
                            )
                            .onTapGesture { w.focus = r.id }.id(r.id)
                            .contextMenu {
                                Button("手动核对…") { w.reviewManually(r) }
                                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([r.file]) }
                                Button("复制路径") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(r.file.path, forType: .string)
                                }
                            }
                            Divider().opacity(0.55)
                        }
                    }
                }.onChange(of: w.focus) { _, id in if let id { reader.scrollTo(id) } }
                    .overlay {
                        if rows.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "film.stack").font(.system(size: 36, weight: .light))
                                Text(w.busy ? "正在读取影片…" : "当前列表没有影片").font(.headline)
                                if w.filtering && !w.busy {
                                    Text("没有符合当前筛选条件的影片").font(.callout)
                                    Button("清除筛选") { w.clearFilters() }
                                } else {
                                    Text(w.shelf == .todo ? "请选择包含 ToDo 和 Complete 的 movie 文件夹" : "整理后的影片会显示在这里")
                                        .font(.callout)
                                }
                            }.foregroundStyle(.secondary)
                        }
                    }
            }.id(w.order).id(w.studioFilter).id(w.actorFilter)
            Divider()
            HStack {
                Toggle(
                    "全选",
                    isOn: Binding(
                        get: { !rows.isEmpty && chosen.count == rows.count },
                        set: { on in
                            let ids = rows.map { $0.id }
                            if on { w.selection.formUnion(ids) } else { w.selection.subtract(ids) }
                        })
                ).toggleStyle(.checkbox)
                Text("已选 \(chosen.count) / \(rows.count) 部   ·   \(human(chosen.reduce(0){$0+$1.size}))")
                    .foregroundStyle(accent).fontWeight(.medium)
                Spacer()
                Text("\(rows.filter{$0.attention}.count) 部待核对").font(.callout).foregroundStyle(.secondary)
                Button {
                    w.reveal()
                } label: {
                    Label("定位文件", systemImage: "folder")
                }.disabled(w.selected == nil)
            }
        }.padding(16).background(tile, in: RoundedRectangle(cornerRadius: 15))
            .onChange(of: w.query) { _, _ in w.sync() }.onChange(
                of: w.filter
            ) { _, _ in w.sync() }
    }
}
struct Editor: View {
    @ObservedObject var w: Workspace
    let r: Film
    @FocusState private var editingActor: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("详情", selection: $w.section) {
                    Text("影片信息").tag(0)
                    Text("整理预览").tag(1)
                    Text("NFO").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                Button("手动核对…") { w.reviewManually(r) }
            }
            if w.section == 0 {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                    GridRow {
                        Text("番号").foregroundStyle(.secondary)
                        HStack {
                            TextField("番号", text: w.edit(r.id, \.code))
                            Text("片商").foregroundStyle(.secondary)
                            Picker("片商", selection: w.edit(r.id, \.studio)) {
                                Text("待确认").tag("")
                                ForEach(studios.keys.sorted(), id: \.self) { Text($0) }
                            }.labelsHidden().frame(maxWidth: 178)
                        }
                    }
                    GridRow {
                        Text("片名").foregroundStyle(.secondary)
                        TextField("输入片名", text: w.edit(r.id, \.title))
                    }
                    GridRow {
                        Text("演员").foregroundStyle(.secondary)
                        TextField("多位演员用顿号隔开", text: w.edit(r.id, \.actor))
                            .focused($editingActor).onSubmit { editingActor = false }
                            .onChange(of: editingActor) { _, editing in
                                if !editing && !w.actorFilter.isEmpty && !w.busy { w.sync() }
                            }
                    }
                    GridRow {
                        Text("发行").foregroundStyle(.secondary)
                        HStack {
                            TextField("YYYY-MM-DD", text: w.edit(r.id, \.date)).frame(width: 124)
                            Spacer()
                            Text(r.canEditNFO ? "手动核对可修改资料" : r.ready ? "已整理 · 可单独换图" : r.dirty ? "已更新预览" : "修改后自动预览").font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }.textFieldStyle(.roundedBorder).disabled(!r.canEdit)
                Spacer(minLength: 0)
                Text(
                    [r.problem, r.reason, r.existing].filter { !$0.isEmpty }.joined(separator: "  ·  ")
                        .nonEmpty ?? r.source
                )
                .foregroundStyle(r.attention ? Color.orange : muted).lineLimit(2).textSelection(.enabled)
                .font(.callout).help(r.problem + " " + r.reason + " " + r.existing)
            } else {
                let text = w.section == 1 ? r.plan(w.root) : ((try? r.nfoText()) ?? r.problem)
                ScrollView {
                    Text(text).font(.system(size: 12, design: .monospaced)).frame(
                        maxWidth: .infinity, alignment: .leading
                    ).textSelection(.enabled).padding(8)
                }.background(canvas, in: RoundedRectangle(cornerRadius: 8))
            }
        }.frame(height: 220, alignment: .top)
    }
}
extension String { var nonEmpty: String? { isEmpty ? nil : self } }
struct Inspector: View {
    @ObservedObject var w: Workspace
    @ObservedObject var media: Playback
    let r: Film
    var body: some View {
        VStack(spacing: 11) {
            HStack {
                if !w.cinema {
                    Picker(
                        "预览",
                        selection: Binding(
                            get: { media.active },
                            set: { on in if on { media.play(r) } else { media.stop() } })
                    ) {
                        Text("封面").tag(false)
                        Text("视频").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 122)
                }
                Text(media.active ? "\(r.info.width) × \(r.info.height)" : (r.picture?.dim ?? "缺图"))
                    .foregroundStyle(.secondary).font(.caption)
                Spacer()
                if media.active {
                    Button {
                        w.shot()
                    } label: {
                        Label("截为封面和海报", systemImage: "camera")
                    }.disabled(!r.canChange || media.loading).help("⌘⇧E")
                } else {
                    Button {
                        w.choose()
                    } label: {
                        Label(r.ready ? "更换配图" : "选图", systemImage: "photo.badge.plus")
                    }.disabled(!r.canChange)
                }
                Button {
                    if media.active { w.cinema.toggle() } else if let pic = r.picture { showPicture(pic) }
                } label: {
                    Image(
                        systemName: w.cinema
                            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.disabled(!media.active && r.picture == nil).help("放大预览")
            }
            if media.active { PlayerPane(media: media) } else { ArtPane(pic: r.picture) }
            Text(
                [
                    r.info.vc.uppercased(), "\(r.info.height)p", r.info.ac.uppercased(),
                    clock(r.info.seconds), human(r.size),
                ].filter { !$0.isEmpty }.joined(separator: "    ·    ")
            ).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if !w.cinema { Editor(w: w, r: r) }
        }.padding(16).background(tile, in: RoundedRectangle(cornerRadius: 15))
    }
}
struct MeterView: View {
    let p: Readout
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(p.count > 0 ? "\(p.index) / \(p.count)    \(p.label)    \(p.stage)" : p.stage)
                        .fontWeight(.medium)
                    Spacer()
                    if p.total > 0 {
                        Text(
                            String(format: "%.1f%%", Double(p.done) * 100 / Double(p.total)) + "   "
                                + human(p.done) + " / " + human(p.total))
                    } else if p.done > 0 {
                        Text("\(p.done) 项")
                    }
                }
                if p.total > 0 { ProgressView(value: Double(p.done) / Double(p.total)) }
                HStack {
                    Text(String(format: "整批约 %.1f%%", p.overall * 100))
                    Text(
                        context.date.timeIntervalSince(p.updated) > 3 || p.rate <= 0
                            ? "测速中" : String(format: "%.1f MB/s", p.rate / 1e6))
                    Spacer()
                    Text(
                        "预计剩余 " + (p.eta.map { clock($0) } ?? "估算中") + "   ·   已用 "
                            + clock(context.date.timeIntervalSince(p.start)))
                }.foregroundStyle(.secondary).font(.caption.monospacedDigit())
                ProgressView(value: p.overall).tint(.green)
            }
        }
    }
}
struct MainView: View {
    @ObservedObject var w: Workspace
    var body: some View {
        VStack(spacing: 0) {
            if !w.cinema {
                HStack(spacing: 13) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                    Text("MovieDock").font(.system(size: 20, weight: .semibold, design: .rounded))
                    Divider().frame(height: 20)
                    Button {
                        w.folder()
                    } label: {
                        Label("选择 movie 根目录", systemImage: "folder.badge.plus")
                    }
                    Text(testing ? "~/Movies/MovieDock Demo" : w.root.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(
                        w.root.path)
                    Spacer()
                    Button {
                        NASPassword.manage()
                    } label: {
                        Label("NAS 密码", systemImage: "key")
                    }.help("在本机钥匙串中保存、更改或忘记 SSH 密码")
                    Button {
                        w.openFolder("记录")
                    } label: {
                        Label("记录", systemImage: "doc.text")
                    }
                    Button {
                        w.rescan()
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise")
                    }.keyboardShortcut("r")
                }.padding(.horizontal, 20).frame(height: 60).disabled(w.busy)
                Divider()
            }
            HStack(spacing: 14) {
                if !w.cinema { Inventory(w: w).frame(minWidth: 545, maxWidth: .infinity) }
                Group {
                    if let r = w.selected { Inspector(w: w, media: w.media, r: r) } else { ArtPane(pic: nil) }
                }.frame(minWidth: 454, maxWidth: w.cinema ? .infinity : 555)
            }.padding(14).background(Color.primary.opacity(0.035)).disabled(w.busy)
            if !w.cinema {
                Divider()
                HStack(spacing: 16) {
                    if w.busy {
                        MeterView(p: w.reading)
                        Button(w.stopRequested ? "正在停止…" : "停止任务", role: .destructive) { w.stop() }
                            .controlSize(.large).disabled(w.stopRequested)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(w.message).lineLimit(2).help(w.message).textSelection(.enabled)
                            Label(nasReady ? "HGST    " + archive + "    ·    顺序写入，保留本机" : "NAS 未配置   ·   可使用本机整理", systemImage: "externaldrive")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        ForEach([Job.compare, .organize, .archive], id: \.rawValue) { job in
                            Button {
                                w.request(job)
                            } label: {
                                Label(
                                    job == .archive && w.shelf == .todo ? "整理并归档" : job.rawValue,
                                    systemImage: job == .archive
                                        ? "arrow.up.to.line" : job == .organize ? "folder" : "externaldrive")
                            }.controlSize(.large).modifier(JobStyle(primary: job == .archive)).disabled(
                                !w.checked.contains { $0.eligible(job) })
                        }
                    }
                }.padding(.horizontal, 20).frame(height: w.busy ? 94 : 76).background(.bar)
            }
        }.background(canvas).frame(minWidth: 1070, minHeight: 700)
            .sheet(item: $w.review, onDismiss: { w.sync() }) { review in ReviewSheet(vm: review) }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { items in
                guard !w.busy, let item = items.first else { return false }
                item.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL,
                        url.isFolder
                    {
                        DispatchQueue.main.async { w.rescan(url) }
                    }
                }
                return true
            }
    }
}
struct JobStyle: ViewModifier {
    let primary: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if primary { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
    }
}
struct SearchField: NSViewRepresentable {
    @Binding var value: String
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: SearchField
        weak var view: NSSearchField?
        init(_ owner: SearchField) { self.owner = owner }
        @objc func activate() {
            view?.window?.makeFirstResponder(view)
            view?.selectText(nil)
        }
        func controlTextDidChange(_ obj: Notification) { owner.value = view?.stringValue ?? "" }
        func controlTextDidEndEditing(_ obj: Notification) { owner.value = view?.stringValue ?? "" }
        @objc func changed(_ field: NSSearchField) { owner.value = field.stringValue }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = "番号、标题或演员"
        f.delegate = context.coordinator
        f.target = context.coordinator
        f.action = #selector(Coordinator.changed(_:))
        context.coordinator.view = f
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.activate),
            name: Notification.Name("MovieDockFind"), object: nil)
        return f
    }
    func updateNSView(_ nsView: NSSearchField, context: Context) {
        if nsView.stringValue != value { nsView.stringValue = value }
    }
}
