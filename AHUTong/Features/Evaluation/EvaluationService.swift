import Foundation

typealias EvaluationJSON = [String: Any]

private extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String {
        (self[key] as? String ?? (self[key] as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func flag(_ key: String) -> Bool { ["true", "1"].contains(text(key)) }
}

struct EvaluationTerm: Identifiable, Sendable {
    let id: String
    let label: String
}

struct TeachingTask: Identifiable, Sendable {
    let id: String
    let formID: String
    let course: String
    let teacher: String
    let open: Bool

    static func tasks(_ lessons: [EvaluationJSON]) -> [Self] {
        var result = [Self]()
        for lesson in lessons {
            for task in lesson["taskList"] as? [EvaluationJSON] ?? [] {
                for person in task["teachers"] as? [EvaluationJSON] ?? [] {
                    let name = lesson.text("courseName")
                    let id = person.text("stdSumTaskId")
                    result.append(.init(id: id.isEmpty ? task.text("stdSumTaskId") : id,
                                        formID: task.text("evaluationQuestionnaireId"),
                                        course: name.isEmpty ? lesson.text("lessonNameZh") : name,
                                        teacher: person.text("teacherName"),
                                        open: task.flag("timeStatus") && person.text("status") == "TO_REVIEW"))
                }
            }
        }
        return result
    }
}

struct EvaluationForm: Sendable {
    struct Option: Identifiable, Sendable {
        let id: String
        let label: String
        let score: Double
    }
    struct Question: Identifiable, Sendable {
        let id: String
        let title: String
        let required: Bool
        let options: [Option]
        let minimum: Int
        let maximum: Int?
    }

    let id: String
    let name: String
    let questions: [Question]

    init(_ json: EvaluationJSON) throws {
        id = json.text("id")
        name = json.text("nameZh")
        guard !id.isEmpty, let items = try JSONSerialization.jsonObject(with: Data(json.text("questions").utf8)) as? [EvaluationJSON],
              !items.isEmpty, json["enable"] as? Bool != false else { throw CampusWebError.invalidResponse }
        questions = try items.map { entry in
            guard let attr = entry["attribute"] as? EvaluationJSON, !attr.text("id").isEmpty,
                  ["1","4"].contains(attr.text("typeId")) else {
                throw CampusWebError.server("问卷包含暂不支持的题型，请在校方系统完成")
            }
            let choices = entry["options"] as? [EvaluationJSON] ?? []
            let options: [Option] = choices.map { choice in
                .init(id: choice.text("optionId"), label: choice.text("value"),
                      score: attr.flag("enableScore") ? Double(choice.text("optionScore")) ?? 0 : 0)
            }
            let settings = entry["optionSetting"] as? EvaluationJSON ?? [:]
            let text = attr.text("typeId") == "4"
            guard text || (!options.isEmpty && options.allSatisfy { !$0.id.isEmpty && !$0.label.isEmpty }) else {
                throw CampusWebError.invalidResponse
            }
            let title = attr.text("name")
            return .init(id: attr.text("id"), title: title.isEmpty ? attr.text("questionItemNameZh") : title,
                         required: attr.flag("required"), options: text ? [] : options,
                         minimum: Int(settings.text("minWords")) ?? 0, maximum: Int(settings.text("maxWords")))
        }
        guard Set(questions.map(\.id)).count == questions.count else { throw CampusWebError.invalidResponse }
    }

    func submission(for task: TeachingTask, answers: [String:String], anonymous: Bool) throws -> Data {
        guard task.open, !task.id.isEmpty, task.formID == id else { throw CampusWebError.invalidResponse }
        let items: [EvaluationJSON] = try questions.map { question in
            let answer = (answers[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if question.required && answer.isEmpty { throw CampusWebError.server("请完成必答题「\(question.title)」") }
            var row: EvaluationJSON = ["questionId":question.id, "questionnaireId":id, "score":0,
                                       "questionAnsExpSaveList":[]]
            if question.options.isEmpty {
                guard (answer.isEmpty || answer.count >= question.minimum),
                      question.maximum.map({ $0 <= 0 || answer.count <= $0 }) ?? true else {
                    throw CampusWebError.server("请检查「\(question.title)」的字数")
                }
                row["type"] = "4"
                row["answer"] = answer
            } else {
                row["type"] = "1"
                if !answer.isEmpty {
                    guard let option = question.options.first(where: { $0.id == answer }) else { throw CampusWebError.invalidResponse }
                    row["questionAnsExpSaveList"] = [["optionId":option.id, "questionnaireId":id]]
                    row["score"] = option.score
                }
            }
            return row
        }
        let form: EvaluationJSON = ["questionnaireId":id, "questionnaireName":name, "enable":true,
                                    "answer":"[]", "score":0, "questionAnsSaveList":items]
        return try JSONSerialization.data(withJSONObject: ["stdSumTaskId":task.id, "anonymous":anonymous,
                                                            "evaluationQuestionnaireRes":form])
    }
}

actor EvaluationService {
    private let client: CampusAuthenticatedClient
    private var token = ""
    private var account: SessionRefreshCoordinator.Revision?
    private var currentTerm = ""
    private let root = URL(string: "https://jw.ahu.edu.cn/eams5-evaluation-service/")!
    private let prefix = "api/v1/for-student/student-summation-forstudent/"
    private var pending = Set<String>()

    init(api: any CampusCoreAPI) { client = CampusAuthenticatedClient(campusAPI: api) }

    static func entryToken(_ location: String) throws -> String {
        guard let link = URLComponents(string: location), link.scheme == "https", link.host == "jw.ahu.edu.cn",
              link.user == nil, link.password == nil, link.port == nil || link.port == 443,
              let query = link.percentEncodedFragment?.split(separator: "?", maxSplits: 1).last,
              let value = URLComponents(string: "?" + query)?.queryItems?.first(where: { $0.name == "token" })?.value,
              !value.isEmpty, value.count < 16384, value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CampusWebError.unauthorized
        }
        return value
    }

    private func checkAccount() async throws {
        try Task.checkCancellation()
        if let account { try await SessionRefreshCoordinator.shared.checkAccount(account) }
        else { account = await SessionRefreshCoordinator.shared.revision() }
    }

    private func connect() async throws {
        try await checkAccount()
        let entry = URL(string: "https://jw.ahu.edu.cn/student/for-std/extra-system/student-summation-forstudent/index")!
        let response = try await DiagnosticLog.$suppressNetworkCapture.withValue(true) {
            try await client.response(url: entry, headers: ["Referer":"https://jw.ahu.edu.cn/student/home"], followsRedirects: false)
        }
        let seed = try Self.entryToken(response.header("Location") ?? "")
        token = seed
        let body = try JSONEncoder().encode(["token":seed])
        do {
            let session = try await call("token/renew", body: body) as? EvaluationJSON
            guard let renewed = session?.text("token"), !renewed.isEmpty else { throw CampusWebError.unauthorized }
            token = renewed
            let profile = try await call("api/v1/poa/sys-auth/account/get-by-login-name", ["token":token]) as? EvaluationJSON
            currentTerm = profile?.text("currentSemesterId") ?? ""
            let identity = profile?.text("currentIdentity") ?? ""
            _ = try await call("api/v1/common/home/current-year", ["token":token])
            _ = try await call("api/v1/common/home/menu", ["identity":identity.isEmpty ? "STUDENT" : identity])
        } catch { token = ""; throw error }
    }

    private func call(_ path: String, _ query: [String:String] = [:], body: Data? = nil) async throws -> Any? {
        try await checkAccount()
        let url = root.appending(path: path).appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        let headers = ["Authorization":token, "Accept":"application/json", "Origin":"https://jw.ahu.edu.cn",
                       "Referer":"https://jw.ahu.edu.cn/evaluation-student-frontend/?bizTypeId=2"]
        let response = try await DiagnosticLog.$suppressNetworkCapture.withValue(true) {
            try await client.response(url: url, method: body == nil ? "GET" : "POST", body: body,
                                      contentType: body == nil ? nil : "application/json", headers: headers,
                                      followsRedirects: false, refreshesSessionOnUnauthorized: false)
        }
        try await checkAccount()
        guard response.statusCode == 200, response.finalURL == url, response.data.count <= 4_000_000,
              let value = try JSONSerialization.jsonObject(with: response.data) as? EvaluationJSON else {
            throw CampusWebError.invalidResponse
        }
        if value.text("code") == "401" || value.text("msg").contains("登录过期") { throw CampusWebError.unauthorized }
        guard value.text("code") == "0" else { throw CampusWebError.server("校方未接受本次评教请求") }
        return value["data"]
    }

    private func read(_ path: String, _ params: [String:String] = [:]) async throws -> Any? {
        if token.isEmpty { try await connect() }
        do { return try await call(path, params) }
        catch CampusWebError.unauthorized {
            try await connect()
            return try await call(path, params)
        }
    }

    func terms() async throws -> [EvaluationTerm] {
        guard let data = try await read("api/v1/common/drop-down/stu_semester", ["enabled":"true", "idc_":"self"]) as? [EvaluationJSON] else {
            throw CampusWebError.invalidResponse
        }
        var result = data.map { EvaluationTerm(id: $0.text("id"), label: $0.text("nameZh")) }.filter { !$0.id.isEmpty }
        if let i = result.firstIndex(where: { $0.id == currentTerm }) { result.insert(result.remove(at:i), at:0) }
        return result
    }

    func tasks(term: String, completed: Bool) async throws -> [TeachingTask] {
        var tasks = [TeachingTask]()
        for page in 1...20 {
            let params = ["queryPage__":"\(page),50", "orderBy":"", "semesterId":term, "evaluated":String(completed)]
            guard let result = try await read(prefix + "search", params) as? EvaluationJSON,
                  let lessons = result["data"] as? [EvaluationJSON] else { throw CampusWebError.invalidResponse }
            tasks += TeachingTask.tasks(lessons)
            if lessons.count < 50 { break }
        }
        return tasks
    }

    func questionnaire(_ task: TeachingTask) async throws -> EvaluationForm {
        guard task.open, task.formID.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              let object = try await read(prefix + "search-questionnaire/" + task.formID) as? EvaluationJSON else {
            throw CampusWebError.invalidResponse
        }
        return try EvaluationForm(object)
    }

    func submit(_ body: Data, id: String) async throws {
        guard pending.insert(id).inserted else { throw CampusWebError.server("已提交，请刷新列表") }
        do {
            let reason = try await call(prefix + "check-submit", body: body) as? String
            if let reason, !reason.isEmpty { throw CampusWebError.server(reason) }
        } catch { pending.remove(id); throw error }
        // A lost response does not establish that the server rejected the write.
        do { _ = try await call(prefix + "submit", body: body) }
        catch { throw CampusWebError.server("未确认提交结果，请返回已评列表核实") }
    }
}
