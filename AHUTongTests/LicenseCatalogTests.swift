import XCTest
@testable import AHUTong

final class LicenseCatalogTests: XCTestCase {
    func testThirdPartyDependenciesProvideOfflineAttribution() throws {
        XCTAssertEqual(IOSLicenseCatalog.entries.last?.name, "holiday-cn")
        for name in ["Material Icons", "Sentry SDK 9.31.0", "ZIPFoundation 0.9.21", "holiday-cn"] {
            let entry = try XCTUnwrap(IOSLicenseCatalog.entries.first { $0.name == name })
            for resource in entry.bundledDocuments {
                let url = try XCTUnwrap(
                    Bundle.main.url(forResource: resource, withExtension: nil),
                    "Missing bundled attribution: \(resource)"
                )
                XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).isEmpty)
            }
        }
    }
}
