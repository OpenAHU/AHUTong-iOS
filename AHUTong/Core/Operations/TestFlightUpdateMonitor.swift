import SwiftUI

struct TestFlightManifest: Codable, Sendable {
    let version: String
    let build: Int
    let joinCode: String

    var number: [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard build > 0, (1...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return parts.compactMap { Int($0) } + Array(repeating: 0, count: 3 - parts.count) + [build]
    }

    var hasInvite: Bool {
        joinCode.utf8.count == 8 && joinCode.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func parse(_ data: Data) -> Self? {
        guard data.count <= 2048, let value = try? JSONDecoder().decode(Self.self, from: data),
              value.number != nil, value.joinCode.isEmpty || value.hasInvite else { return nil }
        return value
    }
}

extension ReleaseDiagnostics {
    // The side-by-side alpha has a separate bundle version. Compare its source build to the TF channel.
    static func testFlightBaseline(bundle: Bundle = .main) -> Self {
        #if AHUTONG_ALPHA
        if let version = bundle.object(forInfoDictionaryKey: "AHUTongTestFlightVersion") as? String,
           let build = bundle.object(forInfoDictionaryKey: "AHUTongTestFlightBuild") as? String {
            return .init(version: version, build: build)
        }
        #endif
        return current(bundle: bundle)
    }

    var testFlightNumber: [Int]? {
        guard let build = Int(build) else { return nil }
        return TestFlightManifest(version: version, build: build, joinCode: "").number
    }
}

struct TestFlightUpdate: Equatable, Sendable {
    let message: String
    let destination: URL
    let number: [Int]
    let simulated: Bool

    init?(data: Data, installed: ReleaseDiagnostics) {
        guard let manifest = TestFlightManifest.parse(data) else { return nil }
        self.init(manifest, installed: installed)
    }

    // A new marketing version can restart at build 1.
    init?(_ release: TestFlightManifest, installed: ReleaseDiagnostics, simulated: Bool = false) {
        guard let current = installed.testFlightNumber,
              let latest = release.number, current.lexicographicallyPrecedes(latest),
              let url = URL(string: "https://testflight.apple.com/") else { return nil }
        if !simulated && !release.hasInvite { return nil }
        number = latest
        self.simulated = simulated
        destination = simulated ? url : url.appending(path: "join").appending(path: release.joinCode)
        message = (simulated ? "【模拟】" : "") + "安大通 \(release.version) build \(release.build) 已发布。"
    }

    #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
    static func preview(installed: ReleaseDiagnostics = .current()) -> Self? {
        guard let build = Int(installed.build), build < Int.max else { return nil }
        return Self(.init(version: installed.version, build: build + 1, joinCode: ""), installed: installed, simulated: true)
    }
    #endif
}

struct TestFlightPrompt: ViewModifier {
    @Binding var update: TestFlightUpdate?
    var acknowledged: (TestFlightUpdate) -> Void = { _ in }
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert("有可用更新", isPresented: Binding(
            get: { update != nil }, set: { if !$0 { update = nil } }
        ), presenting: update) { item in
            Button("前往 TestFlight") {
                acknowledged(item)
                openURL(item.destination)
            }
            Button("暂不更新", role: .cancel) { acknowledged(item) }
        } message: { item in Text(item.message) }
    }
}

@MainActor
final class TestFlightUpdateMonitor: ObservableObject {
    private let endpoint: URL
    private let marker = "updates.last-presented-testflight"
    private let transport: any NetworkTransport
    private let defaults: UserDefaults
    private var checking = false
    private var nextCheck = Date.distantPast
    private(set) var available: TestFlightUpdate?

    init(transport: (any NetworkTransport)? = nil, defaults: UserDefaults = .standard,
         service: NoticeSubscriptions? = NoticeSubscriptions.configured) {
        endpoint = service?.manifestURL ?? URL(string: "https://openahu.org/ahutong/testflight.json")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        self.transport = transport ?? URLSessionTransport(session: URLSession(configuration: configuration))
        self.defaults = defaults
    }

    func fetchManifest() async throws -> TestFlightManifest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpShouldHandleCookies = false
        request.setValue("AHUTong-iOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard response.url == endpoint else { throw URLError(.badServerResponse) }
        guard response.statusCode == 200 else { throw NetworkError.unacceptableStatusCode(response.statusCode) }
        guard let value = TestFlightManifest.parse(data) else { throw URLError(.cannotParseResponse) }
        return value
    }

    func check(installed: ReleaseDiagnostics = .testFlightBaseline(), now: Date = Date()) async {
        guard !checking, now >= nextCheck else { return }
        checking = true
        defer { checking = false }
        do {
            let manifest = try await fetchManifest()
            nextCheck = now.addingTimeInterval(3600)
            let last = defaults.array(forKey: marker) as? [Int] ?? []
            available = TestFlightUpdate(manifest, installed: installed).flatMap {
                last.lexicographicallyPrecedes($0.number) ? $0 : nil
            }
        } catch {
            // A cancelled navigation must not consume the next foreground opportunity.
            if !Task.isCancelled { nextCheck = now.addingTimeInterval(300) }
        }
    }

    // Resolve the current group link again. A notification may outlive its build.
    func resolvePush(_ number: [Int], installed: ReleaseDiagnostics = .testFlightBaseline(),
                     userTapped: Bool) async throws -> TestFlightUpdate? {
        guard let current = installed.testFlightNumber, current.lexicographicallyPrecedes(number) else { return nil }
        let release = try await fetchManifest()
        guard let update = TestFlightUpdate(release, installed: installed),
              !update.number.lexicographicallyPrecedes(number) else { return nil }
        let last = defaults.array(forKey: marker) as? [Int] ?? []
        return userTapped || last.lexicographicallyPrecedes(update.number) ? update : nil
    }

    func markPresented(_ update: TestFlightUpdate) {
        guard !update.simulated else { return }
        let last = defaults.array(forKey: marker) as? [Int] ?? []
        if last.lexicographicallyPrecedes(update.number) { defaults.set(update.number, forKey: marker) }
        if let available, !update.number.lexicographicallyPrecedes(available.number) { self.available = nil }
    }
}
