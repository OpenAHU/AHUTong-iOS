import Foundation

enum GraduateAcademicParser {
    private typealias Row = [String: Any]

    private static func text(_ value: Any?) -> String {
        let string = value as? String ?? (value as? NSNumber)?.stringValue ?? ""
        return string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validTermCode(_ value: String) -> Bool {
        value.wholeMatch(of: #/[a-zA-Z0-9_-]{1,40}/#) != nil
    }

    static func term(in data: Data, next: Bool, now: Date = Date()) throws -> String {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Row], !rows.isEmpty else {
            throw CampusCoreError.invalidResponse
        }
        var codes = Set<String>()
        var selected: String?
        var matched: String?
        let current = Semester.current(date: now)
        let target = next ? current.next : current
        for row in rows {
            let code = text(row["termcode"]), name = text(row["termname"])
            guard validTermCode(code), codes.insert(code).inserted, !name.isEmpty else {
                throw CampusCoreError.invalidResponse
            }
            if ["true", "1"].contains(text(row["selected"]).lowercased()) {
                guard selected == nil else { throw CampusCoreError.invalidResponse }
                selected = code
            }
            if let match = name.wholeMatch(of: #/(\d{4})\s*[-—–]\s*(\d{4})\s*(?:学年)?\s*([春秋])学期/#),
               "\(match.1)-\(match.2)" == target.schoolYear,
               (match.3 == "秋" ? "1" : "2") == target.term {
                matched = code
            }
        }
        guard let code = matched ?? (next ? nil : selected) else { throw GraduatePortalError.noTerm }
        return code
    }

    // GMIS's "week" is a weekday. Use the same public teaching calendar as Android.
    static func week(in data: Data, now: Date) throws -> Int {
        struct CalendarResponse: Decodable {
            let startDate: String
            let weeks: Int?
        }
        let value = try JSONDecoder().decode(CalendarResponse.self, from: data)
        let formatter = Date.ISO8601FormatStyle(timeZone: ScheduleCalendar.campus.timeZone).year().month().day()
        guard let start = try? formatter.parse(value.startDate), formatter.format(start) == value.startDate else {
            throw CampusCoreError.invalidResponse
        }
        let week = ScheduleCalendar.weekOffset(from: start, to: now) + 1
        guard week >= 1, week <= min(value.weeks ?? 20, 20) else { throw GraduatePortalError.noTerm }
        return week
    }

    static func grades(in data: Data) throws -> CampusGradeReport {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Row else { throw CampusCoreError.invalidResponse }
        var grades: [CampusGrade] = []
        for (key, type) in [("xwklist", "学位课"), ("fxwklist", "非学位课")] {
            guard let rows = root[key] as? [Row] else { throw CampusCoreError.invalidResponse }
            for row in rows {
                let name = text(row["kcmc"]), score = text(row["cj"])
                guard let term = Int(text(row["xxxq"])), term > 0, !name.isEmpty,
                      let credit = Double(text(row["kcxf"])), credit.isFinite, credit >= 0 else {
                    throw CampusCoreError.invalidResponse
                }
                grades.append(CampusGrade(courseName: name, courseCode: text(row["kcbh"]), credit: credit,
                                         score: score.isEmpty ? "暂无" : score, gradePoint: nil,
                                         courseProperty: type, semesterID: term, semesterName: "第\(term)学期"))
            }
        }
        grades.sort { ($0.semesterID ?? 0) > ($1.semesterID ?? 0) }
        return CampusGradeReport(grades: grades, gradePointAverage: nil, rank: nil, studentProfiles: [])
    }

    static func weeks(_ label: String) -> [Int]? {
        let odd = label.contains("单"), even = label.contains("双")
        guard !odd || !even else { return nil }
        let parts = label.replacing(#/[第周单双()（）]/#, with: "")
            .replacing(#/\s*[-—–~～至]\s*/#, with: "-")
            .split(whereSeparator: { ",，、;；".contains($0) || $0.isWhitespace })
        var result = Set<Int>()
        for part in parts {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(bounds.count), let start = Int(bounds[0]),
                  let end = Int(bounds[bounds.count - 1]), start > 0, end >= start, end <= 60 else { return nil }
            result.formUnion(start...end)
        }
        let filtered = result.filter { (!odd || $0 % 2 == 1) && (!even || $0 % 2 == 0) }.sorted()
        return filtered.isEmpty ? nil : filtered
    }

    private static func plain(_ value: Any?) -> String {
        text(value).replacing(#/(?i)<br\s*\/?>/#, with: "\n")
            .replacing(#/<[^>]*>/#, with: "")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "［", with: "[")
            .replacingOccurrences(of: "］", with: "]")
    }

    private static func minute(_ hour: Substring, _ minute: Substring) -> Int? {
        guard let hour = Int(hour), let minute = Int(minute), hour < 24, minute < 60 else { return nil }
        return hour * 60 + minute
    }

    private struct Cell: Hashable {
        let day: Int
        let group: String
        let name: String
        let teacher: String
        let room: String
        let weeks: [Int]

        init?(day: Int, group: String, line: String) {
            guard let match = line.wholeMatch(of: #/(.*?)\[([^\]\n]*周[^\]\n]*)\]\s*(.*)/#),
                  let weeks = GraduateAcademicParser.weeks(String(match.2)) else { return nil }
            self.day = day
            self.group = group
            self.weeks = weeks
            name = match.1.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            let suffix = String(match.3)
            let location = suffix.firstMatch(of: #/\[([^\]]*)\]\s*$/#)
            teacher = String(suffix[..<(location?.range.lowerBound ?? suffix.endIndex)]).trimmingCharacters(in: .whitespaces)
            room = String(location?.1 ?? "").replacing(#/[（(]\s*江淮\s*[）)]|\s+/#, with: "")
                .replacingOccurrences(of: "教学主楼二楼阶梯", with: "主楼二阶")
                .replacingOccurrences(of: "教学主楼", with: "主楼")
        }
    }

    static func courses(in data: Data) throws -> [Course] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Row, let rows = root["rows"] as? [Row] else {
            throw CampusCoreError.invalidResponse
        }
        var sections = Set<Int>()
        var clocks: [Int: (start: Int, end: Int)] = [:]
        var periods: [Cell: Set<Int>] = [:]
        var hasUnscheduled = false
        for row in rows {
            let label = plain(row["mc"])
            let number = Int(text(row["jcid"])) ?? 0
            let timed = (1...20).contains(number) && !label.contains("无节次")
            if timed {
                guard sections.insert(number).inserted else { throw CampusCoreError.invalidResponse }
                if let clock = label.firstMatch(of: #/(\d{1,2}):(\d{2})\s*[-—–~～]\s*(\d{1,2}):(\d{2})/#),
                   let start = minute(clock.1, clock.2), let end = minute(clock.3, clock.4), end > start {
                    clocks[number] = (start, end)
                }
            }
            for day in 1...7 {
                for raw in plain(row["z\(day)"]).split(whereSeparator: \.isNewline) {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard !line.isEmpty else { continue }
                    guard timed, let cell = Cell(day: day, group: text(row["sjbz"]), line: line) else {
                        hasUnscheduled = true
                        continue
                    }
                    periods[cell, default: []].insert(number)
                }
            }
        }
        if periods.isEmpty && hasUnscheduled { throw GraduatePortalError.timetableChanged }
        var courses: [Course] = []
        for (cell, values) in periods {
            // Repeated cells in contiguous periods make one course, except across a session break.
            guard let firstWeek = cell.weeks.first, let lastWeek = cell.weeks.last else { continue }
            let sorted = values.sorted()
            var previousEnd = 0
            for first in sorted where first > previousEnd {
                var last = first
                while values.contains(last + 1) {
                    if let end = clocks[last]?.end, let next = clocks[last + 1]?.start, next - end >= 45 { break }
                    last += 1
                }
                let times = (first...last).compactMap { clocks[$0].map { $0.start..<$0.end } }
                previousEnd = last
                let id = ["gmis", cell.name, cell.teacher, String(cell.day), String(first),
                          cell.weeks.map(String.init).joined(separator: ",")].joined(separator: "|")
                courses.append(Course(weekday: cell.day, startWeek: firstWeek, endWeek: lastWeek,
                                      location: cell.room, name: cell.name, teacher: cell.teacher,
                                      duration: last - first + 1, startPeriod: first, courseID: id, weekIndexes: cell.weeks,
                                      startMinute: clocks[first]?.start, endMinute: clocks[last]?.end, periodTimes: times))
            }
        }
        return courses.sorted { ($0.weekday, $0.startPeriod, $0.id) < ($1.weekday, $1.startPeriod, $1.id) }
    }
}
