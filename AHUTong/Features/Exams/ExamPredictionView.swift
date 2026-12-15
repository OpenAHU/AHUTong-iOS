import SwiftUI

@MainActor
final class ExamPredictionModel: ObservableObject {
    struct Saved: Codable, Sendable {
        let feed: ExamPredictionFeed
        let codes: [String: String]
        let fetchedAt: Date
    }

    @Published private(set) var saved: Saved?
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    private let source: any ExamPredictionSource
    private let store: UserScopedStore

    init(source: any ExamPredictionSource, userID: String, store: any DataStore) {
        self.source = source
        self.store = UserScopedStore(store: store, userID: userID)
    }

    func load(now: Date, refresh: Bool = false, demo: Bool = false) async {
        guard !isLoading else { return }
        let semester = Semester.current(date: now).rawValue
        if demo {
            saved = Self.sample(semester: semester, now: now)
            return
        }
        isLoading = true
        message = nil
        defer { isLoading = false }
        let cache = JSONStore<Saved>(store: store, key: "exam-prediction.v1.\(semester)")
        if saved?.feed.semester != semester { saved = nil }
        if saved == nil, let local = try? await cache.load(), local.feed.schemaVersion == 1,
           local.feed.semester == semester, !local.codes.isEmpty {
            saved = local
        }
        if !refresh, let saved, (0..<(6 * 3600.0)).contains(now.timeIntervalSince(saved.fetchedAt)) { return }

        do {
            // Only the public timetable needs refreshing once this account's course numbers are known.
            async let slots = source.feed()
            let codes = try await courseCodes(semester: semester)
            let feed = try await slots
            guard feed.schemaVersion == 1, feed.semester == semester else { throw PredictionError.semesterMismatch }
            try Task.checkCancellation()
            if !feed.courses.isEmpty || feed.complete == true || saved == nil {
                let result = Saved(feed: feed, codes: codes, fetchedAt: now)
                saved = result
                try? await cache.save(result)
            } else {
                message = "本次预测数据不完整，显示上次保存的安排。"
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            message = saved != nil ? "更新失败，正在显示本学期上次保存的预测。"
                : (error as? PredictionError)?.errorDescription ?? "暂时无法获取考试预测，请稍后重试。"
        }
    }

    private func courseCodes(semester: String) async throws -> [String: String] {
        if let saved, saved.feed.semester == semester { return saved.codes }
        let cache = JSONStore<[String: String]>(store: store, key: "exam-codes.v1.\(semester)")
        if let cached = try? await cache.load(), !cached.isEmpty { return cached }
        try Task.checkCancellation()
        let codes = try await source.courseCodes(semester: semester)
        guard !codes.isEmpty else { throw PredictionError.missingCodes }
        try Task.checkCancellation()
        try? await cache.save(codes)
        return codes
    }

    private static func sample(semester: String, now: Date) -> Saved {
        let feed = ExamPredictionFeed(schemaVersion: 1, semester: semester, generatedAt: nil,
            window: .init(start: "2026-07-14", end: "2026-07-31"), complete: false, courses: [
                .init(code: "CS11001", baseCode: nil, name: "计算机网络", date: "2026-07-16", start: "14:00", end: "16:00"),
                .init(code: "CS11002", baseCode: nil, name: "数据结构", date: "2026-07-18", start: "08:30", end: "10:30"),
                .init(code: "CS11002", baseCode: nil, name: "数据结构", date: "2026-07-18", start: "14:30", end: "16:30"),
                .init(code: "CS11003", baseCode: nil, name: "编译原理", date: "2026-07-21", start: "09:00", end: "11:00")
            ])
        return Saved(feed: feed, codes: ["CS11001": "计算机网络", "CS11002": "数据结构", "CS11003": "编译原理"], fetchedAt: now)
    }
}

struct ExamPredictionView: View {
    @ObservedObject var model: ExamPredictionModel
    @ObservedObject var exams: ExamViewModel
    private var demo: Bool { AppRuntime.isDemoSession }
    private var now: Date { demo ? DemoDataState.referenceDate : Date() }

    var body: some View {
        ComponentList(loading: model.isLoading && model.saved == nil ? "正在匹配课程号" : nil) {
            if exams.refreshMessage != nil {
                Text("正式排考未能更新，已公布的时间来自上次保存的安排。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let message = model.message {
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button("重试") { Task { await refresh() } }
                }
            }
            if let saved = model.saved {
                let rows = ExamPrediction.match(saved.feed, semester: Semester.current(date: now).rawValue,
                                                codes: saved.codes, official: exams.state.value ?? [], now: now)
                Section {
                    if rows.isEmpty {
                        ContentUnavailableView("暂无可预测的课程", systemImage: "calendar.badge.clock",
                                               description: Text("当前课表没有匹配到已排考的课程号。"))
                    } else {
                        ForEach(rows) { row in
                            predictionRow(row)
                        }
                    }
                } header: {
                    Text("按教室占用记录推算，考试时间、考场及座位以教务公布为准。")
                        .textCase(nil)
                } footer: {
                    VStack(alignment: .leading, spacing: 5) {
                        if let start = saved.feed.window?.start, let end = saved.feed.window?.end {
                            Text("覆盖日期 \(start) 至 \(end)")
                        }
                        if saved.feed.complete != true { Text("部分日期的数据暂缺，可能有遗漏。") }
                        if let generated = saved.feed.generatedAt, let date = ISO8601DateFormatter().date(from: generated) {
                            Text("数据更新于 \(date.formatted(date: .abbreviated, time: .shortened))")
                        } else {
                            Text("获取于 \(saved.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
            }
        }
        .appBackground()
        .navigationTitle("考试预测")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            RefreshToolbar("刷新预测", disabled: model.isLoading) { await refresh() }
        }
        .refreshable { await refresh() }
        .retryOnReconnect {
            if model.message != nil { await refresh() }
        }
    }

    private func refresh() async {
        await model.load(now: now, refresh: true, demo: demo)
    }

    private func predictionRow(_ row: ExamPrediction) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name).font(.headline)
                Spacer()
                Text(row.confirmed ? "已出正式安排" : "预测")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(row.confirmed ? Color.green : Color.secondary)
                    .fixedSize()
            }
            Label(row.date, systemImage: "calendar").font(.subheadline.monospacedDigit())
            if row.times.count > 1 {
                Label("多批次，具体场次待确认", systemImage: "clock").font(.subheadline)
                Text(row.times.joined(separator: "  ·  ")).font(.footnote.monospacedDigit())
            } else {
                Label(row.times.first ?? "时段待定", systemImage: "clock").font(.subheadline.monospacedDigit())
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("exam-prediction.\(row.name)")
    }
}
