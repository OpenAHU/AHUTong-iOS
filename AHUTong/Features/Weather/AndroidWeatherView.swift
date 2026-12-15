import SwiftUI

struct WeatherView: View {
    @StateObject private var model: WeatherViewModel
    @State private var cityQuery = ""
    @State private var isSearchActive = false
    @State private var showSettings = false

    init(model: @autoclosure @escaping () -> WeatherViewModel = WeatherViewModel()) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        AndroidScreen { stateContent }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(locationTitle)
            .toolbar(.visible, for: .navigationBar)
            .searchable(text: $cityQuery, isPresented: $isSearchActive, prompt: "输入城市名，如 合肥")
            .onSubmit(of: .search, search)
            .toolbar {
                RefreshToolbar("刷新天气", disabled: model.isRefreshing, action: { await model.refresh() }) { refresh in
                    Button("天气设置", systemImage: "gearshape") { showSettings = true }
                    refresh
                }
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack { WeatherSettingsView() }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .task { await model.start(autoLocate: !AppRuntime.isDemoSession) }
            .retryOnReconnect { await model.recoverIfNeeded() }
    }

    private var locationTitle: String {
        model.state.value?.response.locationName ?? "天气"
    }

    @ViewBuilder
    private var stateContent: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .loaded(snapshot):
            WeatherReport(snapshot: snapshot, preferences: model.preferences, notice: model.notice)
                .refreshable { await model.refresh() }
        case .empty:
            unavailable("暂无天气数据", message: "该位置没有可用的预报，请稍后重试或更换城市。")
        case let .failed(error):
            unavailable(error.title, message: error.message)
        }
    }

    private func unavailable(_ title: String, message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "cloud.sun.fill")
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 46))
                .accessibilityHidden(true)
            Text(title).font(.title3.bold())
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { recoveryButtons }
                VStack(spacing: 12) { recoveryButtons }
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 390)
        .componentSurface(28, fill: Color(uiColor: .secondarySystemGroupedBackground))
        .padding(20)
    }

    @ViewBuilder private var recoveryButtons: some View {
        Button("搜索城市") { isSearchActive = true }
            .foregroundStyle(.primary)
            .componentButton()
            .accessibilityIdentifier("weather.search-city")
        Button("重试", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
            .componentButton(prominent: true)
            .accessibilityIdentifier("weather.retry")
    }

    private func search() {
        guard !cityQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isSearchActive = false
        Task { await model.search(city: cityQuery) }
    }
}
