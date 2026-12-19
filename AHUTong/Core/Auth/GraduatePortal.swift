import Foundation

enum GraduatePortalError: LocalizedError, Equatable {
    case studentRequired
    case noTerm
    case timetableChanged

    var errorDescription: String? {
        switch self {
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

    init?(index: URL) {
        guard Self.trusted(index), let path = URLComponents(url: index, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              path.range(of: #"(?i)^/gmis5/(?:\(S\([A-Za-z0-9_-]{1,128}\)\)/)?student/default/index/?$"#,
                         options: .regularExpression) != nil else { return nil }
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

    // CAS advertises an HTTP service identifier. Upgrade only its GET callback, never the CAS form.
    static func upgradedCallback(_ url: URL?) -> URL? {
        guard let url, url.scheme == "http", url.host?.lowercased() == host,
              url.user == nil, url.password == nil, url.port == nil || url.port == 80,
              url.path.lowercased() == entry.path.lowercased(),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "https"
        parts.port = nil
        return parts.url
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
        return {url: home.URL, student: !!home.body?.innerHTML.trim() && !home.querySelector(invalid)
                && !home.title.includes('错误') && !/教师端|导师端|请选择角色/.test(home.body.innerText)};
      }
      return null;
    })();
    """#
}
