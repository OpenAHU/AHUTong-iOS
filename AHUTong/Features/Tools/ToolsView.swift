import SwiftUI

struct ToolsView: View {
    @ObservedObject var appModel: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var searchText: String
    @Binding var searchPresented: Bool
    var onOpenSchedule: () -> Void = {}
    @State private var showsWidgetGuide = false
    @State private var widgetSnapshot: ScheduleWidgetSnapshot?

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matchingTools: [ToolItem] {
        ToolItem.allCases.filter {
            $0.isAvailable(postgraduate: appModel.isPostgraduate) && (query.isEmpty || $0.title.localizedStandardContains(query))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(ToolCategory.allCases, id: \.self) { category in
                    let tools = matchingTools.filter { $0.category == category }
                    if !tools.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(category.rawValue)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 250 : 152), spacing: 12)], spacing: 10) {
                                ForEach(tools) { tool in
                                    NavigationLink(value: tool) { ToolCard(title: tool.title) { ToolIcon(tool: tool) } }
                                        .buttonStyle(PressFeedbackStyle(cornerRadius: 18))
                                        .accessibilityLabel(tool.title)
                                        .accessibilityIdentifier("tools.\(tool.id)")
                                        .accessibilityHint(category.rawValue)
                                }
                            }
                        }
                    }
                }
                if query.isEmpty {
                    Button {
                        showsWidgetGuide = true
                    } label: {
                        Label("添加课表小组件", systemImage: "rectangle.grid.2x2")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .componentButton()
                    .buttonBorderShape(.roundedRectangle(radius: 16))
                    .accessibilityIdentifier("tools.widget-add")
                }
            }
            .padding(16)
        }
        .appBackground()
        .accessibilityIdentifier("tools.grid")
        .overlay {
            if matchingTools.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .searchable(text: $searchText, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索小工具")
        .navigationTitle("小工具")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(isPresented: $showsWidgetGuide) { widgetGuide }
    }

    private var widgetGuide: some View {
        NavigationStack {
            ComponentForm {
                Section {
                    Label("长按主屏幕空白处", systemImage: "hand.tap")
                    Label("点击“编辑”或“+”", systemImage: "plus.circle")
                    Label("搜索“安大通课表”并添加", systemImage: "rectangle.grid.2x2")
                } header: {
                    Text("添加课表小组件")
                } footer: {
                    Text("长按已添加的小组件，选择“编辑小组件”可调整深浅色。")
                }
                Section("自动同步") {
                    if let issue = ScheduleWidgetSnapshotStore.sharing.issue {
                        Label(issue.guidance, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("tools.widget-guide.sharing-issue")
                    } else {
                        Text(widgetSnapshot?.synchronizationSummary ?? "正在读取课表…")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("tools.widget-guide.sync-status")
                    }
                    Button("打开课表") {
                        showsWidgetGuide = false
                        onOpenSchedule()
                    }
                    .accessibilityIdentifier("tools.widget-guide.sync")
                }
                Section("手动导入") {
                    WidgetScheduleCopyView(appModel: appModel)
                }
                Section {
                    ShareLink(item: ScheduleWidgetSnapshotStore.sharing.diagnosticSummary
                        + (widgetSnapshot.map { "\n" + $0.diagnosticSummary } ?? "")) {
                        Label("分享安装检查", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("tools.widget-guide.share-check")
                } footer: {
                    Text("检查结果不含账号或课程。重签后要自动同步，App 和小组件须获准使用同一个 App Group。")
                }
            }
            .navigationTitle("课表小组件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showsWidgetGuide = false }
                        .accessibilityIdentifier("tools.widget-guide.done")
                }
            }
            .task {
                widgetSnapshot = await AppRuntime.widgetSnapshotStore.load().resolved(at: Date())
            }
        }
        .componentSheet()
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("tools.widget-guide")
    }

}

struct WidgetScheduleCopyView: View {
    @ObservedObject var appModel: AppModel
    @State private var copyMessage: String?
    @State private var isCopying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("复制后长按桌面上的安大通课表，选择「编辑小组件」，粘贴到「课表码」。")
            Button("复制课表码") { isCopying = true }
                .componentButton()
                .disabled(isCopying)
                .accessibilityIdentifier("tools.widget-guide.copy")
            if let copyMessage {
                Text(copyMessage).accessibilityIdentifier("tools.widget-guide.copy-result")
            }
            Text("课表码包含课程名、时间和地点，请勿转发。调课后需重新导入，退出账号也会保留这份课表。清空课表码可恢复自动同步。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .task(id: isCopying) {
            if isCopying { await copySchedule() }
        }
    }

    @MainActor
    private func copySchedule() async {
        defer { isCopying = false }
        let session = appModel.sessionState
        let now = Date()
        do {
            let code = try await appModel.widgetScheduleCode(at: now)
            guard !Task.isCancelled, appModel.sessionState == session else { return }
            UIPasteboard.general.setItems([["public.utf8-plain-text": code]],
                                         options: [.localOnly: true, .expirationDate: now.addingTimeInterval(300)])
            copyMessage = "已复制，请在 5 分钟内粘贴。"
        } catch {
            copyMessage = (error as? WidgetScheduleCode.ImportError)?.errorDescription ?? "读取失败，请先刷新课表。"
        }
    }
}
