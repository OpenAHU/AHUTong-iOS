import Compression
import CryptoKit
import Foundation

/// Read-only compatibility for previously installed AHU1 widgets.
enum WidgetScheduleCode {
    enum ImportError: Error { case invalid }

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
