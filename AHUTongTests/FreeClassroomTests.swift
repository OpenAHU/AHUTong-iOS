import XCTest
@testable import AHUTong

final class FreeClassroomTests: XCTestCase {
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
        XCTAssertEqual(room.building, .init(id: 101, nameZh: "博学南楼"))
        XCTAssertEqual(room.seats, 80)
    }

    @MainActor
    func testViewModelClampsDatesAndExpandsAllBuildings() async {
        let model = FreeClassroomViewModel(remote: DemoFreeClassroomRemote(), demo: true)
        await model.loadBuildings()
        let today = DemoDataState.referenceDate
        model.setStartDate(today.addingTimeInterval(-86_400), now: today)
        model.setEndDate(today.addingTimeInterval(-86_400))
        XCTAssertEqual(Calendar.current.startOfDay(for: model.startDate), Calendar.current.startOfDay(for: today))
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
