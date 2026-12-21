import SwiftUI
import WebKit

/// Optional official-client fallback for rich HTML, inline/cloud attachments and
/// operations outside the observed native contract. Never shares the campus jar.
struct StudentMailWebView: View {
    let client: StudentMailClient
    var onVerified: (() -> Void)? = nil
    @State private var context: StudentMailWebContext?
    @State private var error: String?

    var body: some View {
        Group {
            if let context {
                StudentMailWebContainer(context: context, error: $error) { target, id in
                    try await client.finishVerification(target, id: id)
                    try Task.checkCancellation()
                    onVerified?()
                }
            } else if let error {
                ContentUnavailableView("暂时无法打开邮箱", systemImage: "envelope.badge",
                    description: Text(error))
            } else { ProgressView("正在打开邮箱...") }
        }
        .navigationTitle(onVerified == nil ? "邮箱网页版" : "网页验证")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .tabBar)
        .overlay(alignment: .bottom) {
            if context != nil, let error {
                Text(error).font(.footnote).padding().background(.regularMaterial)
            }
        }
        .onDisappear {
            if let id = context?.verificationID {
                Task { await client.cancelVerification(id) }
            }
        }
        .task {
            do {
                if onVerified == nil { context = try await client.webContext() }
                else { context = try await client.verificationEntry() }
            } catch is CancellationError {
                return
            } catch {
                self.error = StudentMailViewModel.message(for: error)
            }
        }
    }
}

struct StudentMailWebContainer: UIViewRepresentable {
    let context: StudentMailWebContext
    @Binding var error: String?

    let verify: @MainActor (URL, UUID) async throws -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(error: $error, verificationID: context.verificationID, verify: verify)
    }

    func makeUIView(context wrapper: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.limitsNavigationsToAppBoundDomains = true
        configuration.ignoresViewportScaleLimits = true
        configuration.defaultWebpagePreferences.preferredContentMode = context.verificationID == nil ? .mobile : .desktop
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = wrapper.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.accessibilityIdentifier = "mail.web"
        let initial = context
        wrapper.coordinator.loading = Task { @MainActor [weak view] in
            guard let view else { return }
            for stored in initial.cookies {
                let item = stored.cookie
                var properties: [HTTPCookiePropertyKey: Any] = [.name: item.name, .value: item.value,
                    .domain: item.domain, .path: item.path ?? "/", .secure: "TRUE"]
                if let expires = stored.expiresAt { properties[.expires] = expires }
                if let cookie = HTTPCookie(properties: properties) {
                    await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                }
            }
            guard !Task.isCancelled else { return }
            view.load(URLRequest(url: initial.url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.loading?.cancel()
        coordinator.returning?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loading: Task<Void, Never>?
        var returning: Task<Void, Never>?
        private let error: Binding<String?>
        private let verificationID: UUID?
        private let verify: @MainActor (URL, UUID) async throws -> Void

        init(error: Binding<String?>, verificationID: UUID?,
             verify: @escaping @MainActor (URL, UUID) async throws -> Void) {
            self.error = error
            self.verificationID = verificationID
            self.verify = verify
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.absoluteString == "about:blank" { return .allow }
            guard let trusted = try? StudentMailRoutes.validate(url, campus: false) else {
                if action.targetFrame?.isMainFrame == true { error.wrappedValue = "请使用浏览器打开此链接。" }
                return .cancel
            }
            // Only the official top-level callback is returned to the native client. Never read form fields or WebKit cookies.
            if let verificationID, action.targetFrame?.isMainFrame != false,
               action.sourceFrame.isMainFrame, action.request.httpMethod == "GET",
               let target = StudentMailRoutes.mailboxCallback(trusted) {
                if returning == nil {
                    returning = Task { [verify, error] in
                        do { try await verify(target, verificationID) }
                        catch is CancellationError { return }
                        catch let failure { error.wrappedValue = StudentMailViewModel.message(for: failure) }
                    }
                }
                return .cancel
            }
            if url.scheme != "https" || action.targetFrame == nil {
                if action.targetFrame?.isMainFrame != false, action.sourceFrame.isMainFrame, action.request.httpMethod == "GET" {
                    webView.load(URLRequest(url: trusted))
                }
                return .cancel
            }
            return .allow
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError failure: Error) {
            if (failure as? URLError)?.code != .cancelled { error.wrappedValue = "邮箱页面暂时无法加载，请返回后重试。" }
        }
    }
}
