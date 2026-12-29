import SwiftUI
import UIKit

struct LaundryView: View {
    private static let qyBatchSize = 16
    private static let qyAutoRefreshSeconds: TimeInterval = 45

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
    @State private var qyOccupancies: [String: LaundryOccupancy] = [:]
    @State private var qyToken: String?
    @State private var qyTokenMessage: String?
    @State private var qyQuerying = false
    @State private var qyDone = 0
    @State private var qyTotal = 0
    @State private var showsTokenSheet = false
    @State private var qyTask: Task<Void, Never>?
    @State private var qyGeneration = UUID()
    @State private var error: String?
    @State private var updatedAt: Date?
    @State private var loading = false
    @State private var service = LongheLaundry()
    @State private var qyClient = QingyuanLaundryClient()
    @State private var generation = UUID()
    @State private var detail: LaundryMachine?
    @ScaledMetric private var tileWidth: CGFloat = 66
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var idleTint: Color { colorScheme == .dark ? .green : Color(red: 0, green: 0.42, blue: 0.23) }
    private var qyHasLiveData: Bool { !longhe && !qyOccupancies.isEmpty }
    private var supportsIdleFilter: Bool { longhe || qyHasLiveData }
    private var firstQYDeviceId: String {
        guard let selected, let first = directory?.devices(park: selected.orgName, kind: kind).first else {
            return directory?.parks.first?.devices.first?.deviceId ?? ""
        }
        return first.deviceId
    }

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

    private func machines(at now: Date) -> [LaundryMachine] {
        guard let selected else { return [] }
        if !longhe {
            return directory?.machines(park: selected.orgName, kind: kind, occupancies: qyOccupancies, now: now) ?? []
        }
        if kind == .shoeWasher && !demo {
            return live.filter { (LaundryResidence.longheBuilding($0.name) ?? "未标楼栋") == selected.id }
        }
        return live
    }

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let all = machines(at: timeline.date)
            let saved = starred
            let filtered = all.filter {
                (!supportsIdleFilter || !idleOnly || $0.idle) &&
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
                            if !longhe && !demo {
                                qyTokenBanner(now: timeline.date)
                            }
                            if !loading, error == nil {
                                floorSummary(all, proxy: proxy)
                            }
                        }
                        .padding(.vertical, 3)
                    } footer: {
                        sectionFooter(all: all)
                    }
                    Section {
                        if loading || (demo && DemoDataState.current == .loading) {
                            CenteredLoadingRow("查询中...")
                                .accessibilityIdentifier("laundry.loading")
                        } else if let error {
                            Text(error)
                            Button("重试") { Task { await load() } }
                        } else if selected == nil {
                            if rooms.isEmpty { Text("暂无楼栋") }
                            else { Text("请选择所在楼栋").foregroundStyle(.secondary) }
                        } else if filtered.isEmpty {
                            Text("暂无匹配设备").foregroundStyle(.secondary)
                        } else {
                            ForEach(LaundryFloor.groups(filtered)) { floor in
                                floorRow(floor, saved: saved, now: timeline.date).id(floor.id)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("laundry.list")
                .searchable(text: $filter, prompt: "搜索编号或机位")
                .onChange(of: longhe) { clearSelection() }
                .onChange(of: kind) {
                    qyTask?.cancel()
                    qyOccupancies = [:]
                    if longhe { clearSelection() }
                }
                .task(id: selection) { await load() }
                .task(id: qyAutoRefreshKey) { await runQYAutoRefresh() }
                .onDisappear { qyTask?.cancel() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, !loading {
                        if longhe, let updatedAt, -updatedAt.timeIntervalSinceNow > 60 {
                            Task { await load() }
                        } else if !longhe, !demo, let qyToken, LaundryToken.isExpired(qyToken) {
                            self.qyToken = nil
                            qyOccupancies = [:]
                            qyTokenMessage = "乐摇摇凭据已过期，请重新从微信导入"
                        }
                    }
                }
                .refreshable { await load(forceTableCheck: true) }
                .sheet(isPresented: $showsTokenSheet) {
                    LaundryTokenImportSheet(
                        existingToken: qyToken,
                        firstDeviceId: firstQYDeviceId,
                        client: qyClient,
                        onImported: { token in
                            qyToken = token
                            qyTokenMessage = nil
                            showsTokenSheet = false
                            startQYOccupancyQuery(token: token)
                        },
                        onCleared: {
                            qyTask?.cancel()
                            qyToken = nil
                            qyOccupancies = [:]
                            updatedAt = nil
                            idleOnly = false
                            qyTokenMessage = nil
                            showsTokenSheet = false
                        }
                    )
                }
                .sheet(item: $detail) { machine in
                    VStack(spacing: 14) {
                        Text(machine.name).font(.headline)
                        Text(machine.occupancy?.caption(now: timeline.date) ?? machine.status)
                            .foregroundStyle(machine.idle ? idleTint : .secondary)
                        let detailText = machine.occupancy.map { occ -> String in
                            let text = occ.detail(now: timeline.date)
                            return text.isEmpty ? machine.detail : "\(text) · 编号 \(machine.deviceId)"
                        } ?? machine.detail
                        if !detailText.isEmpty {
                            Text(detailText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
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
    }

    private var qyAutoRefreshKey: String {
        guard !longhe, !demo, qyToken != nil, scenePhase == .active else { return "" }
        return "\(selection)-\(qyToken != nil)"
    }

    @ViewBuilder
    private func qyTokenBanner(now: Date) -> some View {
        Button {
            showsTokenSheet = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: qyTokenValid(now: now) ? "checkmark.shield.fill" : "key.fill")
                    .foregroundStyle(qyTokenValid(now: now) ? idleTint : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    if let token = qyToken, !LaundryToken.isExpired(token, now: now) {
                        Text("凭据有效 · \(LaundryToken.remainingDescription(for: token, now: now) ?? "")")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        if qyQuerying {
                            Text("正在查询实时状态（\(qyDone)/\(qyTotal)）…")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(qyTokenMessage ?? "导入乐摇摇凭据查看实时空闲")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                }
                Spacer()
                Text(qyTokenValid(now: now) ? "管理" : "导入")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("laundry.qy-token")
    }

    private func qyTokenValid(now: Date) -> Bool {
        guard let qyToken else { return false }
        return !LaundryToken.isExpired(qyToken, now: now)
    }

    @ViewBuilder
    private func sectionFooter(all: [LaundryMachine]) -> some View {
        if !longhe {
            if demo {
                Text("模拟机位 · \(directory?.updatedAt ?? "")")
            } else if qyHasLiveData {
                let idleCount = all.filter(\.idle).count
                let busyCount = all.filter { $0.status == "使用中" }.count
                let timeText = updatedAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
                Text("空闲 \(idleCount) · 使用中 \(busyCount)\(timeText.isEmpty ? "" : " · \(timeText) 更新") · 台账 v\(directory?.effectiveVersion ?? 0)")
            } else {
                Text("导入微信乐摇摇凭据后可查看实时空闲与剩余时间 · \(directory?.updatedAt ?? "")")
            }
        } else if demo {
            Text("模拟设备")
        } else if let updatedAt {
            Text("更新于 \(updatedAt.formatted(date: .omitted, time: .standard)) · 下拉刷新")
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
            if supportsIdleFilter {
                Toggle("仅空闲", isOn: $idleOnly).toggleStyle(.button).controlSize(.small)
            }
        }.font(.subheadline)
    }

    private func floorRow(_ floor: LaundryFloor, saved: Set<String>, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(floor.title).font(.subheadline.bold())
                if let currentFloor, currentFloor == floor.number {
                    Text("我的楼层").foregroundStyle(Color.accentColor)
                }
                Spacer()
                Text(supportsIdleFilter ? floor.availability : "\(floor.machines.count) 台").foregroundStyle(.secondary)
            }.font(.caption)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 6)], spacing: 6) {
                ForEach(floor.machines) { machine in
                    let caption = machine.occupancy?.caption(now: now) ?? machine.caption
                    let tint: Color = if machine.idle {
                        idleTint
                    } else if machine.status == "使用中" {
                        .orange
                    } else {
                        .secondary
                    }
                    let bgTint: Color = if machine.idle {
                        .green
                    } else if machine.status == "使用中" {
                        .orange
                    } else {
                        .secondary
                    }
                    Button { detail = machine } label: {
                        VStack(spacing: 3) {
                            Text(machine.slot).font(.subheadline.weight(.medium)).monospacedDigit()
                            Text(caption)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(tint)
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(bgTint.opacity(0.11), in: .rect(cornerRadius: 9))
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
        qyTask?.cancel()
        selected = nil
        rooms = []
        live = []
        qyOccupancies = [:]
        qyQuerying = false
        qyDone = 0
        qyTotal = 0
        filter = ""
        idleOnly = false
    }

    private func load(forceTableCheck: Bool = false) async {
        qyTask?.cancel()
        let request = UUID()
        generation = request
        loading = true
        error = nil
        updatedAt = nil
        defer { if generation == request { loading = false } }
        do {
            if !longhe {
                if demo {
                    if directory == nil { directory = try LaundryDirectory.bundled() }
                } else {
                    directory = try await LaundryTableStore.shared.loadLocal()
                    if let stored = await LaundryTokenStore.shared.load() {
                        if LaundryToken.isExpired(stored) {
                            await LaundryTokenStore.shared.clear()
                            qyToken = nil
                            qyTokenMessage = "乐摇摇凭据已过期，请重新从微信导入"
                        } else {
                            qyToken = stored
                            qyTokenMessage = nil
                        }
                    } else {
                        qyToken = nil
                    }
                }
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
                let previous = selected
                selected = home == nil ? rooms.first : (matches.count == 1 ? matches.first : nil)
                if selected != previous && selected != nil && kind != .shoeWasher { return }
            }
            if !longhe && !demo {
                // Background incremental table update (version monotonic, ETag/304).
                Task {
                    if let upgraded = await LaundryTableStore.shared.refreshIfNeeded(force: forceTableCheck) {
                        await MainActor.run {
                            directory = upgraded
                            rooms = upgraded.parks.map { LaundryRoom(orgId: $0.parkName, orgName: $0.parkName) }
                        }
                    }
                }
                if let qyToken, !LaundryToken.isExpired(qyToken), selected != nil {
                    startQYOccupancyQuery(token: qyToken)
                }
                return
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

    private func startQYOccupancyQuery(token: String) {
        qyTask?.cancel()
        guard !longhe, !demo, let selected, let directory else { return }
        let deviceIds = directory.devices(park: selected.orgName, kind: kind).map(\.deviceId)
        guard !deviceIds.isEmpty else {
            qyOccupancies = [:]
            return
        }
        let runID = UUID()
        qyGeneration = runID
        qyQuerying = true
        qyDone = 0
        qyTotal = deviceIds.count
        var fresh: [String: LaundryOccupancy] = [:]
        qyTask = Task {
            defer {
                if qyGeneration == runID { qyQuerying = false }
            }
            var start = 0
            while start < deviceIds.count {
                guard !Task.isCancelled, qyGeneration == runID else { return }
                let end = min(deviceIds.count, start + Self.qyBatchSize)
                let slice = Array(deviceIds[start..<end])
                do {
                    let batch = try await qyClient.fetchBatch(deviceIds: slice, token: token, maxConcurrency: 12)
                    guard !Task.isCancelled, qyGeneration == runID else { return }
                    for (id, occ) in batch { fresh[id] = occ }
                    qyOccupancies = fresh
                    qyDone = end
                } catch LaundryAuthError.unauthorized {
                    guard qyGeneration == runID else { return }
                    await LaundryTokenStore.shared.clear()
                    qyToken = nil
                    qyOccupancies = [:]
                    idleOnly = false
                    qyTokenMessage = "乐摇摇凭据已失效，请重新从微信导入"
                    return
                } catch is CancellationError {
                    return
                } catch {
                    return
                }
                start = end
            }
            if qyGeneration == runID { updatedAt = .now }
        }
    }

    private func runQYAutoRefresh() async {
        guard !longhe, !demo, scenePhase == .active else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(Self.qyAutoRefreshSeconds)) }
            catch { return }
            guard !Task.isCancelled, !longhe, !demo, scenePhase == .active, !qyQuerying,
                  let qyToken, !LaundryToken.isExpired(qyToken), selected != nil else { continue }
            startQYOccupancyQuery(token: qyToken)
        }
    }
}

private struct LaundryTokenImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existingToken: String?
    let firstDeviceId: String
    let client: QingyuanLaundryClient
    let onImported: (String) -> Void
    let onCleared: () -> Void

    @State private var input = ""
    @State private var status: String?
    @State private var isError = false
    @State private var validating = false
    @State private var copiedHint = false

    private var relayURL: URL {
        LaundryToken.wechatRelayURL(deviceId: firstDeviceId.isEmpty ? "22660420" : firstDeviceId)
    }

    var body: some View {
        NavigationStack {
            ComponentForm {
                Section("获取乐摇摇凭据（有效期约 2 小时）") {
                    Text("1. 复制或分享下方设备链接，在微信中打开。")
                    HStack {
                        Button("复制链接") {
                            UIPasteboard.general.string = relayURL.absoluteString
                            copiedHint = true
                        }
                        Spacer()
                        ShareLink("分享到微信", item: relayURL)
                    }
                    if copiedHint {
                        Text("已复制设备链接，请在微信内打开。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("2. 在微信打开的页面点右上角 ··· → 复制链接。")
                    Text("3. 回到安大通，点击下方「粘贴」并验证导入。")
                }

                Section {
                    TextField("粘贴微信链接或 JWT 凭据", text: $input, axis: .vertical)
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("laundry.token-input")

                    HStack {
                        PasteButton(payloadType: String.self) { values in
                            if let pasted = values.first {
                                input = pasted
                                status = nil
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        Spacer()
                        Button {
                            Task { await validateAndImport() }
                        } label: {
                            if validating { ProgressView().controlSize(.small) }
                            else { Text("验证并导入") }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(validating || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("laundry.token-submit")
                    }

                    if let status {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(isError ? .red : .secondary)
                    }
                } header: {
                    Text("导入凭据")
                } footer: {
                    Text("凭据仅保存在本机钥匙串中，仅用于向乐摇摇查询设备空闲状态，不会上传至安大通服务器。")
                }

                if existingToken != nil {
                    Section {
                        Button("清除当前凭据", role: .destructive) {
                            Task {
                                await LaundryTokenStore.shared.clear()
                                onCleared()
                            }
                        }
                        .accessibilityIdentifier("laundry.token-clear")
                    }
                }
            }
            .navigationTitle("乐摇摇凭据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func validateAndImport() async {
        status = nil
        isError = false
        guard let token = LaundryToken.extract(from: input) else {
            status = "未能识别有效凭据，请粘贴微信复制的完整链接或 JWT。"
            isError = true
            return
        }
        if LaundryToken.isExpired(token) {
            status = "该凭据已过期或即将过期，请在微信重新打开页面复制最新链接。"
            isError = true
            return
        }
        validating = true
        defer { validating = false }
        do {
            let probeId = firstDeviceId.isEmpty ? "22660420" : firstDeviceId
            let reachable = try await client.probe(token: token, deviceId: probeId)
            if !reachable {
                status = "暂时无法连接乐摇摇校验接口，请稍后重试。"
                isError = true
                return
            }
            try await LaundryTokenStore.shared.save(token)
            onImported(token)
        } catch LaundryAuthError.unauthorized {
            status = "乐摇摇已拒绝该凭据（401），请重新从微信复制最新链接。"
            isError = true
        } catch {
            status = "凭据保存或校验失败，请重试。"
            isError = true
        }
    }
}
