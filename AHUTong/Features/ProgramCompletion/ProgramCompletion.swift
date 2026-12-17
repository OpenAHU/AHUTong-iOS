import Foundation

struct ProgramCompletion: Codable, Equatable, Sendable {
    let programName: String
    let progress: String
    let required: Double
    let passed: Double
    let taking: Double
    let unfinished: Double
    let auditPublished: Bool
    let modules: [CompletionModule]
    let outerCourses: [CompletionCourse]
    var progressTitle: String { progress.isEmpty || progress == "—" ? "学分完成率" : "完成进度" }
    var progressText: String {
        guard progress.isEmpty || progress == "—" else { return progress }
        guard required > 0 else { return "—" }
        return min(1, max(0, passed / required)).formatted(.percent.precision(.fractionLength(1)))
    }
}

struct CompletionModule: Codable, Equatable, Sendable {
    let name: String
    let required: Double
    let passed: Double
    let courses: [CompletionCourse]
    let children: [CompletionModule]
}

struct CompletionCourse: Codable, Equatable, Sendable {
    let name: String
    let code: String
    let credits: Double
    let status: String
    let grade: String?
    let terms: String?
    let remark: String?

    var completed: Bool { ["PASSED", "REPAIRED", "SKIP"].contains(status) }
    var statusText: String {
        switch status {
        case "PASSED": "已通过"
        case "REPAIRED": "已认定"
        case "SKIP": "免修"
        case "TAKING": "在修"
        case "FAILED": "未通过"
        case "UNREPAIRED": "未修读"
        default: "待完成"
        }
    }
}

enum ProgramCompletionParser {
    static func parse(_ html: String) throws -> ProgramCompletion {
        let data = try AcademicPageData.object(named: "model", in: html)
        let model = try JSONDecoder().decode(RawModel.self, from: data)
        guard (model.requireInfo?.credits?.number ?? 0) > 0 || !(model.moduleList ?? []).isEmpty else {
            throw CampusWebError.server("培养方案数据格式已变更")
        }
        return ProgramCompletion(
            programName: model.program?.nameZh ?? "培养方案", progress: model.completionSummary?.completeProgress?.text ?? "—",
            required: model.requireInfo?.credits?.number ?? 0, passed: model.completionSummary?.passedCredits?.number ?? 0,
            taking: model.completionSummary?.takingCredits?.number ?? 0, unfinished: model.completionSummary?.failedCredits?.number ?? 0,
            auditPublished: model.result?.published ?? false, modules: (model.moduleList ?? []).map(\.domain),
            outerCourses: (model.outerCourseList ?? []).map(\.domain)
        )
    }

    private struct Summary: Decodable { let passedCredits: AcademicScalar?; let takingCredits: AcademicScalar?; let failedCredits: AcademicScalar?; let completeProgress: AcademicScalar? }
    private struct Requirement: Decodable { let credits: AcademicScalar? }
    private struct Program: Decodable { let nameZh: String? }
    private struct Result: Decodable { let published: Bool? }
    private struct TypedName: Decodable {
        let name: String?
        enum CodingKeys: String, CodingKey { case name = "$name" }
    }
    private struct RawCourse: Decodable {
        let nameZh: String?; let code: String?; let credits: AcademicScalar?; let gradeStr: AcademicScalar?
        let termsContent: String?; let remark: String?; let resultType: TypedName?; let finalResultType: TypedName?
        var domain: CompletionCourse {
            CompletionCourse(name: nameZh ?? "未命名课程", code: code ?? "", credits: credits?.number ?? 0,
                             status: resultType?.name ?? finalResultType?.name ?? "UNKNOWN", grade: gradeStr?.text, terms: termsContent, remark: remark)
        }
    }
    private struct RawModule: Decodable {
        let nameZh: String?; let requireInfo: Requirement?; let completionSummary: Summary?
        let courseList: [RawCourse]?; let children: [RawModule]?
        var domain: CompletionModule {
            CompletionModule(name: nameZh ?? "课程模块", required: requireInfo?.credits?.number ?? 0,
                             passed: completionSummary?.passedCredits?.number ?? 0, courses: (courseList ?? []).map(\.domain), children: (children ?? []).map(\.domain))
        }
    }
    private struct RawModel: Decodable {
        let program: Program?; let result: Result?; let requireInfo: Requirement?; let completionSummary: Summary?
        let moduleList: [RawModule]?; let outerCourseList: [RawCourse]?
    }
}

protocol ProgramCompletionRemote: Sendable {
    func load(profileID: String?) async throws -> ProgramCompletion
}

struct OfficialProgramCompletionRemote: ProgramCompletionRemote {
    private let client: CampusAuthenticatedClient
    init(api: any CampusCoreAPI, session: URLSession? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        client = CampusAuthenticatedClient(campusAPI: api, session: session ?? URLSession(configuration: configuration))
    }
    func load(profileID: String?) async throws -> ProgramCompletion {
        let base = URL(string: "https://jw.ahu.edu.cn/student/for-std/program-completion-preview")!
        let url: URL
        if let profileID, !profileID.isEmpty {
            guard profileID.allSatisfy(\.isNumber) else { throw CampusWebError.invalidResponse }
            url = base.appendingPathComponent("info").appendingPathComponent(profileID)
        } else { url = base }
        var response = try await client.response(url: url, followsRedirects: false)
        if (300..<400).contains(response.statusCode) {
            guard let location = response.header("Location"),
                  let destination = URL(string: location, relativeTo: url)?.absoluteURL,
                  destination.scheme == "https", destination.host == "jw.ahu.edu.cn",
                  destination.user == nil, destination.password == nil,
                  destination.port == nil || destination.port == 443,
                  destination.query == nil, destination.fragment == nil,
                  destination.path == base.path + "/info/" + destination.lastPathComponent,
                  !destination.lastPathComponent.isEmpty, destination.lastPathComponent.allSatisfy(\.isNumber) else {
                throw CampusWebError.invalidResponse
            }
            response = try await client.response(url: destination, followsRedirects: false)
        }
        guard response.statusCode == 200 else { throw CampusWebError.invalidResponse }
        return try ProgramCompletionParser.parse(String(decoding: response.data, as: UTF8.self))
    }
}
