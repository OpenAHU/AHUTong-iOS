import SwiftUI

enum SharedScheduleMode: String, CaseIterable, Codable {
    case mine, together, partner

    var title: String {
        switch self {
        case .mine: "我的"
        case .together: "并列"
        case .partner: "对方"
        }
    }
}

@MainActor
final class SharedScheduleModel: ObservableObject {
    struct Imported: Codable {
        let semester: String
        let courses: [Course]
        var mode: SharedScheduleMode
        var importedAt: Date?
    }

    @Published private(set) var imported: Imported?
    @Published private(set) var busy = false
    @Published var error: String?
    private let store: JSONStore<Imported>
    private let client: ScheduleShareClient
    private let isolated: Bool

    init(store: UserScopedStore, client: ScheduleShareClient = .init(), isolated: Bool = AppRuntime.usesIsolatedUITestStorage) {
        self.store = JSONStore(store: store, key: "schedule.shared.v1")
        self.client = client
        self.isolated = isolated
    }

    var mode: SharedScheduleMode { imported?.mode ?? .mine }

    func load() async {
        await perform {
            imported = try await store.load()
        }
    }

    func receive(_ text: String, semester: String) async {
        guard imported == nil else { return }
        await perform {
            let payload: ScheduleSharePayload
            if isolated {
                guard ScheduleShareCode.extract(text) == "DEMO2026" else { throw ScheduleShareError.invalidCode }
                payload = try ScheduleSharePayload(semester: semester, start: Date(), courses: ScheduleViewModel.demoNextSemesterCourses)
            } else {
                payload = try await client.fetch(text)
            }
            try Task.checkCancellation()
            let courses = try payload.imported(for: semester)
            try await save(Imported(semester: semester, courses: courses, mode: .together, importedAt: Date()))
        }
    }

    func changeMode(_ mode: SharedScheduleMode) async {
        guard var next = imported, next.mode != mode else { return }
        next.mode = mode
        await perform { try await save(next) }
    }

    func clear() async {
        await perform {
            try await store.remove()
            imported = nil
        }
    }

    private func save(_ value: Imported) async throws {
        try await store.save(value)
        imported = value
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do { try await operation() }
        catch is CancellationError {}
        catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? ScheduleShareError)?.errorDescription ?? "课表处理失败，请重试。"
        }
    }
}

struct ScheduleShareView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var shared: SharedScheduleModel
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var receiving = false
    @State private var confirmDeletion = false
    @Binding var showAllCourses: Bool
    @Binding var previewNext: Bool
    let semester: String

    var body: some View {
        NavigationStack {
            ComponentForm {
                Section("我的课表 · " + semester) {
                    ShareCodeButton(appModel: appModel, expectedSemester: semester)
                }
                if let imported = shared.imported {
                    Section {
                        LabeledContent(imported.semester, value: "\(imported.courses.count) 条排课")
                        if let date = imported.importedAt {
                            LabeledContent("导入时间") { Text(date, format: .dateTime.month().day().hour().minute()) }
                        }
                        if imported.semester == semester {
                            Picker("显示课表", selection: Binding(
                                get: { showAllCourses ? .mine : shared.mode },
                                set: { mode in
                                    Task {
                                        await shared.changeMode(mode)
                                        if mode != .mine && shared.mode == mode {
                                            showAllCourses = false
                                            previewNext = false
                                        }
                                    }
                                }
                            )) {
                                ForEach(SharedScheduleMode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("schedule.share.mode")
                        } else {
                            Text("已跨学期，请删除后重新导入。").foregroundStyle(.secondary)
                        }
                        Button("删除导入的课表", role: .destructive) { confirmDeletion = true }
                            .accessibilityIdentifier("schedule.share.delete")
                    } header: {
                        Text("对方的课表")
                    } footer: {
                        Text("只读副本，不影响本人的课程和提醒。对方修改课表后，需用新分享码重新导入。")
                    }
                    .disabled(shared.busy)
                } else {
                    Section {
                        TextField("8 位分享码或完整分享文案", text: $input)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityIdentifier("schedule.share.input")
                        Button(receiving ? "导入中..." : "导入并列课表") { receiving = true }
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("schedule.share.receive")
                    } header: {
                        Text("导入对方的课表")
                    } footer: {
                        Text("仅限本学期。导入后可在这里切换显示方式。")
                    }
                    .disabled(shared.busy)
                }
                if let error = shared.error {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("schedule.share.error")
                }
            }
            .navigationTitle("共享课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("schedule.share.done")
                }
            }
            .confirmationDialog("删除后需重新获取分享码", isPresented: $confirmDeletion, titleVisibility: .visible) {
                Button("删除", role: .destructive) { Task { await shared.clear() } }
            }
            .task(id: receiving) {
                guard receiving else { return }
                await shared.receive(input, semester: semester)
                receiving = false
                if shared.imported != nil {
                    previewNext = false
                    showAllCourses = false
                    dismiss()
                }
            }
        }
        .componentSheet(detents: [.large])
        .onDisappear { shared.error = nil }
    }
}

struct ShareCodeButton: View {
    @ObservedObject var appModel: AppModel
    var widget = false
    var expectedSemester: String?
    @State private var confirm = false
    @State private var copying = false
    @State private var code: ScheduleShareCode?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if widget {
                Text("长按桌面课表，选择「编辑小组件」，粘贴到「课表码」。留空可恢复自动同步。")
            }
            if let code {
                HStack {
                    Text(code.value).font(.title2.monospaced().bold()).privacySensitive()
                    Spacer()
                    Button("复制") { copy(code) }.componentButton()
                    if !widget {
                        ShareLink(item: code.text) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("分享课表码")
                            .componentButton()
                    }
                }
                .task(id: code.expiresAt) {
                    do { try await Task.sleep(for: .seconds(max(0, code.expiresAt.timeIntervalSinceNow))) }
                    catch { return }
                    self.code = nil
                    message = "分享码已过期"
                }
            } else {
                Button(copying ? "生成中..." : "生成并复制分享码") {
                    if AppRuntime.usesIsolatedUITestStorage { copying = true }
                    else { confirm = true }
                }
                .componentButton()
                .disabled(copying)
                .accessibilityIdentifier(widget ? "tools.widget-guide.copy" : "schedule.share.create")
            }
            if let message {
                Text(message).font(.footnote)
                    .accessibilityIdentifier(widget ? "tools.widget-guide.copy-result" : "schedule.share.result")
            }
            Text(widget ? "请在 30 分钟内首次导入。课表变更后需重新导入，退出账号不会清除手动副本。" : "30 分钟内有效，每天最多 5 次。仅分享给信任的人。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .alert("生成分享码？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("生成并复制") { copying = true }
        } message: {
            Text("本学期的课程名、\(widget ? "" : "教师、")时间和地点将发送到 inchangejiang.cn，凭码可在 30 分钟内领取。服务使用随机标识限制分享次数，不发送账号或登录凭据。")
        }
        .task(id: copying) {
            if copying { await create() }
        }
        .onChange(of: appModel.sessionState) { _, _ in
            copying = false
            code = nil
            message = nil
        }
    }

    private func create() async {
        defer { copying = false }
        message = nil
        let session = appModel.sessionState
        do {
            let result: ScheduleShareCode
            if AppRuntime.usesIsolatedUITestStorage {
                result = .init(value: "DEMO2026", expiresAt: Date().addingTimeInterval(1800))
            } else {
                let payload = try await appModel.shareableSchedule(at: Date(), includeTeachers: !widget)
                if let expectedSemester, payload.semester != expectedSemester { throw ScheduleShareError.mismatch }
                let reporter = try await ScheduleReporter.shared.identifier()
                guard session == appModel.sessionState, !Task.isCancelled else { return }
                result = try await ScheduleShareClient().create(payload, reporter: reporter)
            }
            guard session == appModel.sessionState, !Task.isCancelled else { return }
            code = result
            copy(result)
        } catch {
            if !Task.isCancelled {
                message = (error as? ScheduleShareError)?.errorDescription ?? "生成分享码失败，请重试。"
            }
        }
    }

    private func copy(_ code: ScheduleShareCode) {
        guard code.expiresAt > Date() else { self.code = nil; message = "分享码已过期"; return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": widget ? code.value : code.text]],
                                     options: [.localOnly: true, .expirationDate: code.expiresAt])
        message = "已复制，\(code.expiresAt.formatted(date: .omitted, time: .shortened)) 前有效"
    }
}

private actor ScheduleReporter {
    static let shared = ScheduleReporter()
    private let secure = KeychainSecureStore()
    private let key = "schedule-share.reporter"

    func identifier() async throws -> UUID {
        if let data = try await secure.data(forAccount: key),
           let uuid = UUID(uuidString: String(decoding: data, as: UTF8.self)) { return uuid }
        let uuid = UUID()
        try await secure.set(Data(uuid.uuidString.utf8), forAccount: key)
        return uuid
    }
}
