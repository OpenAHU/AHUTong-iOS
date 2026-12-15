import SwiftUI
import UniformTypeIdentifiers

struct TimetableView: View {
    @Bindable var library: ScheduleLibrary
    let today: Date
    let openCurrentWeek: UUID
    @State private var selectedWeek = 1
    @State private var detail: Course?
    @State private var editing: Course?
    @State private var editorOpen = false
    @State private var showingOptions = false
    @State private var importing = false
    @State private var importAfterDismiss = false
    @State private var pendingImport: LocalTimetable?
    @State private var exportFile: ScheduleFile?
    @State private var exporting = false
    @AppStorage("schedule.show-all") private var overview = false
    @AppStorage(ScheduleWeekPresentation.sundayFirstKey) private var sundayFirst = false

    private var plan: LocalTimetable { library.plan }
    private var weekday: Int { (ScheduleCalendar.campus.component(.weekday, from: today) + 5) % 7 + 1 }
    private var presentation: ScheduleWeekPresentation { .init(sundayFirst: sundayFirst) }
    private var current: Int {
        presentation.clamped(presentation.page(teachingWeek: plan.week(on: today), weekday: weekday))
    }

    var body: some View {
        GeometryReader { geometry in
            AndroidScreen {
                ScrollView(.vertical) {
                    if !LocalTimetable.weeks.contains(plan.week(on: today)) {
                        Button("已超出教学周，点此校准当前周") { showingOptions = true }
                    }
                    ScheduleWeekGrid(courses: plan.courses, presentation: presentation,
                        currentDisplayWeek: current, currentWeekdayIndex: presentation.column(for: weekday),
                        showAllCourses: overview, selectedWeek: $selectedWeek, selectedCourse: $detail) { day, week in
                            ScheduleCalendar.date(week: week, weekday: day, currentWeek: plan.anchorWeek,
                                                  referenceDate: plan.anchor)
                        }
                        .padding(.top, 8).padding(.bottom, 16)
                        .overlay(alignment: .top) {
                            if plan.courses.isEmpty { firstCourse.padding(.top, 120) }
                        }
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("schedule.scroll")
            }
            .toolbar {
                ScheduleWeekToolbar(weekWidth: max(100, geometry.size.width - 184),
                                    presentation: presentation, selectedWeek: $selectedWeek)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("回到当前周", systemImage: "location") { selectedWeek = current }
                        .accessibilityIdentifier("schedule.action.回到当前周")
                    Button("课表设置", systemImage: "gearshape") { showingOptions = true }
                        .accessibilityIdentifier("schedule.settings")
                    Button("添加课程", systemImage: "plus") { edit(nil) }
                        .accessibilityIdentifier("schedule.add")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onChange(of: openCurrentWeek, initial: true) { selectedWeek = current }
        .onChange(of: current) { old, value in
            if selectedWeek == old { selectedWeek = value }
            else { selectedWeek = presentation.clamped(selectedWeek) }
        }
        .onChange(of: plan.courses.isEmpty) { _, empty in if empty { selectedWeek = current } }
        .onChange(of: sundayFirst) { selectedWeek = presentation.clamped(selectedWeek) }
        .sheet(item: $detail, onDismiss: {
            if editing != nil { editorOpen = true }
        }) { course in
            CourseDetailView(course: course) {
                editing = course
                detail = nil
            }
        }
        .sheet(isPresented: $editorOpen, onDismiss: { editing = nil }) {
            CourseEditor(course: editing, day: weekday, save: saveCourse, remove: deleteCourse)
                .scheduleErrors(library)
        }
        .sheet(isPresented: $showingOptions, onDismiss: {
            if importAfterDismiss {
                importAfterDismiss = false
                importing = true
            } else if exportFile != nil { exporting = true }
            else if editing != nil { editorOpen = true }
        }) {
            ScheduleOptions(library: library, overview: $overview, sundayFirst: $sundayFirst,
                resetWeek: { selectedWeek = current },
                importAction: {
                    importAfterDismiss = true
                    showingOptions = false
                },
                exportAction: { export(); showingOptions = false },
                select: { course in
                    showingOptions = false
                    editing = course
                })
                .scheduleErrors(library)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: readImport)
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json, defaultFilename: "安大通课表") {
            if case .failure(let error) = $0 { library.error = error.localizedDescription }
            exportFile = nil
        }
        .alert("替换本机课表？", isPresented: Binding(get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }), presenting: pendingImport) { imported in
            Button("取消", role: .cancel) {}
            Button("确认导入", role: .destructive) {
                if library.save(imported) { selectedWeek = current }
            }
        } message: { imported in
            Text("文件含 \(imported.courses.count) 门课，当前为第 \(imported.anchorWeek) 周。导入会覆盖已有课表，请先导出需要保留的课程。")
        }
        .scheduleErrors(library, enabled: !editorOpen && !showingOptions)
    }

    private var firstCourse: some View {
        AndroidCard(radius: 24) {
            VStack(spacing: 14) {
                Text("我的课表").font(.headline)
                Button("添加第一门课") { edit(nil) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("schedule.first")
                Button("导入课表 JSON") { importing = true }.buttonStyle(.bordered)
                Button("载入示例课表") { if library.save(.example()) { selectedWeek = current } }
                    .font(.subheadline).accessibilityIdentifier("schedule.sample")
            }
            .padding(24)
        }
        .padding(.leading, 32)
    }

    private func edit(_ course: Course?) {
        editing = course
        editorOpen = true
    }

    private func saveCourse(_ course: Course) -> Bool {
        var next = plan
        if next.courses.isEmpty {
            next.anchorWeek = next.visibleWeek(on: today)
            next.anchor = today
        }
        if let i = next.courses.firstIndex(where: { $0.courseID == course.courseID }) {
            next.courses[i] = course
        } else {
            next.courses.append(course)
        }
        guard library.save(next) else { return false }
        if !course.occurs(inWeek: presentation.teachingWeek(weekday: course.weekday, page: selectedWeek)) {
            selectedWeek = presentation.page(teachingWeek: course.startWeek, weekday: course.weekday)
        }
        return true
    }

    private func deleteCourse() -> Bool {
        var next = plan
        next.courses.removeAll { $0.courseID == editing?.courseID }
        guard library.save(next) else { return false }
        if next.courses.isEmpty { selectedWeek = current }
        return true
    }

    private func readImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            pendingImport = try .importing(handle.read(upToCount: LocalTimetable.fileLimit + 1) ?? Data())
        } catch {
            library.error = error.localizedDescription
        }
    }

    private func export() {
        do {
            exportFile = try ScheduleFile(data: plan.export())
        } catch {
            library.error = error.localizedDescription
        }
    }
}

private struct ScheduleFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw TimetableError.invalidFile }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension View {
    func scheduleErrors(_ library: ScheduleLibrary, enabled: Bool = true) -> some View {
        alert("课表操作失败", isPresented: Binding(get: { enabled && library.error != nil },
            set: { if !$0 { library.error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(library.error ?? "") }
    }
}
