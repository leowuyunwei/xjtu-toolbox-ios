import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - 1. QMS Student Course Evaluation (`qms.xjtu.edu.cn`)

struct QmsQuestionnaire: Identifiable, Equatable {
    let responseId: String
    let planTitle: String
    let courseName: String
    let lecturers: [String]
    let status: String
    let deadline: String?

    var id: String { responseId }
    var isFinished: Bool { status.uppercased() != "DRAFT" }

    var lecturersText: String {
        lecturers.isEmpty ? "任课教师" : lecturers.joined(separator: "、")
    }
}

@MainActor
final class QmsEvaluationAPI {
    private static let baseURL = "https://qms.xjtu.edu.cn"
    private static let loginEntryURL = URL(string: "https://qms.xjtu.edu.cn/quality-client/my/tasks")!
    private static let refererURL = "https://qms.xjtu.edu.cn/quality-client/my/tasks"
    private static let businessCode = "student-evaluation"
    static let defaultComment = "该课程整体教学情况良好，暂无进一步建议。"

    private let cookieJar = CampusCookieJar()
    private let redirectDelegate: CampusRedirectDelegate
    private let session: URLSession
    private var hasEstablishedSession = false

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let delegate = CampusRedirectDelegate(cookieJar: cookieJar)
        self.redirectDelegate = delegate
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        cfg.timeoutIntervalForRequest = 18
        cfg.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func resetForLogout() {
        hasEstablishedSession = false
        cookieJar.clear()
    }

    func ensureSession(force: Bool = false) async throws {
        if hasEstablishedSession && !force { return }
        await syncCookiesFromSystem()

        if try await probeQmsSession() {
            hasEstablishedSession = true
            persistQmsCookies()
            return
        }

        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if try await probeQmsSession() {
                hasEstablishedSession = true
                persistQmsCookies()
                return
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func probeQmsSession() async throws -> Bool {
        var currentURL = Self.loginEntryURL
        for _ in 0..<2 {
            var req = URLRequest(url: currentURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: currentURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let finalURL = http?.url ?? currentURL
            let host = finalURL.host?.lowercased() ?? ""
            let body = String(data: data, encoding: .utf8) ?? ""

            if host == "login.xjtu.edu.cn" {
                if !CasLoginPages.extractHiddenInput(body, name: "execution").isEmpty {
                    return false
                }
                if let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: finalURL) {
                    var post = URLRequest(url: auto.actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                    post.httpMethod = "POST"
                    post.httpBody = formEncoded(auto.fields).data(using: .utf8)
                    post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    post.setValue(finalURL.absoluteString, forHTTPHeaderField: "Referer")
                    post.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                    if let header = cookieJar.cookieHeaderValue(for: auto.actionURL) {
                        post.setValue(header, forHTTPHeaderField: "Cookie")
                    }
                    let (_, postResp) = try await session.data(for: post)
                    let postHost = (postResp as? HTTPURLResponse)?.url?.host?.lowercased() ?? ""
                    if postHost == "qms.xjtu.edu.cn" {
                        return true
                    }
                }
                return false
            }

            if host == "qms.xjtu.edu.cn" {
                return true
            }
            currentURL = finalURL
        }
        return false
    }

    private func send(method: String, path: String, jsonObject: Any? = nil) async throws -> Any? {
        try await ensureSession(force: false)
        for attempt in 0..<2 {
            guard let url = URL(string: "\(Self.baseURL)\(path)") else {
                throw CampusAPIError.invalidResponse("评教接口地址无效。")
            }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.httpMethod = method
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue(Self.refererURL, forHTTPHeaderField: "Referer")
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: url) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            if let jsonObject {
                req.httpBody = try JSONSerialization.data(withJSONObject: jsonObject)
                req.setValue("application/json;charset=utf-8", forHTTPHeaderField: "Content-Type")
            }

            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let finalHost = http?.url?.host?.lowercased() ?? ""
            let contentType = http?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""

            let authBroken = status == 401
                || finalHost == "login.xjtu.edu.cn"
                || (path.hasPrefix("/api/") && contentType.contains("text/html"))

            if authBroken {
                if attempt == 0 {
                    hasEstablishedSession = false
                    try await ensureSession(force: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            }

            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if status >= 400 {
                throw CampusAPIError.service(Self.extractErrorMessage(status: status, text: text))
            }
            persistQmsCookies()
            if text.isEmpty { return nil }
            return try JSONSerialization.jsonObject(with: data)
        }
        throw CampusAPIError.loginRequired
    }

    func fetchQuestionnaires() async throws -> (pending: [QmsQuestionnaire], finished: [QmsQuestionnaire]) {
        guard let root = try await send(method: "GET", path: "/api/quality/my/tasks?planStatus=IN_PROGRESS") as? [String: Any],
              let tasks = root["data"] as? [[String: Any]] else {
            throw CampusAPIError.invalidResponse("评教任务列表格式异常。")
        }

        let evalTasks = tasks.filter { task in
            let plan = ((task["plan_instance"] as? [String: Any])?["plan"] as? [String: Any])
                ?? (task["plan"] as? [String: Any])
            return (plan?["business_code"] as? String) == Self.businessCode
        }

        var ordered: [QmsQuestionnaire] = []
        var seen = Set<String>()

        for task in evalTasks {
            guard let taskId = Self.strScalar(task["id"]), !taskId.isEmpty else { continue }
            let plan = ((task["plan_instance"] as? [String: Any])?["plan"] as? [String: Any])
                ?? (task["plan"] as? [String: Any])
            let planTitle = Self.localizedText(plan?["primary_name"])

            var anySucceeded = false
            var firstError: Error?
            for status in ["DRAFT", "ENABLED"] {
                do {
                    let path = "/api/quality/tasks/\(taskId)/\(Self.businessCode)/grouped-courses?status=\(status)&page=0&size=1000&tableMode=CARD"
                    guard let cRoot = try await send(method: "GET", path: path) as? [String: Any],
                          let courses = cRoot["data"] as? [[String: Any]] else {
                        throw CampusAPIError.invalidResponse("评教课程列表格式异常。")
                    }
                    anySucceeded = true
                    for course in courses {
                        let courseName = (course["course_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
                            ?? (course["primary_plan_course_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                            ?? "未命名课程"
                        let outerLecturers = (course["lecturers"] as? [Any] ?? [])
                            .compactMap { Self.strScalar($0)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank }
                        let deadlineRaw = (course["evaluation_end_at"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let deadline = deadlineRaw.map { String($0.prefix(10)) }
                        let surveys = course["surveys"] as? [[String: Any]] ?? []
                        for survey in surveys {
                            let resp = survey["response"] as? [String: Any]
                            guard let respId = Self.strScalar(resp?["id"])?.nilIfBlank ?? Self.strScalar(survey["response_id"])?.nilIfBlank else {
                                continue
                            }
                            if seen.contains(respId) { continue }
                            seen.insert(respId)
                            let targetLecturers = Self.responseLecturers(from: resp)
                            let finalLecturers = targetLecturers.isEmpty ? outerLecturers : targetLecturers
                            let actualStatus = Self.strScalar(resp?["status"]) ?? status
                            ordered.append(QmsQuestionnaire(
                                responseId: respId,
                                planTitle: planTitle,
                                courseName: courseName,
                                lecturers: finalLecturers,
                                status: actualStatus,
                                deadline: deadline
                            ))
                        }
                    }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            if !anySucceeded, let firstError {
                throw firstError
            }
        }

        let sorted = ordered.sorted { lhs, rhs in
            if lhs.courseName != rhs.courseName { return lhs.courseName < rhs.courseName }
            return lhs.lecturersText < rhs.lecturersText
        }
        return (sorted.filter { !$0.isFinished }, sorted.filter { $0.isFinished })
    }

    func submitBest(_ q: QmsQuestionnaire, comment: String = defaultComment) async throws {
        guard let root = try await send(method: "GET", path: "/api/quality/responses/\(q.responseId)") as? [String: Any],
              let detail = root["data"] as? [String: Any],
              let responseObj = detail["response"] as? [String: Any] else {
            throw CampusAPIError.invalidResponse("无法读取该评教问卷详情。")
        }

        let answers = try Self.buildBestSurveyAnswers(detail: detail, comment: comment)
        let payload: [String: Any] = [
            "response": responseObj,
            "extension_data": [
                "lecturers": NSNull(),
                "slots": [Any](),
                "is_new_response": false
            ],
            "video_info": NSNull(),
            "more_survey_answers": answers,
            "status": "ENABLED"
        ]
        _ = try await send(method: "PUT", path: "/api/quality/more-survey/responses/\(q.responseId)", jsonObject: payload)
    }

    func recall(_ q: QmsQuestionnaire) async throws {
        let payload: [String: Any] = ["status": "DRAFT"]
        _ = try await send(method: "PATCH", path: "/api/quality/\(Self.businessCode)/surveys/\(q.responseId)/status", jsonObject: payload)
    }

    // MARK: - QMS Answer Builder

    private static func buildBestSurveyAnswers(detail: [String: Any], comment: String) throws -> [[String: Any]] {
        guard let labels = (detail["labelSurvey"] as? [[String: Any]]) ?? (detail["label_survey"] as? [[String: Any]]) else {
            throw CampusAPIError.invalidResponse("评教问卷结构异常：缺少问卷题目列表。")
        }
        var surveysOut: [[String: Any]] = []
        for label in labels {
            guard let survey = label["survey"] as? [String: Any],
                  let surveyId = survey["id"], !(surveyId is NSNull) else { continue }
            let questions = survey["questions"] as? [[String: Any]] ?? []
            var questionAnswers: [[String: Any]] = []
            for q in questions {
                if let ans = try buildQuestionAnswer(q, comment: comment) {
                    questionAnswers.append(ans)
                }
            }
            surveysOut.append([
                "answers": questionAnswers,
                "survey_id": surveyId
            ])
        }
        if surveysOut.isEmpty {
            throw CampusAPIError.invalidResponse("该评教问卷没有可提交的题目。")
        }
        return surveysOut
    }

    private static func buildQuestionAnswer(_ question: [String: Any], comment: String) throws -> [String: Any]? {
        guard let qid = strScalar(question["id"]), !qid.isEmpty else { return nil }
        let type = (question["type"] as? String) ?? ""
        if type == "TEXT_TITLE" { return nil }
        if type == "EVALUATION" {
            throw CampusAPIError.service("该问卷包含特殊互评题型（EVALUATION），请点击右上角「网页评教」完成。")
        }

        let options = question["options"] as? [String: Any]
        let subs = (question["sub_questions"] as? [[String: Any]] ?? [])
            .compactMap { strScalar($0["id"])?.nilIfBlank }
        let bestChoice = (question["choices"] as? [[String: Any]])?.first

        var fields: [String: Any] = [
            "answer": [Any](),
            "question_id": qid,
            "question_type": type,
            "score": NSNull(),
            "star": NSNull(),
            "input_answers": [Any]()
        ]

        switch type {
        case "SCORING":
            let scoreVal = maxScoreValue(options: options)
            if subs.isEmpty {
                fields["score"] = scoreVal
            } else {
                fields["answer"] = subs.map { subId in
                    [
                        "answer": [Any](),
                        "question_id": subId,
                        "question_type": "SCORING",
                        "score": scoreVal
                    ] as [String: Any]
                }
            }

        case "MATRIX":
            if let bestChoice {
                let scoreObj = (bestChoice["options"] as? [String: Any])?["score"] ?? NSNull()
                let choiceId = bestChoice["id"] ?? NSNull()
                fields["answer"] = subs.map { subId in
                    [
                        "answer": choiceId,
                        "question_id": subId,
                        "question_type": "SINGLE_SELECTION",
                        "score": scoreObj
                    ] as [String: Any]
                }
                let unitScore = dblVal(scoreObj) ?? 0.0
                fields["score"] = unitScore * Double(subs.count)
            }

        case "SHORT_ANSWER", "FILL_BLANK":
            fields["answer"] = subjectiveText(options: options, comment: comment)
            if type == "SHORT_ANSWER" {
                fields["preset_replies"] = [Any]()
            }

        case "SINGLE_SELECTION", "MULTI_SELECTION":
            if let bestChoice {
                let choiceId = bestChoice["id"] ?? NSNull()
                let choiceOptions = bestChoice["options"] as? [String: Any]
                if type == "MULTI_SELECTION" {
                    fields["answer"] = (choiceId is NSNull) ? [Any]() : [choiceId]
                } else {
                    fields["answer"] = choiceId
                }
                fields["score"] = choiceOptions?["score"] ?? NSNull()
                if boolVal(choiceOptions?["star"]) {
                    fields["star"] = choiceOptions?["starCount"] ?? choiceOptions?["star_count"] ?? NSNull()
                }
                let inputEnabled = boolVal(options?["inputtedEnabled"]) || boolVal(options?["inputted_enabled"])
                if inputEnabled && boolVal(choiceOptions?["inputEnabled"]) {
                    fields["input_answers"] = [
                        ["choiceId": choiceId, "inputText": ""] as [String: Any]
                    ]
                }
            }

        default:
            break
        }

        return fields
    }

    private static func maxScoreValue(options: [String: Any]?) -> Any {
        let minR = dblVal(options?["min_range"]) ?? 0.0
        let maxR = dblVal(options?["max_range"]) ?? 100.0
        let places = min(6, max(0, intVal(options?["decimal_places"]) ?? 0))
        let val = max(minR, maxR)
        if places == 0 {
            return Int64(val.rounded())
        }
        let scale = pow(10.0, Double(places))
        return (val * scale).rounded() / scale
    }

    private static func subjectiveText(options: [String: Any]?, comment: String) -> String {
        let minLen = intVal(options?["input_min_length"]) ?? 0
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.isEmpty ? defaultComment : trimmed
        if text.count >= minLen { return text }
        let stripped = text.trimmingCharacters(in: CharacterSet(charactersIn: "，。；;, ."))
        return stripped + "，" + defaultComment
    }

    private static func responseLecturers(from response: [String: Any]?) -> [String] {
        guard let target = response?["target"] as? [String: Any],
              let attrs = target["attributes"] as? [String: Any],
              let course = attrs["course"] as? [String: Any],
              let list = course["lecturers"] as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var result: [String] = []
        for item in list {
            if let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty,
               seen.insert(name).inserted {
                result.append(name)
            }
        }
        return result
    }

    private static func localizedText(_ value: Any?) -> String {
        if let s = value as? String { return s }
        guard let dict = value as? [String: Any] else { return "" }
        let inner = (dict["text"] as? [String: Any]) ?? dict
        for key in ["zh_cn", "zh-CN", "zh", "en_us", "en-US", "en"] {
            if let s = inner[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    private static func extractErrorMessage(status: Int, text: String) -> String {
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let violations = obj["violations"] as? [[String: Any]], !violations.isEmpty {
                let parts = violations.compactMap { v -> String? in
                    let f = strScalar(v["field"]) ?? ""
                    let m = strScalar(v["message"]) ?? ""
                    return f.isEmpty ? m : "\(f): \(m)"
                }.filter { !$0.isEmpty }
                if !parts.isEmpty { return parts.joined(separator: "；") }
            }
            if let msg = (obj["message"] as? String)?.nilIfBlank ?? (obj["error"] as? String)?.nilIfBlank {
                return msg
            }
        }
        return text.isEmpty ? "评教服务返回 HTTP \(status)" : String(text.prefix(240))
    }

    // MARK: - Helpers

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistQmsCookies() {
        let qmsCookies = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !qmsCookies.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(qmsCookies))
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?")
        return fields.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func strScalar(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    private static func dblVal(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func intVal(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolVal(_ any: Any?) -> Bool {
        guard let any, !(any is NSNull) else { return false }
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String { return s.lowercased() == "true" || s == "1" }
        return false
    }
}

@MainActor
final class QmsEvaluationStore: ObservableObject {
    @Published private(set) var pending: [QmsQuestionnaire] = []
    @Published private(set) var finished: [QmsQuestionnaire] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var batchProgress: (done: Int, total: Int)?
    @Published var comment: String = QmsEvaluationAPI.defaultComment
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published private(set) var requiresLogin = false

    let api = QmsEvaluationAPI()
    private var generation = 0
    private var sessionGeneration = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        generation += 1
        sessionGeneration += 1
        api.resetForLogout()
        pending = []
        finished = []
        isLoading = false
        isSubmitting = false
        batchProgress = nil
        statusMessage = nil
        errorMessage = nil
        requiresLogin = false
    }

    func load(force: Bool = false) async {
        if !force && (!pending.isEmpty || !finished.isEmpty) { return }
        generation += 1
        let gen = generation
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == generation { isLoading = false } }

        do {
            let result = try await api.fetchQuestionnaires()
            guard gen == generation else { return }
            pending = result.pending
            finished = result.finished
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == generation else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看评教任务。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func submitSingle(_ q: QmsQuestionnaire) async {
        guard !isSubmitting else { return }
        let sessionGen = sessionGeneration
        isSubmitting = true
        errorMessage = nil
        statusMessage = nil
        defer { if sessionGen == sessionGeneration { isSubmitting = false } }

        do {
            try await api.submitBest(q, comment: comment)
            guard sessionGen == sessionGeneration else { return }
            statusMessage = "已完成「\(q.courseName)」评教"
            await load(force: true)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = "「\(q.courseName)」评教失败：\(error.localizedDescription)"
        }
    }

    func submitAllPending() async {
        guard !isSubmitting, !pending.isEmpty else { return }
        let targets = pending
        let sessionGen = sessionGeneration
        isSubmitting = true
        errorMessage = nil
        statusMessage = nil
        batchProgress = (0, targets.count)
        defer {
            if sessionGen == sessionGeneration {
                isSubmitting = false
                batchProgress = nil
            }
        }

        var successCount = 0
        var lastError: String?
        for (idx, q) in targets.enumerated() {
            guard sessionGen == sessionGeneration else { return }
            do {
                try await api.submitBest(q, comment: comment)
                guard sessionGen == sessionGeneration else { return }
                successCount += 1
            } catch where CampusAPI.isCancellationError(error) {
                return
            } catch {
                guard sessionGen == sessionGeneration else { return }
                lastError = "「\(q.courseName)」：\(error.localizedDescription)"
            }
            guard sessionGen == sessionGeneration else { return }
            batchProgress = (idx + 1, targets.count)
        }

        guard sessionGen == sessionGeneration else { return }
        await load(force: true)
        guard sessionGen == sessionGeneration else { return }
        if let lastError, successCount < targets.count {
            errorMessage = "已提交 \(successCount)/\(targets.count) 份；部分失败：\(lastError)"
        } else {
            statusMessage = "已全部完成 \(successCount) 份课程评教"
        }
    }

    func recall(_ q: QmsQuestionnaire) async {
        guard !isSubmitting else { return }
        let sessionGen = sessionGeneration
        isSubmitting = true
        errorMessage = nil
        statusMessage = nil
        defer { if sessionGen == sessionGeneration { isSubmitting = false } }

        do {
            try await api.recall(q)
            guard sessionGen == sessionGeneration else { return }
            statusMessage = "已将「\(q.courseName)」撤回为草稿"
            await load(force: true)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = "撤回失败：\(error.localizedDescription)"
        }
    }
}

struct CourseEvaluationView: View {
    @ObservedObject var evalStore: QmsEvaluationStore
    @State private var tabIndex = 0
    @State private var showBatchConfirm = false
    @State private var pendingRecall: QmsQuestionnaire?
    @State private var showWebPortal = false

    private static let qmsWebURL = URL(string: "https://qms.xjtu.edu.cn/quality-client/my/tasks")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryHeroCard

                if evalStore.requiresLogin {
                    LoginPrompt(title: "需要登录校园账号", detail: "请使用学校统一身份认证登录后访问评教系统。", target: .jwxt)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("主观评语（用于简答/建议题）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                    TextField("输入评语", text: $evalStore.comment, axis: .vertical)
                        .lineLimit(2...4)
                        .padding(10)
                        .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
                }
                .padding(14)
                .campusCard()

                Picker("问卷状态", selection: $tabIndex) {
                    Text("待评 (\(evalStore.pending.count))").tag(0)
                    Text("已评 (\(evalStore.finished.count))").tag(1)
                }
                .pickerStyle(.segmented)

                if let prog = evalStore.batchProgress {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在批量提交评教 \(prog.done) / \(prog.total)…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.campusBlue.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }

                if let msg = evalStore.statusMessage {
                    InlineMessage(text: msg, icon: "checkmark.circle.fill")
                }

                if let err = evalStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if evalStore.isLoading && evalStore.pending.isEmpty && evalStore.finished.isEmpty {
                    ProgressView("正在读取 QMS 评教任务…").frame(maxWidth: .infinity).padding(28)
                } else if tabIndex == 0 {
                    if evalStore.pending.isEmpty {
                        EmptyState(
                            icon: "checkmark.seal.fill",
                            title: evalStore.finished.isEmpty ? "当前暂无评教任务" : "所有课程均已评教完成",
                            detail: evalStore.finished.isEmpty ? "评教系统仅在学校开放评教窗口期显示待办问卷。" : "可以在「已评」标签查看或按需撤回修改。"
                        )
                    } else {
                        Button {
                            showBatchConfirm = true
                        } label: {
                            Label("全部待评一键满分评教 (\(evalStore.pending.count) 份)", systemImage: "wand.and.stars")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.campusBlue, in: Capsule())
                        }
                        .disabled(evalStore.isSubmitting)

                        ForEach(evalStore.pending) { q in
                            questionnaireCard(q, isPending: true)
                        }
                    }
                } else {
                    if evalStore.finished.isEmpty {
                        EmptyState(icon: "doc.text", title: "暂无已提交的评教记录", detail: "完成评教后将显示在这里。")
                    } else {
                        ForEach(evalStore.finished) { q in
                            questionnaireCard(q, isPending: false)
                        }
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await evalStore.load(force: true)
        }
        .task {
            await evalStore.load(force: false)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("学生评教")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showWebPortal = true
                } label: {
                    Label("网页评教", systemImage: "safari")
                }
            }
        }
        .sheet(isPresented: $showWebPortal) {
            SharedSessionWebSheet(url: Self.qmsWebURL, title: "学生评教（网页）")
        }
        .alert("一键全部满分评教", isPresented: $showBatchConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认全部提交") {
                Task { await evalStore.submitAllPending() }
            }
        } message: {
            Text("将为全部 \(evalStore.pending.count) 份待评问卷勾选最高评价档位并填写上方主观评语后提交。")
        }
        .alert("撤回评教为草稿", isPresented: Binding(
            get: { pendingRecall != nil },
            set: { if !$0 { pendingRecall = nil } }
        )) {
            Button("取消", role: .cancel) { pendingRecall = nil }
            Button("确认撤回") {
                if let q = pendingRecall {
                    pendingRecall = nil
                    Task { await evalStore.recall(q) }
                }
            }
        } message: {
            Text("确定将「\(pendingRecall?.courseName ?? "")」撤回为草稿状态吗？撤回后可重新修改或提交。")
        }
    }

    private var summaryHeroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本科 / 研究生统一评教 (QMS)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            HStack(alignment: .lastTextBaseline) {
                Text("\(evalStore.pending.count)")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("份待评问卷")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.9))
                Spacer()
                Text("已评 \(evalStore.finished.count) 份")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.20), in: Capsule())
            }
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.campusBlue, Color.campusPurple],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private func questionnaireCard(_ q: QmsQuestionnaire, isPending: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(q.courseName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                    Text("教师：\(q.lecturersText)")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                    if !q.planTitle.isEmpty || q.deadline != nil {
                        Text([q.planTitle.isEmpty ? nil : q.planTitle, q.deadline.map { "截止 \($0)" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                }
                Spacer(minLength: 8)
                if isPending {
                    Button {
                        Task { await evalStore.submitSingle(q) }
                    } label: {
                        Text("一键满分")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.campusBlue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(evalStore.isSubmitting)
                } else {
                    Button {
                        pendingRecall = q
                    } label: {
                        Text("撤回")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusOrange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.campusOrange.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(evalStore.isSubmitting)
                }
            }
        }
        .padding(15)
        .campusCard()
    }
}

// MARK: - 2. Faculty Directory Search (`faculty.xjtu.edu.cn` & `gr.xjtu.edu.cn`, Zero-Auth)

struct FacultyOption: Identifiable, Codable, Equatable {
    let id: Int
    let name: String
    let depth: Int
}

enum FacultyTutorFilter: String, CaseIterable, Identifiable {
    case all
    case doctoral
    case master

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "全部教师"
        case .doctoral: "博导"
        case .master: "硕导"
        }
    }
}

struct FacultyMember: Identifiable, Equatable {
    let teacherId: Int64
    let name: String
    let englishName: String
    let homepageUrl: String
    let collegeName: String
    let proRank: String
    let job: String
    let discipline: String
    let degree: String
    let isDoctoralTutor: Bool
    let isMasterTutor: Bool
    let profile: String
    let researchDirections: [String]
    let email: String
    let phone: String
    let officeLocation: String
    let address: String
    let entryTime: String
    let lastUpdate: String

    var id: Int64 { teacherId }
}

final class FacultyAPI {
    private static let facultyHost = "https://faculty.xjtu.edu.cn"
    private static let searchURL = "https://faculty.xjtu.edu.cn/system/resource/tsites/advancesearch.jsp"
    private static let filterPageURL = "https://faculty.xjtu.edu.cn/search.jsp?urltype=tree.TreeTempUrl&wbtreeid=1041"
    private static let collegeCacheKey = "campus.faculty.colleges.v1"

    private struct CollegeCachePayload: Codable {
        let colleges: [FacultyOption]
        let fetchedAt: Date
    }

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 16
        cfg.timeoutIntervalForResource = 25
        return URLSession(configuration: cfg)
    }()

    func loadColleges() async throws -> [FacultyOption] {
        if let data = UserDefaults.standard.data(forKey: Self.collegeCacheKey),
           let cached = try? JSONDecoder().decode(CollegeCachePayload.self, from: data),
           Date().timeIntervalSince(cached.fetchedAt) < 7 * 24 * 3600,
           !cached.colleges.isEmpty {
            return cached.colleges
        }

        guard let url = URL(string: Self.filterPageURL) else { return [] }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("\(Self.facultyHost)/index.jsp", forHTTPHeaderField: "Referer")
        let (data, _) = try await session.data(for: req)
        let html = String(data: data, encoding: .utf8) ?? ""
        let parsed = Self.parseCollegeOptions(from: html)
        if !parsed.isEmpty,
           let encoded = try? JSONEncoder().encode(CollegeCachePayload(colleges: parsed, fetchedAt: Date())) {
            UserDefaults.standard.set(encoded, forKey: Self.collegeCacheKey)
        }
        return parsed
    }

    func search(
        name: String,
        researchDirection: String,
        collegeId: Int,
        tutorFilter: FacultyTutorFilter,
        page: Int,
        pageSize: Int = 20
    ) async throws -> (total: Int, totalPages: Int, members: [FacultyMember]) {
        let clampedSize = min(100, max(1, pageSize))
        let p = max(1, page)
        let (total, raw) = try await fetchPage(
            name: name,
            researchDirection: researchDirection,
            collegeId: collegeId,
            page: p,
            pageSize: clampedSize,
            profileLen: 400,
            lang: "zh_CN"
        )

        var members = raw.map(Self.parseMember)
        if members.contains(where: { $0.homepageUrl.isEmpty }) {
            if let (_, enRaw) = try? await fetchPage(
                name: name,
                researchDirection: researchDirection,
                collegeId: collegeId,
                page: p,
                pageSize: clampedSize,
                profileLen: 1,
                lang: "en"
            ) {
                var enURLById: [Int64: String] = [:]
                for row in enRaw {
                    let tid = Self.int64Val(row["teacherId"])
                    let norm = Self.normalizeHomepage((row["url"] as? String) ?? "")
                    if tid > 0, !norm.isEmpty {
                        enURLById[tid] = norm
                    }
                }
                members = members.map { m in
                    if !m.homepageUrl.isEmpty { return m }
                    guard let filled = enURLById[m.teacherId] else { return m }
                    return FacultyMember(
                        teacherId: m.teacherId,
                        name: m.name,
                        englishName: m.englishName,
                        homepageUrl: filled,
                        collegeName: m.collegeName,
                        proRank: m.proRank,
                        job: m.job,
                        discipline: m.discipline,
                        degree: m.degree,
                        isDoctoralTutor: m.isDoctoralTutor,
                        isMasterTutor: m.isMasterTutor,
                        profile: m.profile,
                        researchDirections: m.researchDirections,
                        email: m.email,
                        phone: m.phone,
                        officeLocation: m.officeLocation,
                        address: m.address,
                        entryTime: m.entryTime,
                        lastUpdate: m.lastUpdate
                    )
                }
            }
        }

        let resolvedTotal = max(total, members.count)
        let totalPages = max(1, (resolvedTotal + clampedSize - 1) / clampedSize)
        let filtered = members.filter { m in
            switch tutorFilter {
            case .all: return true
            case .doctoral: return m.isDoctoralTutor
            case .master: return m.isMasterTutor
            }
        }
        return (resolvedTotal, totalPages, filtered)
    }

    private func fetchPage(
        name: String,
        researchDirection: String,
        collegeId: Int,
        page: Int,
        pageSize: Int,
        profileLen: Int,
        lang: String
    ) async throws -> (Int, [[String: Any]]) {
        guard let url = buildSearchURL(
            name: name,
            researchDirection: researchDirection,
            collegeId: collegeId,
            page: page,
            pageSize: pageSize,
            profileLen: profileLen,
            lang: lang
        ) else {
            throw CampusAPIError.invalidResponse("教师检索地址构造失败。")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("\(Self.facultyHost)/search.jsp", forHTTPHeaderField: "Referer")

        let (data, _) = try await session.data(for: req)
        let text = String(data: data, encoding: .utf8) ?? ""
        guard Self.looksLikeJSON(text),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse("教师检索接口返回了异常内容。")
        }

        if let arr = root["teacherData"] as? [[String: Any]] {
            let total = Self.intVal(root["totalnum"]) ?? arr.count
            return (total, arr)
        }

        // Known upstream quirk: isolated broken records cause `{}` on a page — bisect by smallest divisor to isolate.
        if pageSize <= 1 { return (-1, []) }
        let parts = (2...pageSize).first { pageSize % $0 == 0 } ?? pageSize
        var total = -1
        var combined: [[String: Any]] = []
        for i in 1...parts {
            let subPage = (page - 1) * parts + i
            let (subTotal, subRows) = try await fetchPage(
                name: name,
                researchDirection: researchDirection,
                collegeId: collegeId,
                page: subPage,
                pageSize: pageSize / parts,
                profileLen: profileLen,
                lang: lang
            )
            total = max(total, subTotal)
            combined.append(contentsOf: subRows)
        }
        return (total, combined)
    }

    private func buildSearchURL(
        name: String,
        researchDirection: String,
        collegeId: Int,
        page: Int,
        pageSize: Int,
        profileLen: Int,
        lang: String
    ) -> URL? {
        var comps = URLComponents(string: Self.searchURL)
        comps?.queryItems = [
            URLQueryItem(name: "pageindex", value: "\(page)"),
            URLQueryItem(name: "pagesize", value: "\(pageSize)"),
            URLQueryItem(name: "showlang", value: lang),
            URLQueryItem(name: "profilelen", value: "\(max(0, profileLen))"),
            URLQueryItem(name: "collegeid", value: "\(collegeId)"),
            URLQueryItem(name: "disciplineid", value: "0"),
            URLQueryItem(name: "enrollid", value: "0"),
            URLQueryItem(name: "honorid", value: "0"),
            URLQueryItem(name: "teacherName", value: name.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "searchDirection", value: researchDirection.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "py", value: ""),
            URLQueryItem(name: "rankid", value: "0"),
            URLQueryItem(name: "degreeid", value: "0"),
            URLQueryItem(name: "tutorType", value: ""),
            URLQueryItem(name: "viewmode", value: "8"),
            URLQueryItem(name: "viewid", value: "1095235"),
            URLQueryItem(name: "siteOwner", value: "2105667170"),
            URLQueryItem(name: "viewUniqueId", value: "1095235"),
            URLQueryItem(name: "ispreview", value: "false"),
            URLQueryItem(name: "basenum", value: "0"),
            URLQueryItem(name: "productType", value: "0"),
            URLQueryItem(name: "ellipsis", value: "..."),
            URLQueryItem(name: "alignright", value: "false")
        ]
        return comps?.url
    }

    private static func looksLikeJSON(_ body: String) -> Bool {
        for ch in body {
            if ch.isWhitespace { continue }
            return ch == "{" || ch == "["
        }
        return false
    }

    static func normalizeHomepage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let plain = WebVPNCodec.fromVpnURL(trimmed) ?? trimmed
        guard let url = URL(string: plain), let host = url.host?.lowercased() else { return plain }
        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let langs: Set<String> = ["zh_CN", "en"]
        let site: String?
        if host == "gr.xjtu.edu.cn" {
            site = segments.drop(while: { $0 == "en" || $0 == "zh_CN" || $0 == "web" }).first
        } else if host == "faculty.xjtu.edu.cn", segments.count >= 2, langs.contains(segments[1]) {
            site = segments.first
        } else {
            site = nil
        }
        if let site,
           !site.hasPrefix("_"),
           site != "system",
           !site.hasSuffix(".jsp"),
           !site.hasSuffix(".htm") {
            return "https://gr.xjtu.edu.cn/\(site)/zh_CN/index.htm"
        }
        return plain
    }

    private static func parseMember(_ row: [String: Any]) -> FacultyMember {
        let directions: [String] = (row["researchDirectionList"] as? [[String: Any]] ?? [])
            .compactMap { ($0["researchDirectionTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank }
        return FacultyMember(
            teacherId: int64Val(row["teacherId"]),
            name: ((row["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            englishName: ((row["ename"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            homepageUrl: normalizeHomepage((row["url"] as? String) ?? ""),
            collegeName: (((row["collegeName"] as? String)?.nilIfBlank) ?? ((row["unit"] as? String) ?? "")).trimmingCharacters(in: .whitespacesAndNewlines),
            proRank: ((row["prorank"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            job: ((row["job"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            discipline: ((row["discipline"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            degree: ((row["degree"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            isDoctoralTutor: intVal(row["doctorTutor"]) == 1,
            isMasterTutor: intVal(row["gtutor"]) == 1,
            profile: (((row["profile"] as? String)?.nilIfBlank) ?? ((row["profileSummary"] as? String) ?? "")).trimmingCharacters(in: .whitespacesAndNewlines),
            researchDirections: directions,
            email: ((row["email"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            phone: (((row["phone"] as? String)?.nilIfBlank) ?? ((row["mobilephone"] as? String) ?? "")).trimmingCharacters(in: .whitespacesAndNewlines),
            officeLocation: ((row["officeLocation"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            address: ((row["address"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            entryTime: ((row["entryTime"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            lastUpdate: ((row["latestUpdate"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static let collegeLiRegex = try? NSRegularExpression(
        pattern: #"<li[^>]*onclick\s*=\s*["'][^"']*selectByCollege\(\s*this\s*,\s*(-?\d+)\s*\)["'][^>]*>([^<]+)<"#,
        options: [.caseInsensitive]
    )

    private static func parseCollegeOptions(from html: String) -> [FacultyOption] {
        guard let regex = collegeLiRegex else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var seen = Set<Int>()
        var options: [FacultyOption] = []
        for match in regex.matches(in: html, range: range) {
            guard let idRange = Range(match.range(at: 1), in: html),
                  let textRange = Range(match.range(at: 2), in: html),
                  let id = Int(html[idRange]) else { continue }
            let rawText = String(html[textRange])
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var depth = 0
            var idx = rawText.startIndex
            while idx < rawText.endIndex {
                let ch = rawText[idx]
                if ch == "|" || ch == "-" || ch.isWhitespace {
                    if ch == "-" { depth += 1 }
                    idx = rawText.index(after: idx)
                } else {
                    break
                }
            }
            let name = String(rawText[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(id).inserted else { continue }
            options.append(FacultyOption(id: id, name: name, depth: depth))
        }
        return options
    }

    private static func intVal(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func int64Val(_ any: Any?) -> Int64 {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber { return n.int64Value }
        if let s = any as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }
}

@MainActor
final class FacultyStore: ObservableObject {
    @Published private(set) var members: [FacultyMember] = []
    @Published private(set) var colleges: [FacultyOption] = []
    @Published private(set) var total = 0
    @Published private(set) var currentPage = 1
    @Published private(set) var totalPages = 1
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published var errorMessage: String?

    @Published var searchByDirection = false
    @Published var queryText = ""
    @Published var selectedCollegeId: Int = 0
    @Published var tutorFilter: FacultyTutorFilter = .all

    private let api = FacultyAPI()
    private var requestGeneration = 0

    var canLoadMore: Bool {
        currentPage < totalPages && !isLoading && !isLoadingMore
    }

    func prepareInitialLoad() async {
        if colleges.isEmpty {
            if let fetched = try? await api.loadColleges() {
                colleges = fetched
            }
        }
        if members.isEmpty {
            await search(reset: true)
        }
    }

    func search(reset: Bool = true) async {
        requestGeneration += 1
        let gen = requestGeneration
        if reset {
            currentPage = 1
            isLoading = true
        } else {
            isLoadingMore = true
        }
        errorMessage = nil
        defer {
            if gen == requestGeneration {
                isLoading = false
                isLoadingMore = false
            }
        }

        let nextPage = reset ? 1 : currentPage + 1
        let cleanQuery = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = searchByDirection ? "" : cleanQuery
        let dir = searchByDirection ? cleanQuery : ""

        do {
            let res = try await api.search(
                name: name,
                researchDirection: dir,
                collegeId: selectedCollegeId,
                tutorFilter: tutorFilter,
                page: nextPage
            )
            guard gen == requestGeneration else { return }
            total = res.total
            totalPages = res.totalPages
            currentPage = nextPage
            if reset {
                members = res.members
            } else {
                var seen = Set(members.map(\.teacherId))
                for m in res.members where seen.insert(m.teacherId).inserted {
                    members.append(m)
                }
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == requestGeneration else { return }
            errorMessage = "查询教师信息失败：\(error.localizedDescription)"
        }
    }
}

struct FacultySearchView: View {
    @ObservedObject var facultyStore: FacultyStore
    @State private var selectedMember: FacultyMember?

    private var selectedCollegeName: String {
        if facultyStore.selectedCollegeId == 0 { return "全部学院" }
        return facultyStore.colleges.first(where: { $0.id == facultyStore.selectedCollegeId })?.name ?? "已选学院"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("检索方式", selection: $facultyStore.searchByDirection) {
                        Text("按教师姓名").tag(false)
                        Text("按研究方向").tag(true)
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            TextField(
                                facultyStore.searchByDirection ? "输入研究方向关键词（如：人工智能）" : "输入教师姓名（如：张）",
                                text: $facultyStore.queryText
                            )
                            .submitLabel(.search)
                            .onSubmit {
                                Task { await facultyStore.search(reset: true) }
                            }
                            if !facultyStore.queryText.isEmpty {
                                Button {
                                    facultyStore.queryText = ""
                                    Task { await facultyStore.search(reset: true) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(Color.campusMuted)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("清空关键词")
                            }
                        }
                        .padding(10)
                        .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))

                        Button {
                            Task { await facultyStore.search(reset: true) }
                        } label: {
                            Text("检索")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Color.campusBlue, in: Capsule())
                        }
                    }

                    HStack(spacing: 8) {
                        Menu {
                            Button("全部学院") {
                                facultyStore.selectedCollegeId = 0
                                Task { await facultyStore.search(reset: true) }
                            }
                            ForEach(facultyStore.colleges) { opt in
                                Button(opt.depth > 1 ? "  \(opt.name)" : opt.name) {
                                    facultyStore.selectedCollegeId = opt.id
                                    Task { await facultyStore.search(reset: true) }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "building.columns")
                                    .font(.caption)
                                Text(selectedCollegeName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.campusBlue.opacity(0.09), in: Capsule())
                        }

                        Spacer(minLength: 4)

                        ForEach(FacultyTutorFilter.allCases) { f in
                            let active = facultyStore.tutorFilter == f
                            Button {
                                facultyStore.tutorFilter = f
                                Task { await facultyStore.search(reset: true) }
                            } label: {
                                Text(f.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(active ? Color.white : Color.campusInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(active ? Color.campusBlue : Color.campusCanvas, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .campusCard()

                HStack {
                    SectionTitle(
                        title: "教师名录",
                        subtitle: facultyStore.total > 0 ? "匹配共 \(facultyStore.total) 位教师" : "官方主页免登录检索"
                    )
                    Spacer()
                    if facultyStore.isLoading { ProgressView().controlSize(.small) }
                }

                if let err = facultyStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if facultyStore.isLoading && facultyStore.members.isEmpty {
                    ProgressView("正在检索教师主页…").frame(maxWidth: .infinity).padding(28)
                } else if facultyStore.members.isEmpty {
                    EmptyState(icon: "person.2.slash", title: "没有匹配的教师记录", detail: "换个姓名、研究方向或学院筛选条件试试看。")
                } else {
                    ForEach(facultyStore.members) { member in
                        Button {
                            selectedMember = member
                        } label: {
                            teacherCard(member)
                        }
                        .buttonStyle(.plain)
                    }

                    if facultyStore.canLoadMore {
                        Button {
                            Task { await facultyStore.search(reset: false) }
                        } label: {
                            HStack(spacing: 8) {
                                if facultyStore.isLoadingMore { ProgressView().controlSize(.small) }
                                Text(facultyStore.isLoadingMore ? "正在加载…" : "加载下一页")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color.campusBlue)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.campusBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(facultyStore.isLoadingMore)
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await facultyStore.search(reset: true)
        }
        .onChange(of: facultyStore.searchByDirection) { _, _ in
            if !facultyStore.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Task { await facultyStore.search(reset: true) }
            }
        }
        .task {
            await facultyStore.prepareInitialLoad()
        }
        .sheet(item: $selectedMember) { member in
            FacultyDetailSheet(member: member)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("教师主页")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func teacherCard(_ member: FacultyMember) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(member.name)
                    .font(.headline)
                    .foregroundStyle(Color.campusInk)
                if !member.proRank.isEmpty {
                    Text(member.proRank)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.campusBlue.opacity(0.10), in: Capsule())
                }
                if member.isDoctoralTutor {
                    Text("博导")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.campusPurple)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.campusPurple.opacity(0.10), in: Capsule())
                } else if member.isMasterTutor {
                    Text("硕导")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.campusTeal)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.campusTeal.opacity(0.10), in: Capsule())
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
            }

            let meta = [member.collegeName, member.discipline].filter { !$0.isEmpty }.joined(separator: " · ")
            if !meta.isEmpty {
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                    .lineLimit(1)
            }

            if !member.researchDirections.isEmpty {
                Text("方向：\(member.researchDirections.prefix(3).joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(Color.campusInk.opacity(0.85))
                    .lineLimit(2)
            } else if !member.profile.isEmpty {
                Text(member.profile)
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
                    .lineLimit(2)
            }
        }
        .padding(15)
        .campusCard()
    }
}

private struct FacultyDetailSheet: View {
    let member: FacultyMember
    @Environment(\.dismiss) private var dismiss
    @State private var openHomepageURL: URL?
    @State private var copiedLabel: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(member.name)
                                .font(.title2.bold())
                            if !member.proRank.isEmpty {
                                Text(member.proRank)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.22), in: Capsule())
                            }
                        }
                        if !member.englishName.isEmpty {
                            Text(member.englishName)
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.86))
                        }
                        let tags = [
                            member.collegeName.isEmpty ? nil : member.collegeName,
                            member.isDoctoralTutor ? "博士生导师" : (member.isMasterTutor ? "硕士生导师" : nil),
                            member.discipline.isEmpty ? nil : member.discipline
                        ].compactMap { $0 }
                        if !tags.isEmpty {
                            Text(tags.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.92))
                        }
                    }
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(
                        LinearGradient(
                            colors: [Color.campusTeal, Color.campusBlue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 22)
                    )

                    if let homepage = URL(string: member.homepageUrl), !member.homepageUrl.isEmpty {
                        Button {
                            openHomepageURL = homepage
                        } label: {
                            HStack {
                                Label("打开教师官方个人主页", systemImage: "safari.fill")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption)
                            }
                            .foregroundStyle(Color.white)
                            .padding(15)
                            .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }

                    if let copiedLabel {
                        InlineMessage(text: "已复制：\(copiedLabel)", icon: "checkmark.circle.fill")
                    }

                    if !member.researchDirections.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("研究方向")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Text(member.researchDirections.joined(separator: "；"))
                                .font(.subheadline)
                                .foregroundStyle(Color.campusMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(15)
                        .campusCard()
                    }

                    if !member.profile.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("个人简介")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Text(member.profile)
                                .font(.subheadline)
                                .foregroundStyle(Color.campusInk.opacity(0.9))
                                .lineSpacing(4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(15)
                        .campusCard()
                    }

                    let contacts: [(String, String, String)] = [
                        ("envelope.fill", "电子邮箱", member.email),
                        ("phone.fill", "联系电话", member.phone),
                        ("mappin.and.ellipse", "办公地点", member.officeLocation.isEmpty ? member.address : member.officeLocation)
                    ].filter { !$0.2.isEmpty }

                    if !contacts.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("联系方式")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(contacts, id: \.1) { icon, label, val in
                                HStack(spacing: 10) {
                                    Image(systemName: icon)
                                        .font(.caption)
                                        .foregroundStyle(Color.campusBlue)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(label).font(.caption2).foregroundStyle(Color.campusMuted)
                                        Text(val).font(.caption.weight(.medium)).foregroundStyle(Color.campusInk)
                                    }
                                    Spacer()
                                    Button {
                                        UIPasteboard.general.string = val
                                        copiedLabel = val
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                }
                            }
                        }
                        .padding(15)
                        .campusCard()
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("教师名片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: Binding(
                get: { openHomepageURL != nil },
                set: { if !$0 { openHomepageURL = nil } }
            )) {
                if let url = openHomepageURL {
                    SharedSessionWebSheet(url: url, title: "\(member.name) · 个人主页")
                }
            }
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
