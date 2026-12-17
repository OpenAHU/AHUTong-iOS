import Foundation
import XCTest
@testable import AHUTong

final class CampusCardValidationTests: XCTestCase {
    func testRenewalValidationUsesQRCodeWithoutWaitingForBalance() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        QRValidationURLProtocol.state.reset(payload: "RENEWED-QR")
        let api = RustCampusCoreAPI(session: session)

        try await api.validateSession(scope: .campusCard)

        XCTAssertEqual(QRValidationURLProtocol.state.paths(), ["/ycard/qrcode"])
    }

    func testRenewalValidationRejectsEmptyPaymentCode() async {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        QRValidationURLProtocol.state.reset(payload: "")
        let api = RustCampusCoreAPI(session: session)

        do {
            try await api.validateSession(scope: .campusCard)
            XCTFail("空付款码不能证明会话已恢复")
        } catch {
            XCTAssertEqual(error as? CampusCoreError, .invalidResponse)
        }
        XCTAssertEqual(QRValidationURLProtocol.state.paths(), ["/ycard/qrcode"])
    }

    func testInterruptedLocalReadRecoversOnceWithoutReauthentication() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        QRValidationURLProtocol.state.reset(payload: "RECOVERED", errors: [.cannotConnectToHost])
        let api = RustCampusCoreAPI(session: session)
        try await api.validateSession(scope: .campusCard)
        XCTAssertEqual(QRValidationURLProtocol.state.paths(), ["/ycard/qrcode", "/ycard/qrcode"])
    }

    func testLocalFailureDoesNotLoopOrReplayPost() async {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let api = RustCampusCoreAPI(session: session)
        QRValidationURLProtocol.state.reset(payload: "", errors: [.networkConnectionLost, .networkConnectionLost])
        do {
            try await api.validateSession(scope: .campusCard)
            XCTFail("A second disconnect must reach the caller")
        } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        XCTAssertEqual(QRValidationURLProtocol.state.paths().count, 2)
        QRValidationURLProtocol.state.reset(payload: "", errors: [.networkConnectionLost])
        do {
            _ = try await api.cardAccessToken()
            XCTFail("Transport recovery must not repeat a POST")
        } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        XCTAssertEqual(QRValidationURLProtocol.state.paths(), ["/ycard/refresh_token"])
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QRValidationURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class QRValidationURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = QRValidationState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? ""
        let (payload, error) = Self.state.record(path: path)
        if let error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        // Any attempt to use the balance endpoint fails, just like a weak-network timeout.
        guard path == "/ycard/qrcode", let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let data = try! JSONSerialization.data(withJSONObject: ["code": 10000, "object": payload])
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class QRValidationState: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedPaths: [String] = []
    private var payload = ""
    private var errors: [URLError.Code] = []
    func reset(payload: String, errors: [URLError.Code] = []) {
        lock.withLock {
            self.payload = payload
            self.errors = errors
            recordedPaths = []
        }
    }
    func record(path: String) -> (String, URLError.Code?) {
        lock.withLock {
            recordedPaths.append(path)
            return (payload, errors.isEmpty ? nil : errors.removeFirst())
        }
    }
    func paths() -> [String] { lock.withLock { recordedPaths } }
}
