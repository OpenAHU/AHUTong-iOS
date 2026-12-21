import SwiftUI

struct AttendanceAppeal: Equatable, Sendable {
    let requested: Int
    let original: Int
    let reason: String
    let result: String
    let submitted: String
    let reviewed: String
    let response: String

    static let example = Self(requested: 1, original: 3, reason: "已到课，考勤机未记录", result: "通过",
                              submitted: "2026-10-26", reviewed: "2026-10-27", response: "已核实")
}

extension AttendanceContract {
    static let appealHistoryURL = URL(string: "https://kqcard.ahu.edu.cn/attendance-student/apply/selectList")!

    static func appealRequest(for record: AttendanceRecord) throws -> Data {
        guard !record.classNo.isEmpty, !record.periodCode.isEmpty, !record.classDate.isEmpty else {
            throw CampusWebError.server("校方未提供该节课的申诉查询信息")
        }
        return try JSONEncoder().encode(["classNo": record.classNo, "jc": record.periodCode, "sDate": record.classDate])
    }

    static func appeals(_ data: Data) throws -> [AttendanceAppeal] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["code"] as? Int == 200, let rows = root["data"] as? [[String: Any]] else {
            throw CampusWebError.invalidResponse
        }
        return rows.map { row in
            func value(_ key: String) -> String {
                row[key] as? String ?? (row[key] as? NSNumber)?.stringValue ?? ""
            }
            let result = switch value("flag").first {
            case "0": "未审核"
            case "1": "通过"
            case "2": "不通过"
            default: "状态未知"
            }
            return .init(requested: Int(value("aStatus")) ?? 0, original: Int(value("status")) ?? 0,
                         reason: value("remark"), result: result, submitted: value("applyDate"),
                         reviewed: value("auditDate"), response: value("auditRemark"))
        }
    }
}

struct AppealHistoryView: View {
    let query: () async throws -> [AttendanceAppeal]
    @State private var history: [AttendanceAppeal]?
    @State private var failure: String?

    var body: some View {
        ComponentForm {
            if let history {
                if history.isEmpty { ContentUnavailableView("暂无申诉记录", systemImage: "tray") }
                ForEach(Array(history.enumerated()), id: \.offset) { _, entry in
                    Section {
                        LabeledContent("审核结果", value: entry.result)
                        LabeledContent("申请变更", value: "\(AttendanceRecord.label(entry.original)) → \(AttendanceRecord.label(entry.requested))")
                        if !entry.reason.isEmpty { LabeledContent("申诉原因", value: entry.reason) }
                        if !entry.response.isEmpty { LabeledContent("审核意见", value: entry.response) }
                        if !entry.submitted.isEmpty { LabeledContent("申请时间", value: entry.submitted) }
                        if !entry.reviewed.isEmpty { LabeledContent("处理时间", value: entry.reviewed) }
                    }
                }
            } else if let failure {
                Text(failure)
                Button("重试") { Task { await load() } }
            } else { CenteredLoadingRow("正在查询申诉记录...") }
        }
        .navigationTitle("申诉记录")
        .accessibilityIdentifier("attendance.appeals")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        failure = nil
        do { history = try await query() }
        catch is CancellationError {} catch { history = nil; failure = error.localizedDescription }
    }
}
