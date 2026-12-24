import SwiftUI

// Use the property wrapper with Command Line Tools builds that lack the SwiftUI macro plugin.
private typealias LocalState<Value> = SwiftUI.State<Value>

extension Film {
    // Filter-only labels. Do not change the source text used for NFOs or filenames.
    static let missingActor = "未识别演员"
    private static let separators = CharacterSet(charactersIn: "、,，;；/／|｜\n\r")
    private static let placeholders: Set<String> = [
        "unknown", "未知", "不详", "未知演员", "演员未知", "未识别", "未识别演员", "待确认", "-", "暂无"
    ]
    var castNames: [String] {
        let names = actor.components(separatedBy: Self.separators).map { $0.trim }
            .filter { !$0.isEmpty && !Self.placeholders.contains($0.lowercased()) }
        return names.isEmpty ? [Self.missingActor] : names
    }
}

struct ActorIndex {
    private(set) var count = 0
    private var matches = [String: Set<UUID>]()
    let names: [String]

    init(_ rows: [Film], shelf: Shelf, group: String, studio: Set<String>) {
        var labels = [String: String]()
        for row in rows where row.shelf == shelf {
            guard group == "全部片库" || row.group == group,
                  studio.isEmpty || studio.contains(row.studioLabel) else { continue }
            count += 1
            for name in row.castNames {
                let key = name.lowercased()
                if labels[key] == nil { labels[key] = name }
                matches[key, default: []].insert(row.id)
            }
        }
        names = labels.values.sorted {
            if $0 == Film.missingActor || $1 == Film.missingActor {
                return $0 == Film.missingActor && $1 != Film.missingActor
            }
            return $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    func ids(_ name: String) -> Set<UUID> { matches[name.lowercased()] ?? [] }
    func search(_ query: String) -> [String] {
        let term = query.trim
        return term.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(term) }
    }
}

enum FilterKind: String {
    case studio = "片商", actor = "演员"
    var symbol: String { self == .actor ? "person.2" : "line.3.horizontal.decrease.circle" }
    func selection(_ w: Workspace) -> Set<String> {
        self == .actor ? w.actorFilter : w.studioFilter
    }
    func apply(_ names: Set<String>, to w: Workspace) {
        if self == .actor { w.chooseActors(names) } else { w.chooseStudios(names) }
    }
    func title(_ names: Set<String>) -> String {
        if names.count == 1, let name = names.first { return name }
        return names.isEmpty ? "全部" + rawValue : "\(rawValue) · \(names.count)"
    }
    func options(_ w: Workspace, search: String, selectedOnly: Bool) -> [String] {
        let selected = selection(w)
        let names: [String]
        if self == .studio {
            names = Set(w.studioCounts.keys).union(selected).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
        } else {
            let index = w.actorIndex
            // Keep the original spelling after switching studios; names are matched case-insensitively.
            let picked = Dictionary(selected.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            names = selected.filter { index.ids($0).isEmpty }.sorted() +
                index.names.map { picked[$0.lowercased()] ?? $0 }
        }
        let term = search.trim
        return names.filter {
            (!selectedOnly || selected.contains($0)) && (term.isEmpty || $0.localizedCaseInsensitiveContains(term))
        }
    }
    func count(_ w: Workspace, _ name: String) -> Int {
        self == .studio ? (w.studioCounts[name] ?? 0) : w.actorIndex.ids(name).count
    }
}

struct MultiFilter: View {
    @ObservedObject var w: Workspace
    let kind: FilterKind
    @LocalState private var open = false

    var body: some View {
        let selected = kind.selection(w)
        let label = kind.title(selected)
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.symbol)
                Text(label).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }.foregroundStyle(selected.isEmpty ? Color.primary : accent)
        }
        .frame(minWidth: 100, maxWidth: 148)
        .help(selected.isEmpty ? "按" + kind.rawValue + "筛选，可多选" :
            "已选" + kind.rawValue + " · " + selected.sorted().prefix(12).joined(separator: "、") + (selected.count > 12 ? "…" : ""))
        .accessibilityLabel("按" + kind.rawValue + "筛选").accessibilityValue(label)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            FilterChoices(w: w, kind: kind) { open = false }
        }
    }
}

struct FilterChoices: View {
    @ObservedObject var w: Workspace
    let kind: FilterKind
    let close: () -> Void
    @LocalState private var search = ""
    @LocalState private var selectedOnly = false
    @FocusState private var searching: Bool

    private func option(_ name: String, _ checked: Bool) -> some View {
        let value = Binding<Bool>(get: { kind.selection(w).contains(name) }, set: { on in
            var names = kind.selection(w)
            if on { names.insert(name) } else { names.remove(name) }
            if names.isEmpty { selectedOnly = false }
            kind.apply(names, to: w)
        })
        return Toggle(isOn: value) {
            HStack(spacing: 8) {
                Text(name).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(kind.count(w, name)) 部").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.toggleStyle(.checkbox).padding(.horizontal, 8).frame(height: 30)
            .background(checked ? accent.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .help(name)
    }

    var body: some View {
        let selected = kind.selection(w)
        let names = kind.options(w, search: search, selectedOnly: selectedOnly)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(kind.rawValue + "筛选").font(.headline)
                Text("已选 \(selected.count) 项").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Toggle("仅看已选", isOn: $selectedOnly).toggleStyle(.checkbox)
                    .disabled(selected.isEmpty)
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索" + kind.rawValue, text: $search).textFieldStyle(.plain).focused($searching)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("清除搜索词")
                }
            }.padding(7).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(names, id: \.self) { name in option(name, selected.contains(name)) }
                }
            }.frame(height: 252).id(search).id(selectedOnly)
                .overlay {
                    if names.isEmpty { Text("没有匹配的" + kind.rawValue).foregroundStyle(.secondary) }
                }
            Divider()
            HStack {
                Button(search.trim.isEmpty ? "全选" : "全选搜索结果") {
                    kind.apply(selected.union(names), to: w)
                }.disabled(selectedOnly || names.allSatisfy { selected.contains($0) })
                Button("清空") {
                    selectedOnly = false
                    search = ""
                    kind.apply([], to: w)
                }.disabled(selected.isEmpty)
                    .help("恢复显示全部" + kind.rawValue)
                Spacer()
                Button("完成", action: close).keyboardShortcut(.defaultAction)
            }
        }.padding(14).frame(width: 328).onAppear { searching = true }
    }
}
