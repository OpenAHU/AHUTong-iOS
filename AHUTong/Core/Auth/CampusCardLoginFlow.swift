import Foundation
import UIKit

enum CampusCardAutomaticLoginPolicy {
    static func canAttempt(
        snapshot: CampusSessionSnapshot?, credentials: LoginCredentials?, isActive: Bool
    ) -> Bool {
        guard isActive, let snapshot, let credentials, !credentials.password.isEmpty else { return false }
        let account = StudentIDCanonicalizer.canonical(credentials.studentID)
        return !account.isEmpty && account == StudentIDCanonicalizer.canonical(snapshot.user.studentID)
    }
}

/// A failed OCR result is a failed challenge, not a rejected password. Each
/// retry fetches a fresh image and carries the school's rotated session cookie.
struct CampusCardLoginFlow: Sendable {
    static let shared = CampusCardLoginFlow()
    static let renewalTimeout: Duration = .seconds(60)

    private let captchaClient: CampusCardCaptchaClient
    private let recognizer: any CampusCaptchaRecognizing
    private let loginClient: CampusCardLoginClient

    init(captchaClient: CampusCardCaptchaClient = .init(),
         recognizer: any CampusCaptchaRecognizing = RemoteCampusCaptchaRecognizer(),
         loginClient: CampusCardLoginClient = .init()) {
        self.captchaClient = captchaClient
        self.recognizer = recognizer
        self.loginClient = loginClient
    }

    /// No browser or shared cookie store. The challenge establishes a new ADWMH session.
    @MainActor
    func renew(credentials: LoginCredentials, timeout: Duration = renewalTimeout,
               notifications: NotificationCenter = .default) async throws -> CampusWebAuthenticationResult {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw CampusWebAuthenticationError.inactive }
        let (background, signal) = AsyncStream<Void>.makeStream()
        let observer = notifications.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                 object: nil, queue: nil) { _ in signal.yield(()) }
        defer {
            notifications.removeObserver(observer)
            signal.finish()
        }
        let cookies = try await withThrowingTaskGroup(of: [CampusCookie].self) { group in
            group.addTask { try await login(credentials: credentials) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw CampusWebAuthenticationError.timedOut
            }
            group.addTask {
                for await _ in background { throw CampusWebAuthenticationError.inactive }
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let cookies = try await group.next() else { throw CancellationError() }
            return cookies
        }
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw CampusWebAuthenticationError.inactive }
        return CampusWebAuthenticationResult(credentials: nil, cookies: cookies)
    }

    private func login(credentials: LoginCredentials) async throws -> [CampusCookie] {
        var cookies: [CampusCookie] = []
        // Match Android's bounded challenge attempts. Network errors and
        // credential rejection stop immediately instead of repeating logins.
        for attempt in 0..<5 {
            try Task.checkCancellation()
            let image: CampusCardCaptchaImage
            do { image = try await captchaClient.fetch(cookies: cookies) }
            catch is CancellationError { throw CancellationError() }
            catch let error as CampusCardCaptchaFetchError {
                throw CampusWebAuthenticationError.campusCardCaptchaRequestFailed(error)
            }
            try Task.checkCancellation()
            cookies = image.cookies
            let code: String
            do { code = try await recognizer.recognize(image.data) }
            catch CampusCaptchaRecognitionError.invalidCode where attempt < 4 { continue }
            catch is CancellationError { throw CancellationError() }
            catch let error as CampusCaptchaRecognitionError {
                throw CampusWebAuthenticationError.campusCardOCRFailed(error)
            }
            try Task.checkCancellation()
            guard await UIApplication.shared.applicationState == .active else { throw CampusWebAuthenticationError.inactive }
            try Task.checkCancellation()
            do { return try await loginClient.login(credentials: credentials, captcha: code, cookies: cookies) }
            catch is CancellationError { throw CancellationError() }
            catch CampusCardLoginError.missingSchoolSession {
                throw CampusWebAuthenticationError.campusCardSchoolSessionMissing
            } catch CampusCardLoginError.invalidCaptcha {
                if attempt < 4 { continue }
                throw CampusWebAuthenticationError.campusCardOCRFailed(.invalidCode)
            } catch CampusCardLoginError.invalidResponse {
                throw CampusWebAuthenticationError.campusCardLoginResponseInvalid
            } catch CampusCardLoginError.credentialsRejected {
                throw CampusWebAuthenticationError.campusCardSchoolRejected
            } catch CampusCardLoginError.rejected(let message) {
                if message.contains("验证码") {
                    if attempt < 4 { continue }
                    throw CampusWebAuthenticationError.campusCardCaptchaRejected
                }
                throw CampusWebAuthenticationError.campusCardSchoolRejected
            }
        }
        throw CampusWebAuthenticationError.campusCardCaptchaRejected
    }
}
