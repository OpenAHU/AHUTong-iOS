import UIKit
import XCTest
@testable import AHUTong

@MainActor
final class AppDataCleanerTests: XCTestCase {
    func testFullResetRemovesAppPhotoAndPreferencesButKeepsSourceAndPendingOrder() throws {
        let suite = "reset-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let background = folder.appendingPathComponent("Background")
        try FileManager.default.createDirectory(at: background, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("original.jpg")
        let copy = background.appendingPathComponent("photo.jpg")
        let fixture = try XCTUnwrap(UIImage(named: "AppMark")?.jpegData(compressionQuality: 0.85))
        try fixture.write(to: original)
        try fixture.write(to: copy)
        let store = AppBackgroundStore(defaults: defaults, directory: background)
        XCTAssertNotNil(store.image)
        let keys = ["appearance.mode", "appearance.componentOptimization", "theme.color", "diagnostics.installation-id",
                    "diagnostics.dau-day", "schedule.sunday-first", "weather.show-on-home", "background.motion",
                    "background.adjustments.v1", "experience.schedule.snapshot.v1", "campus-card.balance.mock.updatedAt",
                    AccountPreferenceKey.make("payment.electricity-charge-history.v1", userID: "fixture")]
        for key in keys { defaults.set("fixture", forKey: key) }
        defaults.set(true, forKey: "payments.pending-order.fixture")
        defaults.set(true, forKey: "unrelated")
        AppDataCleaner.clearPreferences(defaults, fullReset: false)
        XCTAssertNotNil(defaults.object(forKey: "theme.color"))
        XCTAssertNotNil(defaults.object(forKey: "background.adjustments.v1"))
        try store.clear()
        AppDataCleaner.clearPreferences(defaults, fullReset: true)
        XCTAssertEqual(try Data(contentsOf: original), fixture)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertNil(store.image)
        XCTAssertNil(AppBackgroundStore(defaults: defaults, directory: background).image)
        for key in keys { XCTAssertNil(defaults.object(forKey: key), key) }
        XCTAssertTrue(defaults.bool(forKey: "payments.pending-order.fixture"))
        XCTAssertTrue(defaults.bool(forKey: "unrelated"))
    }

    func testCleanupRemovesOwnedFilesAndPreservesPaymentJournal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let managed = ["Cache", "Repository", "SchoolCalendar", "AHUTong-Mail", "feedback-exports"]
        for name in managed + ["PaymentTransactions", "unrelated"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        for _ in 1...2 {
            XCTAssertTrue(AppDataCleaner.removeFiles(support: folder, temporary: folder, fullReset: true).isEmpty)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["PaymentTransactions", "unrelated"])
    }

    func testResetClearsCredentialsForAllAppAccountsAndMailSession() async throws {
        let storage = InMemorySecureStore()
        let credentials = CredentialStore(secureStore: storage)
        try await credentials.save(.init(studentID: "fixture-a", password: "fake"))
        try await credentials.save(.init(studentID: "fixture-b", password: "fake"))
        try await storage.set(Data("fixture".utf8), forAccount: StudentMailRoutes.secureAccount)
        try await credentials.removeAllCredentials()
        let first = try await credentials.credentials(for: "fixture-a")
        let second = try await credentials.credentials(for: "fixture-b")
        let mail = try await storage.data(forAccount: StudentMailRoutes.secureAccount)
        XCTAssertNil(first)
        XCTAssertNil(second)
        XCTAssertNil(mail)
    }
}
