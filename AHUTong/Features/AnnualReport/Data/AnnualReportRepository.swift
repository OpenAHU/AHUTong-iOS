import Foundation

enum ReportDates {
    static func day(_ raw: String?) -> Date? {
        guard let raw, raw.count >= 10 else { return nil }
        let value = String(raw.prefix(10))
        let format = Date.ISO8601FormatStyle(timeZone: ScheduleCalendar.campus.timeZone).year().month().day()
        guard let date = try? format.parse(value), format.format(date) == value else { return nil }
        return date
    }
    static func timestamp(_ raw: String?) -> Date? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let date = day(text), text.dropFirst(10).first == " " else { return nil }
        let parts = text.dropFirst(11).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let hour = Int(parts[0]), let minute = Int(parts[1]),
              let second = parts.count == 3 ? Int(parts[2]) : 0,
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        return date.addingTimeInterval(Double(hour * 3600 + minute * 60 + second))
    }
}

enum ReportReads {
    // Share a single budget across all pages, including retries and session recovery.
    @TaskLocal static var deadline: ContinuousClock.Instant?

    // A shared login can outlive the report. Stop waiting without cancelling another screen's login.
    static func limited<T: Sendable>(_ limit: Duration, _ fetch: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let end = ContinuousClock.now.advanced(by: limit)
        let cutoff = min(deadline ?? end, end)
        guard cutoff > .now else { throw URLError(.timedOut) }
        let (stream, result) = AsyncThrowingStream<T, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let read = Task {
            do {
                try Task.checkCancellation()
                result.yield(try await fetch())
                result.finish()
            } catch { result.finish(throwing: error) }
        }
        let timer = Task {
            try await Task.sleep(until: cutoff, clock: .continuous)
            result.finish(throwing: URLError(.timedOut))
        }
        defer { read.cancel(); timer.cancel() }
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return value
    }

    static func retry<T: Sendable>(within limit: Duration = .seconds(10),
                                   _ fetch: @escaping @Sendable () async throws -> T) async throws -> T {
        try await limited(limit) { try await attempt(fetch) }
    }

    private static func attempt<T>(_ fetch: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do { return try await fetch() }
        catch {
            try Task.checkCancellation()
            switch error {
            case let network as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(network.code): break
            case NetworkError.unacceptableStatusCode(500...599), YCardReadOnlyError.server:
                break
            default: throw error
            }
            try await Task.sleep(for: .milliseconds(800))
            return try await fetch()
        }
    }

    static func reason(_ error: Error) -> String {
        switch error {
        case CampusCoreError.credentialsRejected, CampusCoreError.credentialsUnavailable: "请重新登录校园账号"
        case CampusCoreError.unauthorized, CampusWebError.unauthorized, CampusCoreError.sessionRefreshDeferred,
             YCardReadOnlyError.credentialsUnavailable: "服务暂未连接，可稍后重试"
        case let error as URLError where error.code == .timedOut: "请求超时，可稍后重试"
        case is URLError: "网络连接失败"
        default: "暂时无法获取"
        }
    }
}

struct ReportProgress: Encodable, Sendable, Equatable {
    enum State: String, Encodable, Sendable { case pending, running, done, failed }
    struct Stage: Encodable, Equatable, Sendable, Identifiable {
        let id: String
        let label: String
        var state: State = .pending
        @AnnualReportPayload.Nullable var done: Int? = nil
        @AnnualReportPayload.Nullable var total: Int? = nil
        @AnnualReportPayload.Nullable var reason: String? = nil
    }

    var stages = [Stage(id: "card", label: "校园卡流水"), Stage(id: "timetable", label: "课表"),
                  Stage(id: "exam", label: "考试安排"), Stage(id: "attendance", label: "考勤记录")]

    init(postgraduate: Bool = false) {
        if postgraduate { stages.removeAll { $0.id == "exam" } }
    }

    mutating func finish(with report: AnnualReportPayload) {
        let missing = Set(report.missingSources.map(\.id))
        for index in stages.indices {
            if missing.contains(stages[index].id) {
                stages[index].state = .failed
                if stages[index].reason == nil { stages[index].reason = "本次未统计" }
            } else {
                stages[index].state = .done
                stages[index].reason = nil
            }
        }
    }
}

struct AnnualReportRepository: Sendable {
    typealias Builder = AnnualReportBuilder
    let api: any CampusCoreAPI
    let user: User
    let scheduleCache: UserScopedStore
    let store: any DataStore
    let billing: any CardBillingRemote
    let attendance: any AttendanceRemote
    let community: any CanteenCommunityRemote
    let academic: AnnualReportAcademicSource

    init(api: any CampusCoreAPI, user: User, scheduleStore: any DataStore,
         store: any DataStore = AppPersistence.migratingFileCache(),
         billing: (any CardBillingRemote)? = nil, attendance: (any AttendanceRemote)? = nil,
         community: any CanteenCommunityRemote = OfficialCanteenCommunityRemote()) {
        self.api = api
        self.user = user
        self.store = store
        scheduleCache = UserScopedStore(store: scheduleStore, userID: user.studentID)
        self.billing = billing ?? OfficialCardBillingRemote(api: api)
        self.attendance = attendance ?? OfficialAttendanceRemote(api: api)
        self.community = community
        academic = AnnualReportAcademicSource(api: api)
    }

    struct Snapshot: Codable, Sendable {
        let date: Date
        let report: AnnualReportPayload
        func valid(year: Int, today: Date) -> Bool {
            report.schemaVersion == 2 && report.year == year && report.missingSources.isEmpty
                && ScheduleCalendar.campus.isDate(date, inSameDayAs: today)
        }
    }

    func load(year: Int, force: Bool, onCheckpoint: @Sendable (Builder) async -> Void = { _ in },
              onProgress: @Sendable (ReportProgress) async -> Void) async throws -> AnnualReportPayload {
        try await DiagnosticLog.$suppressNetworkCapture.withValue(true) {
            try await ReportReads.$deadline.withValue(.now.advanced(by: .seconds(90))) {
                try await collect(year: year, force: force, onCheckpoint: onCheckpoint, onProgress: onProgress)
            }
        }
    }

    private func collect(year: Int, force: Bool, onCheckpoint: @Sendable (Builder) async -> Void,
                         onProgress: @Sendable (ReportProgress) async -> Void) async throws -> AnnualReportPayload {
        let revision = await SessionRefreshCoordinator.shared.revision()
        let today = Date()
        let profiles = user.isPostgraduate ? nil : try? await ReportReads.retry(within: .seconds(5)) { try await api.gradeProfiles() }
        try Task.checkCancellation()
        let primary = profiles?.first
        let cache = UserScopedStore(store: store, userID: user.studentID)
        let key = user.isPostgraduate ? "annual.gmis.v2.\(year)" : "annual.v2.\(year).\(primary?.id ?? "default")"
        let snapshot = JSONStore<Snapshot>(store: cache, key: key)
        if !force, let saved = try? await snapshot.load(), saved.valid(year: year, today: today) {
            try await SessionRefreshCoordinator.shared.checkAccount(revision)
            return saved.report
        }

        var builder = Builder(year: year, today: today, postgraduate: user.isPostgraduate)
        var complete = true
        var progress = ReportProgress(postgraduate: user.isPostgraduate)
        func update(_ source: ReportEvent.Source, _ state: ReportProgress.State, done: Int? = nil, total: Int? = nil, reason: String? = nil) async {
            guard let index = progress.stages.firstIndex(where: { $0.id == source.rawValue }) else { return }
            progress.stages[index].state = state
            progress.stages[index].done = done ?? progress.stages[index].done
            progress.stages[index].total = total ?? progress.stages[index].total
            progress.stages[index].reason = reason
            await onProgress(progress)
        }
        if !user.isPostgraduate {
            let facts = try? await ReportReads.limited(.seconds(4)) { try await academic.facts(profile: primary) }
            builder.setPersona(facts ?? primary.map {
                .init(major: nil, department: $0.department, campus: nil, birthDate: nil, admissionDate: nil, highSchool: nil)
            })
        }
        try Task.checkCancellation()
        await update(.card, .running, done: 0)
        do {
            try await Self.readBills(billing, year: year, into: &builder) { await update(.card, .running, done: $0) }
            builder.setWindowMap(try? await ReportReads.limited(.seconds(3)) { try await community.windowNames() })
            try Task.checkCancellation()
            try await SessionRefreshCoordinator.shared.checkAccount(revision)
            await update(.card, .done)
            await onCheckpoint(builder)
        } catch {
            try Task.checkCancellation()
            await update(.card, .failed, reason: ReportReads.reason(error))
        }
        try await SessionRefreshCoordinator.shared.checkAccount(revision)
        await update(.timetable, .running, done: 0)
        do {
            let tables: [Builder.TimetableSemester]
            if user.isPostgraduate {
                tables = try await personalTimetable(year: year, today: today, force: force)
            } else {
                do {
                    let result = try await academic.timetable(year: year) {
                        await update(.timetable, .running, done: $0, total: $1)
                    }
                    tables = result.tables
                    complete = result.complete
                } catch {
                    try Task.checkCancellation()
                    try await SessionRefreshCoordinator.shared.checkAccount(revision)
                    // Use the same personal schedule and week anchor as Home. Never mix shared courses into a report.
                    complete = false
                    tables = try await personalTimetable(year: year, today: today, force: false)
                }
            }
            try Task.checkCancellation()
            try await SessionRefreshCoordinator.shared.checkAccount(revision)
            builder.setTimetable(tables)
            await update(.timetable, .done, done: tables.count, total: tables.count)
            await onCheckpoint(builder)
        } catch {
            try Task.checkCancellation()
            await update(.timetable, .failed, reason: ReportReads.reason(error))
        }
        try await SessionRefreshCoordinator.shared.checkAccount(revision)
        if !user.isPostgraduate {
            await update(.exam, .running)
            do {
                // The exam service can take over 20 s even with a healthy session.
                let exams = try await ReportReads.retry(within: .seconds(25)) {
                    if let profiles, profiles.count > 1, let primary {
                        return try await academic.primaryExams(id: primary.id)
                    }
                    return try await api.exams()
                }
                try Task.checkCancellation()
                try await SessionRefreshCoordinator.shared.checkAccount(revision)
                builder.setExams(exams.map(Self.exam))
                await update(.exam, .done)
                await onCheckpoint(builder)
            } catch {
                try Task.checkCancellation()
                try await SessionRefreshCoordinator.shared.checkAccount(revision)
                let stored = JSONStore<[CampusExam]>(store: cache, key: "exams.v1")
                if let profiles, profiles.count <= 1, let cached = try? await stored.load(),
                   cached.contains(where: { exam in
                       guard let date = ExamTimeRange(exam.time)?.startsAt else { return false }
                       return ScheduleCalendar.campus.component(.year, from: date) == year
                   }) {
                    complete = false
                    builder.setExams(cached.map(Self.exam))
                    await update(.exam, .done)
                    await onCheckpoint(builder)
                } else {
                    await update(.exam, .failed, reason: ReportReads.reason(error))
                }
            }
            try await SessionRefreshCoordinator.shared.checkAccount(revision)
        }
        await update(.attendance, .running, done: 0)
        do {
            let records = try await Self.readAttendance(attendance) { await update(.attendance, .running, done: $0) }
            builder.setAttendance(records)
            await update(.attendance, .done)
        } catch {
            try Task.checkCancellation()
            await update(.attendance, .failed, reason: ReportReads.reason(error))
        }
        try Task.checkCancellation()
        try await SessionRefreshCoordinator.shared.checkAccount(revision)
        let report = builder.build()
        if complete && report.missingSources.isEmpty {
            try? await snapshot.save(Snapshot(date: today, report: report))
        }
        return report
    }

    static func readBills(_ remote: any CardBillingRemote, year: Int, into builder: inout Builder,
                          progress: (Int) async -> Void) async throws {
        let range = CardBillRange(from: "\(year)-01-01 00:00:00", to: "\(year)-12-31 23:59:59")
        var seen = Set<String>()
        for page in 1...60 {
            let result = try await ReportReads.retry(within: .seconds(20)) { try await remote.page(page, size: 100, range: range, type: nil) }
            guard let records = result.records else { throw CampusWebError.invalidResponse }
            for row in records where seen.insert(row.orderId).inserted {
                if let value = card(row) { builder.addCardRecord(value) }
            }
            await progress(page)
            let pages = result.pages ?? result.total.map { max(0, $0 / 100) + ($0 % 100 > 0 ? 1 : 0) }
            if records.isEmpty && (result.total.map { seen.count < $0 } == true || (pages ?? 0) > page) {
                throw CampusWebError.invalidResponse
            }
            if pages.map({ page >= $0 }) ?? (records.count < 100) {
                builder.markCardAvailable()
                return
            }
            if records.isEmpty { throw CampusWebError.invalidResponse }
        }
        throw CampusWebError.invalidResponse
    }

    static func readAttendance(_ remote: any AttendanceRemote, progress: (Int) async -> Void) async throws -> [Builder.AttendanceRecord] {
        var rows = [Builder.AttendanceRecord]()
        for page in 1...400 {
            let result = try await ReportReads.retry { try await remote.page(status: 0, page: page) }
            rows += result.records.map { item in
                let status: Builder.AttendanceStatus = switch item.status {
                case 1: .normal
                case 2: .late
                case 3: .absent
                case 5: .leave
                default: .other
                }
                return .init(status: status, courseName: item.courseName, punchTime: ReportDates.timestamp(item.punchTime),
                             classStart: ReportDates.timestamp("\(item.classDate.prefix(10)) \(item.startTime)"), building: item.building)
            }
            await progress(page)
            if rows.count >= result.totalCount { return rows }
            if result.records.isEmpty { throw CampusWebError.invalidResponse }
        }
        throw CampusWebError.invalidResponse
    }

    static func exam(_ value: CampusExam) -> Builder.ExamRecord {
        let time = ExamTimeRange(value.time)
        return .init(courseName: value.course, start: time?.startsAt, end: time?.endsAt, location: value.location, seatNum: value.seatNumber)
    }

    static func card(_ value: CardBill) -> Builder.CardRecord? {
        guard let time = ReportDates.timestamp(value.effectdateStr) ?? ReportDates.timestamp(value.jndatetimeStr) else { return nil }
        let text = [value.resume, value.toMerchant, value.turnoverType, value.consumeTypeName, value.remark]
            .compactMap { $0 }.joined(separator: " ")
        let expense = value.typeFrom.map { $0 != "1" } ?? !["退款", "充值", "入账", "退费", "转入"].contains { text.contains($0) }
        let kind: Builder.CardKind = expense ? (CanteenNames.location(text) != nil ? .meal : .otherExpense) : .income
        func display(_ raw: String?) -> String {
            guard var label = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return "" }
            for (zone, name) in CanteenNames.zones { label = label.replacingOccurrences(of: zone, with: name) }
            let result = label.replacingOccurrences(of: #"\s*[-—_]?扫码支付$"#, with: "", options: .regularExpression)
            return result.isEmpty ? label : result
        }
        let canteen = display(value.toMerchant), location = display(value.resume)
        return .init(time: time, amountFen: value.tranamt, kind: kind, balanceAfterFen: value.cardBalance.flatMap { $0 > 0 ? $0 : nil },
                     terminal: value.locationName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", canteen: canteen,
                     location: location.isEmpty ? canteen : location, name: canteen.isEmpty ? location : canteen)
    }
}
