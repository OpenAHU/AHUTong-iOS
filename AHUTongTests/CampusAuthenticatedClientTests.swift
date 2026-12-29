import Foundation
import XCTest
@testable import AHUTong

final class CampusAuthenticatedClientTests: XCTestCase {
    override func tearDown() {
        CampusTestURLProtocol.handler = nil
        super.tearDown()
    }

    func testParentDomainCookieMatchesCampusSubdomain() throws {
        let cookie = CampusCookie(
            name: "SESSION",
            value: "test-only",
            domain: ".ahu.edu.cn",
            path: "/",
            secure: true,
            httpOnly: true
        )

        XCTAssertTrue(cookie.matches(try XCTUnwrap(URL(string: "https://adwmh.ahu.edu.cn/lostfound/all"))))
        XCTAssertTrue(cookie.matches(try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/for-std/course-table"))))
        XCTAssertFalse(cookie.matches(try XCTUnwrap(URL(string: "https://example.com/"))))
        XCTAssertFalse(cookie.matches(try XCTUnwrap(URL(string: "http://jw.ahu.edu.cn/"))))
    }

    func testCookiePathIsRespected() throws {
        let cookie = CampusCookie(
            name: "JSESSIONID",
            value: "test-only",
            domain: "jw.ahu.edu.cn",
            path: "/student",
            secure: nil,
            httpOnly: nil
        )

        XCTAssertTrue(cookie.matches(try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))))
        XCTAssertTrue(cookie.matches(try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student"))))
        XCTAssertFalse(cookie.matches(try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student-records"))))
        XCTAssertFalse(cookie.matches(try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/teacher/home"))))
    }

    func testEmptyAndRelativePathsUseRootIdentityWhenDeletingCookies() throws {
        var cookies = [
            CampusCookie(
                name: "EMPTY_PATH",
                value: "old",
                domain: "jw.ahu.edu.cn",
                path: "",
                secure: true,
                httpOnly: true
            ),
            CampusCookie(
                name: "RELATIVE_PATH",
                value: "old",
                domain: "jw.ahu.edu.cn",
                path: "student",
                secure: true,
                httpOnly: true
            )
        ]
        let deletions = try ["EMPTY_PATH", "RELATIVE_PATH"].map { name in
            try XCTUnwrap(HTTPCookie(properties: [
                .name: name,
                .value: "",
                .domain: "jw.ahu.edu.cn",
                .path: "/",
                .secure: "TRUE"
            ]))
        }

        CampusCookieResponsePolicy.merge(deletions, into: &cookies)

        XCTAssertTrue(cookies.isEmpty)
        XCTAssertEqual(CampusCookie.normalizedPath(""), "/")
        XCTAssertEqual(CampusCookie.normalizedPath("student"), "/")
        XCTAssertEqual(CampusCookie.normalizedPath("/student"), "/student")
    }

    func testBlockingRedirectReturnsResponseAndSendsMatchingCookieAndHeaders() async throws {
        let api = CampusAuthenticatedClientAPIStub(
            cookies: #"[{"name":"SESSION","value":"test-only","domain":".ahu.edu.cn","path":"/","secure":true}]"#
        )
        let session = Self.makeSession()
        let client = CampusAuthenticatedClient(campusAPI: api, session: session)
        let capturedRequest = CampusTestLockedBox<URLRequest?>(nil)
        CampusTestURLProtocol.handler = { request in
            capturedRequest.set(request)
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": "https://pay.ahu.edu.cn/checkout"]
                )!,
                Data()
            )
        }

        let response = try await client.response(
            url: try XCTUnwrap(URL(string: "https://ycard.ahu.edu.cn/recharge")),
            headers: ["X-Test-Header": "parity"],
            followsRedirects: false,
            refreshesSessionOnUnauthorized: false
        )

        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(response.header("location"), "https://pay.ahu.edu.cn/checkout")
        let request = capturedRequest.value
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Cookie"), "SESSION=test-only")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "X-Test-Header"), "parity")
        let refreshCount = await api.refreshCount()
        XCTAssertEqual(refreshCount, 0)
    }

    func testUnauthorizedRefreshesExactlyOnceThenRetries() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let session = Self.makeSession()
        let client = CampusAuthenticatedClient(campusAPI: api, session: session)
        let requestCount = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            let count = requestCount.withValue {
                $0 += 1
                return $0
            }
            let status = count == 1 ? 401 : 200
            return (
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                Data("ok".utf8)
            )
        }

        let data = try await client.data(
            url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))
        )

        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok")
        XCTAssertEqual(requestCount.value, 2)
        let refreshCount = await api.refreshCount()
        XCTAssertEqual(refreshCount, 1)
    }

    func testSchoolLoginURLIsExpiredButExternalLoginURLIsNot() throws {
        let school = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(URL(string: "https://ycard.ahu.edu.cn/login")),
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/html"]
        ))
        let external = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(URL(string: "https://example.com/login")),
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/html"]
        ))

        XCTAssertTrue(CampusSessionExpiryDetector.isExpired(response: school, data: Data()))
        XCTAssertFalse(CampusSessionExpiryDetector.isExpired(response: external, data: Data()))
    }

    func testStudentLoginRedirectRefreshesSafeReadPostWithoutPersistingGuestCookie() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession(),
            refreshCoordinator: SessionRefreshCoordinator()
        )
        let requestCount = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            let count = requestCount.withValue {
                $0 += 1
                return $0
            }
            if count == 1 {
                return (
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 302,
                        httpVersion: nil,
                        headerFields: [
                            "Location": "https://jw.ahu.edu.cn/student/login?refer=https://jw.ahu.edu.cn/student/ws/room-borrow/free-list",
                            "Set-Cookie": "SESSION=guest-cookie; Path=/student/; Secure; HttpOnly"
                        ]
                    )!,
                    Data()
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"roomList":[]}"#.utf8)
            )
        }

        let response = try await client.response(
            url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/ws/room-borrow/free-list")),
            method: "POST",
            body: Data("{}".utf8),
            contentType: "application/json",
            followsRedirects: false,
            retryPolicy: .safeRead
        )

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(requestCount.value, 2)
        let refreshCount = await api.refreshCount()
        XCTAssertEqual(refreshCount, 1)
        let persisted = try await api.cookiesFlat()
        XCTAssertFalse(persisted.contains("guest-cookie"))
    }

    func testConcurrentUnauthorizedRequestsShareOneRefresh() async throws {
        let api = CampusAuthenticatedClientAPIStub(
            cookies: "[]",
            refreshDelay: .milliseconds(75)
        )
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession(),
            refreshCoordinator: SessionRefreshCoordinator()
        )
        let requestCount = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            let count = requestCount.withValue {
                $0 += 1
                return $0
            }
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: count <= 2 ? 401 : 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                Data("ok".utf8)
            )
        }
        let url = try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))

        async let first = client.data(url: url)
        async let second = client.data(url: url)
        let results = try await [first, second]

        XCTAssertEqual(results.map { String(decoding: $0, as: UTF8.self) }, ["ok", "ok"])
        XCTAssertEqual(requestCount.value, 4)
        let refreshCount = await api.refreshCount()
        XCTAssertEqual(refreshCount, 1)
    }

    func testLoginHTMLAndStudentSSOFinalURLRefreshAndRetry() async throws {
        for mode in ["html", "final-url"] {
            let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
            let client = CampusAuthenticatedClient(
                campusAPI: api,
                session: Self.makeSession(),
                refreshCoordinator: SessionRefreshCoordinator()
            )
            let requestCount = CampusTestLockedBox(0)
            CampusTestURLProtocol.handler = { request in
                let count = requestCount.withValue {
                    $0 += 1
                    return $0
                }
                if count == 1, mode == "html" {
                    return (
                        HTTPURLResponse(
                            url: request.url!,
                            statusCode: 200,
                            httpVersion: nil,
                            headerFields: ["Content-Type": "text/html; charset=utf-8"]
                        )!,
                        Data(#"<html><form id="loginForm"><input name="username"><input name="password"></form></html>"#.utf8)
                    )
                }
                let responseURL = count == 1
                    ? URL(string: "https://jw.ahu.edu.cn/student/sso/login")!
                    : request.url!
                return (
                    HTTPURLResponse(
                        url: responseURL,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]
                    )!,
                    Data("ok".utf8)
                )
            }

            let result = try await client.data(
                url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))
            )

            XCTAssertEqual(String(decoding: result, as: UTF8.self), "ok")
            XCTAssertEqual(requestCount.value, 2)
            let refreshCount = await api.refreshCount()
            XCTAssertEqual(refreshCount, 1)
        }
    }

    func testRepeatedUnauthorizedRetriesGetOnlyOnceAndPreservesCredentials() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession(),
            refreshCoordinator: SessionRefreshCoordinator()
        )
        let requestCount = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            requestCount.withValue { $0 += 1 }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        do {
            _ = try await client.data(
                url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))
            )
            XCTFail("Expected unauthorized")
        } catch {
            XCTAssertEqual(error as? CampusWebError, .unauthorized)
        }

        XCTAssertEqual(requestCount.value, 2)
        let refreshCount = await api.refreshCount()
        let invalidationCount = await api.invalidationCount()
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(invalidationCount, 0)
    }

    func testPaymentPostRefreshesFutureSessionButIsNeverRepeated() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession(),
            refreshCoordinator: SessionRefreshCoordinator()
        )
        let requestCount = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            requestCount.withValue { $0 += 1 }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        do {
            _ = try await client.data(
                url: try XCTUnwrap(URL(string: "https://ycard.ahu.edu.cn/blade-pay/pay")),
                method: "POST",
                body: Data("fixture-only".utf8),
                contentType: "application/x-www-form-urlencoded"
            )
            XCTFail("Expected unauthorized")
        } catch {
            XCTAssertEqual(error as? CampusWebError, .unauthorized)
        }

        XCTAssertEqual(requestCount.value, 1)
        let refreshCount = await api.refreshCount()
        let invalidationCount = await api.invalidationCount()
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(invalidationCount, 0)
    }

    func testFiveHundredNeverRefreshesOrInvalidatesSession() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession(),
            refreshCoordinator: SessionRefreshCoordinator()
        )
        CampusTestURLProtocol.handler = { request in
            (
                HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                Data("upstream changed".utf8)
            )
        }

        do {
            _ = try await client.data(
                url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))
            )
            XCTFail("Expected server error")
        } catch {
            guard let webError = error as? CampusWebError,
                  case .server = webError else {
                return XCTFail("Expected finite server error")
            }
        }

        let refreshCount = await api.refreshCount()
        let invalidationCount = await api.invalidationCount()
        XCTAssertEqual(refreshCount, 0)
        XCTAssertEqual(invalidationCount, 0)
    }

    func testSetCookieIsMergedIntoRustSessionAndPersisted() async throws {
        let api = CampusAuthenticatedClientAPIStub(
            cookies: #"[{"name":"OLD","value":"keep","domain":"jw.ahu.edu.cn","path":"/","secure":true}]"#
        )
        let session = Self.makeSession()
        let client = CampusAuthenticatedClient(campusAPI: api, session: session)
        CampusTestURLProtocol.handler = { request in
            (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Set-Cookie": "NEW=fresh; Path=/; Secure; HttpOnly"]
                )!,
                Data("ok".utf8)
            )
        }

        _ = try await client.data(
            url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home"))
        )
        let initializedValue = await api.lastInitializedCookies()
        let initialized = try XCTUnwrap(initializedValue)
        let cookies = try JSONDecoder().decode([CampusCookie].self, from: Data(initialized.utf8))
        let persistCount = await api.persistCount()

        XCTAssertEqual(Set(cookies.map(\.name)), Set(["OLD", "NEW"]))
        XCTAssertEqual(cookies.first(where: { $0.name == "NEW" })?.value, "fresh")
        XCTAssertEqual(persistCount, 1)
    }

    func testExpiredAndEmptySetCookieDeleteMatchingCookieWithoutAppending() async throws {
        let api = CampusAuthenticatedClientAPIStub(
            cookies: """
            [
              {"name":"EMPTY","value":"old","domain":"jw.ahu.edu.cn","path":"/","secure":true},
              {"name":"EXPIRED","value":"old","domain":"jw.ahu.edu.cn","path":"/","secure":true}
            ]
            """
        )
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession()
        )
        let requestCount = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            let count = requestCount.withValue {
                $0 += 1
                return $0
            }
            let setCookie = count == 1
                ? "EMPTY=; Path=/; Max-Age=0; Secure"
                : "EXPIRED=ignored; Path=/; "
                    + "Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure"
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Set-Cookie": setCookie]
                )!,
                Data("ok".utf8)
            )
        }

        let url = try XCTUnwrap(URL(
            string: "https://jw.ahu.edu.cn/student/home"
        ))
        _ = try await client.data(url: url)
        _ = try await client.data(url: url)

        let initializedValue = await api.lastInitializedCookies()
        let initialized = try XCTUnwrap(initializedValue)
        let cookies = try JSONDecoder().decode(
            [CampusCookie].self,
            from: Data(initialized.utf8)
        )
        XCTAssertTrue(cookies.isEmpty)
    }

    func testLoginRedirectIsUnauthorizedWhenRefreshIsDisabled() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let session = Self.makeSession()
        let client = CampusAuthenticatedClient(campusAPI: api, session: session)
        CampusTestURLProtocol.handler = { request in
            (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": "https://one.ahu.edu.cn/cas/login"]
                )!,
                Data()
            )
        }

        do {
            _ = try await client.response(
                url: try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home")),
                followsRedirects: false,
                refreshesSessionOnUnauthorized: false
            )
            XCTFail("Expected unauthorized")
        } catch {
            XCTAssertEqual(error as? CampusWebError, .unauthorized)
        }
        let refreshCount = await api.refreshCount()
        XCTAssertEqual(refreshCount, 0)
    }

    func testLostFoundAutomaticReadsTryOneSilentCampusRefresh() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]", refreshDelay: .milliseconds(100))
        let client = CampusAuthenticatedClient(
            campusAPI: api,
            session: Self.makeSession(),
            refreshCoordinator: SessionRefreshCoordinator()
        )
        let remote = CampusLostFoundRemote(client: client)
        CampusTestURLProtocol.handler = { request in
            (
                HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        do {
            _ = try await remote.catalog()
            XCTFail("Expected unauthorized")
        } catch {
            XCTAssertEqual(error as? CampusWebError, .unauthorized)
        }
        let refreshCount = await api.refreshCount()
        XCTAssertEqual(refreshCount, 1)
    }

    func testClassroomCatalogTriesSundayOnlyWhenTodayHasNoPhysicalBuilding() async throws {
        // Monday on campus, still Sunday in UTC.
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T16:15:00Z"))
        let requests = CampusTestLockedBox<[RoomFilter]>([])
        let remote = makeClassroomRemote(now: day, requests: requests) { filter in
            filter.dateTimeSegmentCmd.startDateTime == "2026-12-21" ? [Self.room(99, virtual: true)] : [Self.room(2)]
        }
        let catalog = try await remote.buildings(campusID: 2)
        XCTAssertEqual(catalog.map(\.id), [2])
        XCTAssertEqual(requests.value.map(\.dateTimeSegmentCmd.endDateTime), ["2026-12-21", "2026-12-27"])
        for filter in requests.value {
            XCTAssertEqual(filter.campusId, "2")
            XCTAssertEqual(filter.buildingId, "")
            XCTAssertEqual(filter.dateTimeSegmentCmd.startDateTime, filter.dateTimeSegmentCmd.endDateTime)
            XCTAssertEqual(filter.dateTimeSegmentCmd.units, (1...13).map(String.init))
        }
    }

    func testClassroomSundayEmptyCatalogDoesNotRepeatTheSameDay() async throws {
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T09:15:00Z"))
        let requests = CampusTestLockedBox<[RoomFilter]>([])
        let remote = makeClassroomRemote(now: day, requests: requests) { _ in [] }
        let buildings = try await remote.buildings(campusID: 1)
        XCTAssertTrue(buildings.isEmpty)
        XCTAssertEqual(requests.value.count, 1)
    }

    func testClassroomWholeCampusUsesOneReadAndKeepsEqualRoomIDsInDifferentBuildings() async throws {
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T16:15:00Z"))
        let requests = CampusTestLockedBox<[RoomFilter]>([])
        let remote = makeClassroomRemote(now: day, requests: requests) { _ in
            [Self.room(2), Self.room(1), Self.room(2), Self.room(99, virtual: true)]
        }
        let query = FreeClassroomQuery(campusID: 1, buildingIDs: [], units: [15, 0], startDate: day,
                                       endDate: day.addingTimeInterval(86_400))
        let rooms = try await remote.rooms(query: query)
        XCTAssertEqual(rooms.map(\.building.id), [1, 2])
        XCTAssertEqual(requests.value.map(\.buildingId), [""])
        let segment = try XCTUnwrap(requests.value.first?.dateTimeSegmentCmd)
        XCTAssertEqual(segment.units, (1...13).map(String.init))
        XCTAssertEqual(segment.startDateTime, "2026-12-21")
        XCTAssertEqual(segment.endDateTime, "2026-12-22")
    }

    func testClassroomSelectedBuildingsAndUnitsAreDistinctAndSorted() async throws {
        let requests = CampusTestLockedBox<[RoomFilter]>([])
        let remote = makeClassroomRemote(now: .now, requests: requests) { _ in
            [Self.room(1), Self.room(2), Self.room(3)]
        }
        let query = FreeClassroomQuery(campusID: 1, buildingIDs: [2, 1, 2], units: [13, 5, 1, 5, 15],
                                       startDate: .now, endDate: .now)
        let rooms = try await remote.rooms(query: query)
        XCTAssertEqual(requests.value.map(\.buildingId), ["1", "2"])
        XCTAssertEqual(requests.value.map(\.dateTimeSegmentCmd.units), [["1", "5", "13"], ["1", "5", "13"]])
        XCTAssertEqual(rooms.map(\.building.id), [1, 2])
    }

    private struct RoomFilter: Decodable {
        struct Segment: Decodable {
            let startDateTime: String
            let endDateTime: String
            let units: [String]
        }
        let buildingId: String
        let campusId: String
        let dateTimeSegmentCmd: Segment
    }

    private static func room(_ building: Int, virtual: Bool = false) -> FreeClassroomRoom {
        .init(building: .init(id: building, nameZh: "B\(building)", code: nil), code: "101", floor: 1, id: 101,
              nameZh: "101", remark: nil, seats: 60, virtual: virtual)
    }

    private func makeClassroomRemote(now: Date, requests: CampusTestLockedBox<[RoomFilter]>,
                                     reply: @escaping @Sendable (RoomFilter) -> [FreeClassroomRoom]) -> CampusFreeClassroomRemote {
        let client = CampusAuthenticatedClient(campusAPI: CampusAuthenticatedClientAPIStub(cookies: "[]"),
                                               session: Self.makeSession(), refreshCoordinator: SessionRefreshCoordinator())
        CampusTestURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/student/ws/room-borrow/free-list")
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1024)
                while true {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    guard n > 0 else { break }
                    data.append(contentsOf: buffer[..<n])
                }
            }
            let filter = try JSONDecoder().decode(RoomFilter.self, from: data)
            requests.withValue { $0.append(filter) }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try JSONEncoder().encode(["roomList": reply(filter)]))
        }
        return CampusFreeClassroomRemote(client: client, now: { now })
    }

    func testRoomSearchRefreshesOnceAndRepeatsTheReadOnlyPost() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let client = CampusAuthenticatedClient(campusAPI: api, session: Self.makeSession(),
                                               refreshCoordinator: SessionRefreshCoordinator())
        let requests = CampusTestLockedBox<[URLRequest]>([])
        CampusTestURLProtocol.handler = { request in
            let first = requests.withValue { $0.append(request); return $0.count == 1 }
            let status = first ? 401 : 200
            let body = first ? "" : #"{"roomList":[]}"#
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let query = FreeClassroomQuery(campusID: 1, buildingIDs: [101], units: [3],
                                        startDate: DemoDataState.referenceDate, endDate: DemoDataState.referenceDate)
        let rooms = try await CampusFreeClassroomRemote(client: client).rooms(query: query)
        let refreshes = await api.refreshCount()
        XCTAssertTrue(rooms.isEmpty)
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(requests.value.map(\.httpMethod), ["POST", "POST"])
        XCTAssertEqual(requests.value.first?.url?.lastPathComponent, "free-list")
        XCTAssertEqual(requests.value.first?.url, requests.value.last?.url)
    }

    func testExpiredResponseCannotInstallItsCookiesBeforeRetry() async throws {
        let api = CampusAuthenticatedClientAPIStub(cookies: "[]")
        let client = CampusAuthenticatedClient(campusAPI: api, session: Self.makeSession(),
                                               refreshCoordinator: SessionRefreshCoordinator())
        let count = CampusTestLockedBox(0)
        CampusTestURLProtocol.handler = { request in
            let first = count.withValue { $0 += 1; return $0 == 1 }
            return (HTTPURLResponse(url: request.url!, statusCode: first ? 401 : 200, httpVersion: nil,
                                    headerFields: first ? ["Set-Cookie": "SESSION=old; Secure; Path=/"] : nil)!, Data())
        }
        _ = try await client.data(url: XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home")))
        let writes = await api.persistCount()
        XCTAssertEqual(count.value, 2)
        XCTAssertEqual(writes, 0)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CampusTestURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class CampusTestURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let registry = CampusTestURLProtocolRegistry()

    static var handler: Handler? {
        get { registry.handler }
        set { registry.handler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else {
                throw CampusTestURLProtocolError.missingHandler
            }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private enum CampusTestURLProtocolError: Error {
    case missingHandler
}

private final class CampusTestURLProtocolRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var storedHandler: CampusTestURLProtocol.Handler?

    var handler: CampusTestURLProtocol.Handler? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedHandler
        }
        set {
            lock.lock()
            storedHandler = newValue
            lock.unlock()
        }
    }
}

private final class CampusTestLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Value) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }

    func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&storedValue)
    }
}

private actor CampusAuthenticatedClientAPIStub: CampusCoreAPI {
    private var cookies: String
    private var refreshes = 0
    private var persists = 0
    private var initializedCookies: String?
    private var invalidations = 0
    private let refreshDelay: Duration?

    init(cookies: String, refreshDelay: Duration? = nil) {
        self.cookies = cookies
        self.refreshDelay = refreshDelay
    }

    func initialize(cookiesJSON: String) {
        cookies = cookiesJSON
        initializedCookies = cookiesJSON
    }

    func login(studentID: String, password: String) throws -> User {
        throw CampusCoreError.invalidResponse
    }

    func dumpCookies() -> String { cookies }
    func cookiesFlat() -> String { cookies }
    func schedule() throws -> [Course] { throw CampusCoreError.invalidResponse }
    func currentWeek() throws -> Int { throw CampusCoreError.invalidResponse }
    func exams() throws -> [CampusExam] { throw CampusCoreError.invalidResponse }
    func grades() throws -> CampusGradeReport { throw CampusCoreError.invalidResponse }
    func cardBalance() throws -> Double { throw CampusCoreError.invalidResponse }
    func cardQRCode() throws -> String { throw CampusCoreError.invalidResponse }

    func refreshSession(scope: CampusSessionScope) async {
        refreshes += 1
        if let refreshDelay {
            try? await Task.sleep(for: refreshDelay)
        }
    }

    func invalidateStoredSession() {
        invalidations += 1
    }

    func persistSessionCookies() {
        persists += 1
    }

    func refreshCount() -> Int { refreshes }
    func invalidationCount() -> Int { invalidations }
    func persistCount() -> Int { persists }
    func lastInitializedCookies() -> String? { initializedCookies }
}
