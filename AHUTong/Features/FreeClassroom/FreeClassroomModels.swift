import Foundation

struct ClassroomCampus: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String

    static let all = [
        ClassroomCampus(id: 1, name: "磬苑校区"),
        ClassroomCampus(id: 2, name: "龙河校区")
    ]
}

struct ClassroomBuilding: Codable, Identifiable, Equatable, Sendable {
    let code: String
    let enabled: Bool
    let id: Int
    let nameZh: String

    static func catalog(from rooms: [FreeClassroomRoom]) -> [ClassroomBuilding] {
        var seen = Set<Int>()
        return rooms.compactMap { room in
            let building = room.building
            guard seen.insert(building.id).inserted else { return nil }
            return ClassroomBuilding(code: building.code ?? "", enabled: true, id: building.id, nameZh: building.nameZh)
        }.sorted { $0.nameZh < $1.nameZh }
    }
}

struct FreeClassroomRoom: Codable, Equatable, Sendable {
    struct Building: Codable, Equatable, Sendable {
        let id: Int
        let nameZh: String
        let code: String?
    }

    let building: Building
    let code: String
    let floor: Int
    let id: Int
    let nameZh: String
    let remark: String?
    let seats: Int
    let virtual: Bool?

    var key: String { "\(building.id)-\(id)" }

    // Online and miscellaneous venues are grouped with mostly virtual rooms by the registrar.
    static func physicalRooms(in list: [Self]) -> [Self] {
        Dictionary(grouping: list, by: \.building.id).values.flatMap { group -> [Self] in
            let physical = group.filter { $0.virtual != true }
            return physical.count * 2 >= group.count ? physical : []
        }
    }
}

struct FreeClassroomQuery: Equatable, Sendable {
    let campusID: Int
    let buildingIDs: [Int]
    let units: [Int]
    let startDate: Date
    let endDate: Date
}

protocol FreeClassroomRemote: Sendable {
    func buildings(campusID: Int) async throws -> [ClassroomBuilding]
    func rooms(query: FreeClassroomQuery) async throws -> [FreeClassroomRoom]
}

private struct FreeRoomEnvelope: Decodable {
    let roomList: [FreeClassroomRoom]
}

private struct FreeRoomRequest: Encodable {
    struct Segment: Encodable {
        let endDateTime: String
        let endTime = ""
        let startDateTime: String
        let startTime = ""
        let units: [String]
        let weekdays: [String] = []
    }

    let buildingId: String
    let campusId: String
    let dateTimeSegmentCmd: Segment
    let hasDataPermission = false
    let roomId = ""
    let seatsForLessonGte = ""

    init(query: FreeClassroomQuery, building: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = ScheduleCalendar.campus
        formatter.timeZone = ScheduleCalendar.campus.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let units = Set(query.units.filter { (1...13).contains($0) }).sorted()
        buildingId = building
        campusId = String(query.campusID)
        dateTimeSegmentCmd = Segment(
            endDateTime: formatter.string(from: query.endDate),
            startDateTime: formatter.string(from: query.startDate),
            units: (units.isEmpty ? Array(1...13) : units).map(String.init)
        )
    }
}

struct CampusFreeClassroomRemote: FreeClassroomRemote {
    private let client: CampusAuthenticatedClient
    private let now: @Sendable () -> Date
    private static let endpoint = URL(string: "https://jw.ahu.edu.cn/student/ws/room-borrow/free-list")!

    init(campusAPI: any CampusCoreAPI) {
        self.init(client: CampusAuthenticatedClient(campusAPI: campusAPI))
    }

    init(client: CampusAuthenticatedClient, now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    // The school no longer supplies a building list. Use Sunday only if today's full-day search has no usable buildings.
    func buildings(campusID: Int) async throws -> [ClassroomBuilding] {
        let calendar = ScheduleCalendar.campus
        let today = calendar.startOfDay(for: now())
        let sunday = calendar.date(byAdding: .day, value: (8 - calendar.component(.weekday, from: today)) % 7, to: today)
        var dates = [today]
        if let sunday, sunday != today { dates.append(sunday) }
        for day in dates {
            let query = FreeClassroomQuery(campusID: campusID, buildingIDs: [], units: [], startDate: day, endDate: day)
            let catalog = ClassroomBuilding.catalog(from: try await fetch(query, building: ""))
            if !catalog.isEmpty { return catalog }
        }
        return []
    }

    func rooms(query: FreeClassroomQuery) async throws -> [FreeClassroomRoom] {
        let buildings = Set(query.buildingIDs).sorted().map(String.init)
        var seen = Set<String>()
        var result: [FreeClassroomRoom] = []
        // An empty buildingId asks the server for the entire campus in one request.
        for building in buildings.isEmpty ? [""] : buildings {
            let list = try await fetch(query, building: building)
            result += list.filter { room in
                (building.isEmpty || String(room.building.id) == building) && seen.insert(room.key).inserted
            }
        }
        return result.sorted { ($0.building.nameZh, $0.floor, $0.nameZh) < ($1.building.nameZh, $1.floor, $1.nameZh) }
    }

    private func fetch(_ query: FreeClassroomQuery, building: String) async throws -> [FreeClassroomRoom] {
        try Task.checkCancellation()
        let response = try await client.response(
            url: Self.endpoint, method: "POST",
            body: try JSONEncoder().encode(FreeRoomRequest(query: query, building: building)),
            contentType: "application/json", followsRedirects: false, retryPolicy: .safeRead
        )
        try Task.checkCancellation()
        guard response.statusCode == 200, let envelope = try? JSONDecoder().decode(FreeRoomEnvelope.self, from: response.data)
        else { throw CampusWebError.invalidResponse }
        return FreeClassroomRoom.physicalRooms(in: envelope.roomList)
    }
}

struct DemoFreeClassroomRemote: FreeClassroomRemote {
    func buildings(campusID: Int) -> [ClassroomBuilding] {
        if let custom = DebugRuntimeSettings.decode("free-classroom", as: DebugFreeClassroomPayload.self)?.buildings {
            return custom.filter { $0.enabled }
        }
        return campusID == 2
            ? [ClassroomBuilding(code: "LH-JX", enabled: true, id: 201, nameZh: "龙河教学主楼")]
            : [
                ClassroomBuilding(code: "BXN", enabled: true, id: 101, nameZh: "博学南楼"),
                ClassroomBuilding(code: "SYZX", enabled: true, id: 104, nameZh: "实验中心"),
                ClassroomBuilding(code: "WDG", enabled: true, id: 103, nameZh: "文典阁"),
                ClassroomBuilding(code: "DXB", enabled: true, id: 102, nameZh: "笃行北楼")
            ]
    }

    func rooms(query: FreeClassroomQuery) -> [FreeClassroomRoom] {
        if let custom = DebugRuntimeSettings.decode("free-classroom", as: DebugFreeClassroomPayload.self)?.rooms {
            return FreeClassroomRoom.physicalRooms(in: custom).filter { query.buildingIDs.isEmpty || query.buildingIDs.contains($0.building.id) }
        }
        let buildings = buildings(campusID: query.campusID)
        let rooms: [(Int, Int, Int)] = [(201, 2, 72), (305, 3, 48), (512, 5, 96)]
        let candidates = buildings.flatMap { building in
            rooms.map { room in
                FreeClassroomRoom(
                    building: .init(id: building.id, nameZh: building.nameZh, code: building.code),
                    code: "\(building.code)-\(room.0)",
                    floor: room.1,
                    id: building.id * 1000 + room.0,
                    nameZh: "\(room.0) 教室",
                    remark: nil,
                    seats: room.2,
                    virtual: false
                )
            }
        }
        return query.buildingIDs.isEmpty ? candidates : candidates.filter { query.buildingIDs.contains($0.building.id) }
    }
}

private struct DebugFreeClassroomPayload: Codable {
    let buildings: [ClassroomBuilding]?
    let rooms: [FreeClassroomRoom]?
}
