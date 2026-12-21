import Foundation

struct CampusCardCaptchaImage: Sendable {
    let data: Data
    let cookies: [CampusCookie]
}

enum CampusCardCaptchaFetchError: LocalizedError, Equatable, Sendable {
    case missingSchoolSession
    case network
    case redirected
    case status(Int)
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .missingSchoolSession: "校方验证码会话 Cookie 缺失"
        case .network: "校方验证码图片网络请求失败"
        case .redirected: "校方验证码图片请求被重定向"
        case let .status(code): "校方验证码图片返回 HTTP \(code)"
        case .invalidImage: "校方验证码接口未返回有效图片"
        }
    }
}

struct CampusCardCaptchaClient: Sendable {
    static let endpoint = URL(string: "https://adwmh.ahu.edu.cn/remind/authcode")!

    private let session: URLSession

    init(session: URLSession = CampusCardLoginClient.schoolSession) {
        self.session = session
    }

    func fetch(cookies: [CampusCookie]) async throws -> CampusCardCaptchaImage {
        var jar = CampusCookieJar.campusCard(cookies)

        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 10
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        jar.attach(to: &request)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw CampusCardCaptchaFetchError.network
        }
        guard let response = response as? HTTPURLResponse,
              response.url == Self.endpoint else {
            throw CampusCardCaptchaFetchError.redirected
        }
        guard response.statusCode == 200 else {
            if (300..<400).contains(response.statusCode) {
                throw CampusCardCaptchaFetchError.redirected
            }
            throw CampusCardCaptchaFetchError.status(response.statusCode)
        }
        guard data.count <= 256_000, Self.isSupportedImage(data) else {
            throw CampusCardCaptchaFetchError.invalidImage
        }

        jar.receive(response, for: Self.endpoint)
        guard jar.values.contains(where: { $0.matches(CampusCardLoginClient.endpoint) && !$0.value.isEmpty }) else {
            throw CampusCardCaptchaFetchError.missingSchoolSession
        }
        return CampusCardCaptchaImage(data: data, cookies: jar.values)
    }

    private static func isSupportedImage(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return true }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) {
            return true
        }
        return bytes.count >= 12
            && bytes.starts(with: Array("RIFF".utf8))
            && Array(bytes[8..<12]) == Array("WEBP".utf8)
    }
}
