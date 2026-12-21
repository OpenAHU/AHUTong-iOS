import SwiftUI

struct EvaluationView: View {
    @State private var service: EvaluationService
    @State private var terms: [EvaluationTerm] = []
    @State private var term = ""
    @State private var completed = false
    @State private var tasks: [TeachingTask] = []
    @State private var selection: TeachingTask?
    @State private var error: String?
    @State private var loading = false
    @State private var submitted = Set<String>()
    @State private var revision = UUID()
    private let demo: Bool

    init(appModel: AppModel) {
        _service = State(initialValue: EvaluationService(api: appModel.campusAPI))
        demo = AppRuntime.isDemoSession || appModel.isGraduatePreview
    }

    var body: some View {
        ComponentForm {
            Section {
                if !terms.isEmpty {
                    Picker("学期", selection: $term) {
                        ForEach(terms) { Text($0.label).tag($0.id) }
                    }
                }
                Picker("评教状态", selection: $completed) {
                    Text("待评").tag(false)
                    Text("已评").tag(true)
                }.pickerStyle(.segmented)
            }
            if loading { CenteredLoadingRow("正在读取评教任务...") }
            else if let error {
                Text(error)
                Button("重试") { Task { await load() } }
            } else if tasks.isEmpty {
                ContentUnavailableView(completed ? "暂无已评课程" : "暂无待评课程", systemImage: "checkmark.circle")
            } else {
                ForEach(Array(tasks.enumerated()), id: \.offset) { _, item in
                    Button { selection = item } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.course).font(.headline).foregroundStyle(.primary)
                                Text(item.teacher).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if completed || submitted.contains(item.id) { Text("已评") }
                            else if item.open { Text("去评教") }
                            else { Text("未开放").foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(completed || !item.open || submitted.contains(item.id))
                    .accessibilityIdentifier("evaluation.task")
                }
            }
        }
        .accessibilityIdentifier("evaluation.list")
        .task(id: "\(term)-\(completed)") { await load() }
        .refreshable { await load() }
        .sheet(item: $selection) { item in
            EvaluationSheet(item: item, service: service, demo: demo) {
                submitted.insert(item.id)
                Task { await load() }
            }
        }
    }

    private func load() async {
        let request = UUID()
        revision = request
        loading = true
        error = nil
        tasks = []
        defer { if revision == request { loading = false } }
        do {
            if terms.isEmpty {
                let available = demo ? [EvaluationTerm(id: "demo", label: "模拟学期")] : try await service.terms()
                guard !Task.isCancelled, revision == request else { return }
                terms = available
                term = available.first?.id ?? ""
                return
            }
            if demo {
                if submitted.contains("sample") == completed {
                    tasks = [.init(id: "sample", formID: "demo", course: "示例课程", teacher: "示例教师", open: !completed)]
                }
                return
            }
            let list = try await service.tasks(term: term, completed: completed)
            guard !Task.isCancelled, request == revision else { return }
            tasks = list
        } catch {
            guard !Task.isCancelled, request == revision else { return }
            self.error = error.localizedDescription
        }
    }
}

private struct EvaluationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: TeachingTask
    let service: EvaluationService
    let demo: Bool
    let finished: () -> Void
    @State private var form: EvaluationForm?
    @State private var answers: [String: String] = [:]
    @State private var anonymous = false
    @State private var failure: String?
    @State private var confirmation: Data?
    @State private var submitting = false

    var body: some View {
        NavigationStack {
            ComponentForm {
                Section {
                    LabeledContent("课程", value: item.course)
                    LabeledContent("教师", value: item.teacher)
                    Toggle("匿名评教", isOn: $anonymous)
                }
                if let form {
                    ForEach(form.questions) { question in
                        Section {
                            if question.options.isEmpty {
                                TextField("填写评语", text: Binding(get: { answers[question.id] ?? "" },
                                    set: { answers[question.id] = $0 }), axis: .vertical)
                                    .lineLimit(3...10)
                            } else {
                                ForEach(question.options) { option in
                                    Button { answers[question.id] = option.id } label: {
                                        HStack {
                                            Text(option.label).foregroundStyle(.primary)
                                            Spacer()
                                            if answers[question.id] == option.id { Image(systemName: "checkmark") }
                                        }
                                    }.accessibilityAddTraits(answers[question.id] == option.id ? .isSelected : [])
                                }
                            }
                        } header: {
                            Text(question.title + (question.required ? " *" : ""))
                        } footer: {
                            if question.options.isEmpty, let max = question.maximum, max > 0 {
                                Text("\(question.minimum)–\(max) 字")
                            }
                        }
                    }
                    Button(demo ? "模拟提交" : "提交评教") {
                        do { confirmation = try form.submission(for: item, answers: answers, anonymous: anonymous) }
                        catch { failure = error.localizedDescription }
                    }.disabled(submitting)
                } else if failure == nil { ProgressView() }
            }
            .disabled(submitting)
            .navigationTitle("教学评价")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(submitting) }
                if submitting { ToolbarItem(placement: .confirmationAction) { ProgressView() } }
            }
            .interactiveDismissDisabled(submitting)
            .task {
                do {
                    if demo {
                        form = try EvaluationForm(["id":"demo", "nameZh":"示例问卷",
                            "questions":#"[{"attribute":{"id":1,"typeId":1,"name":"教学内容是否清晰","required":true},"options":[{"optionId":1,"value":"清晰"},{"optionId":2,"value":"一般"}]}]"#])
                    } else { form = try await service.questionnaire(item) }
                } catch { failure = error.localizedDescription }
            }
            .confirmationDialog("\(item.course) · \(item.teacher)", isPresented: Binding(
                get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible,
                presenting: confirmation) { body in
                Button("确认提交") {
                    guard !submitting else { return }
                    submitting = true
                    Task {
                        defer { submitting = false }
                        do {
                            if !demo { try await service.submit(body, id: item.id) }
                            finished()
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(demo ? "模拟数据不会发送给学校。" : (anonymous ? "匿名提交后无法撤回。" : "本次未选择匿名，提交后无法撤回。"))
            }
            .alert("评教提示", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("确定") { if form == nil { dismiss() } }
            } message: { Text(failure ?? "") }
        }
    }
}
