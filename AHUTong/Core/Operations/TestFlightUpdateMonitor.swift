import Foundation

struct TestFlightUpdate: Equatable {
    let message: String
    let destination: URL
    let number: [Int]

    // Compare the marketing version first. Build numbers can restart with a new version.
    private static func number(version: String, build: Int) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard build > 0, (1...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return parts.compactMap { Int($0) } + Array(repeating: 0, count: 3 - parts.count) + [build]
    }

    init?(data: Data, installed: ReleaseDiagnostics) {
        struct Manifest: Decodable {
            let version: String
            let build: Int
            let joinCode: String
        }
        guard data.count <= 2048, let release = try? JSONDecoder().decode(Manifest.self, from: data),
              let currentBuild = Int(installed.build),
              let current = Self.number(version: installed.version, build: currentBuild),
              let latest = Self.number(version: release.version, build: release.build),
              current.lexicographicallyPrecedes(latest),
              release.joinCode.utf8.count == 8,
              release.joinCode.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let url = URL(string: "https://testflight.apple.com/join/\(release.joinCode)") else { return nil }
        number = latest
        destination = url
        message = "安大通 \(release.version) build \(release.build) 已发布。"
    }
}

@MainActor
final class TestFlightUpdateMonitor: ObservableObject {
    private let endpoint = URL(string: "https://openahu.org/ahutong/testflight.json")!
    private let marker = "updates.last-presented-testflight"
    private let transport: any NetworkTransport
    private let defaults: UserDefaults
    private var checking = false
    private var nextCheck = Date.distantPast
    private(set) var available: TestFlightUpdate?

    init(transport: (any NetworkTransport)? = nil, defaults: UserDefaults = .standard) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        self.transport = transport ?? URLSessionTransport(session: URLSession(configuration: configuration))
        self.defaults = defaults
    }

    func check(installed: ReleaseDiagnostics = .current(), now: Date = Date()) async {
        guard !checking, now >= nextCheck else { return }
        available = nil
        checking = true
        defer { checking = false }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("AHUTong-iOS", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await transport.data(for: request)
            try Task.checkCancellation()
            guard response.statusCode == 200, response.url == endpoint else { throw URLError(.badServerResponse) }
            nextCheck = now.addingTimeInterval(3600)
            let last = defaults.array(forKey: marker) as? [Int] ?? []
            available = TestFlightUpdate(data: data, installed: installed).flatMap {
                last.lexicographicallyPrecedes($0.number) ? $0 : nil
            }
        } catch {
            // Navigation can cancel this check. A future foreground attempt must still be able to present.
            if !Task.isCancelled { nextCheck = now.addingTimeInterval(300) }
        }
    }

    func markPresented(_ update: TestFlightUpdate) {
        defaults.set(update.number, forKey: marker)
        available = nil
    }
}
