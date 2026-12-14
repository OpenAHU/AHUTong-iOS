import SwiftUI

struct ScheduleOptions: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    let library: ScheduleLibrary
    @Binding var overview: Bool
    @Binding var sundayFirst: Bool
    let resetWeek: () -> Void
    let importAction: () -> Void
    let exportAction: () -> Void
    let select: (Course) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Toggle(isOn: $overview) {
                        Text("总览课表").bold()
                        Text("显示全部周次的课程，重叠课程会平分同一块时间区域").font(.caption)
                    }
                    .accessibilityIdentifier("schedule.settings.overview")
                    Toggle(isOn: $sundayFirst) {
                        Text("每周开始于周日").bold()
                        Text("从周日连续显示到周六，不改变课程日期").font(.caption)
                    }
                    .accessibilityIdentifier("schedule.settings.sunday-first")
                    HStack {
                        Text("当前教学周").bold()
                        Spacer()
                        Picker("当前教学周", selection: Binding(
                            get: { library.plan.visibleWeek(on: Date()) },
                            set: { week in
                                var next = library.plan
                                next.anchorWeek = week
                                next.anchor = Date()
                                if library.save(next) { resetWeek() }
                            }
                        )) {
                            ForEach(LocalTimetable.weeks, id: \.self) { Text("第 \($0) 周").tag($0) }
                        }
                        .labelsHidden()
                    }
                    NavigationLink {
                        List(library.plan.courses) { course in
                            Button {
                                select(course)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(course.name).font(.headline)
                                    Text("\(LocalTimetable.days[course.weekday - 1]) · 第 \(course.startPeriod)–\(course.endPeriod) 节 · \(ScheduleTextFormatter.weekRange(for: course))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .navigationTitle("管理课程")
                    } label: {
                        Label("管理全部课程（\(library.plan.courses.count)）", systemImage: "list.bullet")
                    }
                    .disabled(library.plan.courses.isEmpty)
                    ViewThatFits {
                        HStack { fileButtons }
                        VStack(alignment: .leading) { fileButtons }
                    }
                    .buttonStyle(.bordered)
                    Text("每周一按北京时间自动推进一周。切换浏览周次不会改变今天的课表。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .navigationTitle("课表设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("schedule.settings.done")
                }
            }
        }
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.height(460), .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var fileButtons: some View {
        Button("导入课表 JSON", systemImage: "square.and.arrow.down", action: importAction)
        Button("导出课表 JSON", systemImage: "square.and.arrow.up", action: exportAction)
            .disabled(library.plan.courses.isEmpty)
    }
}

struct WidgetGuide: View {
    let library: ScheduleLibrary

    var body: some View {
        Form {
            Section {
                Label("长按主屏幕空白处", systemImage: "hand.tap")
                Label("点击“编辑”或“+”", systemImage: "plus.circle")
                Label("搜索“安大通课表”并添加", systemImage: "rectangle.grid.2x2")
            } header: { Text("添加课表小组件") } footer: {
                Text("长按已添加的小组件，选择“编辑小组件”可调整深浅色。")
            }
            Section("课表同步") {
                Text(library.widgetMessage).foregroundStyle(.secondary)
                Button("重新同步") { Task { await library.syncWidget() } }
            }
        }
        .navigationTitle("课表小组件")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LocalSettings: View {
    @Environment(\.colorScheme) private var colorScheme
    let library: ScheduleLibrary
    let weather: CityWeather
    @Binding var theme: String
    @State private var clearing = false
    @State private var weatherSettings = false

    var body: some View {
        Form {
            Section {
                AndroidCard(radius: 32, background: AndroidParityPalette.primaryContainer(colorScheme)) {
                    HStack(spacing: 16) {
                        Image("AppMark").resizable().scaledToFit().frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("安大通").font(.title2)
                            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                                .font(.headline)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 24).padding(.vertical, 16)
                }
                .listRowInsets(EdgeInsets())
            }
            Section("偏好设置") {
                Picker(selection: $theme) {
                    ForEach(AndroidThemeColor.options, id: \.value) { option in
                        Text(option.name).tag(option.value)
                    }
                } label: { Label("主题色", systemImage: "paintpalette") }
                Button("天气设置", systemImage: "cloud.sun") { weatherSettings = true }
                NavigationLink { WidgetGuide(library: library) } label: {
                    Label("课表小组件", systemImage: "rectangle.grid.2x2")
                }
            }
            Section("关于") {
                NavigationLink {
                    Form {
                        Section("本地课表") {
                            Text("课程保存在本机。小组件通过本机共享容器读取课程名称、地点、时间和周次。导出的课表含教师和课程信息，请妥善保管。")
                        }
                        Section("天气与电话本") {
                            Text("查询或刷新天气时，城市名会发给 UAPIs（uapis.cn），服务可见网络 IP。应用不请求设备定位，最近一次结果缓存在本机。")
                            Text("电话本在本机检索，仅在您确认拨号后由系统处理号码。")
                        }
                        Section("数据管理") {
                            Text("无需注册或登录。安大通不跟踪用户，也不向开发者上传课程。可在设置里清空课表和天气记录，已导出的文件请自行管理。")
                        }
                    }.navigationTitle("隐私政策")
                } label: { Label("隐私政策", systemImage: "hand.raised") }
                Button("清除天气记录", systemImage: "cloud", role: .destructive) { weather.clear() }
                    .disabled(weather.forecast == nil || weather.loading)
                Button("清空本机课表", systemImage: "trash", role: .destructive) { clearing = true }
                    .disabled(library.plan.courses.isEmpty)
                    .confirmationDialog("清空课表和小组件中的全部课程？", isPresented: $clearing, titleVisibility: .visible) {
                        Button("确认清空", role: .destructive) { library.save(.init()) }
                    }
            }
        }
        .appBackground()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: $weatherSettings) {
            NavigationStack { WeatherSettingsView() }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .scheduleErrors(library)
    }
}
