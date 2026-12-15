import SwiftUI

enum CampusExamDisplayStatus: Equatable {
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
        let values = time.components(separatedBy: "~")
        guard values.count == 2 else { return isFinished ? .finished : .invalid }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let datePart = values[0].prefix(10)
        guard
            let start = formatter.date(from: values[0].trimmingCharacters(in: .whitespaces)),
            let end = formatter.date(from: "\(datePart) \(values[1].trimmingCharacters(in: .whitespaces))")
        else { return isFinished ? .finished : .invalid }
        if now < start { return .notStarted }
        if now > end { return .finished }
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

    init(api: any CampusCoreAPI, userID: String, store: any DataStore = AppPersistence.migratingFileCache()) {
        self.api = api
        predictions = ExamPredictionModel(source: OfficialExamPredictionSource(api: api), userID: userID, store: store)
        cache = JSONStore(
            store: UserScopedStore(store: store, userID: userID),
            key: "exams.v1"
        )
    }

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
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        let calendar = Calendar(identifier: .gregorian)
        let today = DemoDataState.referenceDate
        func date(_ offset: Int) -> String {
            day.string(from: calendar.date(byAdding: .day, value: offset, to: today) ?? today)
        }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = .current
        clock.dateFormat = "HH:mm"
        return [
            CampusExam(course: "操作系统", time: "\(date(0)) \(clock.string(from: today.addingTimeInterval(-20 * 60)))~\(clock.string(from: today.addingTimeInterval(80 * 60)))", seatNumber: "18", location: "博学南楼 A210", isFinished: false),
            CampusExam(course: "计算机网络", time: "\(date(2)) 09:00~11:00", seatNumber: "32", location: "笃行北楼 B402", isFinished: false),
            CampusExam(course: "数据库系统", time: "\(date(5)) 14:30~16:30", seatNumber: "07", location: "文典阁 205", isFinished: false),
            CampusExam(course: "软件工程", time: "\(date(-3)) 08:00~10:00", seatNumber: "21", location: "博学南楼 A101", isFinished: true)
        ]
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
                    content
                }
                .padding(.bottom, 80)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("考场查询")
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, isPresented: $isSearching, prompt: "搜索课程名称")
        .toolbar {
            RefreshToolbar("刷新考试", disabled: model.isRefreshing, action: {
                await model.load(demo: isDemo)
            }) { refresh in
                Button("考试预测", systemImage: "calendar.badge.clock") { showsPredictions = true }
                    .accessibilityIdentifier("exams.prediction")
                refresh
            }
        }
        .navigationDestination(isPresented: $showsPredictions) {
            ExamPredictionView(model: model.predictions, exams: model)
        }
        .task { await model.load(demo: isDemo) }
        .refreshable { await model.load(demo: isDemo) }
        .accessibilityIdentifier("exams.screen")
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(AndroidParityPalette.systemTheme)
                    .frame(width: 32, height: 32)
                Text("加载中…")
                    .androidScaledFont(size: 14, relativeTo: .subheadline)
                    .foregroundStyle(AndroidParityPalette.secondaryText(colorScheme))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 120)
        case .empty:
            VStack(spacing: 10) {
                Text("目前没有任何考试").foregroundStyle(.secondary)
                Button("查看考试预测", systemImage: "calendar.badge.clock") { showsPredictions = true }
                    .componentButton()
            }.padding(.vertical, 72)
        case let .failed(error):
            VStack(spacing: 20) {
                Text(error.message).foregroundStyle(.red).multilineTextAlignment(.center)
                Button("重试") { Task { await model.load(demo: isDemo) } }.componentButton(prominent: true)
            }
            .padding(24)
        case let .loaded(exams):
            let matched = exams.filter { !isSearching || query.isEmpty || $0.course.localizedCaseInsensitiveContains(query) }
            if matched.isEmpty {
                emptyText(isSearching && !query.isEmpty ? "未找到包含「\(query)」的考试" : "目前没有任何考试")
            } else {
                let sorted = matched.sorted(by: examSort)
                let active = sorted.filter {
                    CampusExamDisplayStatus.resolve(
                        time: $0.time,
                        isFinished: $0.isFinished,
                        now: statusReferenceDate
                    ) != .finished
                }
                let finished = sorted.filter {
                    CampusExamDisplayStatus.resolve(
                        time: $0.time,
                        isFinished: $0.isFinished,
                        now: statusReferenceDate
                    ) == .finished
                }
                LazyVStack(spacing: 12) {
                    ForEach(active) { exam in examCard(exam) }
                    if !finished.isEmpty {
                        DisclosureGroup("已结束 (\(finished.count))", isExpanded: $showsFinishedExams) {
                            ForEach(finished) { exam in examCard(exam) }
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

    private func examSort(_ lhs: CampusExam, _ rhs: CampusExam) -> Bool {
        let order: [CampusExamDisplayStatus] = [.ongoing, .notStarted, .finished, .invalid]
        let left = order.firstIndex(of: .resolve(time: lhs.time, isFinished: lhs.isFinished, now: statusReferenceDate)) ?? 3
        let right = order.firstIndex(of: .resolve(time: rhs.time, isFinished: rhs.isFinished, now: statusReferenceDate)) ?? 3
        return left == right ? lhs.time < rhs.time : left < right
    }

    private func examCard(_ exam: CampusExam) -> some View {
        let status = CampusExamDisplayStatus.resolve(time: exam.time, isFinished: exam.isFinished, now: statusReferenceDate)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(exam.course).font(.headline.bold()).lineLimit(1)
                Spacer(minLength: 0)
                Label(status.title, systemImage: statusIcon(status))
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
