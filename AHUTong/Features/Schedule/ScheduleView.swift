import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

enum ScheduleAccessMode: Equatable, Sendable {
    case authenticated
    case experience
}

struct ScheduleWeekNavigation {
    static let validWeeks = 1...20

    static func clamped(_ week: Int) -> Int {
        min(max(week, validWeeks.lowerBound), validWeeks.upperBound)
    }

    static func courseIdentifier(courseID: String, week: Int, selectedWeek: Int) -> String {
        week == selectedWeek
            ? "schedule.course.\(courseID)"
            : "schedule.course.\(courseID).week.\(week)"
    }
}

struct ScheduleOverviewGroup: Equatable, Identifiable {
    let weekday: Int
    let startPeriod: Int
    let duration: Int
    let courses: [Course]

    var id: String { "\(weekday)-\(startPeriod)-\(duration)" }
}

enum ScheduleOverviewLayout {
    private struct Slot: Hashable {
        let weekday: Int
        let startPeriod: Int
        let duration: Int
    }

    static func groups(for courses: [Course]) -> [ScheduleOverviewGroup] {
        Dictionary(grouping: courses) {
            Slot(weekday: $0.weekday, startPeriod: $0.startPeriod, duration: $0.duration)
        }
        .map { slot, courses in
            ScheduleOverviewGroup(
                weekday: slot.weekday,
                startPeriod: slot.startPeriod,
                duration: slot.duration,
                courses: courses.sorted {
                    if $0.startWeek != $1.startWeek { return $0.startWeek < $1.startWeek }
                    if $0.endWeek != $1.endWeek { return $0.endWeek < $1.endWeek }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            )
        }
        .sorted {
            if $0.weekday != $1.weekday { return $0.weekday < $1.weekday }
            if $0.startPeriod != $1.startPeriod { return $0.startPeriod < $1.startPeriod }
            return $0.duration < $1.duration
        }
    }
}

@MainActor
final class ScheduleViewModel: ObservableObject {
    @Published private(set) var state: LoadableState<[Course]> = .idle
    @Published private(set) var currentWeek = 1
    @Published private(set) var referenceDate = Date()
    @Published private(set) var currentWeekIsKnown = false
    @Published private(set) var source: ScheduleSnapshotSource?

    private let currentRepository: ScheduleRepository
    private let nextRepository: ScheduleRepository
    private let weekRepository: ScheduleWeekRepository
    private let now: @Sendable () -> Date
    private var isPreviewingNext = false
    private var requestID = UUID()
    private let semester: Semester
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
        semester = Semester.current(date: now(), calendar: ScheduleCalendar.campus)
        weekRepository = ScheduleWeekRepository(api: api, cache: scopedStore, semester: semester, now: now)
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
        await loadAuthenticated(previewNext: previewNext, policy: .cacheFirst)
    }

    func refresh(previewNext: Bool = false) async {
        requestID = UUID()
        isPreviewingNext = previewNext
        if AppRuntime.isDemoSession {
            await load(demo: true, previewNext: previewNext)
        } else if accessMode == .experience {
            await loadExperience(previewNext: previewNext)
        } else {
            await loadAuthenticated(previewNext: previewNext, policy: .refresh)
        }
    }

    private func loadAuthenticated(previewNext: Bool, policy: ScheduleLoadPolicy) async {
        let id = requestID
        state = .loading
        if previewNext {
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
                semester: previewNext ? semester.next : semester, policy: policy
            )
            guard requestID == id, !Task.isCancelled else { return }
            source = result.source
            state = result.courses.isEmpty ? .empty : .loaded(result.courses)
            if !previewNext, currentWeekIsKnown {
                await publishWidget(.make(courses: result.courses, currentWeek: currentWeek, updatedAt: referenceDate))
            }
            // Cached courses are visible while the week request is still in flight.
            if !previewNext, let position = try? await weekRepository.refresh() {
                guard requestID == id, !Task.isCancelled else { return }
                apply(position)
            }
            guard requestID == id, !Task.isCancelled else { return }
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
                try? await shortcutStore.record(
                    courses: result.courses, semester: semester,
                    currentWeek: currentWeekIsKnown ? currentWeek : nil,
                    source: result.source, at: referenceDate
                )
                await updateSystemIntegrations(courses: result.courses, referenceDate: referenceDate)
            }
        } catch is CancellationError {
            return
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            state = .failed(AppErrorState(error: error, route: "scheduleview"))
            if !previewNext { await publishWidget(.unavailable(.expired)) }
        }
    }

    private func apply(_ position: ScheduleWeekSnapshot) {
        currentWeekIsKnown = !position.isFallback
        currentWeek = position.week
        referenceDate = position.referenceDate
    }

    func advanceDate() {
        guard !AppRuntime.isDemoSession, !isPreviewingNext else { return }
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

enum ScheduleHeaderAction { case currentWeek, settings, refresh }

struct ScheduleView: View {
    private let appModel: AppModel
    @Binding private var headerAction: ScheduleHeaderAction?
    @ScaledMetric(relativeTo: .headline) private var weekIndicatorSize: CGFloat = 44
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model: ScheduleViewModel
    @State private var selectedWeek = 1
    @State private var loadedSemesterPreview: Bool?
    @State private var selectedCourse: Course?
    @State private var showSettings = false
    @State private var showsScheduleImporter = false
    @State private var importMessage: String?
    @AppStorage("schedule.show-all") private var showAllCourses = false
    @AppStorage("schedule.preview-next") private var previewNextSemester = false
    @AppStorage(ScheduleWeekPresentation.sundayFirstKey) private var sundayFirst = false

    private let times = [
        "08:00", "08:50", "09:50", "10:40", "11:30", "14:00", "14:50",
        "15:50", "16:40", "17:30", "19:00", "19:50", "20:40"
    ]
    private var presentation: ScheduleWeekPresentation { ScheduleWeekPresentation(sundayFirst: sundayFirst) }
    private var currentDisplayWeek: Int {
        guard model.currentWeekIsKnown, !previewNextSemester else { return presentation.clamped(model.currentWeek) }
        let weekday = (ScheduleCalendar.campus.component(.weekday, from: model.referenceDate) + 5) % 7 + 1
        return presentation.clamped(presentation.page(teachingWeek: model.currentWeek, weekday: weekday))
    }

    init(appModel: AppModel, headerAction: Binding<ScheduleHeaderAction?>) {
        self.appModel = appModel
        _headerAction = headerAction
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
        _model = StateObject(wrappedValue: ScheduleViewModel(
            api: appModel.campusAPI,
            userID: userID,
            accessMode: accessMode
        ))
        _isExperienceMode = State(initialValue: accessMode == .experience)
    }

    @State private var isExperienceMode: Bool

    var body: some View {
        GeometryReader { geometry in
            AndroidScreen {
                ScrollView(.vertical) {
                    content
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("schedule.scroll")
            }
            .toolbar { scheduleToolbar(weekWidth: max(100, geometry.size.width - 184)) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onChange(of: headerAction) { _, action in
            guard let action else { return }
            headerAction = nil
            switch action {
            case .currentWeek:
                if previewNextSemester { previewNextSemester = false }
                else { withAnimation(.easeInOut(duration: 0.25)) { selectedWeek = currentDisplayWeek } }
            case .settings: showSettings = true
            case .refresh: Task { await model.refresh(previewNext: previewNextSemester) }
            }
        }
        .task(id: previewNextSemester) {
            if loadedSemesterPreview != previewNextSemester {
                selectedWeek = 1
                loadedSemesterPreview = previewNextSemester
            }
            await model.load(demo: AppRuntime.isDemoSession, previewNext: previewNextSemester)
        }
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
        .sheet(isPresented: $showSettings) {
            ScheduleSettingsView(
                appModel: appModel,
                showAllCourses: $showAllCourses,
                previewNextSemester: $previewNextSemester,
                sundayFirst: $sundayFirst,
                isExperienceMode: isExperienceMode,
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

    @ToolbarContentBuilder
    private func scheduleToolbar(weekWidth: CGFloat) -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .principal) { weekSelector.frame(width: weekWidth) }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { weekSelector.frame(width: weekWidth) }
        }
    }

    private var weekSelector: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(presentation.pages, id: \.self) { week in
                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) { selectedWeek = week }
                        } label: {
                            Text(presentation.title(page: week))
                                .font(.headline.bold())
                                .foregroundStyle(selectedWeek == week ? Color.white : Color.primary)
                                .frame(width: weekIndicatorSize, height: weekIndicatorSize)
                                .background(selectedWeek == week ? AndroidParityPalette.brand : .clear, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("schedule.week.\(week)")
                        .accessibilityLabel(presentation.accessibilityTitle(page: week))
                        .accessibilityAddTraits(selectedWeek == week ? .isSelected : [])
                        .id(week)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: selectedWeek) { _, week in
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(max(1, week - 2), anchor: .leading) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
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
                        Button("重试") { Task { await model.refresh(previewNext: previewNextSemester) } }
                    }
                    .padding(24)
                    .accessibilityIdentifier("schedule.error")
                }
        case .empty:
            schedulePager(courses: []).accessibilityIdentifier("schedule.empty")
        case let .loaded(courses):
            schedulePager(courses: courses)
                .overlay {
                    if courses.isEmpty {
                        EmptyView().accessibilityIdentifier("schedule.empty")
                    }
                }
        }
    }

    private func schedulePager(courses: [Course]) -> some View {
        TabView(selection: $selectedWeek) {
            ForEach(presentation.pages, id: \.self) { week in
                scheduleGrid(courses: courses, week: week)
                    .tag(week)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: scheduleGridHeight)
        .accessibilityIdentifier("schedule.week-pager")
        .accessibilityValue(presentation.accessibilityTitle(page: selectedWeek))
    }

    private func scheduleGrid(courses: [Course], week: Int) -> some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 4
            let timeWidth: CGFloat = 40
            let dayWidth = (geometry.size.width - timeWidth - spacing * 9) / 7
            let displayed = visibleCourses(courses, week: week)
            ZStack(alignment: .topLeading) {
                grid(dayWidth: dayWidth, spacing: spacing, timeWidth: timeWidth, week: week)
                if showAllCourses {
                    ForEach(ScheduleOverviewLayout.groups(for: courses)) { group in
                        overviewCourseGroupCard(
                            group,
                            dayWidth: dayWidth,
                            spacing: spacing,
                            timeWidth: timeWidth,
                            week: week
                        )
                    }
                } else {
                    ForEach(displayed) { course in
                        courseCard(
                            course,
                            dayWidth: dayWidth,
                            spacing: spacing,
                            timeWidth: timeWidth,
                            week: week
                        )
                    }
                }
            }
            .padding(.top, 8)
            .padding(4)
        }
        .frame(height: scheduleGridHeight)
    }

    private func grid(dayWidth: CGFloat, spacing: CGFloat, timeWidth: CGFloat, week: Int) -> some View {
        VStack(spacing: spacing) {
            HStack(spacing: spacing) {
                Color.clear.frame(width: timeWidth, height: 64)
                ForEach(presentation.weekdays, id: \.self) { weekday in
                    VStack(spacing: 2) {
                        Text(ScheduleWeekPresentation.weekdayTitle(weekday)).font(.caption.bold())
                        Text(dateLabel(weekday: weekday, week: week)).font(.caption2).foregroundStyle(.secondary)
                            .accessibilityIdentifier("schedule.date.week.\(week).day.\(weekday)")
                    }
                    .frame(width: dayWidth, height: 64)
                    .background(presentation.column(for: weekday) == currentWeekdayIndex && week == currentDisplayWeek ? AndroidParityPalette.primaryContainer(colorScheme) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            ForEach(Array(times.enumerated()), id: \.offset) { index, time in
                HStack(spacing: spacing) {
                    VStack(spacing: 1) {
                        Text("\(index + 1)").font(.caption.bold())
                        Text(time).androidScaledFont(size: 9, relativeTo: .caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: timeWidth, height: 48)
                    ForEach(0..<7, id: \.self) { _ in Color.clear.frame(width: dayWidth, height: 48) }
                }
            }
        }
    }

    private func courseCard(
        _ course: Course,
        dayWidth: CGFloat,
        spacing: CGFloat,
        timeWidth: CGFloat,
        week: Int
    ) -> some View {
        let active = course.occurs(inWeek: presentation.teachingWeek(weekday: course.weekday, page: week))
        let height = CGFloat(course.duration) * 48 + CGFloat(max(course.duration - 1, 0)) * spacing
        return Button { selectedCourse = course } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(course.name).androidScaledFont(size: 11, relativeTo: .caption2, weight: .bold).lineLimit(3)
                Spacer(minLength: 0)
                Text(active ? shortLocation(course.location) : "非本周")
                    .androidScaledFont(size: 10, relativeTo: .caption2, weight: .bold)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
                    .padding(2)
                    .background(.white.opacity(0.82), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.black)
            }
            .foregroundStyle(active ? .white : ScheduleInactiveCourseStyle.foreground(colorScheme))
            .padding(4)
            .frame(width: dayWidth, height: height)
            .background(active ? courseColor(course.name) : ScheduleInactiveCourseStyle.background(colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .offset(
            x: timeWidth + spacing + CGFloat(presentation.column(for: course.weekday)) * (dayWidth + spacing),
            y: 64 + spacing + CGFloat(course.startPeriod - 1) * (48 + spacing)
        )
        .accessibilityLabel("\(course.name)，\(course.location)，第\(course.startPeriod)节")
        .accessibilityIdentifier(
            ScheduleWeekNavigation.courseIdentifier(
                courseID: course.courseID,
                week: week,
                selectedWeek: selectedWeek
            )
        )
    }

    private func overviewCourseGroupCard(
        _ group: ScheduleOverviewGroup,
        dayWidth: CGFloat,
        spacing: CGFloat,
        timeWidth: CGFloat,
        week: Int
    ) -> some View {
        let height = CGFloat(group.duration) * 48 + CGFloat(max(group.duration - 1, 0)) * spacing
        let cardHeight = max(1, (height - CGFloat(group.courses.count - 1)) / CGFloat(max(1, group.courses.count)))
        return VStack(spacing: 1) {
            ForEach(group.courses) { course in
                let active = course.occurs(inWeek: presentation.teachingWeek(weekday: course.weekday, page: week))
                Button { selectedCourse = course } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(course.name)
                            .androidScaledFont(size: 11, relativeTo: .caption2, weight: .bold)
                            .lineLimit(group.courses.count == 1 ? 3 : cardHeight >= 70 ? 2 : 1)
                        Spacer(minLength: 0)
                        if cardHeight >= 48 {
                            Text(ScheduleTextFormatter.weekRange(for: course))
                                .androidScaledFont(size: 9, relativeTo: .caption2, weight: .bold)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        if cardHeight >= 40 {
                            Text(shortLocation(course.location))
                                .androidScaledFont(size: 10, relativeTo: .caption2, weight: .bold)
                                .lineLimit(group.courses.count == 1 ? 2 : 1)
                                .frame(maxWidth: .infinity)
                                .padding(2)
                                .background(active ? Color.white.opacity(0.82) : Color(uiColor: .systemGray6), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(active ? .black : ScheduleInactiveCourseStyle.foreground(colorScheme))
                        }
                    }
                    .foregroundStyle(active ? .white : ScheduleInactiveCourseStyle.foreground(colorScheme))
                    .padding(4)
                    .frame(width: dayWidth, height: cardHeight)
                    .background(active ? courseColor(course.name) : ScheduleInactiveCourseStyle.background(colorScheme),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(course.name)，\(ScheduleTextFormatter.weekRange(for: course))，\(course.location)")
                .accessibilityValue(active ? "本周" : "非本周")
                .accessibilityIdentifier(
                    ScheduleWeekNavigation.courseIdentifier(
                        courseID: course.courseID,
                        week: week,
                        selectedWeek: selectedWeek
                    )
                )
            }
        }
        .frame(width: dayWidth, height: height)
        .offset(
            x: timeWidth + spacing + CGFloat(presentation.column(for: group.weekday)) * (dayWidth + spacing),
            y: 64 + spacing + CGFloat(group.startPeriod - 1) * (48 + spacing)
        )
    }

    private func visibleCourses(_ courses: [Course], week: Int) -> [Course] {
        courses.filter { $0.occurs(inWeek: presentation.teachingWeek(weekday: $0.weekday, page: week)) }
    }

    private func courseColor(_ name: String) -> Color {
        let names: [String]
        if case let .loaded(courses) = model.state {
            var uniqueNames: [String] = []
            for course in courses where !uniqueNames.contains(course.name) {
                uniqueNames.append(course.name)
            }
            names = uniqueNames
        } else {
            names = [name]
        }
        let index = names.firstIndex(of: name) ?? 0
        let colors = [
            Color(red: 182 / 255, green: 84 / 255, blue: 118 / 255),
            Color(red: 181 / 255, green: 108 / 255, blue: 52 / 255),
            Color(red: 145 / 255, green: 128 / 255, blue: 0 / 255),
            Color(red: 62 / 255, green: 139 / 255, blue: 85 / 255),
            Color(red: 76 / 255, green: 124 / 255, blue: 177 / 255),
            Color(red: 80 / 255, green: 130 / 255, blue: 184 / 255),
            Color(red: 112 / 255, green: 82 / 255, blue: 174 / 255)
        ]
        return colors[index % colors.count]
    }

    private var currentWeekdayIndex: Int {
        guard !demo, !previewNextSemester, model.currentWeekIsKnown else { return -1 }
        let weekday = (ScheduleCalendar.campus.component(.weekday, from: model.referenceDate) + 5) % 7 + 1
        return presentation.column(for: weekday)
    }

    private func dateLabel(weekday: Int, week: Int) -> String {
        guard let date = model.date(weekday: weekday, week: presentation.teachingWeek(weekday: weekday, page: week)) else { return "—" }
        let components = ScheduleCalendar.campus.dateComponents([.month, .day], from: date)
        return String(format: "%02d-%02d", components.month ?? 0, components.day ?? 0)
    }

    private var demo: Bool { AppRuntime.isDemoSession }

    private var scheduleGridHeight: CGFloat { 64 + 13 * 52 + 24 }

    private func shortLocation(_ location: String) -> String {
        ScheduleTextFormatter.shortLocation(location)
    }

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
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("schedule.settings.import")
                        WidgetScheduleCopyView(appModel: appModel)
                    }
                }
                .padding(24)
            }
            .navigationTitle("课表设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("schedule.settings.done")
                }
            }
            // Keep the system sheet surface visible. iOS 26 supplies Liquid Glass
            // for partial-height sheets; painting an opaque background hides it.
            .background(Color.clear)
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(isExperienceMode ? 460 : 400), .large])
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

private struct CourseDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var contentHeight: CGFloat = 240
    let course: Course

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(course.name)
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("完成") { dismiss() }
                        .fixedSize()
                        .frame(minHeight: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("周\(weekdayName) · 第\(course.startPeriod)–\(course.endPeriod)节")
                        .font(.headline)
                    Text("第\(weekDescription)周")
                        .font(.subheadline)
                        .accessibilityIdentifier("schedule.course-detail.weeks")
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
                metadata
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 16)
            .onGeometryChange(for: CGFloat.self) { geometry in
                ceil(geometry.size.height)
            } action: { height in
                contentHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(max(180, contentHeight)), .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("schedule.course-detail")
    }

    @ViewBuilder
    private var metadata: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) { metadataFields }
        } else {
            HStack(alignment: .top, spacing: 20) { metadataFields }
        }
    }

    @ViewBuilder
    private var metadataFields: some View {
        detail("location", course.location, label: "地点", identifier: "location")
        detail("person.crop.circle", course.teacher, label: "授课老师", identifier: "teacher")
    }

    private func detail(_ icon: String, _ text: String, label: String, identifier: String) -> some View {
        Label {
            Text(text.isEmpty ? "未提供" : text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("\(label)：\(text.isEmpty ? "未提供" : text)")
        .accessibilityIdentifier("schedule.course-detail.\(identifier)")
    }

    private var weekdayName: String {
        let names = [1: "一", 2: "二", 3: "三", 4: "四", 5: "五", 6: "六", 7: "日"]
        return names[course.weekday] ?? "未知"
    }

    private var weekDescription: String {
        let weeks = course.activeWeeks
        guard let first = weeks.first, let last = weeks.last else { return "未知" }
        if first == last { return String(first) }
        if zip(weeks, weeks.dropFirst()).allSatisfy({ $1 - $0 == 1 }) {
            return "\(first)–\(last)"
        }
        return weeks.map(String.init).joined(separator: "、")
    }
}
