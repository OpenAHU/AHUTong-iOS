import SwiftUI

@MainActor
final class AttendanceViewModel: ObservableObject {
    @Published private(set) var records: [AttendanceRecord] = []
    @Published private(set) var total = 0
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var hasMore = false
    private let remote: any AttendanceRemote
    private var nextPage = 1
    private var generation = 0
    private var activeStatus: Int?
    private var failedPage: Int?
    private(set) var retryFirstPage = true
    @Published private(set) var retryAt: Date?
    init(remote: any AttendanceRemote) { self.remote = remote }

    func appeals(for record: AttendanceRecord, demo: Bool) async throws -> [AttendanceAppeal] {
        if demo { return record.canAppeal ? [.example] : [] }
        return try await remote.appealHistory(for: record)
    }

    func recover(status: Int) async {
        guard let failedPage, !isLoading, activeStatus == status else { return }
        await load(status: status, refresh: failedPage == 1, demo: false, automatic: true)
    }

    func load(status: Int, refresh: Bool, demo: Bool, automatic: Bool = false) async {
        if refresh {
            generation += 1
            if activeStatus != status {
                activeStatus = status
                records = []
                total = 0
                hasMore = false
            }
        } else if isLoading || !hasMore { return }
        let revision = generation, page = refresh ? 1 : nextPage
        failedPage = nil
        if !automatic { retryAt = nil }
        isLoading = true; error = nil
        defer { if revision == generation, !(demo && DemoDataState.current == .loading) { isLoading = false } }
        do {
            let result: AttendancePage
            if demo {
                switch DemoDataState.current {
                case .loading: return
                case .error: throw CampusWebError.server("暂时无法连接考勤服务")
                case .empty: result = AttendancePage(totalCount: 0, records: [])
                case .normal:
                    let values = Self.demo.filter { status == 0 || $0.status == status }
                    result = AttendancePage(totalCount: values.count, records: values)
                }
            } else { result = try await remote.page(status: status, page: page) }
            try Task.checkCancellation()
            guard revision == generation else { return }
            records = refresh ? result.records : records + result.records
            total = result.totalCount
            retryAt = nil
            hasMore = !result.records.isEmpty && records.count < result.totalCount
            nextPage = page + 1
        } catch is CancellationError {} catch {
            guard revision == generation else { return }
            retryFirstPage = page == 1
            self.error = records.isEmpty ? error.localizedDescription : "刷新未完成，保留已加载的记录"
            let recoverable = error as? CampusWebError == .unauthorized ||
                [.network, .timedOut, .deferred, .notForeground, .sessionExpired].contains(DiagnosticFailure.classify(error))
            if !demo && recoverable { failedPage = page }
            retryAt = failedPage != nil && !automatic ? Date().addingTimeInterval(15) : nil
        }
    }

    static let demo: [AttendanceRecord] = [
        .init(courseName: "高等数学", courseCode: "DEMO001", teacher: "示例教师", room: "博学楼 A101", building: "博学楼",
              section: "第1-2节", classDate: "2026-10-26", startTime: "08:20", endTime: "09:55", punchTime: "2026-10-26 08:12:00", status: 1, canAppeal: false),
        .init(courseName: "大学英语", courseCode: "DEMO002", teacher: "示例教师", room: "博学楼 B202", building: "博学楼",
              section: "第3-4节", classDate: "2026-10-23", startTime: "10:15", endTime: "11:50", punchTime: "", status: 3, canAppeal: true,
              periodCode: "3-4", classNo: "DEMO002")
    ]
}

struct AttendanceView: View {
    @StateObject private var model: AttendanceViewModel
    @State private var status = 0
    private var demo = AppRuntime.isDemoSession
    #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
    init(sample: GraduateSample) {
        demo = false
        _model = StateObject(wrappedValue: AttendanceViewModel(remote: sample))
    }
    #endif
    init(appModel: AppModel) {
        _model = StateObject(wrappedValue: AttendanceViewModel(remote: OfficialAttendanceRemote(api: appModel.campusAPI)))
    }
    var body: some View {
        ComponentList(loading: model.isLoading && model.records.isEmpty ? "正在查询考勤" : nil) {
            Picker("考勤状态", selection: $status) {
                Text("全部").tag(0); Text("正常").tag(1); Text("迟到").tag(2); Text("缺勤").tag(3); Text("请假").tag(5)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("attendance.status")
            .listRowBackground(Color.clear)
            Section {
                ForEach(Array(model.records.enumerated()), id: \.offset) { _, record in
                    NavigationLink {
                        AttendanceDetailView(record: record) { try await model.appeals(for: record, demo: demo) }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(record.courseName.isEmpty ? "未知课程" : record.courseName).font(.headline).foregroundStyle(Color.primary)
                                Spacer()
                                Text(record.statusText).font(.subheadline).foregroundStyle(statusColor(record.status))
                            }
                            Text([record.classDate, record.section].filter { !$0.isEmpty }.joined(separator: " · "))
                            Text([record.room, record.teacher].filter { !$0.isEmpty }.joined(separator: " · "))
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if model.records.isEmpty, !model.isLoading, model.error == nil {
                    ContentUnavailableView("暂无考勤记录", systemImage: "checkmark.circle", description: Text("所选状态下没有记录"))
                }
                if let error = model.error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await load(refresh: model.retryFirstPage) } }.accessibilityIdentifier("attendance.retry")
                } else if model.hasMore, !model.isLoading {
                    Button("加载更多") { Task { await load(refresh: false) } }.accessibilityIdentifier("attendance.more")
                }
            } footer: {
                if !model.records.isEmpty { Text("已加载 \(model.records.count) / \(model.total) 条，以教务系统记录为准。") }
            }
        }
        .navigationTitle("教务考勤")
        .accessibilityIdentifier("attendance.screen")
        .task(id: status) { await load(refresh: true) }
        .recoverRead(at: model.retryAt) { await model.recover(status: status) }
        .refreshable { await load(refresh: true) }
        .toolbar {
            RefreshToolbar("刷新", disabled: model.isLoading) {
                await load(refresh: true)
            }
        }
    }
    private func load(refresh: Bool) async { await model.load(status: status, refresh: refresh, demo: demo) }
    private func statusColor(_ value: Int) -> Color {
        switch value { case 1: .green; case 2: .orange; case 3: .red; default: .secondary }
    }
}

private struct AttendanceDetailView: View {
    let record: AttendanceRecord
    let history: () async throws -> [AttendanceAppeal]
    var body: some View {
        ComponentForm {
            Section {
                LabeledContent("课程", value: record.courseName)
                LabeledContent("状态", value: record.statusText)
                LabeledContent("日期", value: record.classDate.isEmpty ? "未记录" : record.classDate)
                if !record.section.isEmpty { LabeledContent("节次", value: record.section) }
                if !record.startTime.isEmpty { LabeledContent("时间", value: [record.startTime, record.endTime].filter { !$0.isEmpty }.joined(separator: "–")) }
                if !record.room.isEmpty { LabeledContent("地点", value: record.room) }
                if !record.teacher.isEmpty { LabeledContent("教师", value: record.teacher) }
                LabeledContent("打卡时间", value: record.punchTime.isEmpty ? "未记录" : record.punchTime)
                if !record.courseCode.isEmpty { LabeledContent("课程代码", value: record.courseCode) }
                if record.hasAppealCoordinates {
                    NavigationLink("申诉记录") { AppealHistoryView(query: history) }
                        .accessibilityIdentifier("attendance.history")
                } else {
                    LabeledContent("申诉记录", value: "缺少查询信息")
                }
            } footer: {
                if record.canAppeal { Text("记录如有异议，请在校方教务考勤中申诉。") }
            }
        }
        .navigationTitle("考勤详情")
        .accessibilityIdentifier("attendance.detail")
    }
}
