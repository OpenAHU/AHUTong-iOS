import Compression
import CryptoKit
import Foundation

/// A user-pasted semester snapshot. The widget never needs the account, teacher,
/// original course ID, or credentials. The checksum catches incomplete pastes.
enum WidgetScheduleCode {
    enum ImportError: LocalizedError {
        case unavailable, tooLarge, invalid

        var errorDescription: String? {
            switch self {
            case .unavailable: "请先打开课表，确认本学期的课程和教学周。"
            case .tooLarge: "这份课表太大，无法手动导入。"
            case .invalid: "课表码无效，请重新复制。"
            }
        }
    }

    private struct Timetable: Codable {
        let start: Int
        let slots: [Slot]
    }

    private struct Slot: Codable {
        let day, first, last, weeks: Int
        let name, room: String

        var isValid: Bool {
            (1...7).contains(day) && (1...13).contains(first) && last >= first && last <= 13
                && (1..<(1 << 20)).contains(weeks) && !name.isEmpty
        }
    }

    private static let prefix = "AHU1."
    private static let maxBytes = 65_536
    private static let maxCharacters = 8_192

    static func encode(courses: [Course], semesterStart: Date, now: Date = Date()) throws -> String {
        let week = ScheduleCalendar.weekOffset(from: semesterStart, to: now) + 1
        guard (1...20).contains(week), !courses.isEmpty else { throw ImportError.unavailable }
        let slots = try courses.map { course in
            let weeks = course.activeWeeks.filter { (1...20).contains($0) }.reduce(0) {
                $0 | (1 << ($1 - 1))
            }
            let slot = Slot(day: course.weekday, first: course.startPeriod, last: course.endPeriod,
                            weeks: weeks, name: course.name, room: course.location)
            guard slot.isValid else { throw ImportError.unavailable }
            return slot
        }
        let start = ScheduleCalendar.monday(containing: semesterStart)
        let timetable = Timetable(start: Int(start.timeIntervalSince1970), slots: slots)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(timetable)
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        var buffer = [UInt8](repeating: 0, count: maxCharacters)
        let length = data.withUnsafeBytes { source in
            compression_encode_buffer(&buffer, maxCharacters, source.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                      source.count, nil, COMPRESSION_ZLIB)
        }
        guard length > 0 else { throw ImportError.tooLarge }
        let packed = Data(buffer.prefix(length))
        let code = prefix + (Data(SHA256.hash(data: packed).prefix(4)) + packed).base64EncodedString()
        guard code.utf8.count <= maxCharacters else { throw ImportError.tooLarge }
        return code
    }

    static func decode(_ code: String) throws -> ScheduleWidgetSnapshot {
        guard code.utf8.count <= maxCharacters, code.hasPrefix(prefix),
              let bytes = Data(base64Encoded: String(code.dropFirst(prefix.count))), bytes.count > 4 else {
            throw ImportError.invalid
        }
        let packed = bytes.dropFirst(4)
        guard bytes.prefix(4).elementsEqual(SHA256.hash(data: packed).prefix(4)) else { throw ImportError.invalid }
        var buffer = [UInt8](repeating: 0, count: maxBytes + 1)
        let length = packed.withUnsafeBytes { source in
            compression_decode_buffer(&buffer, maxBytes + 1, source.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                      source.count, nil, COMPRESSION_ZLIB)
        }
        guard (1...maxBytes).contains(length),
              let decoded = try? JSONDecoder().decode(Timetable.self, from: Data(buffer.prefix(length))),
              (0...4_102_444_800).contains(decoded.start),
              !decoded.slots.isEmpty, decoded.slots.allSatisfy(\.isValid) else { throw ImportError.invalid }
        let courses = decoded.slots.enumerated().map { index, slot in
            Course(weekday: slot.day, startWeek: 1, endWeek: 20, location: slot.room,
                   name: slot.name, teacher: "", duration: slot.last - slot.first + 1, startPeriod: slot.first,
                   courseID: String(index), weekIndexes: (1...20).filter { slot.weeks & (1 << ($0 - 1)) != 0 })
        }
        return .make(courses: courses, currentWeek: 1, updatedAt: Date(timeIntervalSince1970: Double(decoded.start)))
    }

    static func snapshot(for input: String?, shared: () -> ScheduleWidgetSnapshot) -> ScheduleWidgetSnapshot {
        guard let code = input?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else { return shared() }
        return (try? decode(code)) ?? .unavailable(.invalidImport)
    }
}
