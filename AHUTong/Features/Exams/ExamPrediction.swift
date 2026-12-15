import Foundation

struct ExamPredictionFeed: Codable, Sendable {
    struct Window: Codable, Sendable {
        let start: String?
        let end: String?
    }

    struct Slot: Codable, Sendable {
        let code: String?
        let baseCode: String?
        let name: String?
        let date: String?
        let start: String?
        let end: String?
    }

    let schemaVersion: Int
    let semester: String?
    let generatedAt: String?
    let window: Window?
    let complete: Bool?
    let courses: [Slot]

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let feed = try decoder.decode(Self.self, from: data)
        guard feed.schemaVersion == 1 else { throw NetworkError.decodingFailed }
        return feed
    }
}

struct ExamPrediction: Identifiable, Equatable, Sendable {
    let name: String
    let date: String
    let times: [String]
    let confirmed: Bool
    var id: String { "\(date)|\(name)" }

    static func normalize(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !value.isEmpty else { return nil }
        guard let range = value.range(of: #"[A-Z]{2}\d{5}(?:-\d+)?"#, options: .regularExpression) else { return value }
        return String(value[range])
    }

    private static func nameKey(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"[（(](期中|期末|考试|考查|补考|缓考|正考|结课|期末考试|期中考试)[）)]\s*$"#,
                                 with: "", options: .regularExpression).filter { !$0.isWhitespace }
    }

    private static func clock(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces),
              value.range(of: #"^(?:[01]\d|2[0-3]):[0-5]\d$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    /// Only course numbers establish ownership. Names reconcile already-matched courses with official exams.
    static func match(
        _ feed: ExamPredictionFeed, semester: String, codes: [String: String],
        official: [CampusExam], now: Date
    ) -> [Self] {
        guard feed.schemaVersion == 1, feed.semester == semester else { return [] }
        let calendar = ScheduleCalendar.campus
        let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        let today = format.format(now)
        let current = calendar.dateComponents([.hour, .minute], from: now)
        let clockNow = String(format: "%02d:%02d", current.hour ?? 0, current.minute ?? 0)
        var confirmed = [String: Self]()
        for exam in official where !exam.isFinished {
            let parts = exam.time.split(whereSeparator: { $0.isWhitespace || "~～–".contains($0) }).map(String.init)
            guard parts.count == 3, (try? format.parse(parts[0])) != nil,
                  let start = clock(parts[1]), let end = clock(parts[2]), end > start,
                  parts[0] > today || (parts[0] == today && end >= clockNow) else { continue }
            let key = nameKey(exam.course)
            let row = Self(name: key, date: parts[0], times: ["\(start)–\(end)"], confirmed: true)
            if let other = confirmed[key], (other.date, other.times[0]) >= (row.date, row.times[0]) { continue }
            confirmed[key] = row
        }

        var groups = [String: Self]()
        for slot in feed.courses {
            guard let code = normalize(slot.code),
                  let ownName = codes[code] ?? normalize(slot.baseCode).flatMap({ codes[$0] }),
                  let date = slot.date?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let day = try? format.parse(date), format.format(day) == date else { continue }
            let supplied = slot.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = ownName.isEmpty ? (supplied.isEmpty ? code : supplied) : ownName
            if let formal = confirmed[nameKey(name)] ?? confirmed[nameKey(supplied)] {
                let row = Self(name: name, date: formal.date, times: formal.times, confirmed: true)
                groups[row.id] = row
                continue
            }
            let id = "\(date)|\(name)"
            var times = groups[id]?.times ?? []
            if let start = clock(slot.start) {
                let end = clock(slot.end)
                let time = end.map { $0 > start ? "\(start)–\($0)" : start } ?? start
                if !times.contains(time) { times.append(time) }
            }
            groups[id] = Self(name: name, date: date, times: times.sorted(), confirmed: false)
        }
        return groups.values.sorted { ($0.date, $0.times.first ?? "", $0.name) < ($1.date, $1.times.first ?? "", $1.name) }
    }
}

enum PredictionError: LocalizedError {
    case semesterMismatch, missingCodes, notPublished
    var errorDescription: String? {
        switch self {
        case .semesterMismatch: "预测数据与当前学期不符，暂不展示。"
        case .missingCodes: "教务课表暂未提供可匹配的课程号。"
        case .notPublished: "本学期的预测数据暂未发布。"
        }
    }
}

protocol ExamPredictionSource: Sendable {
    func courseCodes(semester: String) async throws -> [String: String]
    func feed() async throws -> ExamPredictionFeed
}

struct OfficialExamPredictionSource: ExamPredictionSource {
    private let client: CampusAuthenticatedClient
    private let transport: any NetworkTransport

    init(api: any CampusCoreAPI, transport: any NetworkTransport = URLSessionTransport()) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        client = CampusAuthenticatedClient(campusAPI: api, session: URLSession(configuration: config))
        self.transport = transport
    }

    private struct Current: Decodable {
        let id: AcademicScalar
        let name: String
    }

    static func semesterID(in html: String, semester: String) throws -> Int {
        let object = try AcademicPageData.object(named: "currentSemester", in: html)
        let current = try JSONDecoder().decode(Current.self, from: object)
        guard current.name.trimmingCharacters(in: .whitespacesAndNewlines) == semester,
              let id = Int(current.id.text), id > 0 else { throw PredictionError.semesterMismatch }
        return id
    }

    static func codes(in data: Data) throws -> [String: String] {
        struct Table: Decodable {
            struct Student: Decodable { let activities: [Activity] }
            struct Activity: Decodable {
                let courseCode: String?
                let lessonCode: String?
                let courseName: String?
            }
            let studentTableVms: [Student]
        }
        let table = try JSONDecoder().decode(Table.self, from: data)
        var result = [String: String]()
        for activity in table.studentTableVms.first?.activities ?? [] {
            guard let code = ExamPrediction.normalize(activity.courseCode) ?? ExamPrediction.normalize(activity.lessonCode)
            else { continue }
            result[code] = activity.courseName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard !result.isEmpty else { throw PredictionError.missingCodes }
        return result
    }

    func courseCodes(semester: String) async throws -> [String: String] {
        let root = URL(string: "https://jw.ahu.edu.cn/student/for-std/course-table")!
        let html = try await client.data(url: root)
        let id = try Self.semesterID(in: String(decoding: html, as: UTF8.self), semester: semester)
        let url = root.appending(path: "semester/\(id)/print-data").appending(queryItems: [
            URLQueryItem(name: "semesterId", value: String(id)),
            URLQueryItem(name: "hasExperiment", value: "false")
        ])
        return try Self.codes(in: await client.data(url: url))
    }

    func feed() async throws -> ExamPredictionFeed {
        // This public file is the same for everyone. No course or account data leaves the device.
        var request = URLRequest(url: URL(string: "https://inchangejiang.cn/exam/exam_schedule.json")!, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        func fetch() async throws -> ExamPredictionFeed {
            let (data, response) = try await transport.data(for: request)
            if (400...499).contains(response.statusCode) { throw PredictionError.notPublished }
            guard response.statusCode == 200 else { throw NetworkError.unacceptableStatusCode(response.statusCode) }
            guard data.count <= 2_000_000 else { throw NetworkError.decodingFailed }
            return try ExamPredictionFeed.decode(data)
        }
        do { return try await fetch() }
        catch {
            guard !(error is PredictionError), !(error is CancellationError), (error as? URLError)?.code != .cancelled else { throw error }
            try await Task.sleep(for: .milliseconds(700))
            return try await fetch()
        }
    }
}
