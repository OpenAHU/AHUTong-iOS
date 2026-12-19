#if !LOCAL_SCHEDULE
import CryptoKit
import Foundation

/// Widget extensions can run without a shared app group. Redeem a short code once,
/// then keep only the display snapshot in the extension's protected container.
actor WidgetShareStore {
    static let shared = WidgetShareStore()
    private let folder: URL
    private let client: ScheduleShareClient

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "ScheduleShares"),
         client: ScheduleShareClient = ScheduleShareClient()) {
        self.folder = folder
        self.client = client
    }

    func snapshot(for text: String?, now: Date = Date(),
                  shared: @Sendable () -> ScheduleWidgetSnapshot = ScheduleWidgetSnapshotStore.loadSharedSnapshot) async -> ScheduleWidgetSnapshot {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return shared() }
        if text.hasPrefix("AHU1.") {
            return WidgetScheduleCode.snapshot(for: text, shared: shared)
        }
        guard let code = ScheduleShareCode.extract(text) else { return .unavailable(.invalidImport) }
        let hash = SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: hash + ".json")
        if let data = try? Data(contentsOf: file),
           let cached = try? JSONDecoder().decode(ScheduleWidgetSnapshot.self, from: data) {
            return cached
        }
        do {
            let payload = try await client.fetch(code)
            let snapshot = try payload.widgetSnapshot(now: now, shared: shared)
            guard snapshot.resolved(at: now).status != .expired else { return .unavailable(.expired) }
            try save(snapshot, at: file, now: now)
            return snapshot
        } catch ScheduleShareError.expired, ScheduleShareError.invalidSchedule, ScheduleShareError.mismatch {
            return .unavailable(.invalidImport)
        } catch {
            return .unavailable(.importUnavailable)
        }
    }

    private func save(_ snapshot: ScheduleWidgetSnapshot, at file: URL, now: Date) throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var directory = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        if let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for entry in entries where entry.pathExtension == "json" {
                if let date = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   now.timeIntervalSince(date) > 140 * 86400 {
                    try? files.removeItem(at: entry)
                }
            }
        }
    }
}
#endif
