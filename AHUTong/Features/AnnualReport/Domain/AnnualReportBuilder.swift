import Foundation

private typealias Report = AnnualReportPayload
private let calendar = ScheduleCalendar.campus

private func dayText(_ date: Date) -> String {
    date.formatted(Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day())
}

private func timeOfDay(_ date: Date) -> Int {
    Int(date.timeIntervalSince(calendar.startOfDay(for: date)))
}

private func clock(_ seconds: Int, withSeconds: Bool = false) -> String {
    let hm = String(format: "%02d:%02d", seconds / 3600, seconds / 60 % 60)
    return withSeconds ? hm + String(format: ":%02d", seconds % 60) : hm
}

private func nonblank(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

private func ratio(_ n: Int, _ d: Int) -> Double {
    d > 0 ? (Double(n) / Double(d) * 1000).rounded() / 1000 : 0
}

private func distinct(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { seen.insert($0).inserted }
}

private func mostFrequent(_ values: [String]) -> (name: String, count: Int)? {
    let counts = values.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
    return counts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }.map { ($0.key, $0.value) }
}

/// All dates use the campus timezone. A successful empty source and a missing source have different H5 scenes.
struct AnnualReportBuilder: Sendable {
    private let year: Int
    private let postgraduate: Bool
    private let dataStartAt: Date?
    private let today: Date
    private var student: StudentFacts?
    private var cardAvailable = false
    private var ledger = CardLedger()
    private var windowMap: [String: String]?
    private var exams: [ExamRecord]?
    private var attendanceRecords: [AttendanceRecord]?
    private var semesters: [TimetableSemester]?

    init(year: Int, dataStartAt: Date? = nil, today: Date = Date(), postgraduate: Bool = false) {
        self.postgraduate = postgraduate
        self.year = year
        self.dataStartAt = dataStartAt
        self.today = calendar.startOfDay(for: today)
    }

    mutating func setPersona(_ facts: StudentFacts?) { student = facts }
    mutating func markCardAvailable() { cardAvailable = true }
    mutating func addCardRecord(_ record: CardRecord) { ledger.add(record, year: year) }
    mutating func setWindowMap(_ map: [String: String]?) { windowMap = map }
    mutating func setTimetable(_ list: [TimetableSemester]) { semesters = list }
    mutating func setExams(_ records: [ExamRecord]) { exams = records }
    mutating func setAttendance(_ records: [AttendanceRecord]) {
        attendanceRecords = records.filter { record in
            guard let date = record.punchTime ?? record.classStart else { return false }
            return calendar.component(.year, from: date) == year
        }
    }

    func build() -> AnnualReportPayload {
        // An incomplete page sequence must never leak partial totals into scenes, ranges or persona.
        let card = cardAvailable && !ledger.overflowed ? ledger : nil
        let meals = card.flatMap { $0.canteen.count > 0 ? $0 : nil }
        let timetable = semesters.map(computeTimetable)
        let exam = computeExams()
        let attendance = computeAttendance(timetable: timetable?.summary)
        let breakfast = card?.breakfast(classDays: Set(timetable?.days ?? []))
        let early = card?.breakfastEarly(timetable?.earlyDays ?? [])
        let dinner = card?.dinner(timetable?.evenings ?? [:])
        let window = meals?.window(windowMap)
        let activity = card.flatMap { computeActivity(card: $0, timetable: timetable) }
        let code = card?.personaCode(early: early, breakfast: breakfast, leads: attendance.leads)

        var missing: [Report.MissingSource] = []
        if card == nil { missing.append(.init(id: "card", label: "校园卡", action: "去绑定")) }
        if attendanceRecords == nil { missing.append(.init(id: "attendance", label: "考勤", action: "去授权")) }
        if !postgraduate && exams == nil { missing.append(.init(id: "exam", label: "教务", action: "去绑定")) }
        if semesters == nil { missing.append(.init(id: "timetable", label: "课表", action: "去刷新")) }

        let scenes = Report.SceneId.allCases.filter { scene in
            switch scene {
            case .cover, .finale: true
            case .bill, .breakfast, .wallet: card != nil
            case .meals, .extremes: meals != nil
            case .breakfastEarly: early != nil
            case .dinner: dinner != nil
            case .window: window?.top != nil
            case .exam: (exam.summary?.count ?? 0) > 0
            case .hardestDay: exams != nil
            case .attendance, .punch: attendance.summary != nil
            case .timetable, .earlyWeekend, .classDays: timetable != nil
            case .activity, .fullestDay: activity != nil
            case .personaCode: code != nil
            }
        }

        let hasData = card != nil || attendanceRecords != nil || exams != nil || semesters != nil
        let coverage = Report.Coverage(
            dataStartAt: dataStartAt.map(dayText) ?? (hasData ? "\(year)-01-01" : nil),
            card: .init(available: card != nil, from: card?.firstDay.map(dayText), to: card?.lastDay.map(dayText),
                        recordCount: card?.recordCount ?? 0),
            attendance: attendance.coverage, exam: exam.coverage,
            timetable: .init(available: timetable != nil, semesters: semesters?.map(\.id) ?? [],
                             from: timetable?.days.first.map(dayText), to: timetable?.days.last.map(dayText))
        )
        return Report(
            schemaVersion: 2, year: year, timezone: "Asia/Shanghai", scenes: scenes, coverage: coverage,
            missingSources: missing, persona: student.map(persona), bill: card?.bill(year: year), meals: meals?.meals,
            breakfast: breakfast, breakfastEarly: early, extremes: meals?.extremes, window: window,
            exam: exam.summary, attendance: attendance.summary, punch: attendance.punch, timetable: timetable?.summary,
            activity: activity?.summary, fullestDay: activity?.fullestDay, wallet: card?.wallet, dinner: dinner,
            classDays: timetable?.classDays, personaCode: code
        )
    }

    private func persona(_ student: StudentFacts) -> Report.Persona {
        func days(since date: Date?) -> Int? {
            guard let date else { return nil }
            return calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day
        }
        let lived = days(since: student.birthDate).flatMap { $0 > 0 ? $0 : nil }
        let enrolled = days(since: student.admissionDate).flatMap { $0 >= 0 ? $0 : nil }
        let share = lived.flatMap { total in enrolled.map { ratio($0, total) } }
        return .init(major: nonblank(student.major), department: nonblank(student.department),
                     gradeLabel: nil, campus: nonblank(student.campus), birthDate: student.birthDate.map(dayText),
                     admissionDate: student.admissionDate.map(dayText), daysSinceAdmission: enrolled,
                     highSchool: nonblank(student.highSchool), lifeShareAtAHU: share, daysSinceBirth: lived)
    }
}

// MARK: - Classes
private extension AnnualReportBuilder {
    struct Session {
        let start: Int
        let end: Int
        let course: String
        let building: String
        let units: Int
    }

    struct TimetableStats {
        let summary: Report.Timetable
        let classDays: Report.ClassDays
        let days: [Date]
        let sessions: [Date: [Session]]
        let earlyDays: Set<Date>
        let evenings: [Date: (start: Int, end: Int)]
    }

    static func seconds(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard !numbers.isEmpty, numbers.count == parts.count, numbers.count <= 3,
              (0...23).contains(numbers[0]), numbers.dropFirst().allSatisfy({ (0...59).contains($0) }) else { return nil }
        return zip(numbers, [3600, 60, 1]).reduce(0) { $0 + $1.0 * $1.1 }
    }

    func computeTimetable(_ semesters: [TimetableSemester]) -> TimetableStats {
        var sessions: [Date: [Session]] = [:]
        var courses = Set<String>()
        var weekend = 0
        for semester in semesters {
            let monday = calendar.startOfDay(for: semester.week1Monday)
            for activity in semester.activities {
                courses.insert(activity.courseName)
                guard let start = Self.seconds(activity.startTime), (1...7).contains(activity.weekday),
                      (1...32).contains(activity.startUnit), (activity.startUnit...32).contains(activity.endUnit) else { continue }
                let units = activity.endUnit - activity.startUnit + 1
                let session = Session(start: start, end: (start + units * 45 * 60) % 86400, course: activity.courseName,
                                      building: activity.building, units: units)
                for week in Set(activity.weekIndexes) where (1...53).contains(week) {
                    let offset = (week - 1) * 7 + activity.weekday - 1
                    guard let day = calendar.date(byAdding: .day, value: offset, to: monday),
                          calendar.component(.year, from: day) == year else { continue }
                    sessions[day, default: []].append(session)
                    if activity.weekday >= 6 { weekend += 1 }
                }
            }
        }
        let days = sessions.keys.sorted()
        var early = Set<Date>()
        var evenings: [Date: (start: Int, end: Int)] = [:]
        var fullest: Report.ClassDayFullness?
        for day in days {
            let classes = sessions[day, default: []]
            if classes.contains(where: { $0.start == 8 * 3600 }) { early.insert(day) }
            let late = classes.filter { $0.start >= 19 * 3600 }
            if let first = late.map(\.start).min(), let last = late.map(\.end).max() { evenings[day] = (first, last) }
            let units = classes.reduce(0) { $0 + $1.units }
            let names = distinct(classes.map(\.course))
            if let best = fullest, (units, names.count) <= (best.units, best.courses.count) { continue }
            fullest = .init(date: dayText(day), units: units, courses: names)
        }
        let all = sessions.values.flatMap { $0 }
        let top = mostFrequent(all.compactMap { nonblank($0.building) })
        let summary = Report.Timetable(
            semesterCount: semesters.count, courseCount: courses.count, sessionCount: all.count,
            totalMinutes: all.reduce(0) { $0 + $1.units * 45 }, earlyEightCount: all.filter { $0.start == 8 * 3600 }.count,
            weekendSessionCount: weekend, topBuilding: top.map { .init(name: $0.name, count: $0.count) }
        )
        let classes = Report.ClassDays(earlyEightDays: early.count, weekendClassDays: days.filter { [1, 7].contains(calendar.component(.weekday, from: $0)) }.count,
                                       fullest: fullest)
        return .init(summary: summary, classDays: classes, days: days, sessions: sessions, earlyDays: early, evenings: evenings)
    }
}

// MARK: - Exams and attendance
private extension AnnualReportBuilder {
    struct ExamMoment {
        let record: ExamRecord
        let start: Date
        let end: Date
    }

    func computeExams() -> (summary: Report.Exam?, coverage: Report.ExamCoverage) {
        guard let exams else { return (nil, .init(available: false, semesterCount: 0, from: nil, to: nil)) }
        let moments = exams.compactMap { record -> ExamMoment? in
            guard let start = record.start, calendar.component(.year, from: start) == year else { return nil }
            return ExamMoment(record: record, start: start, end: record.end ?? start)
        }
        let byDay = Dictionary(grouping: moments) { calendar.startOfDay(for: $0.start) }
        let days = byDay.keys.sorted()
        var hardest: Report.HardestDay?
        var busiest: Report.BusiestDay?
        var backToBack = 0
        for day in days {
            let items = byDay[day, default: []].sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            guard let start = items.first?.start, let end = items.map(\.end).max() else { continue }
            let span = Int(end.timeIntervalSince(start)) / 60
            if (span, items.count) > (hardest?.spanMinutes ?? -1, hardest?.examCount ?? 0) {
                hardest = .init(date: dayText(day), startTime: clock(timeOfDay(start)), endTime: clock(timeOfDay(end)),
                                spanMinutes: span, examCount: items.count, courses: items.map(\.record.courseName))
            }
            if items.count > (busiest?.count ?? 0) { busiest = .init(date: dayText(day), count: items.count) }
            for (previous, next) in zip(items, items.dropFirst()) {
                let minutes = Int(next.start.timeIntervalSince(previous.end)) / 60
                if (0...120).contains(minutes) { backToBack += 1 }
            }
        }
        let seats = moments.compactMap { nonblank($0.record.seatNum) }.filter { Int32($0) != nil }
        let rooms = moments.compactMap { nonblank($0.record.location) }
        let mainRoom = mostFrequent(rooms).map { room in
            let parts = room.name.components(separatedBy: "-")
            return parts.count >= 3 ? "\(parts[0]) \(parts[parts.count - 1])" : room.name
        }
        // January finals belong to the previous autumn term. February–July is spring.
        let terms = Set(days.map { date in
            switch calendar.component(.month, from: date) {
            case 1: 0
            case 2...7: 1
            default: 2
            }
        })
        let weeks = Set(days.map { ScheduleCalendar.monday(containing: $0) })
        let summary = Report.Exam(count: moments.count, roomCount: Set(rooms).count,
                                  luckySeat: mostFrequent(seats).map { .init(seatNum: $0.name, count: $0.count) },
                                  hardestDay: hardest, busiestDay: busiest, backToBackCount: backToBack,
                                  weekCount: weeks.count, mainRoom: mainRoom)
        return (summary, .init(available: true, semesterCount: terms.count,
                               from: days.first.map(dayText), to: days.last.map(dayText)))
    }

    struct AttendanceStats {
        let summary: Report.Attendance?
        let punch: Report.Punch?
        let coverage: Report.SourceRange
        let leads: [Int]
    }

    func computeAttendance(timetable: Report.Timetable?) -> AttendanceStats {
        let rows = attendanceRecords ?? []
        let dates = rows.compactMap { $0.punchTime ?? $0.classStart }
        let coverage = Report.SourceRange(available: attendanceRecords != nil, from: dates.min().map(dayText),
                                          to: dates.max().map(dayText), recordCount: rows.count)
        guard !rows.isEmpty else { return .init(summary: nil, punch: nil, coverage: coverage, leads: []) }
        let courses = rows.compactMap { nonblank($0.courseName) }
        let counts = rows.reduce(into: [AttendanceStatus: Int]()) { $0[$1.status, default: 0] += 1 }
        let normal = counts[.normal, default: 0], late = counts[.late, default: 0], absent = counts[.absent, default: 0]
        let summary = Report.Attendance(normal: normal, late: late, absent: absent, leave: counts[.leave, default: 0],
                                        rate: ratio(normal, normal + late + absent), courseCount: Set(courses).count,
                                        topCourse: mostFrequent(courses).map { .init(name: $0.name, count: $0.count) })

        let observed = mostFrequent(rows.compactMap { nonblank($0.building) })
        let building: Report.PunchBuilding?
        if let timetable, let top = timetable.topBuilding, observed == nil || 2 * summary.courseCount < timetable.courseCount {
            building = .init(name: top.name, count: top.count, source: "timetable")
        } else {
            building = observed.map { .init(name: $0.name, count: $0.count, source: "attendance") }
        }
        var earliest: Report.PunchEarliest?
        var earliestLead = 0
        var tightest: Report.PunchTightest?
        var leads: [Int] = []
        for row in rows {
            guard let punch = row.punchTime, let start = row.classStart else { continue }
            let lead = Int(start.timeIntervalSince(punch))
            guard lead > 0 else { continue }
            leads.append(lead)
            if lead > earliestLead {
                earliestLead = lead
                earliest = .init(date: dayText(punch), courseName: row.courseName,
                                 punchTime: clock(timeOfDay(punch), withSeconds: true),
                                 startTime: clock(timeOfDay(start), withSeconds: true), leadMinutes: lead / 60)
            }
            if row.status == .normal, lead < (tightest?.leadSeconds ?? .max) {
                tightest = .init(date: dayText(punch), courseName: row.courseName,
                                 punchTime: clock(timeOfDay(punch), withSeconds: true),
                                 startTime: clock(timeOfDay(start), withSeconds: true), leadSeconds: lead)
            }
        }
        // Android v2 displays the middle entries in source order. Only persona uses a sorted median.
        let mean = leads.isEmpty ? nil : Int((Double(leads.reduce(0, +)) / Double(leads.count)).rounded())
        let punch = Report.Punch(earliest: earliest, tightest: tightest, topBuilding: building,
                                 leadMedianSeconds: middleValue(leads).map { Int($0.rounded()) },
                                 leadMeanSeconds: mean, lastMinuteCount: leads.filter { $0 <= 60 }.count)
        return .init(summary: summary, punch: punch, coverage: coverage, leads: leads)
    }
}

private func middleValue(_ values: [Int]) -> Double? {
    guard !values.isEmpty else { return nil }
    return Double(values[(values.count - 1) / 2] + values[values.count / 2]) / 2
}

// MARK: - Campus activity
private extension AnnualReportBuilder {
    func computeActivity(card: CardLedger, timetable: TimetableStats?) -> (summary: Report.Activity, fullestDay: Report.FullestDay)? {
        let punches = (attendanceRecords ?? []).compactMap { record -> (time: Date, building: String)? in
            guard let time = record.punchTime else { return nil }
            return (time, record.building)
        }
        let punched = Dictionary(grouping: punches) { calendar.startOfDay(for: $0.time) }
        let dates = Set(card.days.keys).union(timetable?.days ?? []).union(punched.keys).sorted()
        var days: [Report.ActivityDay] = []
        var longest = 0
        var streak = 0
        var streakEnd = 0
        var fullest: Report.FullestDay?
        for (index, day) in dates.enumerated() {
            if index > 0, calendar.date(byAdding: .day, value: 1, to: dates[index - 1]) == day { streak += 1 }
            else { streak = 1 }
            if streak > longest { longest = streak; streakEnd = index }

            let spending = card.days[day]
            let sessions = timetable?.sessions[day] ?? []
            let records = punched[day, default: []]
            let times = (spending?.times ?? []) + records.map { timeOfDay($0.time) }
            let meals = spending?.times.count ?? 0
            let events = meals + sessions.count + records.count
            days.append(.init(date: dayText(day), meals: meals, classes: sessions.count, punches: records.count))

            guard let start = (times + sessions.map(\.start)).min(), let end = (times + sessions.map(\.end)).max() else { continue }
            let span = (end - start) / 60
            if let best = fullest, (events, span) <= (best.events, best.spanMinutes) { continue }
            let places = (spending?.places ?? []) + sessions.compactMap { nonblank($0.building) } + records.compactMap { nonblank($0.building) }
            fullest = .init(date: dayText(day), events: events, startTime: clock(start), endTime: clock(end),
                            spanMinutes: span, places: distinct(places))
        }
        guard let fullest else { return nil }
        let summary = Report.Activity(activeDays: days.count, longestStreak: longest,
                                      streakStart: days[streakEnd - longest + 1].date, streakEnd: days[streakEnd].date, days: days)
        return (summary, fullest)
    }
}

// MARK: - Card ledger
private extension AnnualReportBuilder {
    struct Expense {
        var count = 0
        var fen: Int64 = 0

        mutating func add(_ amount: Int64) {
            count += 1
            fen += amount
        }
    }

    struct SpendingDay {
        var times: [Int] = []
        var places: [String] = []
        var meals: [Report.MealLine] = []
        var mealFen: Int64 = 0
        var dinners: [Int] = []
    }

    struct Terminal {
        let canteen: String
        let location: String
        var expense = Expense()
    }

    /// Keep only statistics and the fields needed for the busiest-day breakdown.
    struct CardLedger {
        var recordCount = 0
        var overflowed = false
        var firstDay: Date?
        var lastDay: Date?
        var days: [Date: SpendingDay] = [:]
        var canteen = Expense()
        var total = Expense()
        var months = Array(repeating: Expense(), count: 12)
        var canteenMonths = Array(repeating: Expense(), count: 12)
        var portions = Array(repeating: Expense(), count: 4)
        var breakfastDays = Set<Date>()
        var terminals: [String: Terminal] = [:]
        var earliest: Report.MealMoment?
        var latestNight: Report.MealMoment?
        var first: (time: Date, meal: Report.MealMoment)?
        var last: (time: Date, meal: Report.MealMoment)?
        var priciest: Report.MealMoment?
        var minimum: Int64?
        var maximum: Int64?

        mutating func add(_ record: CardRecord, year: Int) {
            // Before 04:00, a purchase still belongs to the previous spending day.
            let day = calendar.startOfDay(for: record.time.addingTimeInterval(-4 * 3600))
            guard calendar.component(.year, from: day) == year else { return }
            recordCount += 1
            firstDay = min(firstDay ?? day, day)
            lastDay = max(lastDay ?? day, day)
            if let balance = record.balanceAfterFen {
                minimum = min(minimum ?? balance, balance)
                maximum = max(maximum ?? balance, balance)
            }
            let amount = record.amountFen
            guard record.kind != .income, amount > 0 else { return }
            guard amount <= Int64.max - total.fen else { overflowed = true; return }
            let month = calendar.component(.month, from: day) - 1
            let second = timeOfDay(record.time)
            total.add(amount)
            months[month].add(amount)
            days[day, default: SpendingDay()].times.append(second)
            guard record.kind == .meal else { return }

            canteen.add(amount)
            canteenMonths[month].add(amount)
            let time = clock(second)
            days[day]?.meals.append(.init(time: time, amountFen: amount, name: record.name))
            days[day]?.mealFen += amount
            days[day]?.places += [record.canteen, record.location].compactMap(nonblank)

            let hour = second / 3600
            let bucket: Int
            switch hour {
            case 6...9:
                bucket = 0
                breakfastDays.insert(day)
            case 10...14:
                bucket = 1
            case 16...21:
                bucket = 2
                days[day]?.dinners.append(second)
            default:
                bucket = 3
            }
            portions[bucket].add(amount)
            if bucket == 1 || bucket == 2 {
                let terminal = Terminal(canteen: record.canteen, location: record.location)
                terminals[record.terminal, default: terminal].expense.add(amount)
            }

            let meal = Report.MealMoment(date: dayText(day), time: time, amountFen: amount)
            if time < (earliest?.time ?? "24:00") { earliest = meal }
            if hour >= 22, time > (latestNight?.time ?? "") { latestNight = meal }
            if record.time < (first?.time ?? .distantFuture) { first = (record.time, meal) }
            if record.time > (last?.time ?? .distantPast) { last = (record.time, meal) }
            if amount > (priciest?.amountFen ?? 0) { priciest = meal }
        }

        func bill(year: Int) -> Report.Bill {
            let monthly = months.indices.map { index in
                Report.MonthExpense(month: String(format: "%04d-%02d", year, index + 1),
                                    expenseFen: months[index].fen, count: months[index].count,
                                    canteenFen: canteenMonths[index].fen, canteenCount: canteenMonths[index].count)
            }
            let peak = days.filter { !$0.value.meals.isEmpty }.max { a, b in
                let lhs = (a.value.mealFen, a.value.meals.count), rhs = (b.value.mealFen, b.value.meals.count)
                return lhs == rhs ? a.key > b.key : lhs < rhs
            }
            let maxDay = peak.map { Report.MaxDay(date: dayText($0.key), expenseFen: $0.value.mealFen, count: $0.value.meals.count) }
            return .init(totalExpenseFen: total.fen, expenseCount: total.count, activeDays: days.count,
                         monthly: monthly, maxDay: maxDay, maxDayMeals: peak?.value.meals.sorted { $0.time < $1.time } ?? [],
                         canteenFen: canteen.fen, canteenCount: canteen.count,
                         nonCanteenFen: total.fen - canteen.fen, nonCanteenCount: total.count - canteen.count)
        }

        var meals: Report.Meals {
            let amounts = portions.map(\.fen), counts = portions.map(\.count)
            return .init(amountsFen: .init(buckets: amounts), counts: .init(buckets: counts),
                         amountShare: shares(amounts), countShare: shares(counts.map(Int64.init)))
        }

        var extremes: Report.Extremes { .init(earliestMeal: earliest, latestNight: latestNight) }

        var wallet: Report.Wallet {
            .init(balanceMinFen: minimum, balanceMaxFen: maximum, firstMeal: first?.meal,
                  lastMeal: last?.meal, priciestMeal: priciest)
        }

        func window(_ names: [String: String]?) -> Report.Window {
            let known = terminals.filter { names?[$0.key] != nil }
            let top = known.max { a, b in
                let lhs = a.value.expense.count, rhs = b.value.expense.count
                return lhs == rhs ? a.key > b.key : lhs < rhs
            }.map { id, terminal in
                let count = Int64(terminal.expense.count), fen = terminal.expense.fen
                let average = fen / count + (fen % count * 2 >= count ? 1 : 0)
                return Report.WindowTop(terminal: id, windowName: names?[id], canteen: terminal.canteen,
                                        location: terminal.location, mealCount: terminal.expense.count, avgFen: average)
            }
            return .init(mappingAvailable: names != nil, top: top)
        }

        func breakfast(classDays: Set<Date>) -> Report.Breakfast {
            let eligible = classDays.union(days.keys).count
            return .init(eligibleDays: eligible, consumptionDays: days.count, classDays: classDays.count,
                         breakfastDays: breakfastDays.count, rate: ratio(breakfastDays.count, eligible),
                         earlyEightDays: 0, earlyEightBreakfastDays: 0, earlyEightRate: 0,
                         otherDays: 0, otherBreakfastDays: 0, otherRate: 0)
        }

        func breakfastEarly(_ early: Set<Date>) -> Report.Breakfast? {
            guard !early.isEmpty else { return nil }
            let ate = early.intersection(breakfastDays).count
            let spent = early.intersection(days.keys).count
            let otherDays = days.count - spent, otherAte = breakfastDays.count - ate
            return .init(eligibleDays: early.count, consumptionDays: spent, classDays: early.count,
                         breakfastDays: ate, rate: ratio(ate, early.count),
                         earlyEightDays: early.count, earlyEightBreakfastDays: ate, earlyEightRate: ratio(ate, early.count),
                         otherDays: otherDays, otherBreakfastDays: otherAte, otherRate: ratio(otherAte, otherDays))
        }

        func dinner(_ evenings: [Date: (start: Int, end: Int)]) -> Report.Dinner? {
            guard !evenings.isEmpty else { return nil }
            var before = 0, after = 0
            for (day, range) in evenings {
                let times = days[day]?.dinners ?? []
                if times.contains(where: { $0 < range.start }) { before += 1 }
                else if times.contains(where: { $0 >= range.end }) { after += 1 }
            }
            return .init(eveningClassDays: evenings.count, beforeClass: before, afterClass: after, skipped: evenings.count - before - after)
        }

        func personaCode(early: Report.Breakfast?, breakfast: Report.Breakfast?, leads: [Int]) -> Report.PersonaCode? {
            let regular = portions[1].count + portions[2].count
            guard regular >= 20, leads.count >= 5, let typical = middleValue(leads.sorted()),
                  let frequent = terminals.values.map(\.expense.count).max() else { return nil }
            let rate: Double
            if let early, early.earlyEightDays >= 5 { rate = early.earlyEightRate }
            else if let breakfast, breakfast.eligibleDays >= 5 { rate = breakfast.rate }
            else { return nil }
            return .init(earlyBird: rate >= 0.5, loyal: Double(frequent) / Double(regular) >= 0.35, lastMinute: typical <= 120)
        }
    }
}

private extension AnnualReportPayload.MealValues {
    init(buckets: [T]) {
        self.init(breakfast: buckets[0], lunch: buckets[1], dinner: buckets[2], night: buckets[3])
    }
}

// Largest remainder, with ties in meal order, makes the four shares sum to exactly 1,000 thousandths.
private func shares(_ parts: [Int64]) -> Report.MealValues<Double> {
    let total = parts.reduce(0, +)
    guard total > 0 else { return .init(breakfast: 0, lunch: 0, dinner: 0, night: 0) }
    let exact = parts.map { Double($0) * 1000 / Double(total) }
    var units = exact.map(Int.init)
    let order = exact.indices.sorted { exact[$0] - Double(units[$0]) > exact[$1] - Double(units[$1]) }
    for index in order.prefix(1000 - units.reduce(0, +)) { units[index] += 1 }
    return .init(buckets: units.map { Double($0) / 1000 })
}
