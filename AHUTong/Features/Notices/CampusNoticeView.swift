import SwiftUI

struct CampusNoticeView: View {
    let demo: Bool
    @ObservedObject private var push = CampusPush.shared
    @State private var channel: NoticeChannel

    init(demo: Bool, initial: NoticeChannel = .campus) {
        self.demo = demo
        _channel = State(initialValue: initial)
    }

    @State private var notices: [CampusNotice] = []
    @State private var loading = false
    @State private var failure: String?
    @State private var fetchID = UUID()
    @State private var refresh = ToolbarRefresh()

    var body: some View {
        ComponentList {
            Picker("来源", selection: $channel) {
                ForEach(NoticeChannel.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if push.configured && !demo {
                NavigationLink("推送通知") { PushPreferencesView() }
            }
            Section {
                if loading, notices.isEmpty {
                    CenteredLoadingRow("正在获取通知...")
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary).font(.subheadline)
                    Button("重试") { refresh.start(disabled: loading, action: load) }
                        .disabled(loading || refresh.isRunning)
                }
                ForEach(notices) { notice in
                    Link(destination: notice.url) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(notice.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                            Text(notice.date).foregroundStyle(.secondary).font(.caption).monospacedDigit()
                        }.padding(.vertical, 3)
                    }
                }
                Link(destination: channel.page) {
                    Label("打开\(channel.title)公告页", systemImage: "safari")
                }
            } footer: {
                if demo { Text("模拟通知") }
            }
        }
        .accessibilityIdentifier("campus-notices.list")
        .toolbar {
            RefreshToolbar("刷新公告", disabled: loading, refresh: refresh, action: load)
        }
        .onChange(of: channel) { notices = []; failure = nil }
        .task(id: channel) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let current = channel
        let request = UUID()
        fetchID = request
        failure = nil
        loading = true
        defer { if request == fetchID { loading = false } }
        if demo {
            notices = [.init(title: "\(current.title)公告示例", date: "2026-10-26", url: current.page)]
            return
        }
        let key = "campus-notices.v1.\(current.rawValue)"
        let store = AppRuntime.sessionDefaults
        if notices.isEmpty, let data = store.data(forKey: key),
           let cached = try? JSONDecoder().decode([CampusNotice].self, from: data) {
            notices = cached.filter { current.article($0.url.absoluteString) != nil }
        }
        do {
            let list = try await CampusNoticeSource().fetch(current)
            guard channel == current, request == fetchID, !Task.isCancelled else { return }
            notices = list
            store.set(try JSONEncoder().encode(list), forKey: key)
        } catch {
            guard channel == current, request == fetchID, !Task.isCancelled else { return }
            failure = "暂时无法更新，请稍后重试"
            if !notices.isEmpty { failure?.append("。下方是上次获取的通知。") }
        }
    }
}
