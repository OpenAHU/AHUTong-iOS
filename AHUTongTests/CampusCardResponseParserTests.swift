import XCTest
@testable import AHUTong

final class CampusCardResponseParserTests: XCTestCase {
    @MainActor
    func testBalanceCacheKeyIsStableAndDoesNotExposeStudentID() {
        let studentID = "AB220001"
        let key = CampusCardViewModel.cacheKey(for: studentID)

        XCTAssertEqual(key, CampusCardViewModel.cacheKey(for: studentID))
        XCTAssertFalse(key.contains(studentID))
        XCTAssertEqual(key.count, "campus-card.balance.".count + 64)
    }

    func testParsesAndroidBalanceEnvelope() throws {
        let data = Data(#"{"code":10000,"msg":"success","object":126.35}"#.utf8)
        XCTAssertEqual(try CampusCardResponseParser().balance(from: data), 126.35, accuracy: 0.001)
    }

    func testRejectsCampusCardFailureEnvelope() {
        let data = Data(#"{"code":50000,"msg":"登录已过期","object":null}"#.utf8)
        XCTAssertThrowsError(try CampusCardResponseParser().balance(from: data)) {
            XCTAssertEqual($0 as? CampusCoreError, .unauthorized)
        }
        let busy = Data(#"{"code":50000,"msg":"服务繁忙"}"#.utf8)
        XCTAssertThrowsError(try CampusCardResponseParser().balance(from: busy)) {
            XCTAssertEqual($0 as? CampusCoreError, .campus("服务繁忙"))
        }
    }
}
