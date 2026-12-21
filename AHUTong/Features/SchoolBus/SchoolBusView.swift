import SwiftUI

struct BusLine: Codable, Identifiable, Sendable {
    let name: String
    let time: String
    let minutes: Int
    let stops: [String]
    let rule: String
    var id: String { [name, time, stops.joined(separator: "/"), rule].joined(separator: "|") }

    func serves(_ from: String, _ to: String) -> Bool {
        guard from != to, let index = stops.firstIndex(of: from) else { return false }
        return stops.dropFirst(index + 1).contains(to)
    }

    func status(at now: Date) -> String? {
        let calendar = ScheduleCalendar.campus
        if calendar.isDateInWeekend(now), rule.contains("周末") { return "周末停开" }
        return minutes < calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now) ? "已发车" : nil
    }

    static func parse(_ data: Data) throws -> [BusLine] {
        struct Stop: Decodable { var campusName: String? }
        struct Trip: Decodable {
            var departureCampus: String?
            var departureTime: String?
            var remark: String?
            var detils: [Stop]?
        }
        struct Feed: Decodable { var code: Int; var object: [Trip]? }
        let feed = try JSONDecoder().decode(Feed.self, from: data)
        guard feed.code == 10000, let trips = feed.object else { throw CampusWebError.server("校车时刻表暂不可用") }
        var lines = [BusLine]()
        var seen = Set<String>()
        for trip in trips {
            guard let start = trip.departureCampus?.trimmingCharacters(in: .whitespaces), !start.isEmpty,
                  let time = trip.departureTime?.trimmingCharacters(in: .whitespaces) else { continue }
            let parts = time.split(separator: ":")
            guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]),
                  (0...23).contains(h), (0...59).contains(m) else { continue }
            let remark = trip.remark?.trimmingCharacters(in: .whitespaces) ?? ""
            let name = remark.firstMatch(of: #/^(环线\s*\d+|线路\s*\d+)/#).map { String($0.1) } ?? ""
            let via = remark.firstMatch(of: #/途经([^（(]+)/#).map { match in
                match.1.split(whereSeparator: { "、，,".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            } ?? []
            let rule = remark.firstMatch(of: #/[（(]([^）)]*)[）)]/#).map { String($0.1) } ?? (via.isEmpty && name.isEmpty ? remark : "")
            for stop in trip.detils ?? [] {
                guard let end = stop.campusName?.trimmingCharacters(in: .whitespaces), !end.isEmpty else { continue }
                let line = BusLine(name: name, time: String(format: "%02d:%02d", h, m), minutes: h * 60 + m,
                                   stops: [start] + via.filter { !$0.isEmpty } + [end], rule: rule)
                if seen.insert(line.id).inserted { lines.append(line) }
            }
        }
        if !trips.isEmpty && lines.isEmpty { throw CampusWebError.invalidResponse }
        return lines
    }
}

struct SchoolBusView: View {
    let appModel: AppModel
    @State private var lines: [BusLine] = []
    @State private var loading = false
    @State private var error: String?
    @AppStorage("school-bus.origin") private var origin = ""
    @AppStorage("school-bus.destination") private var destination = ""
    private var stations: [String] { lines.flatMap(\.stops).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
    private var cache: JSONStore<[BusLine]> {
        JSONStore(store: UserScopedStore(store: appModel.scheduleStore, userID: "school-bus"), key: "lines.v1")
    }

    var body: some View {
        ComponentForm {
            if !lines.isEmpty {
                Section {
                    Picker("从", selection: $origin) {
                        ForEach(stations, id: \.self) { Text($0) }
                    }
                    Picker("到", selection: $destination) {
                        ForEach(stations.filter { $0 != origin }, id: \.self) { Text($0) }
                    }
                    Button("交换起终点", systemImage: "arrow.up.arrow.down") {
                        (origin, destination) = (destination, origin)
                    }.accessibilityIdentifier("bus.reverse")
                } footer: { Text("时间为始发站发车时间。节假日及寒暑假请以校方通知为准。") }
            }
            if let error {
                Section {
                    Text(lines.isEmpty ? error : "更新失败，正在显示上次的时刻表")
                    Button("重试") { Task { await load() } }
                }
            }
            if loading && lines.isEmpty { CenteredLoadingRow("查询班次...") }
            else if !lines.isEmpty {
                TimelineView(.everyMinute) { clock in
                    let matches = lines.filter { $0.serves(origin, destination) }.sorted { a, b in
                        (a.status(at: clock.date) == nil ? 0 : 1, a.minutes) < (b.status(at: clock.date) == nil ? 0 : 1, b.minutes)
                    }
                    if matches.isEmpty { Text("所选方向暂无班次") }
                    ForEach(matches) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(line.time).font(.title3.bold()).monospacedDigit()
                                Text(line.name).foregroundStyle(.secondary)
                                Spacer()
                                if let status = line.status(at: clock.date) { Text(status).font(.caption) }
                            }
                            Text(line.stops.joined(separator: " → ")).font(.subheadline)
                            if !line.rule.isEmpty { Text(line.rule).font(.caption).foregroundStyle(.secondary) }
                        }
                        .foregroundStyle(line.status(at: clock.date) == nil ? Color.primary : .secondary)
                    }
                }
            } else if error == nil { ContentUnavailableView("暂无校车班次", systemImage: "bus") }
        }
        .accessibilityIdentifier("bus.list")
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: origin) { old, new in
            if destination == new { destination = old }
        }
    }

    private func apply(_ new: [BusLine]) {
        lines = new
        if !stations.contains(origin) { origin = stations.first ?? "" }
        if !stations.contains(destination) || destination == origin {
            destination = new.first { $0.stops.first == origin }?.stops.last ?? stations.first { $0 != origin } ?? ""
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            if AppRuntime.isDemoSession || appModel.isGraduatePreview {
                apply([BusLine(name: "环线1", time: "08:30", minutes: 510, stops: ["磬苑校区", "龙河校区"], rule: "示例班次")])
                return
            }
            if lines.isEmpty, let saved = try? await cache.load() { apply(saved) }
            let client = CampusAuthenticatedClient(campusAPI: appModel.campusAPI)
            let url = URL(string: "https://adwmh.ahu.edu.cn/schoolbus/all")!
            let data = try await client.response(url: url, followsRedirects: false).data
            let value = try BusLine.parse(data)
            try Task.checkCancellation()
            apply(value)
            try? await cache.save(value)
        } catch is CancellationError {} catch { self.error = "暂时无法获取校车时刻表" }
    }
}
