import SwiftUI

@MainActor
final class FreeClassroomViewModel: ObservableObject {
    @Published private(set) var selectedCampusID = 1
    @Published private(set) var buildings: [ClassroomBuilding] = []
    @Published private(set) var selectedBuildingIDs: Set<Int> = []
    @Published private(set) var selectedUnits: Set<Int> = []
    @Published private(set) var startDate: Date
    @Published private(set) var endDate: Date
    @Published private(set) var buildingsLoading = false
    @Published private(set) var rooms: LoadableState<[FreeClassroomRoom]> = .idle

    @Published private(set) var buildingError: AppErrorState?

    private let remote: any FreeClassroomRemote
    private let demo: Bool
    private var catalog: [Int: (day: Date, buildings: [ClassroomBuilding])] = [:]
    private var buildingRequest = UUID()
    private var roomRequest = UUID()
    private var searchTask: Task<[FreeClassroomRoom], Error>?

    convenience init(api: any CampusCoreAPI, demo: Bool) {
        self.init(remote: demo ? DemoFreeClassroomRemote() : CampusFreeClassroomRemote(campusAPI: api), demo: demo)
    }

    init(remote: any FreeClassroomRemote, demo: Bool = false) {
        self.remote = remote
        self.demo = demo
        let today = ScheduleCalendar.campus.startOfDay(for: Date())
        startDate = today
        endDate = today
    }

    private func resetResults() {
        roomRequest = UUID()
        searchTask?.cancel()
        searchTask = nil
        rooms = .idle
    }

    func loadBuildings() async {
        let campus = selectedCampusID
        let today = ScheduleCalendar.campus.startOfDay(for: Date())
        let id = UUID()
        buildingRequest = id
        buildingsLoading = true
        buildingError = nil
        buildings = []
        selectedBuildingIDs = []
        resetResults()
        defer { if buildingRequest == id { buildingsLoading = false } }
        if let saved = catalog[campus], saved.day == today {
            buildings = saved.buildings
            return
        }
        do {
            if demo && DemoDataState.current == .error { throw CampusWebError.server("获取教学楼失败，请重试") }
            let result = try await remote.buildings(campusID: campus)
            guard buildingRequest == id, !Task.isCancelled else { return }
            buildings = result
            if !result.isEmpty { catalog[campus] = (today, result) }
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

    func selectAllBuildings() {
        guard !selectedBuildingIDs.isEmpty else { return }
        resetResults()
        selectedBuildingIDs.removeAll()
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
        let calendar = ScheduleCalendar.campus
        startDate = max(calendar.startOfDay(for: value), calendar.startOfDay(for: now))
        if endDate < startDate { endDate = startDate }
    }

    func setEndDate(_ value: Date) {
        resetResults()
        endDate = max(ScheduleCalendar.campus.startOfDay(for: value), startDate)
    }

    func useDayOffset(_ offset: Int, now: Date = Date()) {
        resetResults()
        let calendar = ScheduleCalendar.campus
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
        startDate = day
        endDate = day
    }

    func cancelSearch() {
        if rooms.isLoading { resetResults() }
    }

    func search() async {
        guard !buildingsLoading, !rooms.isLoading else { return }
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
            buildingIDs: selectedBuildingIDs.sorted(),
            units: selectedUnits.sorted(), startDate: startDate, endDate: endDate
        )
        let task = Task { [remote] in try await remote.rooms(query: query) }
        searchTask = task
        defer { if roomRequest == id { searchTask = nil } }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard roomRequest == id else { return }
            try Task.checkCancellation()
            if buildings.isEmpty && !result.isEmpty {
                buildings = ClassroomBuilding.catalog(from: result)
                catalog[query.campusID] = (ScheduleCalendar.campus.startOfDay(for: Date()), buildings)
                buildingError = nil
            }
            rooms = result.isEmpty ? .empty : .loaded(result)
        } catch is CancellationError {
            if roomRequest == id { rooms = .idle }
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
        .task { if model.buildings.isEmpty { await model.loadBuildings() } }
        .onDisappear { model.cancelSearch() }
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
                    ProgressView().frame(maxWidth: .infinity)
                } else if let error = model.buildingError {
                    VStack(alignment: .leading) {
                        Text(error.message).foregroundStyle(.secondary)
                            .accessibilityIdentifier("free-classroom.error")
                        Text("也可直接查询全校区").font(.caption).foregroundStyle(.secondary)
                        Button("重新加载教学楼") { Task { await model.loadBuildings() } }
                            .accessibilityIdentifier("free-classroom.retry")
                    }
                } else if model.buildings.isEmpty {
                    Text("暂无楼栋选项，可直接查询全校区").foregroundStyle(.secondary)
                } else {
                    chipRow {
                        chip("全部", selected: model.selectedBuildingIDs.isEmpty) { model.selectAllBuildings() }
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
                let calendar = ScheduleCalendar.campus
                HStack(spacing: 8) {
                    chip("今天", selected: calendar.isDateInToday(model.startDate) && calendar.isDateInToday(model.endDate)) {
                        model.useDayOffset(0)
                    }
                    chip("明天", selected: calendar.isDateInTomorrow(model.startDate) && calendar.isDateInTomorrow(model.endDate)) {
                        model.useDayOffset(1)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    DatePicker(
                        "开始",
                        selection: Binding(get: { model.startDate }, set: { model.setStartDate($0) }),
                        in: ScheduleCalendar.campus.startOfDay(for: Date())...,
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
                .environment(\.calendar, ScheduleCalendar.campus)
                .environment(\.timeZone, ScheduleCalendar.campus.timeZone)
            }
        }
    }

    private var searchControls: some View {
        HStack(spacing: 8) {
            Button {
                Task { await model.search() }
                withAnimation { collapsed = true }
            } label: {
                Text(model.rooms.isLoading ? "查询中..." : "开始查询空闲教室")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .componentButton(prominent: true)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(model.buildingsLoading || model.rooms.isLoading)
            .accessibilityIdentifier("free-classroom.search")
            Button(collapsed ? "展开筛选条件" : "收起筛选条件", systemImage: collapsed ? "chevron.down" : "chevron.up") {
                withAnimation { collapsed.toggle() }
            }
            .accessibilityIdentifier("free-classroom.filters")
            .labelStyle(.iconOnly)
            .componentButton()
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(.horizontal, 16)
    }

    private var results: some View {
        AndroidCard(radius: 32) {
            LazyVStack(spacing: 10) {
                HStack {
                    Text("查询结果").font(.headline)
                    Spacer()
                    if let count = model.rooms.value?.count {
                        Text("共 \(count) 间").foregroundStyle(.secondary)
                    }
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
                        Text("查询失败").font(.headline).accessibilityIdentifier("free-classroom.error")
                        Text(error.message).font(.caption).foregroundStyle(.secondary)
                        Button("重试") { Task { await model.search() } }
                            .accessibilityIdentifier("free-classroom.retry-search")
                    }
                case let .loaded(rooms):
                    ForEach(rooms, id: \.key) { room in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(room.nameZh).font(.headline)
                                Spacer()
                                if room.seats > 0 {
                                    Text("\(room.seats) 座").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Text([room.building.nameZh, "\(room.floor) 层", room.remark].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .componentSurface(20, fill: AndroidParityPalette.background(colorScheme))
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
