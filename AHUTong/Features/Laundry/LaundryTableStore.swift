import Foundation

/// Three-layer Qingyuan laundry device table:
/// 1. Cached `Application Support/AHUTong/Laundry/table.json`
/// 2. Bundled `LaundryRooms.json` baseline
/// 3. Remote `https://openahu.org/download/laundry/table.json` with ETag/304 (version monotonic)
actor LaundryTableStore {
    static let shared = LaundryTableStore()
    static let remoteURL = URL(string: "https://openahu.org/download/laundry/table.json")!
    static let etagKey = "laundry.table.etag.v1"
    static let checkInterval: TimeInterval = 60

    private let transport: any NetworkTransport
    private let cacheURL: URL
    private let defaults: UserDefaults
    private var cachedDirectory: LaundryDirectory?
    private var lastCheck: Date?

    init(
        transport: (any NetworkTransport)? = nil,
        cacheURL: URL = URL.applicationSupportDirectory
            .appendingPathComponent("AHUTong", isDirectory: true)
            .appendingPathComponent("Laundry", isDirectory: true)
            .appendingPathComponent("table.json"),
        defaults: UserDefaults = AppRuntime.sessionDefaults
    ) {
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 25
            self.transport = LaundryURLSessionTransport(session: URLSession(configuration: configuration))
        }
        self.cacheURL = cacheURL
        self.defaults = defaults
    }

    func loadLocal() throws -> LaundryDirectory {
        if let cachedDirectory { return cachedDirectory }
        let stored = (try? Data(contentsOf: cacheURL))
            .flatMap { try? JSONDecoder().decode(LaundryDirectory.self, from: $0) }
            .flatMap { $0.parks.isEmpty ? nil : $0 }
        let bundled = try? LaundryDirectory.bundled()

        let chosen: LaundryDirectory
        if let stored, let bundled {
            chosen = stored.effectiveVersion >= bundled.effectiveVersion ? stored : bundled
        } else if let bundled {
            chosen = bundled
        } else if let stored {
            chosen = stored
        } else {
            throw CampusWebError.invalidResponse
        }
        cachedDirectory = chosen
        return chosen
    }

    /// Returns an upgraded directory when a newer non-empty table is downloaded; nil on 304/throttled/unchanged/failure.
    func refreshIfNeeded(force: Bool = false, now: Date = .now) async -> LaundryDirectory? {
        if !force, let lastCheck, now.timeIntervalSince(lastCheck) < Self.checkInterval {
            return nil
        }
        lastCheck = now
        let current = try? loadLocal()
        let etag = defaults.string(forKey: Self.etagKey)

        var responseData: Data?
        var responseETag: String?
        for attempt in 0...1 {
            do {
                var request = URLRequest(url: Self.remoteURL, timeoutInterval: 20)
                request.httpMethod = "GET"
                request.httpShouldHandleCookies = false
                if let etag, !etag.isEmpty {
                    request.setValue(etag, forHTTPHeaderField: "If-None-Match")
                }
                let (data, response) = try await transport.data(for: request)
                if response.statusCode == 304 {
                    return nil
                }
                guard (200..<300).contains(response.statusCode) else {
                    if attempt == 0 { continue }
                    return nil
                }
                responseData = data
                responseETag = response.value(forHTTPHeaderField: "ETag")
                break
            } catch {
                if attempt == 0 { continue }
                return nil
            }
        }

        guard let responseData,
              let fresh = try? JSONDecoder().decode(LaundryDirectory.self, from: responseData),
              !fresh.parks.isEmpty else {
            return nil
        }

        if let current, fresh.effectiveVersion <= current.effectiveVersion {
            // Persist ETag even when version is unchanged so subsequent checks hit 304.
            if let responseETag, !responseETag.isEmpty {
                defaults.set(responseETag, forKey: Self.etagKey)
            }
            return nil
        }

        cachedDirectory = fresh
        persist(data: responseData, etag: responseETag)
        return fresh
    }

    private func persist(data: Data, etag: String?) {
        let folder = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
        if let etag, !etag.isEmpty {
            defaults.set(etag, forKey: Self.etagKey)
        }
    }
}

final class LaundryURLSessionTransport: NetworkTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CampusWebError.invalidResponse
        }
        return (data, http)
    }
}
