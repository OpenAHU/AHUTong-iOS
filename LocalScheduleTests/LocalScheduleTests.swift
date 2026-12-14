import XCTest
@testable import LocalSchedule

final class LocalScheduleTests: XCTestCase {
    func testExportIsCompatibleWithExperienceImportAndResetsExternalIdentifiers() throws {
        let plan = LocalTimetable.example()
        let json = try plan.export()
        let file = try JSONDecoder().decode(ExperienceScheduleDocumentV1.self, from: json)
        XCTAssertEqual(file.version, 1)
        XCTAssertEqual(file.semester, .current())
        XCTAssertEqual(file.courses, plan.courses)
        let copy = try LocalTimetable.importing(json)
        XCTAssertEqual(copy.courses.map(\.name), plan.courses.map(\.name))
        XCTAssertNotEqual(copy.courses.first?.courseID, plan.courses.first?.courseID)
    }

    func testImporterRejectsOversizedAndUnknownDocuments() throws {
        XCTAssertThrowsError(try LocalTimetable.importing(Data(count: LocalTimetable.fileLimit + 1)))
        let doc = ExperienceScheduleDocumentV1(version: 2, semester: .current(),
            currentWeek: 1, courses: LocalTimetable.example().courses)
        XCTAssertThrowsError(try LocalTimetable.importing(JSONEncoder().encode(doc)))
    }

    func testImporterChecksRangesBeforeExpandingThem() throws {
        for (start, duration, last) in [(1, 1, Int.max), (Int.max, 2, 10), (13, 2, 5), (1, 0, 5)] {
            let bad = Course(weekday: 1, startWeek: 1, endWeek: last, location: "", name: "无效",
                             teacher: "", duration: duration, startPeriod: start, courseID: "1", weekIndexes: [])
            let doc = ExperienceScheduleDocumentV1(version: 1, semester: .current(), currentWeek: 1, courses: [bad])
            XCTAssertThrowsError(try LocalTimetable.importing(JSONEncoder().encode(doc)))
        }
    }

    func testWidgetAndAppAdvanceTogetherAtMondayInShanghai() throws {
        let sunday = try XCTUnwrap(ScheduleCalendar.campus.date(from: DateComponents(
            year: 2026, month: 12, day: 13, hour: 23, minute: 59)))
        let monday = sunday.addingTimeInterval(60)
        let course = Course(weekday: 1, startWeek: 1, endWeek: 3, location: "A101", name: "线性代数",
                            teacher: "示例教师", duration: 2, startPeriod: 1, courseID: "1", weekIndexes: [1, 3])
        let plan = LocalTimetable(anchor: sunday, anchorWeek: 2, courses: [course])
        XCTAssertTrue(plan.courses(in: plan.week(on: sunday), day: 1).isEmpty)
        XCTAssertEqual(plan.widgetSnapshot(at: sunday).status, .empty)
        let widget = plan.widgetSnapshot(at: sunday).resolved(at: monday)
        XCTAssertEqual(widget.currentWeek, 3)
        XCTAssertEqual(widget.courses.map(\.name), plan.courses(in: plan.week(on: monday), day: 1).map(\.name))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(widget), as: UTF8.self).contains("示例教师"))
    }

    func testWidgetStopsAtTermEndInsteadOfRepeatingWeekTwenty() {
        var plan = LocalTimetable.example()
        plan.anchorWeek = 20
        let next = plan.anchor.addingTimeInterval(7 * 86_400)
        XCTAssertEqual(plan.widgetSnapshot(at: plan.anchor).resolved(at: next).status, .expired)
        XCTAssertEqual(plan.widgetSnapshot(at: next).status, .expired)
    }

    @MainActor
    func testSaveReloadAndClearUpdateBothFiles() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshots = ScheduleWidgetSnapshotStore(containerURL: directory)
        let library = ScheduleLibrary(directory: directory, snapshots: snapshots)
        library.load()
        XCTAssertTrue(library.loaded)
        let plan = LocalTimetable.example()
        XCTAssertTrue(library.save(plan))
        await library.syncWidget()
        let widget = await snapshots.load()
        XCTAssertEqual(widget, plan.widgetSnapshot(at: widget.updatedAt))
        var invalid = plan
        invalid.anchorWeek = 0
        XCTAssertFalse(library.save(invalid))
        let reloaded = ScheduleLibrary(directory: directory, snapshots: snapshots)
        reloaded.load()
        XCTAssertEqual(reloaded.plan, plan)
        XCTAssertTrue(reloaded.save(.init()))
        await reloaded.syncWidget()
        let cleared = await snapshots.load()
        XCTAssertEqual(cleared.status, .empty)
        XCTAssertEqual(cleared.allCourses, [])
    }

    @MainActor
    func testMissingAppGroupDoesNotLoseLocalChanges() async {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ScheduleLibrary(directory: directory, snapshots: .init(containerURL: nil))
        library.load()
        XCTAssertTrue(library.save(.example()))
        await library.syncWidget()
        XCTAssertTrue(library.widgetMessage.contains("无法同步"))
        XCTAssertEqual(library.plan.courses.count, 6)
    }
}
