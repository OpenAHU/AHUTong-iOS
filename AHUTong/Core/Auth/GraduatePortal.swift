import Foundation

enum GraduatePortalError: LocalizedError, Equatable {
    case redirectFailed
    case service(Int)
    case loadFailed(Int)
    case verificationRequired
    case studentRequired
    case noTerm
    case timetableChanged

    var errorDescription: String? {
        switch self {
        case .redirectFailed: "研究生教务跳转未完成，请重新打开研究生登录"
        case .service(let status): "研究生登录服务暂不可用（HTTP \(status)），请稍后重试"
        case .loadFailed(let code): "研究生登录页未能载入（\(code)），请重新尝试"
        case .verificationRequired: "需要校方验证，请在「设置」中重新登录，选择「研究生登录」和「校方网页登录」"
        case .studentRequired: "未能确认研究生教务身份，请确认该账号能进入学生端后重试"
        case .noTerm: "研究生教务暂未提供该学期课表"
        case .timetableChanged: "部分课程缺少有效周次或节次，请在研究生教务核对课表"
        }
    }
}

/// GMIS may include an ASP.NET session identifier in the path. Keep it in memory only.
struct GraduatePortal: Sendable {
    static let host = "gmis.ahu.edu.cn"
    static let entry = URL(string: "https://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx")!
    let studentRoot: URL

    // GMIS also supports cookieless ASP.NET sessions, identified by the verified path.
    var hasSessionPath: Bool {
        studentRoot.path.range(of: "/(S(", options: .caseInsensitive) != nil
    }

    private enum Route: String {
        case callback = "oauthLogin/ahdx"
        case index = "student/default/index"
    }

    private static func matches(_ path: String, _ route: Route) -> Bool {
        path.range(of: #"(?i)^/gmis5/(?:\(S\([A-Za-z0-9_-]{1,128}\)\)/)?\#(route.rawValue)/?$"#,
                   options: .regularExpression) != nil
    }

    static func isCallback(_ url: URL) -> Bool {
        trusted(url) && matches(url.path(percentEncoded: true), .callback)
    }

    init?(index: URL) {
        let path = index.path(percentEncoded: true)
        guard Self.trusted(index), Self.matches(path, .index) else { return nil }
        var root = URLComponents()
        root.scheme = "https"
        root.host = Self.host
        root.percentEncodedPath = path.split(separator: "/").dropLast(2).reduce("") { $0 + "/" + $1 }
        guard let url = root.url else { return nil }
        studentRoot = url
    }

    private static func trusted(_ url: URL) -> Bool {
        url.host?.lowercased() == host && url.scheme == "https" && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil
    }

    func accepts(home: URL) -> Bool {
        Self.trusted(home) && home.path == studentRoot.appending(path: "default/home").path
    }

    // Preserve the CAS service identifier and the exact query when upgrading a GMIS redirect.
    static func upgradedCallback(_ url: URL?) -> URL? {
        guard let url, url.scheme == "http", url.host?.lowercased() == host,
              url.user == nil, url.password == nil, url.port == nil || url.port == 80,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              matches(parts.percentEncodedPath, .callback) || matches(parts.percentEncodedPath, .index) else { return nil }
        parts.scheme = "https"
        parts.port = nil
        return parts.url
    }

    // Known CAS landing pages can interpose a device or account guide after sign-in.
    static func isCASLanding(_ url: URL) -> Bool {
        guard url.host?.lowercased() == "one.ahu.edu.cn",
              CampusWebNavigationPolicy.isAllowed(url, scope: .academic) else { return false }
        switch url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
        case "tp_tpass/h5":
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
                $0.name == "act" && $0.value == "tpass/guide"
            } == true
        case "tp_tpass/tpass/guide", "tp_tpass/view", "tp_up/view", "tp_up/portal/viewhome": return true
        default: return false
        }
    }

    static func shouldTryAfterUndergraduate(_ url: URL, status: Int) -> Bool {
        guard url.host == "jw.ahu.edu.cn", CampusWebNavigationPolicy.isAllowed(url, scope: .academic) else { return false }
        return [401, 403, 412].contains(status)
            || (200..<300).contains(status) && ["/student/sso/error", "/student/error", "/error"].contains(url.path)
    }

    static let homeEvidenceScript = #"""
    (() => {
      const invalid = 'input[type=password],form#loginForm,#errorInfo';
      if (document.title.trim() !== '学生端' || document.querySelector(invalid)) return null;
      for (const frame of document.querySelectorAll('iframe[src],frame[src]')) {
        const home = frame.contentDocument;
        if (!home || !/\/student\/default\/home\/?$/i.test(home.location.pathname)) continue;
        if (home.readyState === 'loading' || !home.body?.innerHTML.trim()) continue;
        return {url: home.URL, student: !home.querySelector(invalid)
                && !home.title.includes('错误') && !/教师端|导师端|请选择角色/.test(home.body.innerText)};
      }
      return null;
    })();
    """#
}
