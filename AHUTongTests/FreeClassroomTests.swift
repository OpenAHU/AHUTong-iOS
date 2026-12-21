import XCTest
@testable import AHUTong

final class FreeClassroomTests: XCTestCase {
    func testCatalogExcludesPredominantlyVirtualGroupsAndKeepsTies() {
        func room(_ building: Int, _ id: Int, virtual: Bool) -> FreeClassroomRoom {
            .init(building: .init(id: building, nameZh: "B\(building)", code: "A"), code: "A", floor: 1, id: id,
                  nameZh: "Room", remark: nil, seats: 50, virtual: virtual)
        }
        let list = [room(1, 1, virtual: true), room(1, 2, virtual: true), room(1, 3, virtual: false),
                    room(2, 1, virtual: true), room(2, 2, virtual: false), room(3, 3, virtual: true)]
        let physical = FreeClassroomRoom.physicalRooms(in: list)
        XCTAssertEqual(physical.map(\.key), ["2-2"])
        XCTAssertEqual(ClassroomBuilding.catalog(from: physical).map(\.id), [2])
    }

    @MainActor
    func testEmptyCatalogStillAllowsWholeCampusAndPopulatesBuildingChoices() async {
        let model = FreeClassroomViewModel(remote: NoCatalogRemote())
        await model.loadBuildings()
        XCTAssertTrue(model.buildings.isEmpty)
        await model.search()
        XCTAssertEqual(model.rooms.value?.count, 12)
        XCTAssertEqual(model.buildings.count, 4)
        model.toggleBuilding(101)
        await model.search()
        XCTAssertEqual(model.rooms.value?.count, 3)
        model.selectAllBuildings()
        XCTAssertTrue(model.selectedBuildingIDs.isEmpty)
        XCTAssertEqual(model.rooms, .idle)
    }

    @MainActor
    func testLongheResultsOnlyIncludeSelectedCampus() async {
        let model = FreeClassroomViewModel(remote: DemoFreeClassroomRemote())
        await model.selectCampus(2)
        await model.search()
        XCTAssertEqual(model.rooms.value?.map(\.building.id), [201, 201, 201])
        await model.selectCampus(1)
        XCTAssertEqual(model.rooms, .idle)
        XCTAssertFalse(model.buildings.contains { $0.id == 201 })
    }

    func testDecodesAndroidBuildingAndRoomContracts() throws {
        let building = try JSONDecoder().decode(
            ClassroomBuilding.self,
            from: Data(#"{"code":"BXN","enabled":true,"id":101,"nameEn":"South","nameZh":"博学南楼"}"#.utf8)
        )
        let room = try JSONDecoder().decode(
            FreeClassroomRoom.self,
            from: Data(#"{"building":{"id":101,"nameZh":"博学南楼"},"code":"BXN-A210","floor":2,"id":101210,"nameZh":"A210 教室","remark":"可容纳 80 人","seats":80,"unknown":"ignored"}"#.utf8)
        )
        XCTAssertEqual(building.nameZh, "博学南楼")
        XCTAssertEqual(room.building, .init(id: 101, nameZh: "博学南楼", code: nil))
        XCTAssertEqual(room.seats, 80)
    }

    @MainActor
    func testViewModelClampsDatesAndQueriesAllBuildings() async {
        let model = FreeClassroomViewModel(remote: DemoFreeClassroomRemote(), demo: true)
        await model.loadBuildings()
        let today = DemoDataState.referenceDate
        model.setStartDate(today.addingTimeInterval(-86_400), now: today)
        model.setEndDate(today.addingTimeInterval(-86_400))
        XCTAssertEqual(ScheduleCalendar.campus.startOfDay(for: model.startDate), ScheduleCalendar.campus.startOfDay(for: today))
        XCTAssertGreaterThanOrEqual(model.endDate, model.startDate)
        await model.search()
        XCTAssertEqual(model.rooms.value?.count, 12)
    }

    @MainActor
    func testLateBuildingsCannotReplaceCurrentCampus() async {
        let remote = DelayedClassroomRemote()
        let model = FreeClassroomViewModel(remote: remote)
        let first = Task { await model.loadBuildings() }
        let started = await remote.awaitPending()
        XCTAssertTrue(started)
        await model.selectCampus(2)
        await remote.finish()
        await first.value
        XCTAssertEqual(model.selectedCampusID, 2)
        XCTAssertEqual(model.buildings.map(\.id), [2])
        XCTAssertFalse(model.buildingsLoading)
    }

    @MainActor
    func testChangingCampusDiscardsInFlightRoomSearch() async {
        let remote = DelayedClassroomRemote()
        let model = FreeClassroomViewModel(remote: remote)
        await model.selectCampus(2)
        let first = Task { await model.search() }
        let started = await remote.awaitPending()
        XCTAssertTrue(started)
        await model.selectCampus(3)
        await remote.finish()
        await first.value
        XCTAssertEqual(model.rooms, .idle)
        XCTAssertEqual(model.buildings.map(\.id), [3])
    }
}

private struct NoCatalogRemote: FreeClassroomRemote {
    func buildings(campusID: Int) async throws -> [ClassroomBuilding] { [] }
    func rooms(query: FreeClassroomQuery) async throws -> [FreeClassroomRoom] {
        DemoFreeClassroomRemote().rooms(query: query)
    }
}

private actor DelayedClassroomRemote: FreeClassroomRemote {
    private var pending: CheckedContinuation<Void, Never>?
    private var released = false

    func awaitPending() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while pending == nil && ContinuousClock.now < deadline { await Task.yield() }
        return pending != nil
    }

    func finish() {
        released = true
        pending?.resume()
        pending = nil
    }

    func buildings(campusID: Int) async -> [ClassroomBuilding] {
        if campusID == 1 && !released { await withCheckedContinuation { pending = $0 } }
        return [ClassroomBuilding(code: "A", enabled: true, id: campusID, nameZh: "教学楼")]
    }

    func rooms(query: FreeClassroomQuery) async -> [FreeClassroomRoom] {
        if !released { await withCheckedContinuation { pending = $0 } }
        return []
    }
}
