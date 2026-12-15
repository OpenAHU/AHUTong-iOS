import SwiftUI

@MainActor
final class FreeClassroomViewModel: ObservableObject {
    @Published var selectedCampusID = 1
    @Published var buildings: [ClassroomBuilding] = []
    @Published var selectedBuildingIDs: Set<Int> = []
    @Published var selectedUnits: Set<Int> = []
    @Published var startDate = DemoDataState.referenceDate
    @Published var endDate = DemoDataState.referenceDate
    @Published private(set) var buildingsLoading = false
    @Published private(set) var rooms: LoadableState<[FreeClassroomRoom]> = .idle

    @Published private(set) var buildingError: AppErrorState?

    private let remote: any FreeClassroomRemote
    private let demo: Bool
    private var buildingRequest = UUID()
    private var roomRequest = UUID()
    private var searchTask: Task<[FreeClassroomRoom], Error>?

    convenience init(api: any CampusCoreAPI, demo: Bool) {
        self.init(remote: demo ? DemoFreeClassroomRemote() : CampusFreeClassroomRemote(campusAPI: api), demo: demo)
    }

    init(remote: any FreeClassroomRemote, demo: Bool = false) {
        self.remote = remote
        self.demo = demo
        if !demo {
            startDate = Date()
            endDate = startDate
        }
    }

    private func resetResults() {
        roomRequest = UUID()
        searchTask?.cancel()
        searchTask = nil
        rooms = .idle
    }

    func loadBuildings() async {
        let id = UUID()
        buildingRequest = id
        buildingsLoading = true
        buildingError = nil
        buildings = []
        selectedBuildingIDs = []
        resetResults()
        defer { if buildingRequest == id { buildingsLoading = false } }
        do {
            if demo && DemoDataState.current == .error { throw CampusWebError.server("获取教学楼失败，请重试") }
            let result = try await remote.buildings(campusID: selectedCampusID)
            guard buildingRequest == id, !Task.isCancelled else { return }
            buildings = result
        } catch {
            guard buildingRequest == id, !Task.isCancelled else { return }
            buildingError = AppErrorState(error: error, route: "freeclassroomview")
        }
    }

    func selectCampus(_ id: Int) async {
        guard selectedCampusID != id else { return }
        selectedCampusID = id
        await loadBuildings()
    }

    func toggleBuilding(_ id: Int) {
        resetResults()
        if selectedBuildingIDs.contains(id) { selectedBuildingIDs.remove(id) } else { selectedBuildingIDs.insert(id) }
    }

    func toggleUnit(_ unit: Int) {
        resetResults()
        if selectedUnits.contains(unit) { selectedUnits.remove(unit) } else { selectedUnits.insert(unit) }
    }

    func toggleUnits(_ range: ClosedRange<Int>) {
        resetResults()
        let values = Set(range)
        selectedUnits = values.isSubset(of: selectedUnits) ? selectedUnits.subtracting(values) : selectedUnits.union(values)
    }

    func setStartDate(_ value: Date, now: Date = Date()) {
        resetResults()
        let calendar = Calendar.current
        startDate = max(calendar.startOfDay(for: value), calendar.startOfDay(for: now))
        if endDate < startDate { endDate = startDate }
    }

    func setEndDate(_ value: Date) {
        resetResults()
        endDate = max(Calendar.current.startOfDay(for: value), startDate)
    }

    func useDayOffset(_ offset: Int, now: Date = Date()) {
        resetResults()
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
        startDate = day
        endDate = day
    }

    func search() async {
        guard !buildingsLoading, !buildings.isEmpty, !rooms.isLoading else { return }
        let id = UUID()
        roomRequest = id
        rooms = .loading
        if demo {
            switch DemoDataState.current {
            case .loading: return
            case .empty:
                rooms = .empty
                return
            case .error:
                rooms = .failed(AppErrorState(message: "Mock 场景：接口返回 500"))
                return
            case .normal: break
            }
        }
        let query = FreeClassroomQuery(
            campusID: selectedCampusID,
            buildingIDs: selectedBuildingIDs.isEmpty ? buildings.map(\.id).sorted() : selectedBuildingIDs.sorted(),
            units: selectedUnits.sorted(), startDate: startDate, endDate: endDate
        )
        let task = Task { [remote] in try await remote.rooms(query: query) }
        searchTask = task
        defer { if roomRequest == id { searchTask = nil } }
        do {
            let result = try await task.value
            guard roomRequest == id else { return }
            rooms = result.isEmpty ? .empty : .loaded(result)
        } catch {
            guard roomRequest == id else { return }
            rooms = .failed(AppErrorState(error: error, route: "freeclassroomview"))
        }
    }
}

struct FreeClassroomView: View {
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model: FreeClassroomViewModel
    @State private var collapsed = false

    init(appModel: AppModel) {
        _model = StateObject(
            wrappedValue: FreeClassroomViewModel(
                api: appModel.campusAPI,
                demo: AppRuntime.isDemoSession
            )
        )
    }

    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(spacing: 24) {
                    if !collapsed { filters.transition(.opacity.combined(with: .move(edge: .top))) }
                    searchControls
                    results
                }
                .padding(.bottom, 64)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("空闲教室")
        .toolbar(.visible, for: .navigationBar)
        .task { await model.loadBuildings() }
        .accessibilityIdentifier("free-classroom.screen")
    }

    private var filters: some View {
        VStack(spacing: 24) {
            filterCard("选择校区") {
                chipRow {
                    ForEach(ClassroomCampus.all) { campus in
                        chip(campus.name, selected: model.selectedCampusID == campus.id) {
                            Task { await model.selectCampus(campus.id) }
                        }
                    }
                }
            }
            filterCard("选择教学楼") {
                if model.buildingsLoading {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                } else if let error = model.buildingError {
                    VStack(alignment: .leading) {
                        Text(error.message).foregroundStyle(.secondary)
                            .accessibilityIdentifier("free-classroom.error")
                        Button("重新加载教学楼") { Task { await model.loadBuildings() } }
                            .accessibilityIdentifier("free-classroom.retry")
                    }
                } else if model.buildings.isEmpty {
                    Text("当前校区暂无教学楼").foregroundStyle(.secondary)
                } else {
                    chipRow {
                        ForEach(model.buildings) { building in
                            chip(building.nameZh, selected: model.selectedBuildingIDs.contains(building.id)) {
                                model.toggleBuilding(building.id)
                            }
                        }
                    }
                }
            }
            filterCard("选择节次") {
                HStack(spacing: 8) {
                    shortcut("上午", range: 1...5)
                    shortcut("下午", range: 6...10)
                    shortcut("晚上", range: 11...13)
                    Spacer()
                }
                chipRow {
                    ForEach(1...13, id: \.self) { unit in
                        chip("\(unit)节", selected: model.selectedUnits.contains(unit)) { model.toggleUnit(unit) }
                    }
                }
                Text("未选择节次时，默认按 1-13 节查询")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            filterCard("选择日期") {
                HStack(spacing: 8) {
                    chip("今天", selected: Calendar.current.isDateInToday(model.startDate) && Calendar.current.isDateInToday(model.endDate)) {
                        model.useDayOffset(0)
                    }
                    chip("明天", selected: Calendar.current.isDateInTomorrow(model.startDate) && Calendar.current.isDateInTomorrow(model.endDate)) {
                        model.useDayOffset(1)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    DatePicker(
                        "开始",
                        selection: Binding(get: { model.startDate }, set: { model.setStartDate($0) }),
                        in: Calendar.current.startOfDay(for: Date())...,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    DatePicker(
                        "结束",
                        selection: Binding(get: { model.endDate }, set: { model.setEndDate($0) }),
                        in: model.startDate...,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                }
            }
        }
    }

    private var searchControls: some View {
        HStack(spacing: 8) {
            Button {
                Task { await model.search() }
                withAnimation { collapsed = true }
            } label: {
                Text(model.rooms.isLoading ? "查询中…" : "开始查询空闲教室")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(model.buildingsLoading || model.rooms.isLoading || model.buildings.isEmpty)
            .accessibilityIdentifier("free-classroom.search")
            Button(collapsed ? "展开筛选条件" : "收起筛选条件", systemImage: collapsed ? "chevron.down" : "chevron.up") {
                withAnimation { collapsed.toggle() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(.horizontal, 16)
    }

    private var results: some View {
        AndroidCard(radius: 32) {
            VStack(spacing: 10) {
                HStack {
                    Text("查询结果").font(.headline)
                    Spacer()
                    Text("共 \(model.rooms.value?.count ?? 0) 间").foregroundStyle(.secondary)
                }
                switch model.rooms {
                case .idle:
                    Text("暂无数据，请先设置条件后查询").frame(maxWidth: .infinity, alignment: .leading)
                case .loading:
                    ProgressView().accessibilityIdentifier("free-classroom.loading")
                case .empty:
                    AndroidEmptyState(text: "暂无符合条件的空闲教室").accessibilityIdentifier("free-classroom.empty")
                case let .failed(error):
                    VStack(spacing: 8) {
                        Text("查询失败").font(.headline)
                        Text(error.message).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("free-classroom.error")
                case let .loaded(rooms):
                    ForEach(rooms) { room in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(room.nameZh).font(.headline)
                            Text("\(room.building.nameZh)  \(room.floor)层  \(room.remark ?? "")")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(AndroidParityPalette.background(colorScheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                }
            }
            .padding(20)
        }
        .padding(.horizontal, 16)
    }

    private func filterCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        AndroidCard(radius: 32) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline)
                content()
            }
            .padding(20)
        }
        .padding(.horizontal, 16)
    }

    private func chipRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) { content() }
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Toggle(text, isOn: Binding(get: { selected }, set: { _ in action() }))
            .toggleStyle(.button)
            .buttonBorderShape(.capsule)
            .font(.subheadline)
    }

    private func shortcut(_ text: String, range: ClosedRange<Int>) -> some View {
        chip(text, selected: Set(range).isSubset(of: model.selectedUnits)) { model.toggleUnits(range) }
    }

}
