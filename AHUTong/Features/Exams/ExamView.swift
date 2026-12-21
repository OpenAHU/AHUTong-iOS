import SwiftUI

/// Official arrangements use local campus time, even when the phone is abroad.
struct ExamTimeRange {
    let date: String
    let start: String
    let end: String
    let startsAt: Date
    let endsAt: Date

    init?(_ raw: String) {
        let pattern = #/(\d{4}-\d{2}-\d{2})[\sT]+(\d{1,2}):(\d{2})\s*[~～—–至-]\s*(\d{1,2}):(\d{2})/#
        guard let match = raw.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: pattern) else { return nil }
        let (_, day, h1, m1, h2, m2) = match.output
        let format = Date.ISO8601FormatStyle(timeZone: ScheduleCalendar.campus.timeZone).year().month().day()
        guard let midnight = try? format.parse(String(day)), format.format(midnight) == day,
              let sh = Int(h1), let sm = Int(m1), let eh = Int(h2), let em = Int(m2),
              sh < 24, eh < 24, sm < 60, em < 60, (sh, sm) < (eh, em) else { return nil }
        date = String(day)
        start = String(format: "%02d:%02d", sh, sm)
        end = String(format: "%02d:%02d", eh, em)
        startsAt = midnight.addingTimeInterval(TimeInterval((sh * 60 + sm) * 60))
        endsAt = midnight.addingTimeInterval(TimeInterval((eh * 60 + em) * 60))
    }
}

enum CampusExamDisplayStatus: Int {
    case ongoing
    case notStarted
    case finished
    case invalid

    var title: String {
        switch self {
        case .ongoing: "进行中"
        case .notStarted: "未开始"
        case .finished: "已结束"
        case .invalid: "时间解析错误"
        }
    }

    static func resolve(time: String, isFinished: Bool, now: Date = Date()) -> Self {
        if isFinished { return .finished }
        guard let range = ExamTimeRange(time) else { return .invalid }
        if now < range.startsAt { return .notStarted }
        if now > range.endsAt { return .finished }
        return .ongoing
    }
}

enum CampusExamLocationFormatter {
    static func shortened(_ value: String) -> String {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 3, let first = parts.first, let last = parts.last else { return value }
        return "\(first) \(last)"
    }
}

@MainActor
final class ExamViewModel: ObservableObject {
    @Published private(set) var state: LoadableState<[CampusExam]> = .idle
    @Published private(set) var refreshMessage: String?
    @Published private(set) var isRefreshing = false
    private let api: any CampusCoreAPI
    private let cache: JSONStore<[CampusExam]>
    let predictions: ExamPredictionModel
    private var opening: Task<Void, Never>?

    init(api: any CampusCoreAPI, userID: String, store: any DataStore = AppPersistence.migratingFileCache()) {
        self.api = api
        predictions = ExamPredictionModel(source: OfficialExamPredictionSource(api: api), userID: userID, store: store)
        cache = JSONStore(
            store: UserScopedStore(store: store, userID: userID),
            key: "exams.v1"
        )
    }

    // Both screens share these requests, including when the user opens predictions immediately.
    func open(now: Date, demo: Bool) {
        guard opening == nil else { return }
        opening = Task { [weak self, predictions] in
            async let preload: Void = SessionRefreshCoordinator.$isPassive.withValue(true) {
                await predictions.load(now: now, demo: demo)
            }
            await self?.load(demo: demo)
            await preload
        }
    }

    deinit { opening?.cancel() }

    func load(demo: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if state.value == nil { state = .loading }
        refreshMessage = nil
        if demo {
            switch DemoDataState.current {
            case .normal:
                let exams = DebugRuntimeSettings.decode("exam", as: [CampusExam].self) ?? Self.demoExams
                state = exams.isEmpty ? .empty : .loaded(exams)
            case .loading: return
            case .empty: state = .empty
            case .error: state = .failed(AppErrorState(message: "Mock 场景：接口返回 500"))
            }
            return
        }
        let cached = (try? await cache.load()) ?? state.value
        if let cached, state.value == nil { state = cached.isEmpty ? .empty : .loaded(cached) }
        do {
            let exams = try await api.exams()
            try Task.checkCancellation()
            state = exams.isEmpty ? .empty : .loaded(exams)
            try? await cache.save(exams)
        } catch {
            if cached == nil {
                state = .failed(AppErrorState(error: error, route: "examview"))
            } else {
                refreshMessage = "刷新失败，当前显示上次保存的考试安排。\(error.localizedDescription)"
            }
        }
    }

    static var demoExams: [CampusExam] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.calendar = Calendar(identifier: .gregorian)
        day.timeZone = ScheduleCalendar.campus.timeZone
        day.dateFormat = "yyyy-MM-dd"
        let calendar = ScheduleCalendar.campus
        let today = DemoDataState.referenceDate
        func date(_ offset: Int) -> String {
            day.string(from: calendar.date(byAdding: .day, value: offset, to: today) ?? today)
        }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = ScheduleCalendar.campus.timeZone
        clock.dateFormat = "HH:mm"
        return [
            CampusExam(course: "操作系统", time: "\(date(0)) \(clock.string(from: today.addingTimeInterval(-20 * 60)))~\(clock.string(from: today.addingTimeInterval(80 * 60)))", seatNumber: "18", location: "博学南楼 A210", isFinished: false),
            CampusExam(course: "计算机网络", time: "\(date(2)) 09:00~11:00", seatNumber: "32", location: "笃行北楼 B402", isFinished: false),
            CampusExam(course: "数据库系统", time: "\(date(5)) 14:30~16:30", seatNumber: "07", location: "文典阁 205", isFinished: false),
            CampusExam(course: "软件工程", time: "\(date(-3)) 08:00~10:00", seatNumber: "21", location: "博学南楼 A101", isFinished: true)
        ]
    }
}

private struct ExamPredictionPrompt: View {
    @ObservedObject var model: ExamPredictionModel
    let now: Date
    let empty: Bool
    let open: () -> Void

    private var hasMatches: Bool {
        guard let saved = model.saved else { return false }
        return !ExamPrediction.match(saved.feed, semester: Semester.current(date: now).rawValue,
                                     codes: saved.codes, official: [], now: now).isEmpty
    }

    var body: some View {
        let matched = hasMatches
        if matched || empty {
            VStack(spacing: 10) {
                if matched {
                    Text("暂无新的正式排考，已匹配到本学期的预测安排。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("exams.prediction-hint")
                } else {
                    Text("目前没有任何考试").foregroundStyle(.secondary)
                }
                Button("查看考试预测", systemImage: "calendar.badge.clock", action: open)
                    .componentButton()
            }
            .padding(.horizontal, 16)
        }
    }
}

struct ExamView: View {
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model: ExamViewModel
    @State private var query = ""
    @State private var isSearching = false
    @State private var showsFinishedExams = false
    @State private var showsPredictions = false

    init(appModel: AppModel) {
        let userID = if case let .authenticated(user) = appModel.sessionState { user.studentID } else { "demo" }
        _model = StateObject(wrappedValue: ExamViewModel(api: appModel.campusAPI, userID: userID))
    }

    private var isDemo: Bool {
        AppRuntime.isDemoSession
    }

    private var statusReferenceDate: Date {
        isDemo ? DemoDataState.referenceDate : Date()
    }

    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(spacing: 16) {
                    if let message = model.refreshMessage {
                        Label(message, systemImage: "exclamationmark.arrow.circlepath")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("exams.cached-warning")
                    }
                    TimelineView(.everyMinute) { tick in
                        content(now: isDemo ? DemoDataState.referenceDate : tick.date)
                    }
                }
                .padding(.bottom, 80)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle(ToolItem.exam.title)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, isPresented: $isSearching, prompt: "搜索课程名称")
        .toolbar {
            RefreshToolbar("刷新考试", disabled: model.isRefreshing, action: {
                await model.load(demo: isDemo)
            }) { refresh in
                Button { showsPredictions = true } label: {
                    // Center the calendar and its trailing clock badge together.
                    Image(systemName: "calendar.badge.clock").offset(x: -2)
                }
                .accessibilityLabel("考试预测")
                .accessibilityIdentifier("exams.prediction")
                refresh.accessibilityIdentifier("exams.refresh")
            }
        }
        .navigationDestination(isPresented: $showsPredictions) {
            ExamPredictionView(model: model.predictions, exams: model)
        }
        .onAppear { model.open(now: statusReferenceDate, demo: isDemo) }
        .retryOnReconnect {
            if model.predictions.message != nil {
                await model.predictions.load(now: statusReferenceDate, refresh: true, demo: isDemo)
            }
        }
        .refreshable { await model.load(demo: isDemo) }
        .accessibilityIdentifier("exams.screen")
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        switch model.state {
        case .idle, .loading:
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(AndroidParityPalette.systemTheme)
                    .frame(width: 32, height: 32)
                Text("加载中...")
                    .androidScaledFont(size: 14, relativeTo: .subheadline)
                    .foregroundStyle(AndroidParityPalette.secondaryText(colorScheme))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 120)
        case .empty:
            predictionPrompt(now: now, empty: true)
                .padding(.vertical, 72)
        case let .failed(error):
            VStack(spacing: 20) {
                Text(error.message).foregroundStyle(.red).multilineTextAlignment(.center)
                Button("重试") { Task { await model.load(demo: isDemo) } }.componentButton(prominent: true)
            }
            .padding(24)
        case let .loaded(exams):
            let rows = exams.map { exam in
                (exam: exam, status: CampusExamDisplayStatus.resolve(time: exam.time, isFinished: exam.isFinished, now: now))
            }
            let searching = isSearching && !query.isEmpty
            if !searching && !rows.contains(where: { $0.status == .ongoing || $0.status == .notStarted }) {
                predictionPrompt(now: now)
                    .padding(.vertical, 8)
            }
            let matched = rows.filter { !searching || $0.exam.course.localizedCaseInsensitiveContains(query) }
            if matched.isEmpty {
                emptyText(searching ? "未找到包含「\(query)」的考试" : "目前没有任何考试")
            } else {
                let sorted = matched.sorted {
                    ($0.status.rawValue, $0.exam.time) < ($1.status.rawValue, $1.exam.time)
                }
                let active = sorted.filter { $0.status != .finished }
                let finished = sorted.filter { $0.status == .finished }
                LazyVStack(spacing: 12) {
                    ForEach(active, id: \.exam.id) { row in examCard(row.exam, status: row.status) }
                    if !finished.isEmpty {
                        DisclosureGroup("已结束 (\(finished.count))", isExpanded: $showsFinishedExams) {
                            ForEach(finished, id: \.exam.id) { row in examCard(row.exam, status: row.status) }
                        }
                        .font(.subheadline)
                        .padding(16)
                        .componentSurface(12, fill: AndroidParityPalette.surface(colorScheme))
                        .accessibilityIdentifier("exams.finished-toggle")
                        .accessibilityValue(showsFinishedExams ? "收起" : "展开")
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(AndroidParityPalette.secondaryText(colorScheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
    }

    private func predictionPrompt(now: Date, empty: Bool = false) -> some View {
        ExamPredictionPrompt(model: model.predictions, now: now, empty: empty) {
            showsPredictions = true
        }
    }

    private func examCard(_ exam: CampusExam, status: CampusExamDisplayStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(exam.course).font(.headline.bold()).lineLimit(1)
                Spacer(minLength: 0)
                Label(status == .invalid && exam.time == "待公布" ? "时间待公布" : status.title, systemImage: statusIcon(status))
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(statusColor(status), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Label(exam.time, systemImage: "clock.fill")
                .font(.body)
                .foregroundStyle(AndroidParityPalette.secondaryText(colorScheme))
            Label(CampusExamLocationFormatter.shortened(exam.location), systemImage: "mappin.and.ellipse")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Label("座位号：\(exam.seatNumber)", systemImage: "chair.lounge.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .componentSurface(16, fill: AndroidParityPalette.surface(colorScheme))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("exams.card.\(exam.id)")
    }

    private func statusColor(_ status: CampusExamDisplayStatus) -> Color {
        switch status {
        case .ongoing:
            colorScheme == .dark
                ? AndroidParityPalette.systemTheme.opacity(0.52)
                : AndroidParityPalette.systemTheme.opacity(0.18)
        case .notStarted: AndroidParityPalette.success
        case .finished: .gray
        case .invalid: .red
        }
    }

    private func statusIcon(_ status: CampusExamDisplayStatus) -> String {
        switch status {
        case .ongoing: "clock.fill"
        case .notStarted: "clock"
        case .finished: "checkmark.circle.fill"
        case .invalid: "xmark.circle.fill"
        }
    }
}
