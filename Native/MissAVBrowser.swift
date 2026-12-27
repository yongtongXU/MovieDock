import SwiftUI
import WebKit
import UniformTypeIdentifiers

@MainActor final class MissAVBrowser: NSObject, ObservableObject, Identifiable, WKNavigationDelegate {
    let browser: WKWebView
    let query: Search?
    let resume: (() -> Void)?
    let token = Token()
    let accept: (Hit) -> Void
    @Published var message = "验证后可关闭窗口并搜索。也可进入影片详情页，点「读取当前页」。"
    @Published var reading = false

    init(_ query: Search?, resume: (() -> Void)? = nil, accept: @escaping (Hit) -> Void) {
        self.query = query
        self.accept = accept
        self.resume = resume
        browser = WKWebView(frame: .zero, configuration: MissAVSession.configuration())
        super.init()
        browser.navigationDelegate = self
        if resume != nil { message = "完成登录或验证后点「继续搜索」，仅重试本批未完成的 MissAV 查询。" }
        else if query == nil { message = "登录或验证后关闭此窗口，即可返回搜索。" }
    }
    func load(_ string: String) {
        guard !testing, MissAV.page(string), let url = URL(string: string) else { return }
        browser.load(URLRequest(url: url))
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, !action.shouldPerformDownload else { decisionHandler(.cancel); return }
        if let frame = action.targetFrame, !frame.isMainFrame {
            let check = url.scheme == "https" && url.host == "challenges.cloudflare.com"
            decisionHandler(check || MissAV.page(url.absoluteString) ? .allow : .cancel)
            return
        }
        guard MissAV.page(url.absoluteString) else { decisionHandler(.cancel); return }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { load(url.absoluteString) }
        } else { decisionHandler(.allow) }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { message = "加载失败，可重试或导入 Safari 网页归档。" }
    }
    func stop() {
        token.cancel()
        browser.navigationDelegate = nil
        browser.stopLoading()
        browser.pauseAllMediaPlayback()
    }
    func read() {
        guard !reading else { return }
        reading = true
        message = "正在核对当前页…"
        browser.evaluateJavaScript(MissAVSession.snapshot, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, !self.token.stopped else { return }
            guard case let .success(value) = result, let parts = value as? [String], parts.count == 2,
                  MissAV.page(parts[0]) else {
                self.reading = false
                self.message = "无法读取，请等待网页加载完成或导入网页归档。"
                return
            }
            self.process { (parts[0], parts[1], [:]) }
        }
    }
    func importPage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html] + [UTType(filenameExtension: "webarchive")].compactMap { $0 }
        panel.prompt = "读取网页资料"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reading = true
        message = "正在核对保存的网页…"
        process { try MissAV.savedPage(url.bytes(32 * MiB), archive: url.ext == "webarchive") }
    }

    private func process(_ source: @escaping () throws -> (String, String, [String: Data])) {
        guard let q = query else { reading = false; return }
        let t = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> Hit in
                let (url, html, images) = try source()
                try t.test()
                guard var hit = try q.missDetail(html, url: url) else {
                    throw Failure("请打开与查询匹配的影片详情页，核对番号或片名。")
                }
                // Prefer artwork saved with the page, then use the same image checks as automatic lookup.
                for link in hit.images {
                    if let bytes = images[link], let art = try? Picture.temporary(bytes, remote: true) {
                        hit.art = art
                        break
                    }
                }
                guard let ready = try q.withPictures([hit], t).first else { throw Failure("未找到有效资料") }
                return ready
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !t.stopped else { return }
                self.reading = false
                switch result {
                case .success(let hit): self.accept(hit)
                case .failure(let e):
                    self.message = e.localizedDescription == MissAV.blocked
                        ? "请先在网页完成站点验证，再进入影片详情页。" : e.localizedDescription
                }
            }
        }
    }
}

extension MissAV {
    // Parse saved HTML as inert data. No scripts, cookies or external file references are loaded.
    static func savedPage(_ bytes: Data, archive: Bool) throws -> (String, String, [String: Data]) {
        var attached = [String: Data]()
        var doc = "", origin = ""
        if archive {
            guard let archive = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? Map,
                  let main = archive["WebMainResource"] as? Map,
                  let payload = main["WebResourceData"] as? Data,
                  let url = main["WebResourceURL"] as? String, page(url) else {
                throw Failure("请选择 MissAV 详情页的 Safari 网页归档。")
            }
            doc = payload.string
            origin = url
            for item in archive["WebSubresources"] as? [Map] ?? [] {
                if let link = item["WebResourceURL"] as? String, allowed(link, true),
                   let image = item["WebResourceData"] as? Data, image.count <= 12 * MiB {
                    attached[link] = image
                }
            }
        } else {
            doc = bytes.string
            origin = doc.meta("og:url")
            if origin.isEmpty {
                origin = doc.matches(#"(?i)<link\b[^>]*>"#).first(where: {
                    $0[0].attr("rel").lowercased() == "canonical"
                })?.first?.attr("href") ?? ""
            }
        }
        try check(page(origin) && doc.utf8.count <= 6 * MiB, "不是可核对来源的 MissAV 网页，或网页过大。")
        return (origin, doc, attached)
    }
}

private struct MissAVPage: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct MissAVSheet: View {
    @ObservedObject var session: MissAVBrowser
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MissAV").font(.headline)
                Text(session.query?.query ?? "").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("返回") { session.browser.goBack() }
                Button("首页") { session.load(MissAV.base) }
                if let q = session.query {
                    Button("搜索页") { session.load(q.missSearch) }
                    if !q.key.isEmpty { Button("番号详情") { session.load(q.missDirect) } }
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label("此窗口和批量搜索共用本机登录状态。有效期由网站决定，可在刮削窗口清除。", systemImage: "lock.shield")
                .font(.callout).foregroundStyle(.secondary)
            MissAVPage(view: session.browser)
            HStack {
                if session.reading { ProgressView().controlSize(.small) }
                Text(session.message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if let resume = session.resume {
                    Button("继续搜索") { resume() }.buttonStyle(.borderedProminent)
                } else if session.query != nil {
                    Button("导入已保存网页…") { session.importPage() }.disabled(session.reading)
                    Button("读取当前页") { session.read() }.buttonStyle(.borderedProminent).disabled(session.reading)
                }
            }
        }.frame(minWidth: 850, minHeight: 510).padding(16)
        .onAppear { if session.browser.url == nil { session.load(session.query?.missSearch ?? MissAV.base) } }
        .onDisappear { session.stop() }
    }
}
