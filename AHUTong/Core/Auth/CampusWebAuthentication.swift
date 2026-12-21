import Foundation
import SwiftUI
import UIKit
import WebKit

enum CampusWebNavigationPolicy {
    static let academicEntryURL = URL(string: "https://jw.ahu.edu.cn/student/sso/login")!

    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "one.ahu.edu.cn" || host == "jw.ahu.edu.cn" || host == GraduatePortal.host
    }

    static func isSuccess(_ url: URL?) -> Bool {
        guard let url, isAllowed(url) else { return false }
        return url.host?.lowercased() == "jw.ahu.edu.cn"
            && (url.path == "/student/home" || url.path.hasPrefix("/student/home/"))
    }
}

enum CampusWebDialogPolicy {
    static func message(
        _ value: String,
        scheme: String,
        host: String,
        isMainFrame: Bool
    ) -> String? {
        guard isMainFrame,
              let url = URL(string: "\(scheme)://\(host)/"),
              CampusWebNavigationPolicy.isAllowed(url) else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(240))
    }
}

enum CampusCredentialCapturePolicy {
    static func isTrusted(scheme: String, host: String, path: String, isMainFrame: Bool) -> Bool {
        isMainFrame
            && scheme.lowercased() == "https"
            && host.lowercased() == "one.ahu.edu.cn"
            && (path == "/cas/login" || path.hasPrefix("/cas/login/"))
    }
}

@MainActor
final class SubmittedCredentialsCollector {
    private(set) var credentials: LoginCredentials?
    private var waiter: CheckedContinuation<LoginCredentials?, Never>?
    private var timeoutTask: Task<Void, Never>?

    func capture(_ value: LoginCredentials) {
        credentials = value
        resumeWaiter(with: value)
    }

    func wait(timeout: Duration = .seconds(2)) async -> LoginCredentials? {
        if let credentials { return credentials }
        return await withCheckedContinuation { continuation in
            waiter = continuation
            timeoutTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                self?.resumeWaiter(with: nil)
            }
        }
    }

    func cancel() {
        resumeWaiter(with: nil)
    }

    private func resumeWaiter(with value: LoginCredentials?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        waiter?.resume(returning: value)
        waiter = nil
    }
}

enum CampusWebCookiePolicy {
    static func cookies(from values: [HTTPCookie]) -> [CampusCookie] {
        values.compactMap { value in
            let domain = value.domain
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            guard ["one.ahu.edu.cn", "jw.ahu.edu.cn", GraduatePortal.host, "ahu.edu.cn"].contains(domain)
                else { return nil }
            return CampusCookie(
                name: value.name,
                value: value.value,
                domain: value.domain,
                path: value.path,
                // The school currently emits some session cookies without a
                // Secure attribute even though the login origin is HTTPS.
                // Promote every accepted cookie so native clients never send
                // captured credentials over plaintext transport.
                secure: true,
                httpOnly: value.properties?[HTTPCookiePropertyKey(rawValue: "HttpOnly")] != nil
            )
        }
    }
}

@MainActor
final class CampusWebLoginEngine: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate,
    WKScriptMessageHandler {
    enum Mode {
        case visibleAcademic
        case visibleGraduate
    }

    static let navigationTimeout: TimeInterval = 30

    @Published private(set) var usesGraduatePortal: Bool
    @Published private(set) var errorMessage: String?
    @Published private(set) var progress = 0.0
    @Published private(set) var schoolAlertMessage: String?
    let webView: WKWebView

    private static let captureHandler = "campusCredentialCapture"
    private let mode: Mode
    private var continuation: CheckedContinuation<CampusWebAuthenticationResult, Error>?
    private var schoolAlertCompletion: (@MainActor @Sendable () -> Void)?
    private let submittedCredentials = SubmittedCredentialsCollector()
    private var provisionalNavigation: WKNavigation?
    private let replacedNavigations = NSHashTable<WKNavigation>.weakObjects()
    private var upgradedGraduateCallbacks = Set<URL>()
    private var resumedGraduateSSO = false
    private let academicSSO: AcademicSSOClient
    private var attemptedGraduateHandoff = false
    private var graduateHandoff: Task<Void, Never>?
    @Published private(set) var verifyingGraduate = false
    private var showingGraduateVerification = false
    private var graduatePageTask: Task<Void, Never>?
    private var finishingSuccessfully = false
    private var completed = false

    init(
        mode: Mode,
        academicSSO: AcademicSSOClient = AcademicSSOClient(),
        makeWebView: (WKWebViewConfiguration) -> WKWebView = { WKWebView(frame: .zero, configuration: $0) }
    ) {
        self.mode = mode
        self.academicSSO = academicSSO
        usesGraduatePortal = mode == .visibleGraduate
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.limitsNavigationsToAppBoundDomains = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.applicationNameForUserAgent = "AHUTong/iOS"
        webView = makeWebView(configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        configureScripts()
    }

    func start() async throws -> CampusWebAuthenticationResult {
        guard continuation == nil, !completed else {
            throw CampusWebAuthenticationError.invalidResponse
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let entryURL = usesGraduatePortal ? GraduatePortal.entry : CampusWebNavigationPolicy.academicEntryURL
            var request = URLRequest(
                url: entryURL,
                cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                timeoutInterval: Self.navigationTimeout
            )
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            webView.load(request)
        }
    }

    func cancel() {
        finish(throwing: CampusWebAuthenticationError.cancelled)
    }

    func dismissSchoolAlert() {
        schoolAlertMessage = nil
        let completion = schoolAlertCompletion
        schoolAlertCompletion = nil
        completion?()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let displayed = CampusWebDialogPolicy.message(
            message,
            scheme: frame.securityOrigin.protocol,
            host: frame.securityOrigin.host,
            isMainFrame: frame.isMainFrame
        ) else {
            completionHandler()
            return
        }
        dismissSchoolAlert()
        schoolAlertCompletion = completionHandler
        schoolAlertMessage = displayed
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard !completed, !verifyingGraduate else { return .cancel }
        if navigationAction.targetFrame?.isMainFrame == true,
           followGraduateRedirect(navigationAction.request, in: webView) {
            return .cancel
        }
        guard let url = navigationAction.request.url,
              CampusWebNavigationPolicy.isAllowed(url) else {
            errorMessage = CampusWebAuthenticationError.blockedNavigation.localizedDescription
            return .cancel
        }
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
            return .cancel
        }
        return .allow
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        guard !completed, !verifyingGraduate else { return .cancel }
        guard let url = navigationResponse.response.url,
              CampusWebNavigationPolicy.isAllowed(url) else {
            errorMessage = CampusWebAuthenticationError.blockedNavigation.localizedDescription
            return .cancel
        }
        if let response = navigationResponse.response as? HTTPURLResponse,
           !(200..<400).contains(response.statusCode) {
            if navigationResponse.isForMainFrame, tryGraduatePortal(after: url, status: response.statusCode) {
                return .cancel
            }
            if usesGraduatePortal, navigationResponse.isForMainFrame {
                if response.statusCode == 412 {
                    showingGraduateVerification = true
                    errorMessage = "请在校方页面完成验证后继续"
                    return .allow
                }
                finish(throwing: GraduatePortalError.service(response.statusCode))
            } else {
                errorMessage = CampusWebAuthenticationError.navigationFailed.localizedDescription
            }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard !completed, !verifyingGraduate, !wasReplaced(navigation) else { return }
        provisionalNavigation = nil
        progress = 1
        guard !showingGraduateVerification else { return }
        if usesGraduatePortal, let url = webView.url, url.host?.lowercased() == GraduatePortal.host {
            graduatePageTask?.cancel()
            graduatePageTask = Task { [weak self] in await self?.finishGraduateLogin(at: url) }
            return
        }
        if let url = webView.url, tryGraduatePortal(after: url, status: 200) { return }
        if !usesGraduatePortal && CampusWebNavigationPolicy.isSuccess(webView.url) {
            Task { await finishSuccessfully() }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        guard !completed, !verifyingGraduate, !wasReplaced(navigation) else { return }
        graduatePageTask?.cancel()
        graduatePageTask = nil
        provisionalNavigation = navigation
        showingGraduateVerification = false
        progress = 0
        errorMessage = nil
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        handleNavigationFailure(error, navigation: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: Error
    ) {
        handleNavigationFailure(error, navigation: navigation)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.captureHandler,
              let body = message.body as? [String: Any],
              let path = body["path"] as? String,
              CampusCredentialCapturePolicy.isTrusted(
                scheme: message.frameInfo.securityOrigin.protocol,
                host: message.frameInfo.securityOrigin.host,
                path: path,
                isMainFrame: message.frameInfo.isMainFrame
              ),
              let username = body["username"] as? String,
              let password = body["password"] as? String else {
            return
        }
        let canonicalID = StudentIDCanonicalizer.canonical(username)
        guard !canonicalID.isEmpty, !password.isEmpty else { return }
        submittedCredentials.capture(LoginCredentials(studentID: canonicalID, password: password))
    }

    private func configureScripts() {
        let script = #"""
        (() => {
          const capture = () => {
            if (location.protocol !== 'https:' || location.hostname !== 'one.ahu.edu.cn'
                || !/^\/cas\/login(?:\/|$)/.test(location.pathname)) return;
            const username = document.querySelector('#un')?.value || '';
            const password = document.querySelector('#pd')?.value || '';
            if (username && password) {
              window.webkit.messageHandlers.campusCredentialCapture.postMessage({username, password, path: location.pathname});
            }
          };
          document.addEventListener('click', event => {
            if (event.target instanceof Element && event.target.closest('#index_login_btn')) capture();
          }, true);
          document.addEventListener('submit', capture, true);
          document.addEventListener('keydown', event => {
            if (event.key === 'Enter' && event.target instanceof Element
                && event.target.closest('#un,#pd')) capture();
          }, true);
        })();
        """#
        let styleScript = #"""
        (() => {
          const style = document.createElement('style');
          style.textContent = '#qrcode_login,#mobile_login,#saveDevice,.new-login-way{display:none!important;}';
          document.documentElement.appendChild(style);
        })();
        """#
        let controller = webView.configuration.userContentController
        controller.add(self, name: Self.captureHandler)
        controller.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        controller.addUserScript(
            WKUserScript(source: styleScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
    }

    private func wasReplaced(_ navigation: WKNavigation?) -> Bool {
        guard let navigation else { return false }
        return replacedNavigations.contains(navigation)
    }

    private func replaceGraduateNavigation(in browser: WKWebView, with url: URL) {
        // Cancelling a redirect can deliver WebKit error 102 for the old load after
        // the HTTPS load has started. Only retire that specific navigation.
        if let previous = provisionalNavigation { replacedNavigations.add(previous) }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.navigationTimeout)
        provisionalNavigation = browser.load(request)
        if provisionalNavigation == nil { finish(throwing: GraduatePortalError.redirectFailed) }
    }

    func followGraduateRedirect(_ request: URLRequest, in browser: WKWebView) -> Bool {
        guard usesGraduatePortal, !completed, request.httpMethod == "GET",
              let url = request.url else { return false }
        let destination = GraduatePortal.upgradedCallback(url) ?? url
        if GraduatePortal.isCallback(destination), AcademicSSOClient.hasTicket(destination) {
            if upgradedGraduateCallbacks.contains(destination) {
                finish(throwing: GraduatePortalError.redirectFailed)
                return true
            }
            if let credentials = submittedCredentials.credentials, !attemptedGraduateHandoff {
                upgradedGraduateCallbacks.insert(destination)
                verifyGraduateCallback(destination, credentials: credentials)
                return true
            }
        }
        if let secure = GraduatePortal.upgradedCallback(url) {
            guard upgradedGraduateCallbacks.count < 4, upgradedGraduateCallbacks.insert(secure).inserted else {
                finish(throwing: GraduatePortalError.redirectFailed)
                return true
            }
            replaceGraduateNavigation(in: browser, with: secure)
            return true
        }
        if !resumedGraduateSSO, submittedCredentials.credentials != nil, GraduatePortal.isCASLanding(url) {
            resumedGraduateSSO = true
            replaceGraduateNavigation(in: browser, with: GraduatePortal.entry)
            return true
        }
        return false
    }

    // Keep the official CAS form in WebKit. A callback ticket belongs to one GET only.
    private func verifyGraduateCallback(_ url: URL, credentials: LoginCredentials) {
        attemptedGraduateHandoff = true
        if let previous = provisionalNavigation { replacedNavigations.add(previous) }
        provisionalNavigation = nil
        verifyingGraduate = true
        graduateHandoff = Task { [weak self] in
            guard let self else { return }
            defer { verifyingGraduate = false }
            let cookies = await currentSchoolCookies()
            guard !completed, !Task.isCancelled else { return }
            do {
                let session = try await academicSSO.open(.graduate, from: url, cookies: cookies)
                guard !completed, !Task.isCancelled else { return }
                if let session, let portal = session.graduatePortal {
                    finish(returning: .init(credentials: credentials, cookies: session.cookies, graduatePortal: portal))
                } else {
                    // Let the school handle interactive checks using a fresh entry, never the consumed ticket.
                    verifyingGraduate = false
                    replaceGraduateNavigation(in: webView, with: GraduatePortal.entry)
                }
            } catch CampusWebAuthenticationError.interactionRequired {
                guard !completed, !Task.isCancelled else { return }
                verifyingGraduate = false
                replaceGraduateNavigation(in: webView, with: GraduatePortal.entry)
            } catch {
                guard !completed, !Task.isCancelled else { return }
                if case NetworkError.unacceptableStatusCode(let status) = error {
                    finish(throwing: GraduatePortalError.service(status))
                } else if let network = error as? URLError {
                    finish(throwing: GraduatePortalError.loadFailed(network.errorCode))
                } else {
                    finish(throwing: error)
                }
            }
        }
    }

    private func currentSchoolCookies() async -> [CampusCookie] {
        let values = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies {
                continuation.resume(returning: $0)
            }
        }
        return CampusWebCookiePolicy.cookies(from: values)
    }

    private func tryGraduatePortal(after url: URL, status: Int) -> Bool {
        guard case .visibleAcademic = mode, !usesGraduatePortal,
              submittedCredentials.credentials != nil,
              GraduatePortal.shouldTryAfterUndergraduate(url, status: status) else { return false }
        // Continue with this CAS session. A rejected password must never be resubmitted.
        usesGraduatePortal = true
        replaceGraduateNavigation(in: webView, with: GraduatePortal.entry)
        return true
    }

    private func finishGraduateLogin(at url: URL) async {
        guard !completed, !Task.isCancelled, webView.url == url else { return }
        if GraduatePortal.isCallback(url) {
            // A session-bearing callback can finish before its script redirects to the student shell.
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if !completed, !webView.isLoading, webView.url == url {
                finish(throwing: GraduatePortalError.redirectFailed)
            }
            return
        }
        guard let portal = GraduatePortal(index: url) else {
            finish(throwing: GraduatePortalError.studentRequired)
            return
        }
        // GMIS may attach its protected home frame after the shell's didFinish.
        for attempt in 0...10 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(250)) }
            guard !completed, !Task.isCancelled, webView.url == url, !webView.isLoading else { return }
            let evidence = try? await webView.evaluateJavaScript(GraduatePortal.homeEvidenceScript) as? [String: Any]
            guard !completed, !Task.isCancelled, webView.url == url, !webView.isLoading else { return }
            guard let evidence else { continue }
            if let address = evidence["url"] as? String, let home = URL(string: address),
               evidence["student"] as? Bool == true, portal.accepts(home: home) {
                await finishSuccessfully(graduatePortal: portal)
                return
            }
            break
        }
        finish(throwing: GraduatePortalError.studentRequired)
    }

    private func finishSuccessfully(graduatePortal: GraduatePortal? = nil) async {
        guard !finishingSuccessfully, !completed else { return }
        finishingSuccessfully = true
        let credentials = await submittedCredentials.wait()
        guard !completed else { return }
        let cookies = await currentSchoolCookies()
        guard !completed else { return }
        guard !cookies.isEmpty || graduatePortal?.hasSessionPath == true else {
            finish(throwing: CampusWebAuthenticationError.invalidResponse)
            return
        }
        if credentials == nil {
            finish(throwing: CampusWebAuthenticationError.credentialCaptureFailed)
            return
        }
        finish(returning: CampusWebAuthenticationResult(
            credentials: credentials,
            cookies: cookies,
            graduatePortal: graduatePortal
        ))
    }

    private func handleNavigationFailure(_ error: Error, navigation: WKNavigation?) {
        guard !completed, !verifyingGraduate, !wasReplaced(navigation) else { return }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return }
            if usesGraduatePortal, urlError.code == .timedOut {
                finish(throwing: CampusWebAuthenticationError.timedOut)
                return
            }
            if urlError.code == .appTransportSecurityRequiresSecureConnection, let url = urlError.failingURL,
               followGraduateRedirect(URLRequest(url: url), in: webView) { return }
        }
        if usesGraduatePortal {
            finish(throwing: GraduatePortalError.loadFailed((error as NSError).code))
        } else {
            finish(throwing: CampusWebAuthenticationError.navigationFailed)
        }
    }

    private func finish(returning result: CampusWebAuthenticationResult) {
        guard !completed else { return }
        completed = true
        dismissSchoolAlert()
        submittedCredentials.cancel()
        webView.stopLoading()
        continuation?.resume(returning: result)
        continuation = nil
        tearDown()
    }

    private func finish(throwing error: Error) {
        guard !completed else { return }
        completed = true
        dismissSchoolAlert()
        submittedCredentials.cancel()
        webView.stopLoading()
        errorMessage = error.localizedDescription
        continuation?.resume(throwing: error)
        continuation = nil
        tearDown()
    }

    private func tearDown() {
        graduateHandoff?.cancel()
        graduateHandoff = nil
        graduatePageTask?.cancel()
        graduatePageTask = nil
        provisionalNavigation = nil
        replacedNavigations.removeAllObjects()
        upgradedGraduateCallbacks.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.captureHandler)
        webView.configuration.userContentController.removeAllUserScripts()
    }
}

struct CampusWebViewContainer: UIViewRepresentable {
    @ObservedObject var engine: CampusWebLoginEngine

    func makeUIView(context: Context) -> WKWebView {
        engine.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

struct CampusWebLoginScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var engine: CampusWebLoginEngine
    let title: String
    let onCompletion: @MainActor (Result<CampusWebAuthenticationResult, Error>) -> Void

    init(
        mode: CampusWebLoginEngine.Mode,
        title: String,
        onCompletion: @escaping @MainActor (Result<CampusWebAuthenticationResult, Error>) -> Void
    ) {
        _engine = StateObject(wrappedValue: CampusWebLoginEngine(mode: mode))
        self.title = title
        self.onCompletion = onCompletion
    }

    var body: some View {
        NavigationStack {
            ZStack {
                CampusWebViewContainer(engine: engine)
                    .allowsHitTesting(!engine.verifyingGraduate)
                if engine.verifyingGraduate {
                    ProgressView("正在验证研究生身份...")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityIdentifier("login.graduate.verifying")
                } else if engine.progress < 1 {
                    ProgressView(value: engine.progress)
                        .frame(maxWidth: 180)
                }
            }
            .navigationTitle(engine.usesGraduatePortal ? "研究生教务登录" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        engine.cancel()
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let message = engine.errorMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(AndroidParityPalette.error)
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                }
            }
        }
        .alert("校园服务提示", isPresented: Binding(
            get: { engine.schoolAlertMessage != nil },
            set: { if !$0 { engine.dismissSchoolAlert() } }
        )) {
            Button("确定") { engine.dismissSchoolAlert() }
        } message: {
            Text(engine.schoolAlertMessage ?? "")
        }
        .task {
            do {
                let result = try await engine.start()
                onCompletion(.success(result))
                dismiss()
            } catch {
                if error as? CampusWebAuthenticationError == .cancelled {
                    onCompletion(.failure(error))
                    dismiss()
                } else {
                    onCompletion(.failure(error))
                    if engine.usesGraduatePortal { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("login.webview")
    }
}
