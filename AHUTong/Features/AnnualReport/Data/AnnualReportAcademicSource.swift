import Foundation

struct AnnualReportAcademicSource: Sendable {
    typealias Builder = AnnualReportBuilder
    private let client: CampusAuthenticatedClient
    private let root = URL(string: "https://jw.ahu.edu.cn/student/for-std/")!

    init(api: any CampusCoreAPI) {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.urlCache = nil
        client = CampusAuthenticatedClient(campusAPI: api, session: URLSession(configuration: c))
    }

    private func html(_ path: String) async throws -> String {
        let data = try await client.data(url: root.appending(path: path))
        guard data.count < 8_000_000 else { throw CampusWebError.invalidResponse }
        return String(decoding: data, as: UTF8.self)
    }

    func facts(profile: CampusGradeStudentProfile?) async throws -> Builder.StudentFacts? {
        let html = try await html("student-info")
        if let value = Self.facts(in: html) { return value }
        guard let id = profile?.id, !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        return Self.facts(in: try await self.html("student-info/info/\(id)"))
    }

    private static func groups(_ pattern: String, _ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }

    private static func text(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func facts(in html: String) -> Builder.StudentFacts? {
        guard html.contains("baseInfo") else { return nil }
        var fields = [String: String]()
        let keys = ["管理部门", "专业院系", "专业", "校区", "入学日期", "毕业中学", "出生日期"]
        for row in groups(#"<tr\b[^>]*>(.*?)</tr>"#, html) {
            let cells = groups(#"<td\b[^>]*>(.*?)</td>"#, row).map(text)
            for index in stride(from: 0, to: cells.count - 1, by: 2) {
                let value = cells[index + 1]
                if keys.contains(cells[index]), !value.isEmpty, value != "--" { fields[cells[index]] = value }
            }
        }
        let birth = groups(#"class\s*=\s*["'][^"']*darkGrey[^"']*["'][^>]*>[^<]*?(\d{4}-\d{2}-\d{2})"#, html).first
        guard !fields.isEmpty || birth != nil else { return nil }
        return .init(major: fields["专业"], department: fields["管理部门"] ?? fields["专业院系"], campus: fields["校区"],
                     birthDate: ReportDates.day(birth ?? fields["出生日期"]), admissionDate: ReportDates.day(fields["入学日期"]),
                     highSchool: fields["毕业中学"])
    }

    struct Term: Equatable {
        let id: Int
        let name: String
        let start: Date
    }

    static func terms(in html: String, year: Int) throws -> (current: Int, terms: [Term]) {
        func number(_ raw: Any?) -> Int? {
            if let value = raw as? Int { return value }
            if let value = raw as? String { return Int(value) }
            return nil
        }
        func date(_ raw: Any?) -> Date? {
            if let value = raw as? String { return ReportDates.day(value) }
            guard let d = raw as? [String: Any], let y = number(d["year"]),
                  let m = number(d["monthOfYear"]), let day = number(d["dayOfMonth"]) else { return nil }
            return ReportDates.day(String(format: "%04d-%02d-%02d", y, m, day))
        }
        func object(_ key: String) throws -> Any {
            try JSONSerialization.jsonObject(with: AcademicPageData.object(named: key, in: html))
        }
        guard let current = try object("currentSemester") as? [String: Any],
              let id = number(current["id"]), id > 0 else { throw CampusWebError.invalidResponse }
        var terms = [Int: Term]()
        func add(_ value: [String: Any]) {
            guard let key = number(value["id"]), key > 0,
                  let start = date(value["startDate"]) ?? terms[key]?.start,
                  ScheduleCalendar.campus.component(.year, from: start) == year else { return }
            let name = (value["nameZh"] ?? value["name"] ?? value["nameEn"]) as? String
            terms[key] = Term(id: key, name: name ?? terms[key]?.name ?? "学期 \(key)", start: start)
        }
        for select in groups(#"<select\b[^>]*semester[^>]*>(.*?)</select>"#, html) {
            for item in groups(#"<option\b(.*?)</option>"#, select) {
                guard let key = groups(#"\bvalue\s*=\s*['"]?(\d+)"#, item).first,
                      let start = groups(#"data-start-date\s*=\s*['"]([^'"]+)"#, item).first else { continue }
                add(["id": key, "name": text(String(item.drop(while: { $0 != ">" }).dropFirst())), "startDate": start])
            }
        }
        for key in ["semesters", "semesterList"] {
            if let list = try? object(key) as? [[String: Any]] { list.forEach(add) }
            else if let groups = try? object(key) as? [String: Any] {
                for case let list as [[String: Any]] in groups.values { list.forEach(add) }
            }
        }
        add(current)
        guard !terms.isEmpty else { throw CampusWebError.invalidResponse }
        return (id, terms.values.sorted { $0.name > $1.name })
    }

    static func tableURL(id: Int) -> URL {
        URL(string: "https://jw.ahu.edu.cn/student/for-std/course-table/semester/\(id)/print-data")!
            .appending(queryItems: [.init(name: "semesterId", value: String(id)), .init(name: "hasExperiment", value: "false")])
    }

    static func table(_ data: Data, term: Term) throws -> Builder.TimetableSemester {
        struct Response: Decodable {
            struct Table: Decodable { let activities: [Activity] }
            struct Activity: Decodable {
                let courseName, startTime, campus, building: String?
                let startUnit, endUnit, weekday: Int
                let weekIndexes: [Int]?
            }
            let studentTableVms: [Table]
        }
        guard let table = try JSONDecoder().decode(Response.self, from: data).studentTableVms.first else {
            throw CampusWebError.invalidResponse
        }
        let activities: [Builder.TimetableActivity] = table.activities.compactMap { item in
            guard let clock = item.startTime, let name = item.courseName, !name.isEmpty, (1...7).contains(item.weekday),
                  (1...24).contains(item.startUnit), (item.startUnit...24).contains(item.endUnit) else { return nil }
            let building = [item.campus, item.building].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            return .init(courseName: name.trimmingCharacters(in: .whitespacesAndNewlines), weekday: item.weekday, startTime: clock,
                         startUnit: item.startUnit, endUnit: item.endUnit, weekIndexes: (item.weekIndexes ?? []).filter { (1...53).contains($0) },
                         building: building)
        }
        return .init(id: term.name, week1Monday: term.start, activities: activities)
    }

    func timetable(year: Int, progress: (Int, Int) async -> Void) async throws -> (tables: [Builder.TimetableSemester], complete: Bool) {
        let html = try await ReportReads.limited(.seconds(8)) { try await self.html("course-table") }
        let directory = try Self.terms(in: html, year: year)
        var tables = [Builder.TimetableSemester]()
        var failure: Error?
        await progress(0, directory.terms.count)
        for (index, term) in directory.terms.enumerated() {
            try Task.checkCancellation()
            let url = Self.tableURL(id: term.id)
            do {
                let data = try await ReportReads.retry { try await client.data(url: url) }
                tables.append(try Self.table(data, term: term))
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                failure = error
            }
            await progress(index + 1, directory.terms.count)
        }
        if tables.isEmpty, let failure { throw failure }
        return (tables, failure == nil)
    }

    func primaryExams(id: String) async throws -> [CampusExam] {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { throw CampusWebError.invalidResponse }
        return try Self.parseExams(await html("exam-arrange/info/\(id)"))
    }

    static func parseExams(_ html: String) throws -> [CampusExam] {
        guard !html.contains("student-panel-block") else { throw CampusWebError.invalidResponse }
        func list(_ key: String) -> [[String: Any]]? {
            guard let raw = try? AcademicPageData.object(named: key, in: html) else { return nil }
            return try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]]
        }
        func scalar(_ value: Any?) -> String { (value as? String) ?? (value as? NSNumber)?.stringValue ?? "" }
        let rows = groups(#"<tr\b[^>]*data-finished[^>]*>(.*?)</tr>"#, html)
        if rows.isEmpty {
            if let items = list("studentExamInfoVms") {
                return items.map { item in
                    let name = (item["course"] as? [String: Any])?["nameZh"] as? String ?? ""
                    let campus = (item["requiredCampus"] as? [String: Any])?["nameZh"] as? String ?? ""
                    let kind = (item["examType"] as? [String: Any])?["nameZh"] as? String ?? ""
                    return CampusExam(course: name + (kind.isEmpty ? "" : "(\(kind))"), time: scalar(item["examTime"]),
                        seatNumber: scalar(item["seatNo"]), location: [campus, scalar(item["room"])].filter { !$0.isEmpty }.joined(separator: "-"),
                        isFinished: item["finished"] as? Bool ?? false)
                }
            }
            guard list("studentExamList")?.isEmpty == true else { throw CampusWebError.invalidResponse }
            return []
        }
        var seats = [String: String]()
        for entry in list("studentExamList") ?? [] { seats[scalar(entry["id"])] = scalar(entry["seatNo"]) }
        return rows.map { row in
            func field(_ pattern: String) -> String { text(groups(pattern, row).first ?? "") }
            let course = field(#"<span[^>]*font-weight[^>]*bold[^>]*>(.*?)</span>"#)
            let kind = field(#"<span[^>]*tag-span[^>]*>(.*?)</span>"#)
            let cell = groups(#"<td\b[^>]*>(.*?)</td>"#, row).first ?? ""
            let place = groups(#"<span(?![^>]*seat-)[^>]*>(.*?)</span>"#, cell).map(text).filter { !$0.isEmpty }.joined(separator: "-")
            let time = field(#"<div[^>]*class\s*=\s*["'][^"']*\btime\b[^>]*>(.*?)</div>"#)
            return CampusExam(course: course + (kind.isEmpty ? "" : "(\(kind))"), time: time,
                              seatNumber: seats[field(#"id\s*=\s*["']seat-([^"']+)"#)] ?? "", location: place, isFinished: false)
        }
    }
}
