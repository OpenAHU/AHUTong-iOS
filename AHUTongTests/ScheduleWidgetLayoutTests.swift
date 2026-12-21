import SwiftUI
import WidgetKit
import XCTest
@testable import AHUTong

final class ScheduleWidgetLayoutTests: XCTestCase {
    private func course(_ id: String, day: Int, start: Int, end: Int) -> ScheduleWidgetCourse {
        .init(id: id, weekday: day, startPeriod: start, endPeriod: end, name: ["高等数学", "大学英语", "程序设计", "计算机网络", "线性代数", "大学物理", "体育"][max(0, day + start - 2) % 7],
              location: start == 1 ? "博学南楼A301" : start == 7 ? "笃行北楼B203" : "文典阁205", weekIndexes: [7])
    }
    func testWeeklyLayoutPreservesWeekendAndOverlappingCourses() {
        let courses = [course("a", day: 6, start: 1, end: 2), course("b", day: 6, start: 2, end: 3), course("c", day: 6, start: 5, end: 6), course("d", day: 7, start: 11, end: 13)]
        let saturday = ScheduleWidgetBlock.make(courses: courses, day: 6)
        XCTAssertEqual(saturday.count, 2)
        XCTAssertEqual(saturday[0].courses.map(\.id), ["a", "b"])
        XCTAssertEqual(saturday[0].end, 3)
        XCTAssertEqual(ScheduleWidgetBlock.make(courses: courses, day: 7).first?.end, 13)
        XCTAssertEqual((1...7).flatMap { ScheduleWidgetBlock.make(courses: courses, day: $0) }.flatMap(\.courses).count, courses.count)
    }
    func testAgendaExcludesCompletedTodayAndKeepsNextTeachingDays() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-19T07:00:00Z"))
        let snapshot = ScheduleWidgetSnapshot(status: .ready, currentWeek: 7, updatedAt: now, courses: [course("past", day: 1, start: 1, end: 2), course("next", day: 2, start: 1, end: 2)], allCourses: nil)
        let agenda = ScheduleWidgetAgenda.make(snapshot: snapshot, date: now, limit: 2)
        XCTAssertEqual(agenda.map(\.day), [2])
        XCTAssertEqual(agenda[0].courses.map(\.id), ["next"])
    }
    func testAgendaFollowsCustomBellTimesAndRetainsLateClasses() throws {
        let calendar = ScheduleCalendar.campus
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 21, minute: 59)))
        var record = course("late", day: 1, start: 13, end: 14)
        record.startMinute = 20 * 60 + 40
        record.endMinute = 22 * 60 + 30
        let snapshot = ScheduleWidgetSnapshot(status: .ready, currentWeek: 7, updatedAt: now, courses: [record], allCourses: [record])
        let end = now.addingTimeInterval(31 * 60)
        XCTAssertEqual(ScheduleWidgetAgenda.make(snapshot: snapshot, date: now, limit: 1).first?.courses, [record])
        XCTAssertTrue(ScheduleWidgetTimeline.dates(source: snapshot, now: now).contains(end))
        XCTAssertEqual(ScheduleWidgetAgenda.make(snapshot: snapshot, date: end, limit: 1).first?.courses, [record])
    }

    func testTimelineChangesWeekOnMondayAndIncludesNextWeekCourses() throws {
        let calendar = ScheduleCalendar.campus
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 18, hour: 22)))
        let monday = now.addingTimeInterval(2 * 3600)
        let snapshot = ScheduleWidgetSnapshot(status: .empty, currentWeek: 6, updatedAt: now, courses: [],
                                              allCourses: [course("morning", day: 1, start: 1, end: 2)])
        let dates = ScheduleWidgetTimeline.dates(source: snapshot, now: now)
        XCTAssertTrue(dates.contains(monday))
        XCTAssertTrue(dates.contains(monday.addingTimeInterval(8 * 3600)))
        XCTAssertEqual(dates, Set(dates).sorted())
    }

    func testEmptyWeekNeverBorrowsCoursesFromAnotherWeek() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-25T14:55:00Z"))
        let snapshot = ScheduleWidgetSnapshot(status: .empty, currentWeek: 6, updatedAt: now, courses: [],
                                              allCourses: [course("next", day: 1, start: 1, end: 2)])
        XCTAssertTrue(ScheduleWidgetAgenda.make(snapshot: snapshot, date: now, limit: 2).isEmpty)
        XCTAssertEqual(snapshot.resolved(at: now).currentWeek, 6)
        XCTAssertTrue(snapshot.resolved(at: now).courses.isEmpty)
    }

    func testCompletedWeekRetainsTheLastTeachingDaysInOrder() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-25T14:55:00Z"))
        let classes = [course("early", day: 1, start: 1, end: 2), course("late", day: 5, start: 6, end: 7),
                       course("weekend", day: 7, start: 3, end: 4)]
        let snapshot = ScheduleWidgetSnapshot(status: .ready, currentWeek: 7, updatedAt: now, courses: classes, allCourses: nil)
        let days = ScheduleWidgetAgenda.make(snapshot: snapshot, date: now, limit: 2)
        XCTAssertEqual(days.map(\.day), [5, 7])
        XCTAssertEqual(days.flatMap(\.courses).map(\.id), ["late", "weekend"])
        XCTAssertEqual(ScheduleWidgetAgenda.make(snapshot: snapshot, date: now, limit: 1).first?.day, 7)
    }

    @MainActor
    func testRenderFinishedWeekAndEmptySchedule() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-25T14:55:00Z"))
        let courses = (1...5).flatMap { day in
            [course("\(day)-early", day: day, start: 1, end: 2), course("\(day)-late", day: day, start: 7, end: 8)]
        }
        let finished = ScheduleWidgetSnapshot(status: .ready, currentWeek: 7, updatedAt: now, courses: courses, allCourses: courses)
        let empty = ScheduleWidgetSnapshot(status: .empty, currentWeek: 16, updatedAt: now, courses: [], allCourses: [])
        for (name, snapshot) in [("finished", finished), ("empty", empty)] {
            for family in [WidgetFamily.systemSmall, .systemMedium, .systemLarge] {
                let small = family == .systemSmall
                let dark = name == "finished"
                let content = ScheduleWidgetContent(date: now, snapshot: snapshot, family: family, dark: dark, manual: false)
                    .padding(16).background(dark ? Color(white: 0.09) : Color(white: 0.97))
                    .frame(width: small ? 158 : 350, height: family == .systemLarge ? 354 : 158)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                let shot = XCTAttachment(image: image)
                shot.name = "week-\(name)-\(family)"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }
    }

    func testWidgetThemePropagatesWithoutOverwritingTimetable() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let theme = WidgetTheme(tint: AndroidThemeColor.irisPurple, appearance: "dark")
        XCTAssertFalse(try theme.publish(in: nil))
        XCTAssertTrue(try theme.publish(in: folder))
        XCTAssertEqual(WidgetTheme.read(in: folder), theme)
        XCTAssertFalse(try theme.publish(in: folder))
        XCTAssertTrue(WidgetTheme.read(in: folder).isDark(system: .light))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["widget-theme.json"])
    }

    @MainActor
    func testCampusCardActionUsesExistingAuthenticatedShortcut() {
        XCTAssertEqual(ShortcutDestination(url: ScheduleWidgetContent.campusCardURL), .paymentCode)
    }

    @MainActor
    func testRenderLightAndDarkScheduleAtWidgetSizes() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-19T00:00:00Z"))
        let courses = (1...7).flatMap { day in
            [course("\(day)-early", day: day, start: 1, end: 2), course("\(day)-late", day: day, start: 7, end: 8), course("\(day)-evening", day: day, start: 11, end: 13)]
        }
        let snapshot = ScheduleWidgetSnapshot(status: .ready, currentWeek: 7, updatedAt: now, courses: courses, allCourses: courses)
        for dark in [false, true] {
            for family in [WidgetFamily.systemSmall, .systemMedium, .systemLarge] {
                let size = CGSize(width: family == .systemSmall ? 170 : 354, height: family == .systemLarge ? 370 : 170)
                let content = ScheduleWidgetContent(date: now, snapshot: snapshot, family: family, dark: dark, manual: dark, tint: dark ? AndroidThemeColor.irisPurple : AndroidThemeColor.defaultValue)
                    .padding(14).background(dark ? Color(white: 0.08) : Color(red: 0.975, green: 0.97, blue: 0.992))
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                let name = "widget-\(family)-\(dark ? "dark" : "light")"
                let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
                if let directory = ProcessInfo.processInfo.environment["AHUTONG_WIDGET_EVIDENCE_DIR"] {
                    try image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
                }
            }
        }
    }
}
