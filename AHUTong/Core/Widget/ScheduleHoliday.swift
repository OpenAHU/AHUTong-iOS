import Foundation

struct ScheduleHoliday: Codable, Equatable, Sendable {
    let date: String
    let name: String
    let isOffDay: Bool
    var badge: String { isOffDay ? "休" : "调" }
    var title: String { name + (isOffDay ? "放假" : "调休补班") }
    var notice: String { "\(title)，上课及补课安排请以学校通知为准。" }
}

/// Calendar dates refer to campus time, including when the device is overseas.
struct ScheduleHolidayCalendar: Sendable {
    struct Year: Codable, Sendable {
        let year: Int
        let papers: [String]
        let days: [ScheduleHoliday]
    }

    private(set) var years = Set<Int>()
    private var days: [Date: ScheduleHoliday] = [:]

    static let bundled: Self = {
        var result = Self()
        if let url = Bundle.main.url(forResource: "Holidays-CN", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let records = try? JSONDecoder().decode([Year].self, from: data) {
            for record in records { _ = result.insert(record, expected: record.year) }
        }
        return result
    }()

    subscript(date: Date?) -> ScheduleHoliday? {
        guard let date else { return nil }
        return days[ScheduleCalendar.campus.startOfDay(for: date)]
    }

    static func years(for dates: [Date]) -> Set<Int> {
        var result = Set<Int>()
        for date in dates {
            let calendar = ScheduleCalendar.campus
            let year = calendar.component(.year, from: date)
            result.insert(year)
            // A January holiday may include a make-up day in December.
            if calendar.component(.month, from: date) == 12 { result.insert(year + 1) }
        }
        return result
    }

    static func cacheURL(_ year: Int) -> URL {
        (ScheduleWidgetSnapshotStore.sharedContainerURL ?? URL.cachesDirectory)
            .appendingPathComponent("holiday-cn-\(year).json")
    }

    static func local(for date: Date) -> Self {
        var result = bundled
        let monday = ScheduleCalendar.monday(containing: date)
        let dates = [monday, date, date.addingTimeInterval(21 * 86400)]
        for year in years(for: dates).sorted() where !result.years.contains(year) {
            if let data = try? Data(contentsOf: cacheURL(year)),
               let record = try? JSONDecoder().decode(Year.self, from: data) {
                _ = result.insert(record, expected: year)
            }
        }
        return result
    }

    mutating func insert(_ record: Year, expected: Int) -> Bool {
        guard record.year == expected, !record.papers.isEmpty, !record.days.isEmpty else { return false }
        let calendar = ScheduleCalendar.campus
        let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        var parsed = [Date: ScheduleHoliday]()
        for day in record.days {
            guard let date = try? format.parse(day.date), format.format(date) == day.date,
                  !day.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, day.name.count <= 40,
                  parsed[calendar.startOfDay(for: date)] == nil else { return false }
            let year = calendar.component(.year, from: date)
            let month = calendar.component(.month, from: date)
            guard year == expected || (year == expected - 1 && month == 12)
                || (year == expected + 1 && month == 1) else { return false }
            parsed[calendar.startOfDay(for: date)] = day
        }
        days.merge(parsed) { _, new in new }
        years.insert(expected)
        return true
    }
}
