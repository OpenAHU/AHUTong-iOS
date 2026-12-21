import SwiftUI
import WebKit
import ImageIO

struct ReportEvent: Decodable, Sendable {
    enum Kind: String, Decodable { case ready, started, refresh, error, shareImage, openSource }
    enum Source: String, Decodable { case card, attendance, exam, timetable, persona, login }
    let type: Kind
    let code: String?
    let sourceId: Source?
    let base64: String?

    static func decode(_ string: String) -> Self? {
        guard string.utf8.count <= 12 * 1024 * 1024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(string.utf8))
    }

    static func image(_ encoded: String) async -> Data? {
        guard let data = Data(base64Encoded: encoded), data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let image = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(image) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_000_000 else { return nil }
        return data
    }
}

struct AnnualReportWebView: UIViewRepresentable {
    let page: AnnualReportResources.Page
    let progress: ReportProgress
    let encoded: String?
    let generation: Int
    let active: Bool
    let onEvent: (ReportEvent) -> Void
    let onFailure: () -> Void
    var isPostgraduate = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static let script = """
    window.AHU_NATIVE = { postEvent: function(json) {
        if (typeof json === 'string') window.webkit.messageHandlers.annualReport.postMessage(json);
    }};
    """

    // The report draws its own header. Leave room for the cutout and the native close button.
    private var headerScript: String {
        // v15 always adds a binding button for missing exams, including unsupported accounts.
        let examRule = isPostgraduate ? #".cov__row:has([data-source="exam"]) { display: none; }"# : ""
        return """
        {
            const style = document.createElement('style');
            style.textContent = `
                \(examRule)
                :root { --safe-t: max(44px, calc(env(safe-area-inset-top, 0px) + 14px)); }
                .chrome__row { padding-inline-start: 40px; }
                #chromeTitle { max-width: calc(50vw - 82px); overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
            `;
            document.head.appendChild(style);
        }
        """
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.limitsNavigationsToAppBoundDomains = true
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addUserScript(WKUserScript(source: headerScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.add(context.coordinator, name: "annualReport")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.accessibilityIdentifier = "annual.web"
        web.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.start(web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let previous = context.coordinator.parent
        context.coordinator.parent = self
        if previous.active != active { web.setAllMediaPlaybackSuspended(!active, completionHandler: nil) }
        context.coordinator.update()
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        web.navigationDelegate = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "annualReport")
        web.stopLoading()
        web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: AnnualReportWebView
        private weak var web: WKWebView?
        private var loading: Task<Void, Never>?
        private var timeout: Task<Void, Never>?
        private var heartbeat: Task<Void, Never>?
        private var ready = false
        private var rendered: Int?
        private var lastProgress: ReportProgress?

        init(_ parent: AnnualReportWebView) { self.parent = parent }

        func start(_ web: WKWebView) {
            self.web = web
            loading = Task { [weak self, weak web] in
                do {
                    // Even a signed page must not send report data off-device.
                    let rules = #"""
                    [
                        {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
                        {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
                        {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}
                    ]
                    """#
                    let list = try await WKContentRuleListStore.default().compileContentRuleList(
                        forIdentifier: "annual-local-only", encodedContentRuleList: rules)
                    guard !Task.isCancelled, let self, let web else { return }
                    guard let list else { self.fail(); return }
                    web.configuration.userContentController.add(list)
                    if !parent.active { web.setAllMediaPlaybackSuspended(true, completionHandler: nil) }
                    web.loadFileURL(parent.page.entry, allowingReadAccessTo: parent.page.directory)
                    armTimeout(seconds: 15)
                } catch { self?.fail() }
            }
        }

        func stop() {
            web = nil
            loading?.cancel()
            timeout?.cancel()
            heartbeat?.cancel()
        }

        func fail() {
            guard web != nil else { return }
            stop()
            parent.onFailure()
        }

        private func armTimeout(seconds: Int) {
            timeout?.cancel()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, self?.ready == false else { return }
                self?.fail()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
            if !ready { armTimeout(seconds: 5) }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }

        private func local(_ url: URL?) -> Bool {
            guard let url, url.isFileURL else { return false }
            return url.standardizedFileURL.path == parent.page.entry.standardizedFileURL.path
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.targetFrame?.isMainFrame == true && local(action.request.url) ? .allow : .cancel
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let web, message.webView === web, message.frameInfo.isMainFrame, local(message.frameInfo.request.url),
                  let text = message.body as? String, let event = ReportEvent.decode(text) else { return }
            switch event.type {
            case .ready:
                guard !ready else { return }
                timeout?.cancel()
                ready = true
                update()
                heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(4))
                        guard !Task.isCancelled, let self else { return }
                        if self.parent.encoded == nil { self.update(force: true) }
                    }
                }
            case .error:
                if event.code != "payloadTimeout" || rendered == parent.generation { fail() }
            case .started: break
            default: if ready { parent.onEvent(event) }
            }
        }

        func update(force: Bool = false) {
            guard ready, let web, parent.active else { return }
            if parent.encoded != nil {
                guard rendered != parent.generation else { return }
            } else if !force && lastProgress == parent.progress { return }
            guard let data = try? JSONEncoder().encode(parent.progress),
                  let value = try? JSONSerialization.jsonObject(with: data) else { fail(); return }
            lastProgress = parent.progress
            var script = "window.AHU_REPORT.setProgress?.(progress)"
            var arguments: [String: Any] = ["progress": value]
            if let encoded = parent.encoded {
                // H5 marks every non-failed row complete on render. Deliver the final source states first.
                rendered = parent.generation
                script += "; window.AHU_REPORT.render(payload)"
                arguments["payload"] = encoded
            }
            web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
                if case .failure = result { self?.fail() }
            }
        }
    }
}
