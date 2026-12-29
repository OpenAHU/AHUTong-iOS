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
    private var demoAppeals: [String: [AttendanceAppeal]] = [:]

    init(remote: any AttendanceRemote) { self.remote = remote }

    private func key(for record: AttendanceRecord) -> String {
        "\(record.classNo)|\(record.periodCode)|\(record.classDate)"
    }

    func appeals(for record: AttendanceRecord, demo: Bool) async throws -> [AttendanceAppeal] {
        if demo {
            let recordKey = key(for: record)
            if let existing = demoAppeals[recordKey] { return existing }
            let seeded = record.canAppeal ? [AttendanceAppeal.example] : []
            demoAppeals[recordKey] = seeded
            return seeded
        }
        return try await remote.appealHistory(for: record)
    }

    func submitAppeal(for record: AttendanceRecord, targetStatus: Int, remark: String, demo: Bool) async throws {
        // Validate locally before sending in both demo and live modes.
        _ = try AttendanceContract.submitAppealPayload(for: record, targetStatus: targetStatus, remark: remark)
        if demo {
            let recordKey = key(for: record)
            var list = demoAppeals[recordKey] ?? (record.canAppeal ? [AttendanceAppeal.example] : [])
            let entry = AttendanceAppeal(
                requested: targetStatus,
                original: record.status,
                reason: remark.trimmingCharacters(in: .whitespacesAndNewlines),
                result: "未审核",
                submitted: "2026-10-28",
                reviewed: "",
                response: "",
                bh: "DEMO-\(UUID().uuidString.prefix(8))",
                pending: true,
                auditUser: ""
            )
            list.insert(entry, at: 0)
            demoAppeals[recordKey] = list
            return
        }
        try await remote.submitAppeal(for: record, targetStatus: targetStatus, remark: remark)
    }

    func revokeAppeal(_ appeal: AttendanceAppeal, for record: AttendanceRecord, demo: Bool) async throws {
        _ = try AttendanceContract.revokeAppealPayload(bh: appeal.bh)
        if demo {
            let recordKey = key(for: record)
            var list = demoAppeals[recordKey] ?? (record.canAppeal ? [AttendanceAppeal.example] : [])
            list.removeAll { $0.bh == appeal.bh }
            demoAppeals[recordKey] = list
            return
        }
        try await remote.revokeAppeal(bh: appeal.bh)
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
                        AttendanceDetailView(
                            record: record,
                            history: { try await model.appeals(for: record, demo: demo) },
                            submit: { targetStatus, remark in
                                try await model.submitAppeal(for: record, targetStatus: targetStatus, remark: remark, demo: demo)
                            },
                            revoke: { appeal in
                                try await model.revokeAppeal(appeal, for: record, demo: demo)
                            }
                        )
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
    let submit: (Int, String) async throws -> Void
    let revoke: (AttendanceAppeal) async throws -> Void

    @State private var showsAppealSheet = false
    @State private var submitSuccess = false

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
                if !record.appealDeadline.isEmpty { LabeledContent("申诉说明", value: record.appealDeadline) }
                if record.hasAppealCoordinates {
                    NavigationLink("申诉记录") { AppealHistoryView(query: history, onRevoke: revoke) }
                        .accessibilityIdentifier("attendance.history")
                } else {
                    LabeledContent("申诉记录", value: "缺少查询信息")
                }
            } footer: {
                if record.canAppeal {
                    Text("可在此提交申诉，或进入「申诉记录」查看审核进度及撤销未审核申诉。")
                }
            }

            if record.canAppeal && record.hasAppealCoordinates {
                Section {
                    Button {
                        submitSuccess = false
                        showsAppealSheet = true
                    } label: {
                        Label("发起申诉", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("attendance.appeal.open")
                } footer: {
                    if submitSuccess {
                        Text("申诉已提交，可在「申诉记录」中查看审核进度或撤销。")
                            .foregroundStyle(.green)
                    }
                }
            }
        }
        .navigationTitle("考勤详情")
        .accessibilityIdentifier("attendance.detail")
        .sheet(isPresented: $showsAppealSheet) {
            AttendanceAppealSheet(record: record) { targetStatus, remark in
                try await submit(targetStatus, remark)
                submitSuccess = true
            }
        }
    }
}

private struct AttendanceAppealSheet: View {
    @Environment(\.dismiss) private var dismiss
    let record: AttendanceRecord
    let onSubmit: (Int, String) async throws -> Void

    @State private var targetStatus: Int
    @State private var remark = ""
    @State private var confirming = false
    @State private var submitting = false
    @State private var error: String?

    init(record: AttendanceRecord, onSubmit: @escaping (Int, String) async throws -> Void) {
        self.record = record
        self.onSubmit = onSubmit
        _targetStatus = State(initialValue: record.status == 1 ? 5 : 1)
    }

    private var trimmedRemark: String { remark.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ComponentForm {
                Section("考勤信息") {
                    LabeledContent("课程", value: record.courseName)
                    LabeledContent("日期", value: [record.classDate, record.section].filter { !$0.isEmpty }.joined(separator: " · "))
                    LabeledContent("当前状态", value: record.statusText)
                    if !record.appealDeadline.isEmpty {
                        LabeledContent("申诉说明", value: record.appealDeadline)
                    }
                }

                Section {
                    Picker("申请变更为", selection: $targetStatus) {
                        ForEach(AttendanceContract.appealTargetStatuses, id: \.self) { code in
                            Text(AttendanceRecord.label(code)).tag(code)
                        }
                    }
                    .accessibilityIdentifier("attendance.appeal.status")

                    TextField("请说明具体情况（如已到课但未刷卡成功）", text: $remark, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: remark) { _, value in
                            if value.count > AttendanceContract.appealRemarkMaxLength {
                                remark = String(value.prefix(AttendanceContract.appealRemarkMaxLength))
                            }
                        }
                        .accessibilityIdentifier("attendance.appeal.remark")
                } header: {
                    Text("申诉内容")
                } footer: {
                    HStack {
                        Text("\(remark.count)/\(AttendanceContract.appealRemarkMaxLength)")
                            .monospacedDigit()
                        Spacer()
                        if let error {
                            Text(error).foregroundStyle(.red)
                        }
                    }
                }

                Section {
                    Button {
                        error = nil
                        confirming = true
                    } label: {
                        HStack {
                            Spacer()
                            if submitting { ProgressView().controlSize(.small) }
                            Text(submitting ? "正在提交..." : "提交申诉")
                            Spacer()
                        }
                    }
                    .disabled(submitting || trimmedRemark.isEmpty)
                    .accessibilityIdentifier("attendance.appeal.submit")
                }
            }
            .navigationTitle("发起申诉")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(submitting)
                }
            }
            .alert("确认提交申诉", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("确认提交") { Task { await performSubmit() } }
            } message: {
                Text("将向校方教务考勤系统提交本次申诉，提交后可在申诉记录中查看或撤销未审核记录。")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func performSubmit() async {
        submitting = true
        error = nil
        defer { submitting = false }
        do {
            try await onSubmit(targetStatus, trimmedRemark)
            dismiss()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
