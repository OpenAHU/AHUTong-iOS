import CryptoKit
import Foundation
import Security
import ZIPFoundation

enum ReportAssetError: Error {
    case unavailable, invalidPackage
}

struct ReportManifest: Decodable, Sendable {
    let schemaVersion: Int
    let version: Int
    let year: Int
    let entry: String
    let packageUrl: URL
    let size: Int
    let sha256: String
    let minAppBuild: Int?
    let maxAppBuild: Int?
    let cipher: String?
    let iv: Data?
    let keyUrl: URL?

    static func safePath(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("\\") && !path.contains("\0")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "ahutongassests.muxyang.com"
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    func accepts(build: Int) -> Bool {
        guard schemaVersion == 1, version > 0, (2020...2100).contains(year),
              Self.safePath(entry), entry.hasSuffix(".html"), Self.allowed(packageUrl),
              (1...20 * 1024 * 1024).contains(size), sha256.utf8.count == 64,
              minAppBuild.map({ build >= $0 }) ?? true, maxAppBuild.map({ build <= $0 }) ?? true else { return false }
        if cipher == "aes-256-gcm" {
            return iv?.count == 12 && keyUrl.map(Self.allowed) == true
        }
        return cipher == nil || cipher == "none"
    }

    static func verified(_ raw: Data, signature: Data, build: Int) throws -> Self {
        guard let url = Bundle.main.url(forResource: "annual_report_public_key", withExtension: "pem"),
              let der = Data(base64Encoded: try String(contentsOf: url, encoding: .utf8)
                .split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()),
              let key = SecKeyCreateWithData(try RSAPublicKey.rawKey(in: der) as CFData,
                    [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, raw as CFData, signature as CFData, nil)
        else { throw ReportAssetError.invalidPackage }
        let manifest = try JSONDecoder().decode(Self.self, from: raw)
        guard manifest.accepts(build: build) else { throw ReportAssetError.invalidPackage }
        return manifest
    }

    func verifyArchive(_ data: Data) throws {
        guard data.count == size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256
        else { throw ReportAssetError.invalidPackage }
    }
}

private final class ReportRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Public resources never receive the campus cookie jar or enter diagnostic request logs.
actor AnnualReportResources {
    struct Page: Sendable {
        let year: Int
        let entry: URL
        let directory: URL
    }

    static let shared = AnnualReportResources()
    static let root = URL.cachesDirectory.appending(path: "AHUTong-Annual", directoryHint: .isDirectory)
    private let session: URLSession
    private var checked: Date?
    private var enabled = false
    private let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 35
        session = URLSession(configuration: config, delegate: ReportRedirectBlocker(), delegateQueue: nil)
    }

    private func fetch(_ url: URL, maximum: Int, timeout: TimeInterval = 4) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        let (stream, response) = try await session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              response.expectedContentLength <= maximum else { throw ReportAssetError.unavailable }
        var data = Data()
        data.reserveCapacity(min(maximum, max(0, Int(response.expectedContentLength))))
        for try await byte in stream {
            guard data.count < maximum else { throw ReportAssetError.invalidPackage }
            data.append(byte)
        }
        return data
    }

    func entryEnabled() async -> Bool {
        struct Response: Decodable {
            struct Switch: Decodable { let enabled: Bool? }
            let features: [String: Switch]
        }
        if let checked, Date().timeIntervalSince(checked) < 300 { return enabled }
        do {
            let raw = try await fetch(URL(string: "https://openahu.org/api/feature_control")!, maximum: 65_536)
            let flags = try JSONDecoder().decode(Response.self, from: raw).features
            enabled = (flags["annual_report_ios"] ?? flags["annual_report"])?.enabled == true
            checked = Date()
            UserDefaults.standard.set(enabled, forKey: "annual.entry")
        } catch {
            enabled = UserDefaults.standard.bool(forKey: "annual.entry")
        }
        return enabled
    }

    private struct Cached: Codable {
        let raw: Data
        let signature: Data
        let zip: Data
    }

    private func archive(_ m: ReportManifest, stamp: URLQueryItem) async throws -> Data {
        if m.cipher == "aes-256-gcm", let url = m.keyUrl, let iv = m.iv {
            struct Key: Decodable { let key: Data }
            let body = try await fetch(url.appending(queryItems: [stamp]), maximum: 4096)
            let key = try JSONDecoder().decode(Key.self, from: body).key
            guard key.count == 32 else { throw ReportAssetError.invalidPackage }
            let data = try await fetch(m.packageUrl, maximum: m.size + 16, timeout: 25)
            guard data.count == m.size + 16 else { throw ReportAssetError.invalidPackage }
            let sealed = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: data.prefix(m.size), tag: data.suffix(16))
            return try AES.GCM.open(sealed, using: SymmetricKey(data: key))
        }
        return try await fetch(m.packageUrl, maximum: m.size, timeout: 25)
    }

    func resolve() async throws -> Page {
        let root = Self.root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cachedURL = root.appending(path: "verified.plist")
        let cached = try? PropertyListDecoder().decode(Cached.self, from: Data(contentsOf: cachedURL))
        let previous = cached.flatMap { try? ReportManifest.verified($0.raw, signature: $0.signature, build: build) }
        do {
            let base = URL(string: "https://ahutongassests.muxyang.com/manifest.json")!
            let stamp = URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970 * 1000)))
            async let manifest = fetch(base.appending(queryItems: [stamp]), maximum: 65_536)
            async let signed = fetch(base.appendingPathExtension("sig").appending(queryItems: [stamp]), maximum: 2048)
            let (raw, sig) = try await (manifest, signed)
            let m = try ReportManifest.verified(raw, signature: sig, build: build)
            let zip: Data
            if let cached, let previous, previous.version >= m.version, (try? previous.verifyArchive(cached.zip)) != nil {
                return try Self.unpack(cached.zip, manifest: previous, root: root)
            }
            zip = try await archive(m, stamp: stamp)
            try Task.checkCancellation()
            let page = try Self.unpack(zip, manifest: m, root: root)
            let value = Cached(raw: raw, signature: sig, zip: zip)
            try? PropertyListEncoder().encode(value).write(to: cachedURL, options: [.atomic, .completeFileProtection])
            return page
        } catch {
            try Task.checkCancellation()
            guard let cached, let previous else { throw error }
            return try Self.unpack(cached.zip, manifest: previous, root: root)
        }
    }

    static func unpack(_ zip: Data, manifest: ReportManifest, root: URL) throws -> Page {
        try manifest.verifyArchive(zip)
        let archive = try Archive(data: zip, accessMode: .read)
        let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            var remaining = 60 * 1024 * 1024
            var files = Set<String>()
            for (index, entry) in archive.enumerated() {
                try Task.checkCancellation()
                guard index < 2000, entry.type != .symlink else { throw ReportAssetError.invalidPackage }
                if entry.type == .directory { continue }
                var path = entry.path
                while path.hasPrefix("./") { path.removeFirst(2) }
                guard ReportManifest.safePath(path), files.insert(path.lowercased()).inserted,
                      entry.uncompressedSize <= UInt64(remaining) else { throw ReportAssetError.invalidPackage }
                let target = directory.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                var bytes = Data()
                let crc = try archive.extract(entry) { chunk in
                    guard chunk.count <= remaining else { throw ReportAssetError.invalidPackage }
                    remaining -= chunk.count
                    bytes.append(chunk)
                }
                guard crc == entry.checksum, bytes.count == entry.uncompressedSize else { throw ReportAssetError.invalidPackage }
                try bytes.write(to: target, options: .withoutOverwriting)
            }
            let url = directory.appendingPathComponent(manifest.entry)
            guard files.contains(manifest.entry.lowercased()), FileManager.default.fileExists(atPath: url.path)
            else { throw ReportAssetError.invalidPackage }
            return Page(year: manifest.year, entry: url, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
