import SwiftUI

struct FitnessScore {
    enum Item: Int, CaseIterable, Identifiable {
        case bmi, vital, sprint, reach, jump, strength, run
        var id: Int { rawValue }
        var weight: Int { [15, 15, 20, 10, 10, 10, 20][rawValue] }
        func name(male: Bool) -> String {
            ["体重指数 BMI", "肺活量", "50 米跑", "坐位体前屈", "立定跳远",
             male ? "引体向上" : "一分钟仰卧起坐", male ? "1000 米跑" : "800 米跑"][rawValue]
        }
    }

    let male: Bool
    let senior: Bool

    func points(_ item: Item, value: Double) -> (score: Int, bonus: Int) {
        if item == .bmi {
            let lower = male ? 17.9 : 17.2
            return (value < lower ? 80 : value <= 23.9 ? 100 : value <= 27.9 ? 80 : 60, 0)
        }
        let table = FitnessTables.rows[(male ? 0 : 2) + (senior ? 1 : 0)][item.rawValue - 1]
        let timed = item == .sprint || item == .run
        guard let index = table.firstIndex(where: { timed ? value <= $0 : value >= $0 }) else { return (0, 0) }
        let score = (table.count == 15 ? FitnessTables.shortScale : FitnessTables.scale)[index]
        guard score == 100 else { return (score, 0) }
        let excess = abs(value - table[0])
        let bonuses: [Double]
        switch item {
        case .strength: bonuses = male ? [1,2,3,4,5,6,7,8,9,10] : [2,4,6,7,8,9,10,11,12,13]
        case .run: bonuses = [4,8,12,16,20,23,26,29,32,35]
        default: bonuses = []
        }
        return (score, bonuses.filter { excess >= $0 }.count)
    }

    static func seconds(_ input: String) -> Double? {
        let parts = input.replacingOccurrences(of: "：", with: ":").components(separatedBy: ":")
        guard let start = Int(parts[0]), start >= 0 else { return nil }
        if parts.count == 1 { return start > 0 ? Double(start) : nil }
        guard parts.count == 2, let sec = Int(parts[1]), (0..<60).contains(sec), start < 100,
              start + sec > 0 else { return nil }
        return Double(start * 60 + sec)
    }
}

struct FitnessView: View {
    @State private var male = true
    @State private var senior = false
    @State private var height = ""
    @State private var weight = ""
    @State private var input: [FitnessScore.Item: String] = [:]
    private var standard: FitnessScore { .init(male: male, senior: senior) }

    private func value(_ item: FitnessScore.Item) -> Double? {
        if item == .bmi {
            guard let cm = Double(height), let kg = Double(weight), cm > 0, kg > 0, cm.isFinite, kg.isFinite else { return nil }
            return kg / pow(cm / 100, 2)
        }
        let raw = input[item, default: ""]
        if item == .run { return FitnessScore.seconds(raw) }
        guard let n = Double(raw), n.isFinite, item == .reach || n >= 0,
              item != .sprint || n > 0, item != .strength || n.rounded() == n else { return nil }
        return n
    }

    private var summary: some View {
        let results = FitnessScore.Item.allCases.compactMap { item -> (Double, Int)? in
            guard let n = value(item) else { return nil }
            let points = standard.points(item, value: n)
            return (Double(points.score * item.weight) / 100, points.bonus)
        }
        let bonus = results.reduce(0) { $0 + $1.1 }
        let total = results.reduce(Double(bonus)) { $0 + $1.0 }
        let grade = total >= 90 ? "优秀" : total >= 80 ? "良好" : total >= 60 ? "及格" : "不及格"
        return VStack(alignment: .leading, spacing: 5) {
            Text(results.count == 7 ? "预计总分 · \(grade)" : "已填 \(results.count) / 7 项 · 当前得分")
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(total, format: .number.precision(.fractionLength(0...2)))
                    .font(.largeTitle.bold()).monospacedDigit().foregroundStyle(.tint)
                if bonus > 0 { Text("含加分 \(bonus) 分").font(.caption) }
            }
        }
        .accessibilityIdentifier("fitness.result")
    }

    var body: some View {
        ComponentForm {
            Section {
                Picker("性别", selection: $male) { Text("男").tag(true); Text("女").tag(false) }.pickerStyle(.segmented)
                Picker("年级", selection: $senior) { Text("大一 / 大二").tag(false); Text("大三 / 大四").tag(true) }.pickerStyle(.segmented)
                summary
            }
            Section("身体形态 · 15%") {
                entry("身高", hint: "cm", text: $height)
                entry("体重", hint: "kg", text: $weight)
                if let bmi = value(.bmi) {
                    LabeledContent("BMI \(bmi.formatted(.number.precision(.fractionLength(1))))", value: "\(standard.points(.bmi, value: bmi).score) 分")
                }
            }
            Section {
                ForEach(FitnessScore.Item.allCases.dropFirst()) { item in
                    let hint = ["", "ml", "秒", "cm", "cm", "个", "分:秒或秒"][item.rawValue]
                    let score = value(item).map { standard.points(item, value: $0) }
                    VStack(alignment: .leading, spacing: 3) {
                        entry(item.name(male: male), hint: hint, text: Binding(get: { input[item] ?? "" }, set: { input[item] = $0 }), signed: item == .reach || item == .run)
                        HStack {
                            Text("权重 \(item.weight)%")
                            if let score { Text("\(score.score) 分"); if score.bonus > 0 { Text("加 \(score.bonus) 分") } }
                            else if !input[item, default: ""].isEmpty { Text("请检查输入").foregroundStyle(.red) }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("测试成绩") } footer: { Text("按大学生体测标准估算，成绩以学校发布为准。输入内容仅本次使用。") }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: male) { input[.strength] = nil; input[.run] = nil }
        .toolbar {
            Button("重置") { height = ""; weight = ""; input = [:] }
        }
    }

    private func entry(_ title: String, hint: String, text: Binding<String>, signed: Bool = false) -> some View {
        LabeledContent(title) {
            TextField(hint, text: text)
                .keyboardType(signed ? .numbersAndPunctuation : .decimalPad)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
                .frame(maxWidth: 138)
        }
    }
}
