import Foundation
import SwiftUI
import UIKit
import WebKit

enum CampusSessionScope: String, Codable, Hashable, Sendable {
    case academic
    case campusCard
}

struct CampusWebAuthenticationResult: Sendable {
    let credentials: LoginCredentials?
    let cookies: [CampusCookie]
    var graduatePortal: GraduatePortal? = nil

    func sessionCookies(merging existing: [CampusCookie]) -> [CampusCookie] {
        guard graduatePortal != nil else { return CampusCookieMerger.merge(existing: existing, incoming: cookies) }
        // This is a complete verified graduate session. Never resurrect an expired CAS
        // or GMIS cookie from the previous snapshot. Keep unrelated services intact.
        let otherServices = existing.filter {
            !["one.ahu.edu.cn", GraduatePortal.host].contains(AcademicCookies.domain($0)) && $0.name != "CASTGC"
        }
        let persistent = cookies.filter {
            $0.path?.range(of: "/(S(", options: .caseInsensitive) == nil
        }
        return CampusCookieMerger.merge(existing: otherServices, incoming: persistent)
    }
}

@MainActor
protocol CampusWebAuthenticating: AnyObject {
    func refreshAcademic(credentials: LoginCredentials) async throws -> CampusWebAuthenticationResult
    func refreshCampusCard(credentials: LoginCredentials) async throws -> CampusWebAuthenticationResult
}

enum CampusCookieMerger {
    // The student portal issues SESSION for /student/. Older flat snapshots can also
    // contain an unrelated root SESSION. Sending both makes login depend on jar order.
    static func normalizedStudentCookies(_ cookies: [CampusCookie]) -> [CampusCookie]? {
        func isJWSession(_ cookie: CampusCookie) -> Bool {
            cookie.name == "SESSION" && normalizedDomain(cookie.domain) == "jw.ahu.edu.cn"
        }
        guard let student = cookies.last(where: {
            isJWSession($0) && ($0.path == "/student/" || $0.path == "/student") && !$0.value.isEmpty
        }) else { return nil }
        return cookies.filter { cookie in
            guard isJWSession(cookie) else { return true }
            let path = CampusCookie.normalizedPath(cookie.path)
            return path != "/" && path != "/student" && path != "/student/"
        } + [student]
    }

    static func merge(existing: [CampusCookie], incoming: [CampusCookie]) -> [CampusCookie] {
        var result = existing
        for cookie in incoming {
            result.removeAll {
                $0.name == cookie.name
                    && normalizedDomain($0.domain) == normalizedDomain(cookie.domain)
                    && CampusCookie.normalizedPath($0.path) == CampusCookie.normalizedPath(cookie.path)
            }
            result.append(cookie)
        }
        return result
    }

    private static func normalizedDomain(_ value: String) -> String {
        value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
}

enum CampusWebAuthenticationError: LocalizedError, Equatable, Sendable {
    case cancelled
    case inactive
    case timedOut
    case blockedNavigation
    case credentialsUnavailable
    case credentialCaptureFailed
    case credentialsRejected
    case interactionRequired
    case academicFormUnavailable
    case invalidResponse
    case navigationFailed
    case campusCardPageChanged
    case campusCardCaptchaRequestFailed(CampusCardCaptchaFetchError)
    case campusCardOCRFailed(CampusCaptchaRecognitionError)
    case campusCardSchoolSessionMissing
    case campusCardCaptchaRejected
    case campusCardLoginResponseInvalid
    case campusCardSchoolRejected

    var errorDescription: String? {
        switch self {
        case .cancelled: "已取消登录"
        case .inactive: "请回到 App 前台后重试登录"
        case .timedOut: "校方登录超时，请重试"
        case .blockedNavigation: "已阻止打开非校方登录页面"
        case .credentialsUnavailable: "本机没有可用的登录信息"
        case .credentialCaptureFailed: "校园登录已成功，但未能读取这次提交的账号密码，请返回重试"
        case .credentialsRejected: "账号或密码已失效，请重新登录"
        case .interactionRequired: "校方登录需要您继续操作"
        case .academicFormUnavailable: "教务登录页面暂未就绪，请稍后重试"
        case .invalidResponse: "校方登录页返回了无法识别的结果"
        case .navigationFailed: "校方登录页加载失败，请检查网络"
        case .campusCardPageChanged: "校方登录页面结构或地址已变化"
        case let .campusCardCaptchaRequestFailed(reason): reason.localizedDescription
        case let .campusCardOCRFailed(reason): reason.localizedDescription
        case .campusCardSchoolSessionMissing: "校方验证码会话 Cookie 缺失或失效"
        case .campusCardCaptchaRejected: "校方拒绝本次验证码（识别结果可能不正确）"
        case .campusCardLoginResponseInvalid: "校方登录接口返回异常或网络失败"
        case .campusCardSchoolRejected: "校方未接受自动登录（验证码或账号信息）"
        }
    }
}

enum AcademicLoginFailurePolicy {
    /// A CAPTCHA, a locked account or a transient CAS error is not proof that
    /// the password is wrong. Never delete credentials for an arbitrary banner.
    static func error(for message: String?) -> CampusWebAuthenticationError {
        let text = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let explicitRejections = [
            "用户名或密码错误", "用户名或密码不正确", "用户名或密码有误",
            "账号或密码错误", "帐号或密码错误", "invalid username or password"
        ]
        return explicitRejections.contains(where: text.contains)
            ? .credentialsRejected : .interactionRequired
    }
}

enum CampusWebNavigationPolicy {
    static let academicEntryURL = URL(string: "https://jw.ahu.edu.cn/student/sso/login")!
    static let campusCardEntryURL = URL(string: "https://adwmh.ahu.edu.cn/index/tologin")!

    static func isAllowed(_ url: URL, scope: CampusSessionScope) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased() else {
            return false
        }
        switch scope {
        case .academic:
            return host == "one.ahu.edu.cn" || host == "jw.ahu.edu.cn" || host == GraduatePortal.host
        case .campusCard:
            return host == "adwmh.ahu.edu.cn"
        }
    }

    static func isAcademicLoginPage(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https"
            && url.host?.lowercased() == "one.ahu.edu.cn"
            && (url.path == "/cas/login" || url.path.hasPrefix("/cas/login/"))
    }

    static func isSuccess(_ url: URL?, scope: CampusSessionScope) -> Bool {
        guard let url, isAllowed(url, scope: scope) else { return false }
        switch scope {
        case .academic:
            return url.host?.lowercased() == "jw.ahu.edu.cn"
                && (url.path == "/student/home" || url.path.hasPrefix("/student/home/"))
        case .campusCard:
            return url.host?.lowercased() == "adwmh.ahu.edu.cn"
                && url.path == "/index/user/success"
        }
    }
}

enum CampusWebDialogPolicy {
    static func message(
        _ value: String,
        scheme: String,
        host: String,
        isMainFrame: Bool,
        scope: CampusSessionScope
    ) -> String? {
        guard isMainFrame,
              let url = URL(string: "\(scheme)://\(host)/"),
              CampusWebNavigationPolicy.isAllowed(url, scope: scope) else {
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

enum CampusCardAutomaticLoginPolicy {
    static func canAttempt(
        snapshot: CampusSessionSnapshot?,
        credentials: LoginCredentials?,
        isActive: Bool
    ) -> Bool {
        snapshot != nil && credentials != nil && isActive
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
    static func cookies(from values: [HTTPCookie], scope: CampusSessionScope) -> [CampusCookie] {
        values.compactMap { value in
            let domain = value.domain
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            let allowed: Bool
            switch scope {
            case .academic:
                allowed = domain == "one.ahu.edu.cn" || domain == "jw.ahu.edu.cn"
                    || domain == GraduatePortal.host || domain == "ahu.edu.cn"
            case .campusCard:
                allowed = domain == "adwmh.ahu.edu.cn" || domain == "ahu.edu.cn"
            }
            guard allowed else { return nil }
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
        case hiddenGraduate(LoginCredentials)
        case hiddenAcademic(LoginCredentials)
        case visibleCampusCard(LoginCredentials)
        case hiddenCampusCard(LoginCredentials)

        var scope: CampusSessionScope {
            switch self {
            case .visibleAcademic, .hiddenAcademic, .visibleGraduate, .hiddenGraduate: .academic
            case .visibleCampusCard, .hiddenCampusCard: .campusCard
            }
        }

        var timeout: TimeInterval { isVisible ? 30 : 60 }

        var isVisible: Bool {
            switch self {
            case .visibleAcademic, .visibleGraduate, .visibleCampusCard: true
            case .hiddenAcademic, .hiddenGraduate, .hiddenCampusCard: false
            }
        }
    }

    @Published private(set) var usesGraduatePortal: Bool
    @Published private(set) var errorMessage: String?
    @Published private(set) var progress = 0.0
    @Published private(set) var schoolAlertMessage: String?
    @Published private(set) var isSubmittingCampusCard = false
    let webView: WKWebView

    private static let captureHandler = "campusCredentialCapture"
    private static let campusServiceStatusHandler = "campusServiceStatus"
    private let mode: Mode
    private let captchaRecognizer: any CampusCaptchaRecognizing
    private let captchaClient: CampusCardCaptchaClient
    private let cardLoginClient: CampusCardLoginClient
    private var continuation: CheckedContinuation<CampusWebAuthenticationResult, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var campusBindTimeoutTask: Task<Void, Never>?
    private var campusLoginTask: Task<Void, Never>?
    private var schoolAlertCompletion: (@MainActor @Sendable () -> Void)?
    private let submittedCredentials = SubmittedCredentialsCollector()
    private var attemptedAutomation = false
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
        makeWebView: (WKWebViewConfiguration) -> WKWebView = { WKWebView(frame: .zero, configuration: $0) },
        captchaRecognizer: any CampusCaptchaRecognizing = RemoteCampusCaptchaRecognizer(),
        captchaClient: CampusCardCaptchaClient = CampusCardCaptchaClient(),
        cardLoginClient: CampusCardLoginClient = CampusCardLoginClient()
    ) {
        self.mode = mode
        self.academicSSO = academicSSO
        switch mode {
        case .visibleGraduate, .hiddenGraduate: usesGraduatePortal = true
        default: usesGraduatePortal = false
        }
        self.captchaRecognizer = captchaRecognizer
        self.captchaClient = captchaClient
        self.cardLoginClient = cardLoginClient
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
        webView.allowsBackForwardNavigationGestures = mode.isVisible
        configureScripts()
    }

    deinit {
        timeoutTask?.cancel()
        campusBindTimeoutTask?.cancel()
        campusLoginTask?.cancel()
    }

    func start() async throws -> CampusWebAuthenticationResult {
        guard continuation == nil, !completed else {
            throw CampusWebAuthenticationError.invalidResponse
        }
        if !mode.isVisible, UIApplication.shared.applicationState != .active {
            throw CampusWebAuthenticationError.inactive
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let entryURL = mode.scope == .campusCard ? CampusWebNavigationPolicy.campusCardEntryURL
                : (usesGraduatePortal ? GraduatePortal.entry : CampusWebNavigationPolicy.academicEntryURL)
            var request = URLRequest(
                url: entryURL,
                cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                timeoutInterval: mode.timeout
            )
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            webView.load(request)
            if !mode.isVisible {
                let timeout = Duration.seconds(mode.timeout)
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.finish(throwing: CampusWebAuthenticationError.timedOut)
                }
            }
        }
    }

    func cancel() {
        finish(throwing: CampusWebAuthenticationError.cancelled)
    }

    func deferUntilForeground() {
        guard !mode.isVisible else { return }
        finish(throwing: CampusWebAuthenticationError.inactive)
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
            isMainFrame: frame.isMainFrame,
            scope: mode.scope
        ) else {
            completionHandler()
            return
        }
        stopCampusBindFeedback()
        if !mode.isVisible {
            completionHandler()
            finish(throwing: CampusWebAuthenticationError.interactionRequired)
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
              CampusWebNavigationPolicy.isAllowed(url, scope: mode.scope) else {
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
              CampusWebNavigationPolicy.isAllowed(url, scope: mode.scope) else {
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
                    if mode.isVisible {
                        showingGraduateVerification = true
                        errorMessage = "请在校方页面完成验证后继续"
                        return .allow
                    }
                    finish(throwing: CampusWebAuthenticationError.interactionRequired)
                } else {
                    finish(throwing: GraduatePortalError.service(response.statusCode))
                }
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
        if !usesGraduatePortal && CampusWebNavigationPolicy.isSuccess(webView.url, scope: mode.scope) {
            stopCampusBindFeedback()
            Task { await finishSuccessfully() }
            return
        }
        switch mode {
        case let .hiddenAcademic(credentials), let .hiddenGraduate(credentials):
            guard CampusWebNavigationPolicy.isAcademicLoginPage(webView.url) else { return }
            if attemptedAutomation {
                detectRejectedCredentials()
            } else {
                attemptedAutomation = true
                automateAcademicLogin(credentials)
            }
        case let .visibleCampusCard(credentials):
            prefillCampusCardLogin(credentials)
        case let .hiddenCampusCard(credentials):
            guard webView.url?.host?.lowercased() == "adwmh.ahu.edu.cn",
                  webView.url?.path == "/index/tologin" else {
                finish(throwing: CampusWebAuthenticationError.campusCardPageChanged)
                return
            }
            guard !attemptedAutomation else {
                finish(throwing: CampusWebAuthenticationError.campusCardPageChanged)
                return
            }
            attemptedAutomation = true
            campusLoginTask = Task { [weak self] in
                await self?.automateCampusCardLogin(credentials)
            }
        case .visibleAcademic, .visibleGraduate:
            break
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        guard !completed, !verifyingGraduate, !wasReplaced(navigation) else { return }
        graduatePageTask?.cancel()
        graduatePageTask = nil
        provisionalNavigation = navigation
        showingGraduateVerification = false
        stopCampusBindFeedback()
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
        if message.name == Self.campusServiceStatusHandler {
            handleCampusServiceStatus(message)
            return
        }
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

    private func handleCampusServiceStatus(_ message: WKScriptMessage) {
        guard case let .visibleCampusCard(credentials) = mode,
              message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol.lowercased() == "https",
              message.frameInfo.securityOrigin.host.lowercased() == "adwmh.ahu.edu.cn",
              let body = message.body as? [String: Any],
              body["path"] as? String == "/index/tologin",
              let kind = body["kind"] as? String else { return }

        switch kind {
        case "submit":
            guard !isSubmittingCampusCard else { return }
            errorMessage = nil
            isSubmittingCampusCard = true
            campusBindTimeoutTask?.cancel()
            campusBindTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled, let self, !self.completed,
                      self.webView.url?.path == "/index/tologin" else { return }
                self.isSubmittingCampusCard = false
                self.errorMessage = "校方登录请求尚未完成，请检查网络后重试"
            }
            let captcha = body["captcha"] as? String ?? ""
            campusLoginTask = Task { [weak self] in
                await self?.submitCampusCardLogin(credentials: credentials, captcha: captcha)
            }
        default:
            break
        }
    }

    private func stopCampusBindFeedback() {
        campusBindTimeoutTask?.cancel()
        campusBindTimeoutTask = nil
        isSubmittingCampusCard = false
    }

    private func configureScripts() {
        if case .visibleCampusCard = mode {
            configureCampusCardScripts()
            return
        }
        guard mode.scope == .academic && mode.isVisible else { return }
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

    private func configureCampusCardScripts() {
        let script = #"""
        (() => {
          const isLoginPage = () => location.protocol === 'https:'
              && location.hostname === 'adwmh.ahu.edu.cn'
              && location.pathname === '/index/tologin';
          document.addEventListener('click', event => {
            if (!isLoginPage() || !(event.target instanceof Element)
                || !event.target.closest('#btnlogin')) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            const captcha = document.querySelector('#imgcode')?.value || '';
            window.webkit.messageHandlers.campusServiceStatus.postMessage({
              kind: 'submit', captcha, path: location.pathname
            });
          }, true);
          document.addEventListener('DOMContentLoaded', () => {
            if (!isLoginPage()) return;
            const button = document.querySelector('#btnlogin');
            if (button) button.textContent = '登录校园服务';
            const description = document.querySelector('.weui-cells__title.title');
            if (description && description.textContent.includes('进行绑定')) {
              description.textContent = '使用已保存的校园账号登录，请填写图形验证码';
            }
          }, {once: true});
        })();
        """#
        let controller = webView.configuration.userContentController
        controller.add(self, name: Self.campusServiceStatusHandler)
        controller.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
    }

    private func automateAcademicLogin(_ credentials: LoginCredentials) {
        submittedCredentials.capture(credentials)
        let script = #"""
        // CAS can mount the form after the navigation finishes. Wait for the
        // controls on this document without submitting the credentials twice.
        const ready = () => document.querySelector('#un') && document.querySelector('#pd')
            && document.querySelector('#index_login_btn');
        if (!ready()) {
            await new Promise(resolve => {
                const done = () => { observer.disconnect(); clearTimeout(timer); resolve(); };
                const observer = new MutationObserver(() => { if (ready()) done(); });
                const timer = setTimeout(done, 5000);
                observer.observe(document.documentElement, {childList: true, subtree: true, attributes: true});
            });
        }
        if (!ready() || location.origin !== 'https://one.ahu.edu.cn'
            || !/^\/cas\/login(?:\/|$)/.test(location.pathname)) return false;
        const usernameField = document.querySelector('#un');
        const passwordField = document.querySelector('#pd');
        const loginButton = document.querySelector('#index_login_btn');
        usernameField.value = username;
        passwordField.value = password;
        usernameField.dispatchEvent(new Event('input', {bubbles: true}));
        passwordField.dispatchEvent(new Event('input', {bubbles: true}));
        loginButton.click();
        return true;
        """#
        webView.callAsyncJavaScript(
            script,
            arguments: [
                "username": credentials.studentID,
                "password": credentials.password
            ],
            in: nil,
            in: .page,
            completionHandler: { [weak self] result in
            let succeeded: Bool
            if case let .success(value) = result {
                succeeded = value as? Bool == true
            } else {
                succeeded = false
            }
            Task { @MainActor [weak self] in
                guard let self, !self.completed, !self.verifyingGraduate else { return }
                guard succeeded else {
                    self.finish(throwing: CampusWebAuthenticationError.academicFormUnavailable)
                    return
                }
            }
        })
    }

    private func detectRejectedCredentials() {
        let script = #"""
        const error = document.querySelector('#errormsg');
        if (!error) return '';
        const style = window.getComputedStyle(error);
        return style.display !== 'none' ? (error.textContent || '').trim() : '';
        """#
        webView.callAsyncJavaScript(
            script,
            arguments: [:],
            in: nil,
            in: .page,
            completionHandler: { [weak self] result in
            let message: String?
            if case let .success(value) = result {
                message = value as? String
            } else {
                message = nil
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.finish(throwing: AcademicLoginFailurePolicy.error(for: message))
            }
        })
    }

    private func prefillCampusCardLogin(_ credentials: LoginCredentials) {
        guard !attemptedAutomation else { return }
        attemptedAutomation = true
        let script = #"""
        const usernameField = document.querySelector('#username');
        const passwordField = document.querySelector('#pwd');
        if (!usernameField || !passwordField) return false;
        usernameField.value = username;
        passwordField.value = password;
        usernameField.readOnly = true;
        passwordField.readOnly = true;
        usernameField.dispatchEvent(new Event('input', {bubbles: true}));
        passwordField.dispatchEvent(new Event('input', {bubbles: true}));
        return true;
        """#
        webView.callAsyncJavaScript(
            script,
            arguments: [
                "username": credentials.studentID,
                "password": credentials.password
            ],
            in: nil,
            in: .page,
            completionHandler: nil
        )
        submittedCredentials.capture(credentials)
    }

    private func submitCampusCardLogin(credentials: LoginCredentials, captcha: String) async {
        do {
            let cookies = await currentSchoolCookies()
            guard !completed, !Task.isCancelled else { return }
            let authenticatedCookies = try await cardLoginClient.login(
                credentials: credentials,
                captcha: captcha,
                cookies: cookies
            )
            guard !completed, !Task.isCancelled else { return }
            submittedCredentials.capture(credentials)
            finish(returning: CampusWebAuthenticationResult(
                credentials: credentials,
                cookies: authenticatedCookies
            ))
        } catch {
            guard !completed, !Task.isCancelled else { return }
            stopCampusBindFeedback()
            errorMessage = error is URLError
                ? "校方登录请求失败，请检查网络后重试"
                : error.localizedDescription
        }
    }

    private func automateCampusCardLogin(_ credentials: LoginCredentials) async {
        do {
            guard webView.url?.scheme == "https",
                  webView.url?.host?.lowercased() == "adwmh.ahu.edu.cn",
                  webView.url?.path == "/index/tologin" else {
                throw CampusWebAuthenticationError.campusCardPageChanged
            }
            let cookies = await currentSchoolCookies()
            guard !completed, !Task.isCancelled else { return }
            let authenticatedCookies = try await CampusCardLoginFlow(
                captchaClient: captchaClient, recognizer: captchaRecognizer, loginClient: cardLoginClient
            ).login(credentials: credentials, cookies: cookies)
            guard !completed, !Task.isCancelled else { return }
            submittedCredentials.capture(credentials)
            finish(returning: CampusWebAuthenticationResult(
                credentials: credentials,
                cookies: authenticatedCookies
            ))
        } catch let error as CampusWebAuthenticationError {
            guard !completed else { return }
            finish(throwing: error)
        } catch {
            guard !completed else { return }
            finish(throwing: CampusWebAuthenticationError.campusCardLoginResponseInvalid)
        }
    }

    private func wasReplaced(_ navigation: WKNavigation?) -> Bool {
        guard let navigation else { return false }
        return replacedNavigations.contains(navigation)
    }

    private func replaceGraduateNavigation(in browser: WKWebView, with url: URL) {
        // Cancelling a redirect can deliver WebKit error 102 for the old load after
        // the HTTPS load has started. Only retire that specific navigation.
        if let previous = provisionalNavigation { replacedNavigations.add(previous) }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: mode.timeout)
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
            } catch CampusWebAuthenticationError.interactionRequired where mode.isVisible {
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
        return CampusWebCookiePolicy.cookies(from: values, scope: mode.scope)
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
        let credentials: LoginCredentials?
        if mode.scope == .academic {
            credentials = await submittedCredentials.wait()
        } else {
            credentials = submittedCredentials.credentials
        }
        guard !completed else { return }
        let cookies = await currentSchoolCookies()
        guard !completed else { return }
        guard !cookies.isEmpty || graduatePortal?.hasSessionPath == true else {
            finish(throwing: CampusWebAuthenticationError.invalidResponse)
            return
        }
        if mode.scope == .academic, credentials == nil {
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
        if !mode.isVisible, let urlError = error as? URLError {
            finish(throwing: URLError(urlError.code))
        } else if usesGraduatePortal {
            finish(throwing: GraduatePortalError.loadFailed((error as NSError).code))
        } else {
            finish(throwing: CampusWebAuthenticationError.navigationFailed)
        }
    }

    private func finish(returning result: CampusWebAuthenticationResult) {
        guard !completed else { return }
        completed = true
        campusLoginTask?.cancel()
        campusLoginTask = nil
        stopCampusBindFeedback()
        dismissSchoolAlert()
        submittedCredentials.cancel()
        timeoutTask?.cancel()
        timeoutTask = nil
        webView.stopLoading()
        continuation?.resume(returning: result)
        continuation = nil
        tearDown()
    }

    private func finish(throwing error: Error) {
        guard !completed else { return }
        completed = true
        campusLoginTask?.cancel()
        campusLoginTask = nil
        stopCampusBindFeedback()
        dismissSchoolAlert()
        submittedCredentials.cancel()
        timeoutTask?.cancel()
        timeoutTask = nil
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
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.campusServiceStatusHandler)
        webView.configuration.userContentController.removeAllUserScripts()
    }
}

@MainActor
final class CampusWebAuthenticationService: CampusWebAuthenticating {
    static let shared = CampusWebAuthenticationService()

    func refreshAcademic(credentials: LoginCredentials) async throws -> CampusWebAuthenticationResult {
        try await refreshHidden(mode: .hiddenAcademic(credentials))
    }

    func refreshGraduate(credentials: LoginCredentials) async throws -> CampusWebAuthenticationResult {
        try await refreshHidden(mode: .hiddenGraduate(credentials))
    }

    func refreshCampusCard(credentials: LoginCredentials) async throws -> CampusWebAuthenticationResult {
        try await refreshHidden(mode: .hiddenCampusCard(credentials))
    }

    private func refreshHidden(mode: CampusWebLoginEngine.Mode) async throws -> CampusWebAuthenticationResult {
        guard try await CampusForegroundReadiness.wait() else {
            throw CampusWebAuthenticationError.inactive
        }
        let engine = CampusWebLoginEngine(mode: mode)
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else {
            throw CampusWebAuthenticationError.inactive
        }
        let host = UIView(frame: CGRect(x: -2, y: -2, width: 1, height: 1))
        host.alpha = 0.01
        host.isUserInteractionEnabled = false
        host.accessibilityElementsHidden = true
        engine.webView.accessibilityElementsHidden = true
        engine.webView.frame = host.bounds
        host.addSubview(engine.webView)
        window.addSubview(host)
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak engine] _ in
            Task { @MainActor in engine?.deferUntilForeground() }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            host.removeFromSuperview()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await engine.start()
        } onCancel: {
            Task { @MainActor in engine.cancel() }
        }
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
                    ProgressView("正在验证研究生身份…")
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
                } else if engine.isSubmittingCampusCard {
                    ProgressView("正在提交校园服务登录…")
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
