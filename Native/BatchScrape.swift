import Foundation

extension Film {
    mutating func markScraped(_ site: String, root: URL) {
        dirty = true
        source = site
        status = ""
        reason = ""
        existing = ""
        assess(root)
    }
}

// The review sheet holds one proposal per film. Applying it only changes the workspace preview.
struct BatchProposal {
    let preview: Film
    let candidate: Hit
    let cover: Hit?
    let fields: [String]

    static func make(_ film: Film, hits: [Hit], query: Search, root: URL) throws -> BatchProposal? {
        guard film.shelf == .todo, film.canEdit, matchesSearchCode(query.key, canonical(film.code)),
              query.group == film.group else { throw Failure("请逐部核对") }
        let exact = hits.filter { matchesSearchCode($0.code, query.key) && query.providers.contains($0.site) }
        try check(!exact.isEmpty, "番号不匹配")
        let brands = Set(([film.studio, query.studio] + exact.map(\.studio)).filter { !$0.isEmpty })
        try check(brands.count <= 1, "片商冲突")
        guard let studio = brands.first, studios[studio] != nil, region(query.key, studio) == film.group else {
            throw Failure("请确认片商")
        }

        let missingActor = film.actor.trim.isEmpty || film.actor.trim.lowercased() == "unknown"
        // Use one metadata source. The configured provider order breaks ties, independent of network timing.
        let ordered = exact.sorted {
            (query.providers.firstIndex(of: $0.site) ?? Int.max) < (query.providers.firstIndex(of: $1.site) ?? Int.max)
        }
        func hasActor(_ hit: Hit) -> Bool {
            !hit.actor.trim.isEmpty && hit.actor.trim.lowercased() != "unknown"
        }
        func score(_ hit: Hit) -> Int {
            var value = 0
            if missingActor && hasActor(hit) { value += 2 }
            if film.date.trim.isEmpty && !hit.date.isEmpty { value += 1 }
            return value
        }
        let metadata = ordered.filter { !$0.title.trim.isEmpty }.max { score($0) < score($1) }
        func pixels(_ h: Hit) -> Int { (h.art?.width ?? 0) * (h.art?.height ?? 0) }
        let cover = film.picture == nil
            ? ordered.filter { $0.art != nil }.max { pixels($0) < pixels($1) } : nil
        var next = film
        var fields = [String]()
        if film.studio.isEmpty { next.studio = studio; fields.append("片商") }
        if let h = metadata {
            if film.title.trim.isEmpty { next.title = h.title; fields.append("片名") }
            if missingActor && hasActor(h) {
                next.actor = h.actor
                fields.append("演员")
            }
            if film.date.trim.isEmpty && !h.date.isEmpty { next.date = h.date; fields.append("发行日期") }
            if !fields.isEmpty && film.website.isEmpty { next.website = h.link }
        }
        let source = fields.isEmpty ? cover : metadata ?? cover
        if let art = cover?.art {
            next.picture = art
            next.manualArt = false
            fields.append("配图")
        }
        guard let source, !fields.isEmpty else { return nil }
        next.markScraped(source.site, root: root)
        if !next.problem.isEmpty && !["待补片名", "待补原图"].contains(next.problem) {
            throw Failure(next.problem)
        }
        return BatchProposal(preview: next, candidate: source, cover: cover, fields: fields)
    }
}

struct BatchRow: Identifiable {
    let film: Film
    var id: UUID { film.id }
    var query: Search?
    var finished = false
    var retryable = false
    var status = "待刮削"
    var proposal: BatchProposal?
    var needsReview: Bool {
        if proposal != nil { return false }
        if query == nil { return !applied || film.attention }
        return finished || (film.source == "手动核对" && film.attention)
    }
    let applied: Bool

    init(_ film: Film, site: String, applied: Bool) {
        self.film = film
        self.applied = applied
        if applied {
            status = film.attention ? (film.problem.nonEmpty ?? film.summary) : "已应用"
            return
        }
        guard film.shelf == .todo, film.canEdit else {
            status = film.ready ? "已成套，需单独换图" : film.fault.nonEmpty ?? "无法编辑"
            return
        }
        guard film.group != "未识别" else { status = "请核对番号与片商"; return }
        do {
            query = try Search(film.code, film.group, film.studio, false, site)
            if film.source == "手动核对" && film.attention { status = film.problem.nonEmpty ?? film.summary }
        } catch { status = error.localizedDescription }
    }

    mutating func finish(_ request: Search, hits: [Hit], pending: Bool, failed: Bool = false, root: URL) {
        guard let query, matchesSearchCode(request.key, query.key), request.group == query.group,
              request.providers == query.providers else { return }
        finished = true
        proposal = nil
        retryable = hits.isEmpty && !pending
        guard !hits.isEmpty else {
            status = pending ? "等待验证" : failed ? "查询失败，可重试" : "未匹配"
            return
        }
        do {
            proposal = try BatchProposal.make(film, hits: hits, query: query, root: root)
            status = proposal?.fields.joined(separator: "、") ?? "没有可补内容"
        } catch { status = error.localizedDescription }
    }
}

extension Review {
    func showBatch() {
        if backToBatch { site = store.site }
        backToBatch = true
        rebuildBatch()
        batchMode = true
    }

    func rebuildBatch() {
        let films = Dictionary(uniqueKeysWithValues: store.rows.map { ($0.id, $0) })
        let pending = Set(pendingMissAV.map { $0.0 })
        batchRows = ids.compactMap { id in
            guard let film = films[id] else { return nil }
            var item = BatchRow(film, site: site, applied: done.contains(id))
            if manuallyChecked.contains(id) && !film.attention { item.status = "已核对" }
            if let request = finishedQueries[id] {
                item.finish(request, hits: results[id] ?? [], pending: pending.contains(id),
                            failed: failedQueries.contains(id), root: store.root)
            }
            return item
        }
    }

    func inspect(_ item: BatchRow) {
        guard !busy, !clearing, let i = ids.firstIndex(of: item.id) else { return }
        load(i)
        if let proposal = item.proposal {
            select(proposal.candidate)
            studio = proposal.preview.studio
            cover = proposal.cover?.id
        }
        batchMode = false
    }

    func searchBatch(retry: Bool = false, using lookup: @escaping Lookup = Review.lookup) {
        guard !busy, !clearing else { return }
        let jobs = batchRows.compactMap { item -> Request? in
            guard let query = item.query, !done.contains(item.id),
                  retry ? item.retryable : !item.finished else { return nil }
            return (item.id, query)
        }
        guard !jobs.isEmpty else { return }
        runQueries(jobs, using: lookup)
    }

    func applyBatch() {
        guard batchMode, !busy, !clearing, !store.busy else { return }
        var updates = [UUID: Film]()
        let checked = Set(store.checked.map(\.id))
        let current = Dictionary(uniqueKeysWithValues: store.rows.map { ($0.id, $0) })
        for item in batchRows where checked.contains(item.id) && !excluded.contains(item.id) && !done.contains(item.id) {
            guard let proposal = item.proposal, let film = current[item.id], film.shelf == .todo,
                  film.canEdit, film.code == item.film.code, film.studio == item.film.studio,
                  film.title == item.film.title, film.actor == item.film.actor, film.date == item.film.date,
                  film.website == item.film.website, film.picture == item.film.picture else { continue }
            updates[item.id] = proposal.preview
        }
        guard !updates.isEmpty else { rebuildBatch(); return }
        store.rows = store.rows.map { updates[$0.id] ?? $0 }
        done.formUnion(updates.keys)
        pendingMissAV.removeAll { updates[$0.0] != nil }
        store.sync()
        progress = "已将 \(updates.count) 部应用到预览，尚未整理"
        store.message = progress
        rebuildBatch()
        if done.count == ids.count && !batchRows.contains(where: \.needsReview) { store.review = nil }
    }
}
