import Foundation

enum SortField: String, CaseIterable {
    case code = "番号", added = "添加日期", modified = "修改日期", released = "发行日期"
    case title = "片名", studio = "片商", actor = "演员", duration = "时长", size = "文件大小"
    case filename = "文件名", status = "状态"

    var newestFirst: Bool {
        switch self {
        case .added, .modified, .released, .duration, .size: return true
        default: return false
        }
    }
    var showsDate: Bool { self == .added || self == .modified || self == .released }
    func direction(_ descending: Bool) -> String {
        if showsDate { return descending ? "最新在前" : "最早在前" }
        if self == .size { return descending ? "大到小" : "小到大" }
        if self == .duration { return descending ? "长到短" : "短到长" }
        return descending ? "降序" : "升序"
    }
}

struct ListOrder: Hashable {
    var field: SortField
    var descending: Bool
    init(_ field: SortField = .code, descending: Bool? = nil) {
        self.field = field
        self.descending = descending ?? field.newestFirst
    }
    init(_ values: Map?) {
        self.init(SortField(rawValue: values?["field"] as? String ?? "") ?? .code,
                  descending: values?["descending"] as? Bool)
    }
    var settings: Map { ["field": field.rawValue, "descending": descending] }

    // Sort a snapshot of the selected field. Missing values stay last in both directions.
    func indices(_ rows: [Film], _ shelf: Shelf) -> [Int] {
        let ids = rows.indices.filter { rows[$0].shelf == shelf }
        func ordered<T>(_ key: (Film) -> T?, _ compare: (T, T) -> ComparisonResult) -> [Int] {
            let entries = ids.map { ($0, key(rows[$0])) }
            return entries.sorted { l, r in
                switch (l.1, r.1) {
                case (nil, .some): return false
                case (.some, nil): return true
                case let (a?, b?):
                    let result = compare(a, b)
                    if result != .orderedSame {
                        return result == (descending ? .orderedDescending : .orderedAscending)
                    }
                default: break
                }
                let a = rows[l.0], b = rows[r.0]
                if a.code.isEmpty != b.code.isEmpty { return !a.code.isEmpty }
                let tie = a.code.localizedStandardCompare(b.code)
                if tie != .orderedSame { return tie == .orderedAscending }
                return a.file.path < b.file.path
            }.map { $0.0 }
        }
        func numeric<T: Comparable>(_ value: (Film) -> T?) -> [Int] {
            ordered(value) { $0 == $1 ? .orderedSame : $0 < $1 ? .orderedAscending : .orderedDescending }
        }
        func text(_ value: (Film) -> String) -> [Int] {
            ordered({ r -> String? in
                let item = value(r).trim
                return item.isEmpty || item.lowercased() == "unknown" ? nil : item
            }) { $0.localizedStandardCompare($1) }
        }
        switch field {
        case .code: return text { $0.code }
        case .title: return text { $0.title }
        case .filename: return text { $0.file.lastPathComponent }
        case .studio: return text { $0.studio }
        case .actor: return text { $0.actor }
        case .status: return text { $0.summary }
        case .added: return numeric { $0.added }
        case .modified: return numeric { $0.modified }
        case .released: return text { $0.date }
        case .size: return numeric { $0.size > 0 ? $0.size : nil }
        case .duration: return numeric { $0.info.seconds > 0 ? $0.info.seconds : nil }
        }
    }
}

extension Film {
    var modified: Date? {
        guard stamp.count > 3 else { return nil }
        return Date(timeIntervalSince1970: Double(stamp[3]) / 1e9)
    }
    mutating func readAddedDate() {
        // A packaged movie may have been moved as a directory with its video untouched.
        let url = shelf == .done && file.parent.lastPathComponent.nfc == file.stem ? file.parent : file
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        if let date = values?.addedToDirectoryDate, date.timeIntervalSince1970 > 0 {
            added = date
            addedSource = "添加日期"
        } else if let date = values?.creationDate, date.timeIntervalSince1970 > 0 {
            added = date
            addedSource = "创建日期"
        } else {
            added = modified
            addedSource = "修改日期"
        }
    }
    func dateText(_ field: SortField) -> String {
        if field == .released { return date.isEmpty ? "暂无发行日期" : date }
        guard let value = field == .added ? added : modified else { return "日期未知" }
        return Self.dateDisplay.string(from: value)
    }
    private static let dateDisplay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
