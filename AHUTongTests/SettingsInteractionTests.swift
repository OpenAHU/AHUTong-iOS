import XCTest
@testable import AHUTong

final class SettingsInteractionTests: XCTestCase {
    func testCampusBuildsHaveMatchingBundledReleaseNotes() throws {
        let bundle = Bundle.main
        let version = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "AHUTongTestFlightVersion") as? String)
        let build = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "AHUTongTestFlightBuild") as? String)
        let latest = try XCTUnwrap(Int(build))
        guard latest >= 2 else { return }
        for number in 2...latest {
            let name = "TestFlight-\(version)-\(number)-zh-Hans"
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "txt"), name)
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(text.split(separator: "\n").first.map(String.init), "build \(number)")
            let sections = text.components(separatedBy: "\n\n").dropFirst()
            XCTAssertFalse(sections.isEmpty, name)
            for section in sections {
                let items = section.split(separator: "\n").dropFirst()
                XCTAssertFalse(items.isEmpty, name)
                for (index, item) in items.enumerated() {
                    XCTAssertTrue(item.hasPrefix("\(index + 1). "), name)
                }
            }
        }
    }

    func testAccountPreferenceKeysDoNotExposeOrCrossUsers() {
        let firstKey = AccountPreferenceKey.make(
            "payment.cmb-card-recharge-preferred",
            userID: "student-a"
        )
        let secondKey = AccountPreferenceKey.make(
            "payment.cmb-card-recharge-preferred",
            userID: "student-b"
        )
        XCTAssertNotEqual(firstKey, secondKey)
        XCTAssertFalse(firstKey.contains("student-a"))
    }

    func testRetiredEvaluationPreferencesAreRemoved() throws {
        let suite = "retired-preferences-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scopedKey = AccountPreferenceKey.make("evaluation.preset.v1", userID: "student-a")
        defaults.set(Data("legacy".utf8), forKey: scopedKey)
        defaults.set(Data("legacy".utf8), forKey: "evaluation.preset.v1")
        defaults.set(true, forKey: "unrelated")

        RetiredPreferenceCleaner.clean(defaults: defaults)

        XCTAssertNil(defaults.data(forKey: scopedKey))
        XCTAssertNil(defaults.data(forKey: "evaluation.preset.v1"))
        XCTAssertTrue(defaults.bool(forKey: "unrelated"))
    }

    func testRetiredDemoSwitchAndFixedClockAreRemovedWithoutTouchingSchedule() throws {
        let suite = "retired-demo-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "debug.mock.enabled")
        defaults.set("loading", forKey: "debug.mock.scenario")
        defaults.set(1_784_023_200, forKey: "debug.mock.time")
        defaults.set("{}", forKey: "debug.mock.endpoint.schedule")
        defaults.set("enabled", forKey: "debug.gray.home_edit")
        defaults.set(true, forKey: "schedule.show-all")

        RetiredPreferenceCleaner.clean(defaults: defaults)

        XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("debug.") })
        XCTAssertTrue(defaults.bool(forKey: "schedule.show-all"))
    }
}
