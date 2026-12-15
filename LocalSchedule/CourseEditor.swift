import SwiftUI

struct CourseEditor: View {
    @Environment(\.dismiss) private var dismiss
    let original: Course?
    let save: (Course) -> Bool
    let remove: () -> Bool

    @State private var name: String
    @State private var location: String
    @State private var teacher: String
    @State private var day: Int
    @State private var start: Int
    @State private var end: Int
    @State private var weeks: Set<Int>
    @State private var deleting = false

    init(course: Course?, day: Int, save: @escaping (Course) -> Bool, remove: @escaping () -> Bool) {
        original = course
        self.save = save
        self.remove = remove
        _name = State(initialValue: course?.name ?? "")
        _location = State(initialValue: course?.location ?? "")
        _teacher = State(initialValue: course?.teacher ?? "")
        _day = State(initialValue: course?.weekday ?? day)
        _start = State(initialValue: course?.startPeriod ?? 1)
        _end = State(initialValue: course?.endPeriod ?? 2)
        _weeks = State(initialValue: Set(course?.activeWeeks ?? Array(LocalTimetable.weeks)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("课程名称", text: $name).accessibilityIdentifier("course.name")
                    TextField("教室（选填）", text: $location).accessibilityIdentifier("course.room")
                    TextField("教师（选填）", text: $teacher)
                } footer: {
                    if tooLong { Text("每项最多 100 个字符。").foregroundStyle(.red) }
                }

                Section("上课时间") {
                    Picker("星期", selection: $day) {
                        ForEach(1...7, id: \.self) { Text(LocalTimetable.days[$0 - 1]).tag($0) }
                    }
                    Picker("开始", selection: $start) {
                        ForEach(1...13, id: \.self) { p in
                            Text("第 \(p) 节 · \(periodTime(p))").tag(p)
                        }
                    }
                    .onChange(of: start) { _, value in end = max(value, end) }
                    Picker("结束", selection: $end) {
                        ForEach(start...13, id: \.self) { p in
                            Text("第 \(p) 节 · \(periodTime(p, end: true))").tag(p)
                        }
                    }
                }
                Section {
                    HStack {
                        preset("全部") { _ in true }
                        Spacer()
                        preset("单周") { !$0.isMultiple(of: 2) }
                        Spacer()
                        preset("双周") { $0.isMultiple(of: 2) }
                        Spacer()
                        Button("清空") { weeks.removeAll() }
                    }
                    .buttonStyle(.borderless)
                    LazyVGrid(columns: [.init(.adaptive(minimum: 44))], spacing: 6) {
                        ForEach(LocalTimetable.weeks, id: \.self) { week in
                            let selected = weeks.contains(week)
                            Button {
                                if selected { weeks.remove(week) } else { weeks.insert(week) }
                            } label: {
                                Text(week.formatted()).font(.body.monospacedDigit())
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(selected ? Color.accentColor : Color.secondary.opacity(0.1),
                                                in: RoundedRectangle(cornerRadius: 12))
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("第 \(week) 周")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("上课周次 · 已选 \(weeks.count) 周")
                } footer: {
                    if weeks.isEmpty { Text("请至少选择一周。") }
                }

                if original != nil {
                    Button("删除课程", role: .destructive) { deleting = true }
                        .accessibilityIdentifier("course.delete")
                        .confirmationDialog("删除所有已选周次的这门课？", isPresented: $deleting, titleVisibility: .visible) {
                            Button("确认删除", role: .destructive) { if remove() { dismiss() } }
                        }
                }
            }
            .navigationTitle(original == nil ? "添加课程" : "编辑课程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: submit)
                        .disabled(trim(name).isEmpty || tooLong || weeks.isEmpty)
                        .accessibilityIdentifier("course.save")
                }
            }
        }
    }

    private var tooLong: Bool { [name, location, teacher].contains { trim($0).count > 100 } }

    private func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func preset(_ label: String, _ predicate: @escaping (Int) -> Bool) -> some View {
        Button(label) { weeks = Set(LocalTimetable.weeks.filter(predicate)) }
    }

    private func submit() {
        guard let first = weeks.min(), let last = weeks.max() else { return }
        let course = Course(weekday: day, startWeek: first, endWeek: last,
            location: trim(location), name: trim(name), teacher: trim(teacher),
            duration: end - start + 1, startPeriod: start,
            courseID: original?.courseID ?? UUID().uuidString, weekIndexes: weeks.sorted())
        if save(course) { dismiss() }
    }
}

func periodTime(_ period: Int, end: Bool = false) -> String {
    let date = end ? ScheduleCalendar.endTime(period: period, on: Date())
                   : ScheduleCalendar.startTime(period: period, on: Date())
    guard let date else { return "" }
    let parts = ScheduleCalendar.campus.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
}
