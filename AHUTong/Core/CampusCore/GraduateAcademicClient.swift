import Foundation
import CommonCrypto

/// One instance per verified student session. All rotated cookies stay in that session.
actor GraduateAcademicClient {
    let portal: GraduatePortal
    private var cookies: AcademicCookies
    private let transport: any NetworkTransport
    private var previousRead: Task<Void, Never>?

    init(portal: GraduatePortal, cookies: [CampusCookie], transport: any NetworkTransport = AcademicHTTPTransport()) {
        self.portal = portal
        self.cookies = AcademicCookies(cookies)
        self.transport = transport
    }

    enum Query: Sendable {
        case terms, schedule(String), grades

        var path: String {
            switch self {
            case .terms: "default/bindterm"
            case .schedule: "pygl/py_kbcx_ew"
            case .grades: "pygl/xscjcx_list"
            }
        }

        var referer: String {
            if case .grades = self { return "pygl/xscjcx" }
            return "pygl/xskbcx"
        }
    }

    func request(_ query: Query) throws -> URLRequest {
        let url = portal.studentRoot.appending(path: query.path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(portal.studentRoot.appending(path: query.referer).absoluteString, forHTTPHeaderField: "Referer")
        cookies.attach(to: &request)
        if case let .schedule(term) = query {
            guard GraduateAcademicParser.validTermCode(term) else { throw CampusCoreError.invalidResponse }
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("kblx=xs&termcode=\(term)".utf8)
        }
        return request
    }

    private func read(_ query: Query) async throws -> Data {
        // Actor methods are reentrant across awaits. A later request must see the earlier Set-Cookie.
        let previous = previousRead
        let read = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await send(query)
        }
        previousRead = Task { _ = await read.result }
        return try await withTaskCancellationHandler {
            try await read.value
        } onCancel: { read.cancel() }
    }

    private func send(_ query: Query) async throws -> Data {
        let request = try request(query)
        let (data, http) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard let url = request.url, http.url == url else {
            throw CampusCoreError.invalidResponse
        }
        if [401, 403, 412].contains(http.statusCode) || (300..<400).contains(http.statusCode) {
            throw CampusCoreError.unauthorized
        }
        guard http.statusCode == 200, data.count <= 4_000_000 else {
            throw CampusCoreError.campus("研究生教务暂不可用，请稍后重试")
        }
        let decoded = try GraduateResponseCodec.decode(data)
        cookies.receive(http, for: url)
        return decoded
    }

    func courses(next: Bool) async throws -> [Course] {
        let term = try GraduateAcademicParser.term(in: await read(.terms), next: next)
        return try GraduateAcademicParser.courses(in: await read(.schedule(term)))
    }

    func grades() async throws -> CampusGradeReport {
        try GraduateAcademicParser.grades(in: await read(.grades))
    }

    static func currentWeek() async throws -> Int {
        let url = URL(string: "https://inchangejiang.cn/open/ahu-week.json")!
        let (data, response) = try await AcademicHTTPTransport().data(for: URLRequest(url: url, timeoutInterval: 8))
        guard response.url == url, response.statusCode == 200, data.count <= 16_384 else {
            throw CampusCoreError.campus("教学周历暂不可用")
        }
        return try GraduateAcademicParser.week(in: data, now: Date())
    }
}

/// Compatibility with GMIS's public rAjax response format, shared with the Android client.
enum GraduateResponseCodec {
    private static func decrypt(_ body: String, key: Data) throws -> Data {
        let encoded = body.filter { !$0.isWhitespace }
        guard let input = Data(base64Encoded: encoded), !input.isEmpty,
              input.count.isMultiple(of: kCCBlockSizeAES128) else { throw CampusCoreError.invalidResponse }
        var output = Data(count: input.count)
        var length = 0
        let result = output.withUnsafeMutableBytes { dest in
            input.withUnsafeBytes { source in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, keyBytes.count, nil, source.baseAddress, source.count,
                            dest.baseAddress, dest.count, &length)
                }
            }
        }
        guard result == kCCSuccess else { throw CampusCoreError.invalidResponse }
        return output.prefix(length)
    }

    static func decode(_ data: Data) throws -> Data {
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        let body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: trim)
        if body.hasPrefix("<") { throw CampusCoreError.unauthorized }
        if body.hasPrefix("[") || body.hasPrefix("{") { return Data(body.utf8) }
        let encoded = body.hasPrefix("\"") ? try JSONDecoder().decode(String.self, from: Data(body.utf8)) : body
        let seed = Data(String("sopthsk!#032IJDS".reversed()).utf8)
        let parts = ["ND7TLBY9Cx/SdS0R/7dqmg==", String("==AVRFTTkU6hlHQpo3Q+3FXZ".reversed()), "2dLxnqs81pKORjc2MlklrQ=="]
        let key = try parts.reduce(Data()) { try $0 + decrypt($1, key: seed) }
        let decoded = try decrypt(encoded, key: key)
        if decoded.first(where: { $0 > 32 }) == Character("<").asciiValue { throw CampusCoreError.unauthorized }
        return decoded
    }
}
