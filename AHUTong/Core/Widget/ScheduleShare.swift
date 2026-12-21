import Foundation

extension Course {
    var isShared: Bool { courseID.hasPrefix("shared:") }
}

#if !LOCAL_SCHEDULE

enum ScheduleShareError: LocalizedError, Equatable {
    case notReady, invalidCode, expired, invalidSchedule, mismatch, limit, unavailable, creationUnconfirmed

    var errorDescription: String? {
        switch self {
        case .notReady: "请先打开课表，确认本学期的课程和教学周。"
        case .invalidCode: "请粘贴 8 位分享码或完整分享文案。"
        case .expired: "分享码不存在或已过期。"
        case .invalidSchedule: "分享的课表内容无效。"
        case .mismatch: "学期不一致，无法导入。"
        case .limit: "今日分享次数已达上限。"
        case .unavailable: "课表分享暂不可用，请稍后重试。"
        case .creationUnconfirmed: "未收到分享码，无法确认是否已生成。重新生成可能再占用一次额度。"
        }
    }
}

extension Semester {
    // Android uses the cached academic term. A confirmed week may cross the calendar cutoff.
    static func sharing(at date: Date, cached: Semester?, start: Date?) -> Semester {
        let nominal = current(date: date)
        guard let cached, let start, cached == nominal.previous, current(date: start) == cached,
              (0..<20).contains(ScheduleCalendar.weekOffset(from: start, to: date)) else { return nominal }
        return cached
    }
}

/// Wire format shared with Android. e denotes the number of periods, not the last period.
struct ScheduleSharePayload: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let n: String
        let w, s, e: Int
        let ws: [Int]
        let t, l, x, c, sd, id: String?

        init?(course: Course, includeTeacher: Bool) {
            guard !course.isShared, let name = clean(course.name, limit: 60),
                  (1...7).contains(course.weekday), (1...20).contains(course.startPeriod),
                  (1...20).contains(course.duration) else { return nil }
            var weeks = validWeeks(course.weekIndexes)
            if weeks.isEmpty, (1...30).contains(course.startWeek), (course.startWeek...30).contains(course.endWeek) {
                weeks = Array(course.startWeek...course.endWeek)
            }
            guard !weeks.isEmpty else { return nil }
            n = name
            w = course.weekday
            s = course.startPeriod
            e = course.duration
            ws = weeks
            t = includeTeacher ? clean(course.teacher, limit: 120) : nil
            l = clean(course.location, limit: 120)
            // Do not share source IDs or free-form notes.
            x = nil
            id = nil
            sd = nil
            if let start = course.startMinute, let end = course.endMinute,
               start >= 0, start < end, end < 1440 {
                c = String(format: "%02d:%02d-%02d:%02d", start / 60, start % 60, end / 60, end % 60)
            } else {
                c = nil
            }
        }

        func course(at index: Int) -> Course? {
            let weeks = validWeeks(ws)
            guard let name = clean(n, limit: 60), (1...7).contains(w),
                  (1...20).contains(s), (1...20).contains(e),
                  let first = weeks.first, let last = weeks.last else { return nil }
            let clock = c.flatMap(Self.clockRange)
            return Course(weekday: w, startWeek: first, endWeek: last, extra: clean(x, limit: 120) ?? "",
                          location: clean(l, limit: 120) ?? "", name: name, teacher: clean(t, limit: 120) ?? "",
                          duration: e, startPeriod: s, courseID: "shared:\(index)", weekIndexes: weeks,
                          startMinute: clock?.0, endMinute: clock?.1)
        }

        private static func clockRange(_ raw: String) -> (Int, Int)? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let match = value.wholeMatch(of: #/(\d{1,2})[:：]([0-5]\d)\s*[-~–—～至]\s*(\d{1,2})[:：]([0-5]\d)/#),
                  let h = Int(match.1), let m = Int(match.2), let h2 = Int(match.3), let m2 = Int(match.4),
                  h < 24, h2 < 24, (h, m) < (h2, m2) else { return nil }
            return (h * 60 + m, h2 * 60 + m2)
        }
    }

    let v: Int
    let semester: String
    let term, startDate: String?
    let courses: [Entry]

    // Skip an invalid time slice without losing valid courses from the same Android share.
    private struct IncomingEntry: Decodable {
        let entry: Entry?
        init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        v = try fields.decode(Int.self, forKey: .v)
        guard v == 1 else { throw ScheduleShareError.invalidSchedule }
        semester = try fields.decode(String.self, forKey: .semester)
        term = try fields.decodeIfPresent(String.self, forKey: .term)
        startDate = try fields.decodeIfPresent(String.self, forKey: .startDate)
        var entries = try fields.nestedUnkeyedContainer(forKey: .courses)
        var valid = [Entry]()
        while !entries.isAtEnd {
            guard entries.currentIndex < 500 else { throw ScheduleShareError.invalidSchedule }
            if let entry = try entries.decode(IncomingEntry.self).entry { valid.append(entry) }
        }
        courses = valid
    }

    init(semester: String, start: Date, courses: [Course], includeTeachers: Bool = true) throws {
        v = 1
        self.semester = semester
        term = semester
        startDate = Self.day.format(ScheduleCalendar.monday(containing: start))
        self.courses = courses.compactMap { Entry(course: $0, includeTeacher: includeTeachers) }
        guard !self.courses.isEmpty else { throw ScheduleShareError.notReady }
        guard self.courses.count <= 500 else { throw ScheduleShareError.invalidSchedule }
    }

    private static let day = Date.ISO8601FormatStyle(timeZone: ScheduleCalendar.campus.timeZone).year().month().day()

    func imported(for current: String) throws -> [Course] {
        guard v == 1, let semester = Self.clean(semester, limit: 32), courses.count <= 500 else {
            throw ScheduleShareError.invalidSchedule
        }
        guard semester == current else { throw ScheduleShareError.mismatch }
        let result = courses.enumerated().compactMap { $0.element.course(at: $0.offset) }
        guard !result.isEmpty else { throw ScheduleShareError.invalidSchedule }
        return result
    }

    func widgetSnapshot(now: Date, shared: () -> ScheduleWidgetSnapshot) throws -> ScheduleWidgetSnapshot {
        if let startDate, let date = try? Self.day.parse(startDate), Self.day.format(date) == startDate {
            let current = Semester.sharing(at: now, cached: Semester.parse(semester), start: date)
            return .make(courses: try imported(for: current.rawValue), currentWeek: 1, updatedAt: date)
        }
        // Some Android shares omit the start date. Borrow a known week, never the user's courses.
        let courses = try imported(for: Semester.current(date: now).rawValue)
        let local = shared().resolved(at: now)
        guard local.status == .ready || local.status == .empty else { throw ScheduleShareError.notReady }
        return .make(courses: courses, currentWeek: local.currentWeek, updatedAt: now)
    }

    private static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let clean = String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        var result = String(clean.prefix(limit))
        while result.utf16.count > limit { result.removeLast() }
        return result.isEmpty ? nil : result
    }

    private static func validWeeks(_ weeks: [Int]) -> [Int] {
        Set(weeks.filter { (1...30).contains($0) }).sorted()
    }
}

struct ScheduleShareCode: Sendable, Equatable {
    let value: String
    let expiresAt: Date
    var text: String { "我在「安大通」给你分享了我的课表，快去粘贴查看吧：" + value }

    static func extract(_ text: String) -> String? {
        guard text.utf8.count <= 8192 else { return nil }
        let words = text.uppercased().split { !$0.isASCII || !($0.isNumber || $0.isLetter) }
        return words.last(where: { $0.count == 8 }).map(String.init)
    }
}

struct ScheduleShareClient: Sendable {
    private struct Created: Decodable {
        let code: String
        let expiresIn: Int?
    }
    private struct Fetched: Decodable { let schedule: ScheduleSharePayload }
    private static let base = URL(string: "https://inchangejiang.cn/api/schedule-share")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(send: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = { request in
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ScheduleShareError.unavailable }
        return (data, http)
    }) {
        self.send = send
    }

    func create(_ payload: ScheduleSharePayload, reporter: UUID) async throws -> ScheduleShareCode {
        var request = URLRequest(url: Self.base)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(reporter.uuidString.lowercased(), forHTTPHeaderField: "X-Reporter-Token")
        request.httpBody = try JSONEncoder().encode(payload)
        let created: Created
        do {
            created = try await perform(request)
        } catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
            // A write may have reached the server. Never automatically create a second code.
            throw ScheduleShareError.creationUnconfirmed
        }
        let code = created.code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard ScheduleShareCode.extract(code) == code, (created.expiresIn ?? 1800) > 0 else {
            throw ScheduleShareError.invalidCode
        }
        return .init(value: code, expiresAt: Date().addingTimeInterval(TimeInterval(min(created.expiresIn ?? 1800, 1800))))
    }

    func fetch(_ text: String) async throws -> ScheduleSharePayload {
        guard let code = ScheduleShareCode.extract(text) else { throw ScheduleShareError.invalidCode }
        let response: Fetched = try await perform(URLRequest(url: Self.base.appendingPathComponent(code)))
        return response.schedule
    }

    private func perform<T: Decodable>(_ request: URLRequest) async throws -> T {
        var request = request
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        let (data, response) = try await send(request)
        try Task.checkCancellation()
        guard response.url == request.url else { throw ScheduleShareError.unavailable }
        switch response.statusCode {
        case 404 where request.httpMethod == "GET", 410 where request.httpMethod == "GET": throw ScheduleShareError.expired
        case 429 where request.httpMethod == "POST": throw ScheduleShareError.limit
        case 200...299:
            guard data.count <= 512_000, let decoded = try? JSONDecoder().decode(T.self, from: data) else {
                throw ScheduleShareError.invalidSchedule
            }
            return decoded
        default: throw ScheduleShareError.unavailable
        }
    }
}
#endif
