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
        VStack(spacing: 0) { stateContent }
            .appBackground()
            .navigationTitle(locationTitle)
            .toolbar(.visible, for: .navigationBar)
            .searchable(text: $cityQuery, isPresented: $isSearchActive, prompt: "输入城市名，如 合肥")
            .onSubmit(of: .search, search)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("天气设置", systemImage: "gearshape") { showSettings = true }
                    Button("刷新天气", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .disabled(model.isRefreshing)
                }
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack { WeatherSettingsView() }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .task { await model.start(autoLocate: !AppRuntime.isDemoSession) }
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
            AndroidEmptyState(text: "暂无天气数据")
            Spacer()
        case let .failed(error):
            VStack(spacing: 16) {
                Text(error.message).foregroundStyle(AndroidParityPalette.error).multilineTextAlignment(.center)
                Button("重试") { Task { await model.refresh() } }.buttonStyle(.borderedProminent)
            }
            .padding(32)
            Spacer()
        }
    }

    private func search() {
        guard !cityQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isSearchActive = false
        Task { await model.search(city: cityQuery) }
    }
}
