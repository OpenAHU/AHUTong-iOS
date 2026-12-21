import Foundation
import WebKit

/// Public list rendering is isolated from all login, card and mail website data.
@MainActor
final class NoticeListRenderer: NSObject, WKNavigationDelegate {
    private let channel: NoticeChannel

    init(channel: NoticeChannel) { self.channel = channel }

    func load() async throws -> [CampusNotice] {
        try Task.checkCancellation()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.limitsNavigationsToAppBoundDomains = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 760), configuration: configuration)
        web.navigationDelegate = self
        defer {
            web.stopLoading()
            web.navigationDelegate = nil
        }
        web.load(URLRequest(url: channel.page, timeoutInterval: 12))
        let selector = channel == .graduate ? "ul.wp_article_list" : "ul.news_list.list2"
        let script = """
        (() => {
          const html = Array.from(document.querySelectorAll('\(selector)'), el => el.outerHTML).join('');
          return html.length <= 2000000 ? html : '';
        })()
        """
        for _ in 0..<48 {
            try await Task.sleep(for: .milliseconds(250))
            guard !web.isLoading, let url = web.url, channel.isList(url) else { continue }
            let html: String? = await withCheckedContinuation { continuation in
                web.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                    continuation.resume(returning: (try? result.get()) as? String)
                }
            }
            if let html, !html.isEmpty, let notices = try? CampusNoticeSource.parse(Data(html.utf8), channel: channel) {
                try Task.checkCancellation()
                return notices
            }
        }
        throw CampusWebError.invalidResponse
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, action.request.httpMethod == "GET",
              let url = action.request.url, channel.isList(url) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}
