import Foundation

protocol NetworkTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: NetworkTransport {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        #if LOCAL_SCHEDULE
        let (data, response) = try await session.data(for: request)
        #else
        let (data, response) = try await session.diagnosticData(for: request)
        #endif
        guard let response = response as? HTTPURLResponse else {
            throw NetworkError.nonHTTPResponse
        }
        return (data, response)
    }
}

enum NetworkError: Error, Equatable, Sendable {
    case invalidURL
    case nonHTTPResponse
    case unacceptableStatusCode(Int)
    case decodingFailed
}
