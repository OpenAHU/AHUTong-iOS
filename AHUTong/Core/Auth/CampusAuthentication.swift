import Foundation

enum CampusSessionScope: String, Codable, Hashable, Sendable {
    case academic
    case campusCard
}

struct CampusWebAuthenticationResult: Sendable {
    let credentials: LoginCredentials?
    let cookies: [CampusCookie]
    var graduatePortal: GraduatePortal? = nil

    func sessionCookies(merging existing: [CampusCookie]) -> [CampusCookie] {
        guard graduatePortal != nil else {
            let replacesCAS = cookies.contains {
                $0.name == "CASTGC" && !$0.value.isEmpty
                    && ["one.ahu.edu.cn", "ahu.edu.cn"].contains(CampusCookieJar.domain($0))
            }
            let base = replacesCAS
                ? existing.filter {
                    !($0.name == "CASTGC"
                        && ["one.ahu.edu.cn", "ahu.edu.cn"].contains(CampusCookieJar.domain($0)))
                }
                : existing
            return CampusCookieMerger.merge(existing: base, incoming: cookies)
        }
        // This is a complete verified graduate session. Never resurrect an expired CAS
        // or GMIS cookie from the previous snapshot. Keep unrelated services intact.
        let otherServices = existing.filter {
            !["one.ahu.edu.cn", GraduatePortal.host].contains(CampusCookieJar.domain($0)) && $0.name != "CASTGC"
        }
        let persistent = cookies.filter {
            $0.path?.range(of: "/(S(", options: .caseInsensitive) == nil
        }
        return CampusCookieMerger.merge(existing: otherServices, incoming: persistent)
    }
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
    case deviceRejected
    case credentialsRejected
    case interactionRequired
    case academicFormUnavailable
    case invalidResponse
    case navigationFailed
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
        case .deviceRejected: "校方未通过登录验证，请核对账号和密码，或使用校方网页登录"
        case .credentialsRejected: "账号或密码已失效，请重新登录"
        case .interactionRequired: "校方登录需要您继续操作"
        case .academicFormUnavailable: "教务登录页面暂未就绪，请稍后重试"
        case .invalidResponse: "校方登录页返回了无法识别的结果"
        case .navigationFailed: "校方登录页加载失败，请检查网络"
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

struct CampusCookieJar: Sendable {
    private(set) var values: [CampusCookie]

    init(_ cookies: [CampusCookie]) { values = cookies }

    static func campusCard(_ cookies: [CampusCookie]) -> Self {
        Self(cookies.filter {
            !["CASTGC", "TGC"].contains($0.name) && !$0.value.isEmpty &&
                ["adwmh.ahu.edu.cn", "ahu.edu.cn"].contains(domain($0))
        })
    }

    func attach(to request: inout URLRequest) {
        request.httpShouldHandleCookies = false
        guard let url = request.url else { return }
        let header = values.filter {
            $0.matches(url) && ($0.name != "CASTGC" || url.host == "one.ahu.edu.cn")
        }.sorted { ($0.path?.count ?? 0) > ($1.path?.count ?? 0) }
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        request.setValue(header.isEmpty ? nil : header, forHTTPHeaderField: "Cookie")
    }

    mutating func receive(_ response: HTTPURLResponse, for url: URL) {
        guard let host = url.host?.lowercased(), response.url == url else { return }
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, field in
            if let name = field.key as? String { result[name] = String(describing: field.value) }
        }
        let received = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        CampusCookieResponsePolicy.merge(received, into: &values, identityIsAllowed: { cookie in
            if ["CASTGC", "TGC"].contains(cookie.name), host != "one.ahu.edu.cn" { return false }
            let domain = Self.domain(cookie)
            return domain == host || domain == "ahu.edu.cn" && host.hasSuffix(".ahu.edu.cn")
        })
        // Match the HTTPS-only policy used when importing WebKit cookies.
        values = values.map { cookie in
            guard cookie.secure != true else { return cookie }
            return CampusCookie(name: cookie.name, value: cookie.value, domain: cookie.domain,
                                path: cookie.path, secure: true, httpOnly: cookie.httpOnly)
        }
    }

    static func domain(_ cookie: CampusCookie) -> String {
        cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }
}

enum CampusFormEncoding {
    static func body(_ fields: [String: String]) throws -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = try fields.sorted { $0.key < $1.key }.map { key, value in
            guard let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw CampusWebAuthenticationError.invalidResponse
            }
            return "\(key)=\(escaped)"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }
}
