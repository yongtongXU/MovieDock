import Foundation

struct Readout {
    var label = "", stage = "", done = 0, total = 0, index = 0, count = 0, overall = 0.0, rate = 0.0,
        eta: Double? = nil, start = Date(), updated = Date()
}
final class Meter {
    let start = Date(), weights: [Double], total: Double, fast: Bool
    var i = 0, peak = 0.0, phase = "", prior = 0, rate = 0.0, completed = 0.0
    var last = Date.distantPast, since = Date(), lastIO = Date.distantPast
    let send: (Readout) -> Void
    init(_ rows: [Film], _ fast: Bool, _ send: @escaping (Readout) -> Void) {
        self.fast = fast
        weights = rows.map { fast ? 1 : Double(max(1, $0.size)) }
        total = max(1, weights.reduce(0, +))
        self.send = send
    }
    func event(_ name: String, _ stage: String, _ n: Int, _ m: Int) {
        let now = Date()
        if phase != stage || n < prior || n == 0 {
            phase = stage
            since = now
            prior = 0
            rate = 0
        }
        if n > 0 && m > 0 && now.timeIntervalSince(since) > 0.07 {
            let speed = Double(n - prior) / now.timeIntervalSince(since)
            rate = rate > 0 ? rate * 0.6 + speed * 0.4 : speed
            since = now
            prior = n
            lastIO = now
        }
        if now.timeIntervalSince(last) < 0.12 && n != 0 && n != m { return }
        last = now
        var progress = 0.0
        let frac = Double(n) / Double(max(1, m))
        if i > 0 {
            switch stage {
            case "本机抽样": peak = max(peak, frac * (fast ? 0.12 : 0.01))
            case "HGST 抽样": peak = max(peak, fast ? 0.12 + frac * 0.86 : 0.01 + frac * 0.01)
            case "本机全量校验": peak = max(peak, 0.02 + 0.07 * frac)
            case "HGST 全量校验": peak = max(peak, 0.09 + 0.90 * frac)
            case "顺序写入": peak = max(peak, 0.10 + 0.45 * frac)
            case "HGST 读回校验": peak = max(peak, 0.55 + 0.44 * frac)
            default: break
            }
            progress = (completed + weights[i - 1] * peak) / total
        }
        let elapsed = now.timeIntervalSince(start)
        let eta = elapsed > 0.5 && progress > 0.001 ? elapsed * (1 - progress) / progress : nil
        send(
            Readout(
                label: name, stage: stage, done: n, total: m, index: i, count: weights.count,
                overall: progress, rate: now.timeIntervalSince(lastIO) < 2 ? rate : 0, eta: eta, start: start,
                updated: now))
    }
    func next(_ index: Int) {
        if i > 0 { completed += weights[i - 1] }
        i = index
        peak = 0
        rate = 0
        phase = ""
    }
}
func perform(
    _ job: Job, _ items: [Film], _ root: URL, _ fast: Bool, _ version: Bool, _ token: Token,
    _ report: @escaping (Readout) -> Void, _ update: @escaping (Film) -> Void
) -> String {
    let meter = Meter(items, fast || job == .organize, report)
    var session: ArchiveSession?
    var lines = [String]()
    var states = [String: Int]()
    var used = 0
    var issue = ""
    defer { session?.close() }
    func batch() throws {
        if job != .organize {
            meter.event("", "连接飞牛并核对挂载", 0, 0)
            session = try ArchiveSession(write: job == .archive, fast: fast, token: token) {
                meter.event("", $0, $1, $2)
            }
        }
        for (index, item) in items.enumerated() {
            try token.test()
            meter.next(index + 1)
            let code = item.code
            let before = session?.hits ?? 0
            meter.event(code, job.rawValue, 0, 0)
            session?.emit = { meter.event(code, $0, $1, $2) }
            var row = item
            var fatal = false
            do {
                if job != .compare {
                    row = try row.organized(root)
                    row.status = "已整理"
                    row.reason = "本机整理完成"
                    row.existing = ""
                    update(row)
                }
                if let session {
                    fatal = true
                    row = try session.process(row, root, version)
                }
            } catch is CancellationError { throw CancellationError() } catch {
                row.status = "未完成"
                row.reason = error.localizedDescription
                if fatal { issue = row.reason }
            }
            update(row)
            if (session?.hits ?? 0) > before { used += 1 }
            let loc =
                row.existing.isEmpty ? (job == .organize ? row.file.parent.path : row.target) : row.existing
            let cols = [row.code, row.status, row.reason, loc].map {
                $0.replace(#"[\r\n]+"#, " ").replacingOccurrences(of: "|", with: "｜")
            }
            lines.append("| " + cols.joined(separator: " | ") + " |")
            states[row.status, default: 0] += 1
            if fatal && !issue.isEmpty { return }
        }
        try session?.finish()
    }
    do { if job == .compare { try batch() } else { try locked(root, batch) } } catch is CancellationError {
        issue = "任务已停止"
    } catch { issue = error.localizedDescription }
    var summary =
        ([issue] + states.keys.sorted().map { "\($0) \(states[$0] ?? 0) 部" } + [
            "缓存命中 \(used) 部", "用时 " + clock(Date().timeIntervalSince(meter.start)),
        ]).filter { !$0.isEmpty }.joined(separator: "  ·  ")
    if token.stopped && !summary.contains("已停止") { summary = "已停止  ·  " + summary }
    let hashes = session?.hashLog ?? []
    let md = [
        "# " + job.rawValue + "记录", summary, "NAS 根目录 " + archive,
        "| 番号 | 结果 | 说明 | 位置 |\n|---|---|---|---|\n" + lines.joined(separator: "\n"),
        "## SHA-256\n\n" + hashes.map { "    " + $0 }.joined(separator: "\n"),
    ]
    do {
        try writeNew(
            Data(md.joined(separator: "\n\n").utf8),
            home.file("记录").file(stampTime() + "-" + job.rawValue + ".md"))
    } catch { summary += " · 记录保存失败" }
    return summary
}
