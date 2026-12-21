import SwiftUI

struct LaundryView: View {
    let demo: Bool
    private let residences: [LaundryResidence]
    @AppStorage private var favorites: String
    @State private var residence: LaundryResidence?
    @State private var longhe: Bool
    @State private var kind = LaundryKind.washingMachine
    @State private var rooms: [LaundryRoom] = []
    @State private var selected: LaundryRoom?
    @State private var directory: LaundryDirectory?
    @State private var filter = ""
    @State private var idleOnly = false
    @State private var live: [LaundryMachine] = []
    @State private var error: String?
    @State private var updatedAt: Date?
    @State private var loading = false
    @State private var service = LongheLaundry()
    @State private var generation = UUID()
    @State private var detail: LaundryMachine?
    @ScaledMetric private var tileWidth: CGFloat = 66
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var idleTint: Color { colorScheme == .dark ? .green : Color(red: 0, green: 0.42, blue: 0.23) }

    init(userID: String, demo: Bool) {
        self.demo = demo
        let presets = ElectricityRoomPresetStore(userID: userID).load().compactMap(LaundryResidence.init)
        var seen = Set<LaundryResidence>()
        residences = presets.filter { seen.insert($0).inserted }
        _residence = State(initialValue: residences.first)
        _longhe = State(initialValue: residences.first?.longhe ?? false)
        _favorites = AppStorage(wrappedValue: "", AccountPreferenceKey.make("laundry.favorites", userID: userID),
                                store: AppRuntime.sessionDefaults)
    }

    private var starred: Set<String> { Set(favorites.split(separator: ",").map(String.init)) }
    private var home: LaundryResidence? { residence?.longhe == longhe ? residence : nil }
    private var matches: [LaundryRoom] { home?.candidates(in: rooms) ?? [] }
    private var currentFloor: Int? {
        guard let selected, matches.contains(selected) else { return nil }
        return home?.floor
    }
    private var selection: String { "\(longhe)-\(kind.rawValue)-\(kind == .shoeWasher ? "" : selected?.id ?? "")" }

    private var machines: [LaundryMachine] {
        guard let selected else { return [] }
        if !longhe { return directory?.machines(park: selected.orgName, kind: kind) ?? [] }
        if kind == .shoeWasher && !demo {
            return live.filter { (LaundryResidence.longheBuilding($0.name) ?? "未标楼栋") == selected.id }
        }
        return live
    }

    var body: some View {
        let all = machines
        let saved = starred
        let filtered = all.filter {
            (!longhe || !idleOnly || $0.idle) &&
            (filter.isEmpty || ($0.name + $0.detail).localizedStandardContains(filter))
        }.sorted { saved.contains($0.id) && !saved.contains($1.id) }
        ScrollViewReader { proxy in
            ComponentList {
                Section {
                    VStack(spacing: 10) {
                        Picker("校区", selection: $longhe) {
                            Text("磬苑").tag(false)
                            Text("龙河").tag(true)
                        }.pickerStyle(.segmented)
                        HStack {
                            buildingMenu
                            Spacer(minLength: 4)
                            if !residences.isEmpty { presetMenu }
                        }
                        Picker("类型", selection: $kind) {
                            ForEach(LaundryKind.allCases, id: \.self) { Text($0.title) }
                        }.pickerStyle(.segmented)
                        if !loading, error == nil {
                            floorSummary(all, proxy: proxy)
                        }
                    }
                    .padding(.vertical, 3)
                } footer: {
                    if !longhe {
                        Text("磬苑仅提供机位查询，暂无法确认空闲状态 · \(directory?.updatedAt ?? "")")
                    } else if demo {
                        Text("模拟设备")
                    } else if let updatedAt {
                        Text("更新于 \(updatedAt.formatted(date: .omitted, time: .standard)) · 下拉刷新")
                    }
                }
                Section {
                    if loading || (demo && DemoDataState.current == .loading) {
                        CenteredLoadingRow("查询中...")
                            .accessibilityIdentifier("laundry.loading")
                    }
                    else if let error {
                        Text(error)
                        Button("重试") { Task { await load() } }
                    } else if selected == nil {
                        if rooms.isEmpty { Text("暂无楼栋") }
                        else { Text("请选择所在楼栋").foregroundStyle(.secondary) }
                    } else if filtered.isEmpty {
                        Text("暂无匹配设备").foregroundStyle(.secondary)
                    } else {
                        ForEach(LaundryFloor.groups(filtered)) { floor in
                            floorRow(floor, saved: saved).id(floor.id)
                        }
                    }
                }
            }
            .accessibilityIdentifier("laundry.list")
            .searchable(text: $filter, prompt: "搜索编号或机位")
            .onChange(of: longhe) { clearSelection() }
            .onChange(of: kind) {
                if longhe { clearSelection() }
            }
            .task(id: selection) { await load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, longhe, !loading, let updatedAt, -updatedAt.timeIntervalSinceNow > 60 {
                    Task { await load() }
                }
            }
            .refreshable { await load() }
            .sheet(item: $detail) { machine in
                VStack(spacing: 14) {
                    Text(machine.name).font(.headline)
                    Text(machine.status).foregroundStyle(machine.idle ? idleTint : .secondary)
                    if !machine.detail.isEmpty { Text(machine.detail).font(.subheadline).foregroundStyle(.secondary) }
                    Button(saved.contains(machine.id) ? "取消常用" : "设为常用") {
                        var pins = saved
                        if !pins.insert(machine.id).inserted { pins.remove(machine.id) }
                        favorites = pins.sorted().joined(separator: ",")
                        detail = nil
                    }.buttonStyle(.bordered)
                }
                .padding()
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private var buildingMenu: some View {
        Menu {
            if !matches.isEmpty {
                Section("电费预设") {
                    ForEach(matches) { roomButton($0) }
                }
            }
            Section("全部楼栋") {
                ForEach(rooms) { roomButton($0) }
            }
        } label: {
            HStack(spacing: 5) {
                Label(selected?.orgName ?? "选择楼栋", systemImage: "building.2.fill").font(.headline)
                Image(systemName: "chevron.down").font(.caption)
            }
        }
        .accessibilityIdentifier("laundry.building")
        .disabled(rooms.isEmpty)
    }

    private func roomButton(_ room: LaundryRoom) -> some View {
        Button {
            selected = room
            filter = ""
        } label: {
            if room == selected { Label(room.orgName, systemImage: "checkmark") }
            else { Text(room.orgName) }
        }
    }

    private var presetMenu: some View {
        Menu {
            Section("电费预设") {
                ForEach(residences, id: \.self) { preset in
                    Button(preset.label) {
                        residence = preset
                        longhe = preset.longhe
                        let candidates = preset.candidates(in: rooms)
                        selected = candidates.count == 1 ? candidates.first : nil
                        filter = ""
                        idleOnly = false
                    }
                }
            }
        } label: {
            Label("我的宿舍", systemImage: "house.fill").font(.subheadline)
        }
        .accessibilityIdentifier("laundry.presets")
    }

    @ViewBuilder
    private func floorSummary(_ devices: [LaundryMachine], proxy: ScrollViewProxy) -> some View {
        HStack {
            if let level = currentFloor {
                let floor = LaundryFloor(number: level, machines: devices.filter { $0.floor == level })
                if floor.machines.isEmpty {
                    Text("\(level) 楼 · 暂无\(kind.title)楼层数据")
                } else {
                    Button {
                        filter = ""
                        idleOnly = false
                        Task { @MainActor in
                            await Task.yield()
                            proxy.scrollTo(level, anchor: .center)
                        }
                    } label: {
                        Label("\(level) 楼\(kind.title) · \(floor.availability)", systemImage: "location.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("laundry.my-floor")
                }
            } else if selected == nil, let home {
                Text("\(home.label) · 请确认楼栋")
            } else if !devices.isEmpty {
                Text("共 \(devices.count) 台")
            }
            Spacer()
            if longhe {
                Toggle("仅空闲", isOn: $idleOnly).toggleStyle(.button).controlSize(.small)
            }
        }.font(.subheadline)
    }

    private func floorRow(_ floor: LaundryFloor, saved: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(floor.title).font(.subheadline.bold())
                if let currentFloor, currentFloor == floor.number {
                    Text("我的楼层").foregroundStyle(Color.accentColor)
                }
                Spacer()
                Text(longhe ? floor.availability : "\(floor.machines.count) 台").foregroundStyle(.secondary)
            }.font(.caption)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 6)], spacing: 6) {
                ForEach(floor.machines) { machine in
                    Button { detail = machine } label: {
                        VStack(spacing: 3) {
                            Text(machine.slot).font(.subheadline.weight(.medium)).monospacedDigit()
                            Text(machine.caption)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(machine.idle ? idleTint : .secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background((machine.idle ? Color.green : Color.secondary).opacity(0.11), in: .rect(cornerRadius: 9))
                        .overlay(alignment: .topTrailing) {
                            if saved.contains(machine.id) {
                                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.orange).padding(3)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(floor.title) \(machine.name) \(machine.status)")
                }
            }
        }
        .padding(.vertical, 2)
        .listRowInsets(EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14))
    }

    private func clearSelection() {
        selected = nil
        rooms = []
        live = []
        filter = ""
        idleOnly = false
    }

    private func load() async {
        let request = UUID()
        generation = request
        loading = true
        error = nil
        updatedAt = nil
        defer { if generation == request { loading = false } }
        do {
            if !longhe {
                if directory == nil { directory = try LaundryDirectory.bundled() }
                rooms = directory?.parks.map { LaundryRoom(orgId: $0.parkName, orgName: $0.parkName) } ?? []
            } else if demo {
                rooms = [.init(orgId: "demo", orgName: "402 栋")]
                live = (1...12).map {
                    LaundryMachine(id: "demo-\($0)", name: "\($0) 号\(kind.title)", detail: "",
                                   status: $0.isMultiple(of: 3) ? "使用中" : "空闲", floor: ($0 - 1) / 4 + 1, slot: "\($0)号")
                }
            } else if kind == .shoeWasher {
                let all = try await service.machines(kind: kind, room: "0")
                guard request == generation, !Task.isCancelled else { return }
                live = all
                rooms = Set(all.map { LaundryResidence.longheBuilding($0.name) ?? "未标楼栋" })
                    .sorted().map { LaundryRoom(orgId: $0, orgName: $0) }
            } else {
                let list = try await service.rooms(for: kind)
                guard request == generation, !Task.isCancelled else { return }
                rooms = list
            }
            if selected.map({ !rooms.contains($0) }) ?? true {
                selected = home == nil ? rooms.first : (matches.count == 1 ? matches.first : nil)
                if selected != nil && kind != .shoeWasher { return }
            }
            if longhe, !demo, kind != .shoeWasher, let selected {
                let result = try await service.machines(kind: kind, room: selected.id)
                guard request == generation, !Task.isCancelled else { return }
                live = result
            }
            updatedAt = .now
        } catch {
            if request == generation && !Task.isCancelled { self.error = "暂时无法查询洗衣房，请稍后重试" }
        }
    }
}
