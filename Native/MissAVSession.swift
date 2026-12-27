import WebKit

// WebKit owns this site's data. Neither curl nor the NAS ever receives session cookies.
@MainActor enum MissAVSession {
    static let store: WKWebsiteDataStore = testing ? .nonPersistent()
        : WKWebsiteDataStore(forIdentifier: UUID(uuidString: "A7461850-EE51-4896-9637-5EBFA934FF2A")!)

    static func configuration() -> WKWebViewConfiguration {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = store
        settings.mediaTypesRequiringUserActionForPlayback = .all
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        return settings
    }
    static func clear() async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
    // Keep script and form contents out of the parser. Preserve markers before stripping scripts.
    static let snapshot = #"""
    (() => {
        const root = document.documentElement.cloneNode(true);
        if (root.querySelector('script[src*="/cdn-cgi/challenge-platform/"][src*="orchestrate"],#challenge-running,#challenge-form')
            || Array.from(root.querySelectorAll('script')).some(e => /_cf_chl_opt\s*=/.test(e.textContent))) {
            return [location.href, '<title>Just a moment</title>'];
        }
        root.querySelectorAll('script:not([type="application/ld+json"]),style,iframe,form,input,source,svg,noscript').forEach(e => e.remove());
        return [location.href, root.outerHTML.slice(0, 2100000)];
    })()
    """#
    // Background navigation requests HTML only. Interactive login keeps regular WebKit settings.
    static let rules = Task { @MainActor in
        let json = #"[{"trigger":{"url-filter":".*","resource-type":["image","style-sheet","script","font","media","raw","svg-document","popup"]},"action":{"type":"block"}}]"#
        return try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "MovieDock-MissAV-pages-v1", encodedContentRuleList: json)
    }
}

// The existing provider API is synchronous on an OperationQueue worker. Only that worker
// waits. Cancellation or timeout tears down WebKit on the main actor.
private final class PageResponse: @unchecked Sendable {
    let ready = DispatchSemaphore(value: 0)
    var result: Result<Data, Error>?
}
extension MissAV {
    static func loadPage(_ link: String, _ token: Token, fixture: String? = nil) throws -> Data {
        try token.test()
        try check(!Thread.isMainThread && page(link), "无效的 MissAV 网页请求")
        try check(testing == (fixture != nil), "测试网页与网站会话须分开")
        let reply = PageResponse()
        let task = Task { @MainActor in
            defer { reply.ready.signal() }
            do {
                let rules = try await MissAVSession.rules.value
                try Task.checkCancellation()
                let reader = MissAVReader()
                try reader.start(link, rules, fixture)
                defer { reader.stop() }
                while reader.result == nil { try await Task.sleep(nanoseconds: 60_000_000) }
                reply.result = reader.result
            } catch { reply.result = .failure(error) }
        }
        defer { task.cancel() }
        let deadline = DispatchTime.now() + 20
        while reply.ready.wait(timeout: .now() + 0.15) != .success {
            try token.test()
            try check(DispatchTime.now() < deadline, "MissAV 网页读取超时")
        }
        try token.test()
        guard let result = reply.result else { throw Failure("没有网页响应") }
        return try result.get()
    }

    static func pageError(_ status: Int, _ url: URL, challenge: Bool) -> Failure? {
        if !page(url.absoluteString) { return Failure("MissAV 跳转到了其他网站") }
        if challenge || [401,403].contains(status)
            || url.path.has(#"(?i)/(?:login|sign-in|signin|verify|challenge)(/|$)"#) { return Failure(blocked) }
        if status == 429 { return Failure(limited) }
        if status == 404 { return Failure("未收录") }
        if status >= 400 { return Failure("HTTP \(status)") }
        return nil
    }
    static let limited = "请求过于频繁，本批暂停，请稍后再试"
}

@MainActor private final class MissAVReader: NSObject, WKNavigationDelegate {
    private var view: WKWebView?
    private(set) var result: Result<Data, Error>?
    func start(_ link: String, _ rules: WKContentRuleList?, _ fixture: String?) throws {
        guard let url = URL(string: link), let rules else { throw Failure("无法配置网页读取") }
        let config = MissAVSession.configuration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.userContentController.add(rules)
        let web = WKWebView(frame: .zero, configuration: config)
        view = web
        web.navigationDelegate = self
        if let fixture { web.loadHTMLString(fixture, baseURL: url) }
        else { web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)) }
    }
    func stop() {
        view?.navigationDelegate = nil
        view?.stopLoading()
        view = nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, !action.shouldPerformDownload,
              let url = action.request.url, MissAV.page(url.absoluteString) else {
            if action.targetFrame?.isMainFrame == true { result = .failure(Failure("已阻止站外跳转")) }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = response.response as? HTTPURLResponse
        guard response.isForMainFrame, let url = response.response.url else { decisionHandler(.cancel); return }
        if let error = MissAV.pageError(http?.statusCode ?? 200, url,
                                        challenge: http?.value(forHTTPHeaderField: "cf-mitigated") == "challenge") {
            result = .failure(error)
        } else if response.response.expectedContentLength > 4 * MiB || response.response.mimeType != "text/html" {
            result = .failure(Failure("非 HTML 网页或网页过大"))
        }
        decisionHandler(result == nil ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(MissAVSession.snapshot, in: nil, in: .defaultClient) { [weak self] response in
            guard let self, self.result == nil else { return }
            guard case let .success(value) = response, let parts = value as? [String],
                  parts.count == 2, MissAV.page(parts[0]) else {
                self.result = .failure(Failure("无法读取 MissAV 网页"))
                return
            }
            self.result = .success(Data(parts[1].utf8))
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if result == nil { result = .failure(Failure("MissAV 网页加载失败")) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if result == nil { result = .failure(Failure("MissAV 网页读取中断")) }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        result = .failure(Failure("MissAV 网页进程已退出"))
    }
}
