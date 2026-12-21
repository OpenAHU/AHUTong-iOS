import Foundation
import Observation
import WidgetKit

enum TimetableError: LocalizedError {
    case invalidFile, tooLarge, invalidCourse, tooManyCourses

    var errorDescription: String? {
        switch self {
        case .invalidFile: "请使用安大通导出的第 1 版课表 JSON，当前周应在 1 到 20 之间。"
        case .tooLarge: "课表文件不能超过 1 MB。"
        case .invalidCourse: "请检查课程名称、星期、节次（1 到 13）和周次（1 到 20）。"
        case .tooManyCourses: "一份课表最多可保存 500 门课。"
        }
    }
}

struct LocalTimetable: Codable, Equatable {
    static let weeks = 1...20
    static let days = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    static let fileLimit = 1_048_576

    var anchor = Date()
    var anchorWeek = 1
    var courses: [Course] = []

    func week(on date: Date) -> Int {
        anchorWeek + ScheduleCalendar.weekOffset(from: anchor, to: date)
    }

    func visibleWeek(on date: Date) -> Int {
        min(20, max(1, week(on: date)))
    }

    func courses(in week: Int, day: Int) -> [Course] {
        courses.filter { $0.weekday == day && $0.occurs(inWeek: week) }
            .sorted { ($0.startPeriod, $0.name) < ($1.startPeriod, $1.name) }
    }

    func validated() throws -> Self {
        guard Self.weeks.contains(anchorWeek) else { throw TimetableError.invalidFile }
        guard courses.count <= 500 else { throw TimetableError.tooManyCourses }
        // Check the bounds before expanding week ranges or adding period offsets.
        guard Set(courses.map(\.courseID)).count == courses.count, courses.allSatisfy({
            !$0.courseID.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.name.count <= 100 && $0.location.count <= 100 && $0.teacher.count <= 100
                && (1...7).contains($0.weekday) && (1...13).contains($0.startPeriod)
                && (1...(14 - $0.startPeriod)).contains($0.duration)
                && Self.weeks.contains($0.startWeek) && ($0.startWeek...20).contains($0.endWeek)
        }) else { throw TimetableError.invalidCourse }
        return self
    }

    static func importing(_ data: Data, now: Date = Date()) throws -> Self {
        guard data.count <= fileLimit else { throw TimetableError.tooLarge }
        guard let file = try? JSONDecoder().decode(ExperienceScheduleDocumentV1.self, from: data),
              file.version == 1, !file.courses.isEmpty else { throw TimetableError.invalidFile }
        // A course may meet several times a week with the same external ID.
        let courses = file.courses.map {
            Course(weekday: $0.weekday, startWeek: $0.startWeek, endWeek: $0.endWeek,
                   location: $0.location, name: $0.name, teacher: $0.teacher,
                   duration: $0.duration, startPeriod: $0.startPeriod,
                   courseID: UUID().uuidString, weekIndexes: $0.weekIndexes)
        }
        return try Self(anchor: now, anchorWeek: file.currentWeek, courses: courses).validated()
    }

    func export(now: Date = Date()) throws -> Data {
        let doc = ExperienceScheduleDocumentV1(version: 1, semester: .current(date: now),
            currentWeek: visibleWeek(on: now), courses: courses)
        let data = try JSONEncoder().encode(doc)
        guard data.count <= Self.fileLimit else { throw TimetableError.tooLarge }
        return data
    }

    func widgetSnapshot(at date: Date) -> ScheduleWidgetSnapshot {
        let current = week(on: date)
        guard Self.weeks.contains(current) else { return .unavailable(.expired, updatedAt: date) }
        return .make(courses: courses, currentWeek: current, updatedAt: date)
    }

    static func example(now: Date = Date()) -> Self {
        let items = [
            ("高等数学", "博学南楼 A301", 1, 1), ("大学英语", "博学北楼 B202", 1, 6),
            ("程序设计", "计算机实验室 3", 2, 3), ("线性代数", "博学南楼 A201", 3, 1),
            ("大学物理", "笃行北楼 B302", 4, 6), ("体育", "体育场", 5, 3)
        ]
        return Self(anchor: now, courses: items.map { name, room, day, start in
            Course(weekday: day, startWeek: 1, endWeek: 16, location: room, name: name,
                   teacher: "", duration: 2, startPeriod: start, courseID: UUID().uuidString, weekIndexes: [])
        })
    }
}

@Observable @MainActor
final class ScheduleLibrary {
    private(set) var plan = LocalTimetable()
    private(set) var loaded = false
    private(set) var widgetMessage = "正在同步课表..."
    var error: String?
    private let file: URL
    private let snapshots: ScheduleWidgetSnapshotStore

    init(directory: URL = .applicationSupportDirectory, snapshots: ScheduleWidgetSnapshotStore = .shared) {
        file = directory.appending(path: "LocalSchedule/timetable.json")
        self.snapshots = snapshots
    }

    static func current() -> ScheduleLibrary {
        guard let directory = AppRuntime.testDirectory else { return ScheduleLibrary() }
        return ScheduleLibrary(directory: directory, snapshots: .init(fileURL: directory.appending(path: "widget.json")))
    }

    func load() {
        do {
            plan = try JSONDecoder().decode(LocalTimetable.self, from: Data(contentsOf: file)).validated()
            loaded = true
        } catch CocoaError.fileReadNoSuchFile {
            loaded = true
        } catch {
            self.error = "无法读取本机课表，请稍后重试。原文件已保留。"
        }
    }

    @discardableResult
    func save(_ proposed: LocalTimetable) -> Bool {
        do {
            let checked = try proposed.validated()
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(checked).write(to: file, options: [.atomic, .completeFileProtection])
            plan = checked
            return true
        } catch {
            self.error = (error as? TimetableError)?.errorDescription ?? "本机课表保存失败，请检查设备存储空间后重试。"
            return false
        }
    }

    func syncWidget() async {
        guard loaded else { return }
        let snapshot = plan.widgetSnapshot(at: Date())
        do {
            try await snapshots.save(snapshot)
            guard !Task.isCancelled else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget")
            widgetMessage = snapshot.status == .expired ? "请在课表设置中校准教学周。" : snapshot.synchronizationSummary
        } catch {
            widgetMessage = "课表已保存在本机，小组件暂时无法同步。请检查安装的版本是否支持共享课表。"
        }
    }
}
