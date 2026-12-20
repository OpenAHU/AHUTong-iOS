import Combine
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

enum ScheduleAccessMode: Equatable, Sendable {
    case authenticated
    case experience
}

@MainActor
final class ScheduleViewModel: ObservableObject {
    @Published private(set) var state: LoadableState<[Course]> = .idle
    @Published private(set) var currentWeek = 1
    @Published private(set) var referenceDate = Date()
    @Published private(set) var currentWeekIsKnown = false
    @Published private(set) var source: ScheduleSnapshotSource?
    @Published private(set) var showingPreviousSemester = false
    @Published private(set) var retryAt: Date?

    private let currentRepository: ScheduleRepository
    private let nextRepository: ScheduleRepository
    private let api: any CampusCoreAPI
    private var observations = Set<AnyCancellable>()
    private let cache: UserScopedStore
    private let now: @Sendable () -> Date
    private var isPreviewingNext = false
    private var requestID = UUID()
    private var semester: Semester { Semester.current(date: now()) }
    private let accessMode: ScheduleAccessMode
    private let experienceStore: ExperienceScheduleStore
    private let shortcutStore: ScheduleShortcutStore
    private let widgetStore: ScheduleWidgetSnapshotStore

    init(
        api: any CampusCoreAPI,
        userID: String,
        accessMode: ScheduleAccessMode = .authenticated,
        experienceStore: ExperienceScheduleStore = ExperienceScheduleStore(),
        store: any DataStore = AppPersistence.migratingDefaults(),
        widgetStore: ScheduleWidgetSnapshotStore = AppRuntime.widgetSnapshotStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        shortcutStore = ScheduleShortcutStore(userID: userID, dataStore: store)
        self.now = now
        self.widgetStore = widgetStore
        self.accessMode = accessMode
        self.experienceStore = experienceStore
        let scopedStore = UserScopedStore(store: store, userID: userID)
        currentRepository = ScheduleRepository(
            remote: RustScheduleRemoteDataSource(api: api),
            cache: scopedStore
        )
        nextRepository = ScheduleRepository(
            remote: RustScheduleRemoteDataSource(api: api, scope: .next),
            cache: scopedStore
        )
        self.api = api
        cache = scopedStore
        guard accessMode == .authenticated else { return }
        ScheduleSync.courses.updates.sink { [weak self] update in
            guard let self, !isPreviewingNext, update.key == ScheduleKey(scopedStore, semester) else { return }
            showingPreviousSemester = false
            retryAt = nil
            source = .remote
            state = .loaded(update.value)
        }.store(in: &observations)
        ScheduleSync.weeks.updates.sink { [weak self] update in
            guard let self, !isPreviewingNext, !showingPreviousSemester,
                  update.key == ScheduleKey(scopedStore, semester) else { return }
            apply(update.value.resolved(at: now()))
            if state.value != nil { retryAt = nil }
        }.store(in: &observations)
    }

    func recoverIfNeeded(reconnected: Bool) async {
        guard accessMode == .authenticated, !AppRuntime.isDemoSession, !isPreviewingNext,
              retryAt != nil, !state.isLoading else { return }
        await SessionRefreshCoordinator.$isPassive.withValue(!reconnected) {
            requestID = UUID()
            await loadAuthenticated(previewNext: false, policy: .cacheFirst)
        }
    }

    func load(demo: Bool = false, previewNext: Bool = false) async {
        requestID = UUID()
        isPreviewingNext = previewNext
        referenceDate = demo ? DemoDataState.referenceDate : now()
        if demo {
            currentWeekIsKnown = true
            currentWeek = 1
            switch DemoDataState.current {
            case .normal:
                let fallback = previewNext ? Self.demoNextSemesterCourses : Self.demoCourses
                let courses = DebugRuntimeSettings.decode("schedule", as: [Course].self) ?? fallback
                state = courses.isEmpty ? .empty : .loaded(courses)
                if !previewNext {
                    await updateSystemIntegrations(courses: courses, referenceDate: DemoDataState.referenceDate)
                }
            case .loading: state = .loading
            case .empty:
                state = .empty
                if !previewNext {
                    await updateSystemIntegrations(courses: [], referenceDate: DemoDataState.referenceDate)
                }
            case .error:
                state = .failed(AppErrorState(message: "Mock 场景：接口返回 500"))
                if !previewNext { await publishWidget(.unavailable(.expired, updatedAt: DemoDataState.referenceDate)) }
            }
            source = .cache
            return
        }
        if accessMode == .experience {
            await loadExperience(previewNext: previewNext)
            return
        }
        await SessionRefreshCoordinator.$isPassive.withValue(true) {
            await loadAuthenticated(previewNext: previewNext, policy: .cacheFirst)
        }
    }

    func refresh(previewNext: Bool = false) async {
        requestID = UUID()
        isPreviewingNext = previewNext
        if AppRuntime.isDemoSession {
            if ProcessInfo.processInfo.arguments.contains("--demo-slow-schedule-refresh") {
                try? await Task.sleep(for: .seconds(3))
            }
            await load(demo: true, previewNext: previewNext)
        } else if accessMode == .experience {
            await loadExperience(previewNext: previewNext)
        } else {
            await loadAuthenticated(previewNext: previewNext, policy: .refresh)
        }
    }

    private func loadAuthenticated(previewNext: Bool, policy: ScheduleLoadPolicy) async {
        let id = requestID
        let semester = self.semester
        let weekRepository = ScheduleWeekRepository(api: api, cache: cache, semester: semester, now: now)
        defer {
            if id == requestID, Task.isCancelled, !previewNext {
                if state.isLoading { state = .failed(AppErrorState(message: "课表加载中断，请重试")) }
                if !currentWeekIsKnown || state.value == nil { retryAt = now().addingTimeInterval(15) }
            }
        }
        if state.value == nil || (policy == .cacheFirst && retryAt == nil) { state = .loading }
        if previewNext {
            retryAt = nil
            showingPreviousSemester = false
            currentWeekIsKnown = false
            currentWeek = 1
            referenceDate = now()
        } else {
            let cached = await weekRepository.cached()
            guard requestID == id, !Task.isCancelled else { return }
            apply(cached)
        }
        do {
            let result = try await repository(previewNext: previewNext).load(
                semester: previewNext ? semester.next : semester, policy: policy, at: now()
            )
            guard requestID == id, !Task.isCancelled else { return }
            source = result.source
            showingPreviousSemester = false
            state = .loaded(result.courses)
            retryAt = nil
            if !previewNext, currentWeekIsKnown {
                await publishWidget(.make(courses: result.courses, currentWeek: currentWeek, updatedAt: referenceDate))
            }
            // The stored week advances locally across Mondays.
            if !previewNext, result.needsWeekRefresh(known: currentWeekIsKnown),
               let position = try? await weekRepository.refresh(courseSource: result.source) {
                guard requestID == id, !Task.isCancelled else { return }
                apply(position)
            }
            guard requestID == id, !Task.isCancelled, state.value == result.courses else { return }
            if !previewNext, !currentWeekIsKnown, currentWeek < 20 {
                let retry = await ScheduleSync(cache: cache, semester: semester, week: true).nextAttempt(hasCache: false)
                guard requestID == id, !currentWeekIsKnown, state.value == result.courses else { return }
                retryAt = retry ?? now().addingTimeInterval(15)
            }
            // Without a valid week anchor, keep the courses visible but do not
            // publish a made-up week to experience mode, widgets or reminders.
            guard previewNext || currentWeekIsKnown else { return }
            try? await experienceStore.save(
                courses: result.courses,
                semester: previewNext ? semester.next : semester,
                currentWeek: currentWeek,
                updatesCurrentWeek: !previewNext
            )
            if !previewNext {
                guard requestID == id, !Task.isCancelled, state.value == result.courses else { return }
                try? await shortcutStore.record(
                    courses: result.courses, semester: semester,
                    currentWeek: currentWeekIsKnown ? currentWeek : nil,
                    source: result.source, at: referenceDate
                )
                guard requestID == id, !Task.isCancelled, state.value == result.courses else { return }
                await updateSystemIntegrations(courses: result.courses, referenceDate: referenceDate)
            }
        } catch is CancellationError {
            if requestID == id, state.isLoading {
                state = .failed(AppErrorState(message: "课表加载中断，请重试"))
                if !previewNext { retryAt = now().addingTimeInterval(15) }
            }
        } catch {
            // Keep the previous term readable without publishing it as today's schedule.
            let previous = previewNext ? nil : await currentRepository.cachedCourses(for: semester.previous)
            let retry = previewNext ? nil : await ScheduleSync(cache: cache, semester: semester).nextAttempt(hasCache: false)
            guard requestID == id, !Task.isCancelled else { return }
            retryAt = retry
            if let previous {
                let prior = ScheduleWeekRepository(api: api, cache: cache, semester: semester.previous, now: now)
                let start = await prior.storedSemesterStart()
                guard requestID == id, !Task.isCancelled else { return }
                showingPreviousSemester = true
                if let start, Semester.sharing(at: now(), cached: semester.previous, start: start) == semester.previous {
                    apply(ScheduleWeekSnapshot(week: 1, referenceDate: start).resolved(at: now()))
                } else {
                    currentWeekIsKnown = false
                    currentWeek = 1
                }
                source = .cache
                state = .loaded(previous)
                return
            }
            if error as? ScheduleRepositoryError == .waitingToRetry {
                state = .failed(AppErrorState(message: "联网后将自动重试，也可手动刷新"))
            } else {
                state = .failed(AppErrorState(error: error, route: "scheduleview"))
            }
        }
    }

    private func apply(_ position: ScheduleWeekSnapshot) {
        currentWeekIsKnown = !position.isFallback
        currentWeek = position.week
        referenceDate = position.referenceDate
    }

    func advanceDate() {
        guard !AppRuntime.isDemoSession else { return }
        if Semester.current(date: referenceDate) != semester {
            referenceDate = now()
            Task { await load(previewNext: isPreviewingNext) }
            return
        }
        guard !isPreviewingNext else { return }
        apply(ScheduleWeekSnapshot(week: currentWeek, referenceDate: referenceDate,
                                   isFallback: !currentWeekIsKnown).resolved(at: now()))
    }

    func date(weekday: Int, week: Int) -> Date? {
        // The next semester's start date is unknown; do not label it with this semester's dates.
        guard !isPreviewingNext, currentWeekIsKnown else { return nil }
        return ScheduleCalendar.date(
            week: week, weekday: weekday, currentWeek: currentWeek, referenceDate: referenceDate
        )
    }

    func importExperienceSchedule(_ data: Data) async throws -> Semester {
        guard accessMode == .experience else {
            throw ExperienceScheduleError.invalidDocument
        }
        let imported = try await experienceStore.importDocument(
            data,
            allowedSemesters: [semester, semester.next]
        )
        await loadExperience(previewNext: imported == semester.next)
        return imported
    }

    private func loadExperience(previewNext: Bool) async {
        let id = requestID
        isPreviewingNext = previewNext
        state = .loading
        let snapshot = await experienceStore.snapshot()
        guard requestID == id, !Task.isCancelled else { return }
        let target = previewNext ? semester.next : semester
        let courses = snapshot.coursesBySemester[target.rawValue] ?? []
        referenceDate = now()
        currentWeekIsKnown = !previewNext && snapshot.knownWeek(at: referenceDate) != nil
        currentWeek = previewNext ? 1 : snapshot.resolvedCurrentWeek(at: referenceDate)
        source = .cache
        state = courses.isEmpty ? .empty : .loaded(courses)
        if !previewNext, currentWeekIsKnown {
            await updateSystemIntegrations(courses: courses, referenceDate: referenceDate)
        } else if !previewNext {
            await publishWidget(.unavailable(.expired))
        }
    }

    private func updateSystemIntegrations(courses: [Course], referenceDate: Date = Date()) async {
        await publishWidget(.make(courses: courses, currentWeek: currentWeek, updatedAt: referenceDate))
        guard !AppRuntime.usesIsolatedUITestStorage else { return }
        if accessMode == .authenticated, !AppRuntime.isDemoSession {
            _ = try? await CourseLiveActivityCoordinator.shared.setEnabled(
                AppRuntime.sessionDefaults.bool(forKey: "notifications.live-activity"),
                courses: courses,
                currentWeek: currentWeek,
                now: referenceDate
            )
        }
        if AppRuntime.sessionDefaults.bool(forKey: "notifications.course-reminders") {
            _ = try? await CourseReminderCoordinator().setEnabled(
                true,
                courses: courses,
                currentWeek: currentWeek,
                now: referenceDate
            )
        }
    }

    private func publishWidget(_ snapshot: ScheduleWidgetSnapshot) async {
        do {
            try await widgetStore.save(snapshot)
        } catch {
            AppDiagnostics.shared.report(.widgetWriteFailed, stage: .widgetPublish, error: error)
        }
        if !AppRuntime.usesIsolatedUITestStorage {
            WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget")
        }
    }

    private func repository(previewNext: Bool) -> ScheduleRepository {
        previewNext ? nextRepository : currentRepository
    }

    static let demoCourses = [
        Course(weekday: 1, startWeek: 1, endWeek: 16, location: "博学南楼 A301", name: "移动应用开发", teacher: "张老师", duration: 2, startPeriod: 1, courseID: "demo-1", weekIndexes: Array(1...16)),
        Course(weekday: 1, startWeek: 1, endWeek: 16, location: "文典阁 205", name: "数据库系统", teacher: "李老师", duration: 3, startPeriod: 6, courseID: "demo-2", weekIndexes: Array(1...16)),
        Course(weekday: 2, startWeek: 1, endWeek: 12, location: "笃行北楼 B402", name: "计算机网络", teacher: "王老师", duration: 2, startPeriod: 3, courseID: "demo-3", weekIndexes: Array(1...12)),
        Course(weekday: 3, startWeek: 1, endWeek: 16, location: "博学南楼 A210", name: "操作系统", teacher: "陈老师", duration: 2, startPeriod: 1, courseID: "demo-4", weekIndexes: Array(1...16)),
        Course(weekday: 4, startWeek: 3, endWeek: 15, location: "实验中心 503", name: "软件工程实践", teacher: "刘老师", duration: 3, startPeriod: 8, courseID: "demo-5", weekIndexes: Array(3...15)),
        Course(weekday: 5, startWeek: 1, endWeek: 16, location: "磬苑操场", name: "大学体育", teacher: "赵老师", duration: 2, startPeriod: 3, courseID: "demo-6", weekIndexes: Array(1...16)),
        Course(weekday: 7, startWeek: 4, endWeek: 16, location: "线上", name: "形势与政策", teacher: "辅导员", duration: 2, startPeriod: 11, courseID: "demo-7", weekIndexes: [4, 8, 12, 16])
    ]

    static let demoNextSemesterCourses = [
        Course(weekday: 1, startWeek: 1, endWeek: 16, location: "博学南楼 A205", name: "编译原理", teacher: "周老师", duration: 2, startPeriod: 1, courseID: "demo-next-1", weekIndexes: Array(1...16)),
        Course(weekday: 3, startWeek: 1, endWeek: 12, location: "笃行北楼 B305", name: "计算机图形学", teacher: "吴老师", duration: 2, startPeriod: 3, courseID: "demo-next-2", weekIndexes: Array(1...12)),
        Course(weekday: 5, startWeek: 2, endWeek: 16, location: "实验中心 407", name: "软件测试", teacher: "郑老师", duration: 3, startPeriod: 6, courseID: "demo-next-3", weekIndexes: Array(2...16))
    ]
}

struct ScheduleView: View {
    private let appModel: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var widthClass
    @StateObject private var model: ScheduleViewModel
    @StateObject private var shared: SharedScheduleModel
    @State private var refresh = ToolbarRefresh()
    @State private var showSharing = false
    @State private var shareAfterSettings = false
    @State private var selectedWeek = 1
    @State private var loadedSemesterPreview: Bool?
    @State private var selectedCourse: Course?
    @State private var showSettings = false
    @State private var showsScheduleImporter = false
    @State private var importMessage: String?
    @AppStorage("schedule.show-all") private var showAllCourses = false
    @AppStorage("schedule.preview-next") private var previewNextSemester = false
    @AppStorage(ScheduleWeekPresentation.sundayFirstKey) private var sundayFirst = false

    private var semester: String {
        let current = Semester.current(date: model.referenceDate)
        return model.showingPreviousSemester && model.currentWeekIsKnown ? current.previous.rawValue : current.rawValue
    }
    private var hasPartner: Bool {
        !previewNextSemester && (!model.showingPreviousSemester || model.currentWeekIsKnown) && shared.imported?.semester == semester
    }
    private var sharedMode: SharedScheduleMode { hasPartner && !showAllCourses ? shared.mode : .mine }
    private var presentation: ScheduleWeekPresentation {
        let partnerWeeks = hasPartner ? shared.imported?.courses.map(\.endWeek).max() ?? 0 : 0
        return ScheduleWeekPresentation(sundayFirst: sundayFirst, lastWeek: min(30, max(20, partnerWeeks)))
    }
    private var currentDisplayWeek: Int {
        guard model.currentWeekIsKnown, !previewNextSemester else { return presentation.clamped(model.currentWeek) }
        let weekday = (ScheduleCalendar.campus.component(.weekday, from: model.referenceDate) + 5) % 7 + 1
        return presentation.clamped(presentation.page(teachingWeek: model.currentWeek, weekday: weekday))
    }

    init(appModel: AppModel) {
        self.appModel = appModel
        let userID: String
        let accessMode: ScheduleAccessMode
        switch appModel.sessionState {
        case let .authenticated(user):
            userID = user.studentID
            accessMode = .authenticated
        case .experience:
            userID = AppModel.experienceUser.studentID
            accessMode = .experience
        default:
            userID = "guest"
            accessMode = .authenticated
        }
        let sharedStore: any DataStore = AppRuntime.isDemoSession ? InMemoryDataStore() : appModel.scheduleStore
        _shared = StateObject(wrappedValue: SharedScheduleModel(store: UserScopedStore(store: sharedStore, userID: userID)))
        _model = StateObject(wrappedValue: ScheduleViewModel(
            api: appModel.campusAPI,
            userID: userID,
            accessMode: accessMode,
            store: appModel.scheduleStore
        ))
        _isExperienceMode = State(initialValue: accessMode == .experience)
    }

    @State private var isExperienceMode: Bool

    var body: some View {
        GeometryReader { geometry in
            AndroidScreen {
                ScrollView(.vertical) {
                    content
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("schedule.scroll")
            }
            .toolbar {
                if widthClass == .regular {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("共享课表", systemImage: hasPartner ? "person.2.fill" : "person.2") { showSharing = true }
                            .disabled(previewNextSemester)
                            .accessibilityIdentifier("schedule.share")
                    }
                }
                ScheduleWeekToolbar(weekWidth: max(44, geometry.size.width - (widthClass == .regular ? 230 : 184)),
                                    presentation: presentation, selectedWeek: $selectedWeek)
                RefreshToolbar("刷新课表", disabled: model.state.isLoading, refresh: refresh,
                               action: refreshSchedule) { refresh in
                    Button("回到当前周", systemImage: "location") {
                        if previewNextSemester { previewNextSemester = false }
                        else { withAnimation(.easeInOut(duration: 0.25)) { selectedWeek = currentDisplayWeek } }
                    }
                    .accessibilityIdentifier("schedule.action.回到当前周")
                    Button("课表设置", systemImage: "gearshape") { showSettings = true }
                        .accessibilityIdentifier("schedule.settings")
                    refresh.accessibilityIdentifier("schedule.refresh")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { await shared.load() }
        .onChange(of: presentation.pages) { _, _ in selectedWeek = presentation.clamped(selectedWeek) }
        .onChange(of: showAllCourses) { _, enabled in
            if enabled { Task { await shared.changeMode(.mine) } }
        }
        .task(id: previewNextSemester) {
            if loadedSemesterPreview != previewNextSemester {
                selectedWeek = 1
                loadedSemesterPreview = previewNextSemester
            }
            await model.load(demo: AppRuntime.isDemoSession, previewNext: previewNextSemester)
        }
        .task(id: scenePhase == .active ? model.retryAt : nil) {
            guard scenePhase == .active, let date = model.retryAt else { return }
            do { try await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow))) }
            catch { return }
            // A successful save clears retryAt. Don't cancel the following week read with this timer.
            Task { await model.recoverIfNeeded(reconnected: false) }
        }
        .retryOnReconnect { await model.recoverIfNeeded(reconnected: true) }
        .onChange(of: currentDisplayWeek) { oldWeek, newWeek in
            if selectedWeek == oldWeek { selectedWeek = newWeek }
        }
        .onChange(of: sundayFirst) { _, _ in
            selectedWeek = presentation.clamped(selectedWeek)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.advanceDate() }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            model.advanceDate()
        }
        .sheet(item: $selectedCourse) { course in CourseDetailView(course: course) }
        .sheet(isPresented: $showSharing) {
            ScheduleShareView(appModel: appModel, shared: shared, showAllCourses: $showAllCourses,
                              previewNext: $previewNextSemester, semester: semester)
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if shareAfterSettings {
                shareAfterSettings = false
                showSharing = true
            }
        }) {
            ScheduleSettingsView(
                appModel: appModel,
                showAllCourses: $showAllCourses,
                previewNextSemester: $previewNextSemester,
                sundayFirst: $sundayFirst,
                isExperienceMode: isExperienceMode,
                openSharing: {
                    shareAfterSettings = true
                    showSettings = false
                },
                importAction: {
                    showSettings = false
                    Task { @MainActor in
                        await Task.yield()
                        showsScheduleImporter = true
                    }
                }
            )
        }
        .fileImporter(
            isPresented: $showsScheduleImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .alert("课表导入", isPresented: Binding(
            get: { importMessage != nil },
            set: { if !$0 { importMessage = nil } }
        )) {
            Button("好", role: .cancel) { importMessage = nil }
        } message: {
            Text(importMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if hasPartner {
            Picker("查看课表", selection: Binding(
                get: { sharedMode },
                set: { mode in
                    if mode != .mine { showAllCourses = false }
                    Task { await shared.changeMode(mode) }
                }
            )) {
                ForEach(SharedScheduleMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .disabled(shared.busy)
            .accessibilityIdentifier("schedule.share.mode")
        }
        if !showSharing, let error = shared.error {
            Text(error).font(.footnote).foregroundStyle(.secondary)
        }
        if sharedMode == .partner {
            schedulePager(courses: [])
        } else {
            personalSchedule
        }
    }

    private func refreshSchedule() async {
        await model.refresh(previewNext: previewNextSemester)
    }

    @ViewBuilder private var personalSchedule: some View {
        switch model.state {
        case .idle, .loading:
            schedulePager(courses: [])
                .overlay { ProgressView("加载课表…").accessibilityIdentifier("schedule.loading") }
        case let .failed(error):
            schedulePager(courses: [])
                .overlay {
                    VStack(spacing: 12) {
                        Text("加载课表失败").font(.headline)
                        Text(error.message).font(.caption).multilineTextAlignment(.center)
                        Button("重试") {
                            refresh.start(disabled: model.state.isLoading, action: refreshSchedule)
                        }
                        .disabled(refresh.isRunning)
                        .accessibilityIdentifier("schedule.retry")
                    }
                    .padding(24)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("schedule.error")
                }
        case .empty:
            schedulePager(courses: []).accessibilityIdentifier("schedule.empty")
        case let .loaded(courses):
            if model.showingPreviousSemester {
                Text(model.currentWeekIsKnown ? "正在显示已同步的 \(semester) 学期课表" : "本学期课表暂不可用，以下为上学期课表")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            schedulePager(courses: courses)
        }
    }

    private func schedulePager(courses: [Course]) -> some View {
        let shown = switch sharedMode {
        case .mine: courses
        case .together: courses + (shared.imported?.courses ?? [])
        case .partner: shared.imported?.courses ?? []
        }
        return ScheduleWeekGrid(courses: shown, presentation: presentation, currentDisplayWeek: currentDisplayWeek,
            currentWeekdayIndex: currentWeekdayIndex, showAllCourses: showAllCourses,
            selectedWeek: $selectedWeek, selectedCourse: $selectedCourse, date: model.date)
    }

    private var currentWeekdayIndex: Int {
        guard !demo, !previewNextSemester, model.currentWeekIsKnown else { return -1 }
        let weekday = (ScheduleCalendar.campus.component(.weekday, from: model.referenceDate) + 5) % 7 + 1
        return presentation.column(for: weekday)
    }

    private var demo: Bool { AppRuntime.isDemoSession }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else {
            if case let .failure(error) = result { importMessage = error.localizedDescription }
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= ExperienceScheduleStore.maximumDocumentSize else {
                throw ExperienceScheduleError.fileTooLarge
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            Task {
                do {
                    let semester = try await model.importExperienceSchedule(data)
                    previewNextSemester = semester == Semester.current().next
                    importMessage = "课表导入成功"
                } catch {
                    importMessage = error.localizedDescription
                }
            }
        } catch {
            importMessage = error.localizedDescription
        }
    }
}

private struct ScheduleSettingsView: View {
    let appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var showAllCourses: Bool
    @Binding var previewNextSemester: Bool
    @Binding var sundayFirst: Bool
    let isExperienceMode: Bool
    let openSharing: () -> Void
    let importAction: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    settingToggle(title: "总览课表", description: "显示全部周次的课程，重叠课程会平分同一块时间区域",
                                  identifier: "schedule.settings.overview", isOn: $showAllCourses)
                    settingToggle(title: "每周开始于周日", description: "从周日连续显示到周六，不改变课程日期",
                                  identifier: "schedule.settings.sunday-first", isOn: $sundayFirst)
                    settingToggle(title: "预览下学期课表", description: "切换到教务系统中的下学期课表",
                                  identifier: "schedule.settings.next-semester", isOn: $previewNextSemester)
                    if isExperienceMode {
                        Button("导入课表 JSON", systemImage: "square.and.arrow.down", action: importAction)
                            .componentButton()
                            .accessibilityIdentifier("schedule.settings.import")
                        ShareCodeButton(appModel: appModel, widget: true)
                    }
                }
                .padding(24)
            }
            .navigationTitle("课表设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("共享课表", action: openSharing)
                        .disabled(previewNextSemester)
                        .accessibilityIdentifier("schedule.settings.share")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("schedule.settings.done")
                }
            }
            // Keep the system sheet surface visible. iOS 26 supplies Liquid Glass
            // for partial-height sheets; painting an opaque background hides it.
            .background(Color.clear)
        }
        .componentSheet(detents: dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(isExperienceMode ? 460 : 400), .large])
        .presentationDragIndicator(.visible)
    }

    private func settingToggle(title: String, description: String, identifier: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.bold())
                Text(description).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier(identifier)
        .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
    }
}
