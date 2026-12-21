import SwiftUI

enum ScheduleClock {
    static let key = "schedule.now-line"
    private static let starts = [480, 530, 590, 640, 690, 840, 890, 950, 1000, 1050, 1140, 1190, 1240, 1290]
    static let header: CGFloat = 64

    static func periods(_ count: Int, courses: [Course]) -> [Range<Int>] {
        var rows = starts.prefix(count).map { $0..<($0 + 45) }
        let own = courses.filter { !$0.isShared }
        let source = own.isEmpty ? courses : own
        for course in source where course.periodTimes == nil {
            guard let start = course.startMinute, let end = course.endMinute,
                  course.startPeriod > 0, course.duration > 0, course.endPeriod <= count else { continue }
            let first = course.startPeriod - 1
            if course.endPeriod <= rows.count, rows[first].lowerBound == start,
               rows[course.endPeriod - 1].upperBound == end { continue }
            let step = (end - start + 5) / course.duration
            guard step > 5 else { continue }
            for i in 0..<course.duration {
                let index = first + i
                let from = start + i * step
                let until = i == course.duration - 1 ? end : from + step - 5
                while rows.count <= index { rows.append(0..<0) }
                rows[index] = from..<until
            }
        }
        // GMIS supplies per-section times. Keep the actual long breaks inside a multi-period class.
        for course in source {
            guard let times = course.periodTimes, course.startPeriod > 0, course.endPeriod <= count else { continue }
            while rows.count < course.endPeriod { rows.append(0..<0) }
            rows.replaceSubrange((course.startPeriod - 1)..<course.endPeriod, with: times)
        }
        return rows
    }

    struct Preview {
        let minute: Int
        let enabled: Bool
    }

    struct Layout {
        enum Timeline { case off, continuous, compact }
        let rows: [Range<Int>]
        private let timeline: Timeline
        private static let pointsPerMinute: CGFloat = 48 / 45
        private static let gap: CGFloat = 4
        private static let rowHeight: CGFloat = 48
        private static let stride = rowHeight + gap

        init(rows: [Range<Int>], timeline: Timeline) {
            self.rows = rows
            let valid = !rows.isEmpty && rows.allSatisfy { !$0.isEmpty } &&
                zip(rows, rows.dropFirst()).allSatisfy { $0.lowerBound < $1.lowerBound }
            self.timeline = valid ? timeline : .off
        }

        private func position(_ minute: Int) -> CGFloat {
            Self.gap + CGFloat(minute - rows[0].lowerBound) * Self.pointsPerMinute
        }

        func top(_ period: Int) -> CGFloat {
            let index = period - 1
            guard timeline == .continuous, rows.indices.contains(index) else {
                return Self.gap + CGFloat(index) * Self.stride
            }
            return position(rows[index].lowerBound)
        }

        func height(_ period: Int, duration: Int = 1) -> CGFloat {
            let last = period + duration - 2
            guard timeline == .continuous, rows.indices.contains(last) else {
                return max(1, CGFloat(duration) * Self.stride - Self.gap)
            }
            return max(1, position(rows[last].upperBound) - top(period))
        }

        var height: CGFloat { top(rows.count) + height(rows.count) }

        func marker(at minute: Int) -> CGFloat? {
            guard timeline != .off, let last = rows.last, minute < last.upperBound,
                  let index = rows.lastIndex(where: { $0.lowerBound <= minute }) else { return nil }
            if timeline == .continuous { return position(minute) }

            // Keep classes equal in height. Map each real break, including lunch, into the gutter.
            let row = rows[index]
            let y = top(index + 1)
            if row.contains(minute) {
                return y + Self.rowHeight * CGFloat(minute - row.lowerBound) / CGFloat(row.count)
            }
            let breakMinutes = rows[index + 1].lowerBound - row.upperBound
            return y + Self.rowHeight + Self.gap * CGFloat(minute - row.upperBound) / CGFloat(breakMinutes)
        }
    }
}

struct ScheduleNowLine: View {
    @Environment(\.displayScale) private var scale
    let layout: ScheduleClock.Layout
    let width: CGFloat
    let color: Color
    let previewMinute: Int?

    var body: some View {
        TimelineView(.everyMinute) { context in
            let clock = ScheduleCalendar.campus.dateComponents([.hour, .minute], from: context.date)
            let minute = previewMinute ?? ((clock.hour ?? 0) * 60 + (clock.minute ?? 0))
            if let y = layout.marker(at: minute) {
                Rectangle().fill(color)
                    .frame(width: width, height: 2)
                    .overlay(alignment: .leading) { Circle().fill(color).frame(width: 6, height: 6) }
                    .overlay(alignment: .leading) {
                        if layout.rows.allSatisfy({ minute < $0.lowerBound - 10 || minute > $0.upperBound + 10 }) {
                            Text(ScheduleWeekGrid.clock(minute))
                                .font(.caption2.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(color).offset(x: -39)
                        }
                    }
                    .offset(y: ScheduleClock.header + (y * scale).rounded() / scale - 1)
                    .accessibilityElement()
                    .accessibilityLabel("当前时间 \(ScheduleWeekGrid.clock(minute))")
                    .accessibilityIdentifier("schedule.now-line")
            }
        }
        .allowsHitTesting(false)
    }
}
