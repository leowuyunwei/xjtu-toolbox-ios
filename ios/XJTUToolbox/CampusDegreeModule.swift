import Foundation
import SwiftUI
import UIKit
import WebKit

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Curriculum Plan & Graduation Credit Audit Models

enum DegreeCourseStatus: String, CaseIterable {
    case passed
    case failed
    case notTaken
    case inProgress
    case other

    var label: String {
        switch self {
        case .passed: "已通过"
        case .failed: "未通过"
        case .notTaken: "未修读"
        case .inProgress: "在修"
        case .other: "其他"
        }
    }

    var color: Color {
        switch self {
        case .passed: Color.campusGreen
        case .failed: Color.campusPink
        case .notTaken: Color.campusMuted
        case .inProgress: Color.campusBlue
        case .other: Color.campusOrange
        }
    }
}

struct DegreeCourseItem: Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let credit: Double
    var status: DegreeCourseStatus
    var statusText: String
    var score: String?
    var term: String?
    var plannedTerm: String?
    var substitute: String?
}

struct DegreeGroupNode: Identifiable, Equatable {
    let id: String
    let name: String
    let required: Double
    let minCourses: Int?
    let requirementText: String?
    let earned: Double
    let counted: Double
    let satisfied: Bool
    let officialTaken: Double?
    let officialPassed: Bool?
    let courses: [DegreeCourseItem]
    let children: [DegreeGroupNode]
}

struct DegreeLooseCourseItem: Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let credit: Double
    let passed: Bool
    let score: String?
    let term: String?
    let inProgress: Bool
}

struct DegreePlanSummaryItem: Identifiable, Equatable {
    var id: String { code }
    let code: String
    let name: String
    let college: String
    let grade: String
}

struct DegreeProgressSnapshot: Identifiable, Equatable {
    var id: String { planCode }
    let planCode: String
    let planName: String
    let grade: String?
    let required: Double
    let earned: Double
    let counted: Double
    let officialTaken: Double?
    let officialEarned: Double?
    let calculatedAt: String?
    let notes: String
    let nodes: [DegreeGroupNode]
    let unplaced: [DegreeLooseCourseItem]
    let inProgressCredits: Double
    let inProgressCount: Int
    let warnings: [String]
}

// MARK: - Redirect & Cookie Delegate

private final class DegreeRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        saveCookies(from: response)
        var next = request
        if let nextURL = next.url {
            if let header = cookieJar.cookieHeaderValue(for: nextURL) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
            } else {
                next.setValue(nil, forHTTPHeaderField: "Cookie")
            }
        }
        completionHandler(next)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            saveCookies(from: http)
        }
        completionHandler(.allow)
    }

    private func saveCookies(from http: HTTPURLResponse) {
        guard let url = http.url else { return }
        cookieJar.store(from: http, for: url)
    }
}

// MARK: - Degree Audit API (`jwxt.xjtu.edu.cn/jwapp`)

@MainActor
final class DegreeAuditAPI {
    private static let baseURL = "https://jwxt.xjtu.edu.cn/jwapp"
    private static let planApp = "xsfacx"
    private static let reportApp = "xywccx"
    private static let catalogApp = "qxfacx"
    private static let checkType = "04"

    private let cookieJar = CampusCookieJar()
    private let delegate: DegreeRedirectDelegate
    private let session: URLSession
    private var usingWebVPN = false

    private var lastPlanCode: String?
    private var lastStudentId: String?

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = DegreeRedirectDelegate(cookieJar: cookieJar)
        self.delegate = del
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 35
        self.session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func resetForLogout() {
        lastPlanCode = nil
        lastStudentId = nil
        cookieJar.clear()
    }

    // MARK: - Public Endpoints

    func fetchMyProgress(localGrades: [Grade], localCourses: [Course]) async throws -> DegreeProgressSnapshot {
        await syncCookiesFromSystem()
        do {
            let snap = try await performFetchMyProgress(localGrades: localGrades, localCourses: localCourses)
            persistCampusCookies()
            return snap
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            if await onAttemptSilentCasRenewal?() == true {
                await syncCookiesFromSystem()
                let snap = try await performFetchMyProgress(localGrades: localGrades, localCourses: localCourses)
                persistCampusCookies()
                return snap
            }
            throw CampusAPIError.loginRequired
        }
    }

    func recalculateOfficialReport() async throws -> Bool {
        await syncCookiesFromSystem()
        guard let planCode = lastPlanCode, let studentId = lastStudentId, !planCode.isEmpty, !studentId.isEmpty else {
            throw CampusAPIError.service("请先加载个人培养方案后再发起重算。")
        }

        try await enterApp(Self.reportApp)
        _ = try await postForm(
            app: Self.reportApp,
            path: "sys/xywccx/modules/xywccx/bysc.do",
            fields: [
                ("PYFADM", planCode),
                ("BYNJDM", "-"),
                ("SCLBDM", Self.checkType),
                ("XH", studentId)
            ]
        )

        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let progressRoot = try await postForm(
                app: Self.reportApp,
                path: "sys/xywccx/modules/xywccx/byscjd.do",
                fields: [("ZXJDKEY", "BYSC_\(studentId)")]
            )
            if let row = Self.extractRows(from: progressRoot, module: "byscjd").first {
                let done = Self.doubleScalar(row["YWCS"]) ?? 0
                let total = Self.doubleScalar(row["ZS"]) ?? 0
                if total > 0 && done >= total {
                    persistCampusCookies()
                    return true
                }
            }
        }
        persistCampusCookies()
        return false
    }

    func searchCampusPlans(keyword: String, grade: String) async throws -> [DegreePlanSummaryItem] {
        await syncCookiesFromSystem()
        try await enterApp(Self.catalogApp)

        var setting: [Any] = []
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyword.isEmpty {
            setting.append([
                [
                    "name": "PYFAMC",
                    "value": trimmedKeyword,
                    "builder": "include",
                    "linkOpt": "OR"
                ]
            ])
        }
        let trimmedGrade = grade.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedGrade.isEmpty {
            setting.append([
                "name": "NJDM",
                "linkOpt": "AND",
                "builder": "equal",
                "value": trimmedGrade
            ])
        }
        setting.append(["name": "FAZTDM", "linkOpt": "AND", "builder": "equal", "value": "99"])
        setting.append(["name": "XDLXDM", "linkOpt": "AND", "builder": "equal", "value": "01"])

        let settingData = try JSONSerialization.data(withJSONObject: setting)
        let settingString = String(data: settingData, encoding: .utf8) ?? "[]"

        let root = try await postForm(
            app: Self.catalogApp,
            path: "sys/qxfacx/modules/pyfacxepg/qxpyfacxzl.do",
            fields: [
                ("querySetting", settingString),
                ("*order", "-NJDM,+DWDM,+ZYDM"),
                ("pageSize", "40"),
                ("pageNumber", "1")
            ]
        )
        persistCampusCookies()

        return Self.extractRows(from: root, module: "qxpyfacxzl").compactMap { row in
            guard let code = Self.scalarString(row["PYFADM"])?.nilIfBlank else { return nil }
            return DegreePlanSummaryItem(
                code: code,
                name: Self.scalarString(row["PYFAMC"])?.nilIfBlank ?? code,
                college: Self.scalarString(row["DWDM_DISPLAY"]) ?? "",
                grade: Self.scalarString(row["NJDM"]) ?? ""
            )
        }
    }

    func fetchOtherPlan(
        _ plan: DegreePlanSummaryItem,
        localGrades: [Grade],
        localCourses: [Course]
    ) async throws -> DegreeProgressSnapshot {
        await syncCookiesFromSystem()
        try await enterApp(Self.catalogApp)

        let byPlan = [("PYFADM", plan.code)]
        let detail = try? await postForm(app: Self.catalogApp, path: "sys/jwpubapp/modules/pyfa/qxpyfacx.do", fields: byPlan)
        let detailRow = detail.flatMap { Self.extractRows(from: $0, module: "qxpyfacx").first }
        let groupsRoot = try await postForm(app: Self.catalogApp, path: "sys/jwpubapp/modules/pyfa/kzcx.do", fields: byPlan)
        let coursesRoot = try await postForm(app: Self.catalogApp, path: "sys/jwpubapp/modules/pyfa/kzkccx.do", fields: byPlan)

        let notes = Self.extractNotes(from: detailRow)
        let required = Self.doubleScalar(detailRow?["ZSYQXF"])
        persistCampusCookies()

        return Self.buildSnapshot(
            planCode: plan.code,
            planName: plan.name,
            grade: plan.grade.nilIfBlank,
            requiredCredits: required,
            notes: notes,
            groups: Self.extractRows(from: groupsRoot, module: "kzcx"),
            courses: Self.extractRows(from: coursesRoot, module: "kzkccx"),
            reportData: nil,
            localGrades: localGrades,
            localCourses: localCourses
        )
    }

    // MARK: - Private Workflow

    private func performFetchMyProgress(localGrades: [Grade], localCourses: [Course]) async throws -> DegreeProgressSnapshot {
        try await enterApp(Self.planApp)
        let planRoot = try await postForm(app: Self.planApp, path: "sys/xsfacx/modules/pyfacxepg/grpyfacx.do", fields: [])
        let planRows = Self.extractRows(from: planRoot, module: "grpyfacx")
        guard let planRow = planRows.first(where: { Self.scalarString($0["XDLXDM"]) == "01" }) ?? planRows.first,
              let planCode = Self.scalarString(planRow["PYFADM"])?.nilIfBlank else {
            throw CampusAPIError.service("未查询到您的主修培养方案。")
        }

        let planName = Self.scalarString(planRow["PYFAMC"])?.nilIfBlank ?? "本科培养方案"
        let requiredCredits = Self.doubleScalar(planRow["ZSYQXF"])
        let gradeText = Self.scalarString(planRow["XZNJ"])?.nilIfBlank
        let studentId = Self.scalarString(planRow["XH"]) ?? ""
        let studentName = Self.scalarString(planRow["XM"]) ?? ""
        lastPlanCode = planCode
        lastStudentId = studentId

        let byPlan = [("PYFADM", planCode)]
        let groupsRoot = try await postForm(app: Self.planApp, path: "sys/jwpubapp/modules/pyfa/kzcx.do", fields: byPlan)
        let coursesRoot = try await postForm(app: Self.planApp, path: "sys/jwpubapp/modules/pyfa/kzkccx.do", fields: byPlan)

        let notesRoot = try? await postForm(app: Self.planApp, path: "sys/jwpubapp/modules/pyfa/qxpyfacx.do", fields: byPlan)
        let notes = Self.extractNotes(from: notesRoot.flatMap { Self.extractRows(from: $0, module: "qxpyfacx").first })

        var reportData: [String: Any]?
        if !studentId.isEmpty {
            reportData = try? await fetchOfficialReport(
                studentId: studentId,
                studentName: studentName,
                planCode: planCode,
                planName: planName
            )
        }

        return Self.buildSnapshot(
            planCode: planCode,
            planName: planName,
            grade: gradeText,
            requiredCredits: requiredCredits,
            notes: notes,
            groups: Self.extractRows(from: groupsRoot, module: "kzcx"),
            courses: Self.extractRows(from: coursesRoot, module: "kzkccx"),
            reportData: reportData,
            localGrades: localGrades,
            localCourses: localCourses
        )
    }

    private func fetchOfficialReport(
        studentId: String,
        studentName: String,
        planCode: String,
        planName: String
    ) async throws -> [String: Any]? {
        try await enterApp(Self.reportApp)
        let paramObj: [String: Any] = [
            "fromPage": "grxyjcbg",
            "XH": studentId,
            "XM": studentName,
            "PYFADM": planCode,
            "PYFAMC": planName,
            "BYNJDM": "-",
            "SCLBDM": Self.checkType
        ]
        let paramData = try JSONSerialization.data(withJSONObject: paramObj)
        let paramStr = String(data: paramData, encoding: .utf8) ?? "{}"
        let root = try await postForm(
            app: Self.reportApp,
            path: "sys/xywccx/api/grbg/queryXyzhbx.do",
            fields: [("requestParamStr", paramStr)]
        )
        guard Self.scalarString(root["code"]) == "0" else { return nil }
        return root["data"] as? [String: Any]
    }

    private func enterApp(_ app: String) async throws {
        if let userJSON = try? await getJSON(path: "sys/homeapp/api/home/currentUser.do"),
           let datas = userJSON["datas"] as? [String: Any],
           let groups = datas["userGroups"] as? [[String: Any]],
           let student = groups.first(where: { Self.scalarString($0["roleName"]) == "学生" }),
           let roleId = Self.scalarString(student["roleId"])?.nilIfBlank {
            let isCurrent = (student["currentRole"] as? Bool) ?? false
            if !isCurrent {
                _ = try? await postForm(
                    app: "homeapp",
                    path: "sys/homeapp/api/home/changeAppRole.do",
                    fields: [("appRole", roleId)]
                )
            }
            _ = try? await postForm(
                app: app,
                path: "sys/jwpubapp/pub/setJwCommonAppRole.do",
                fields: [("ROLEID", roleId)]
            )
        }
        _ = try await rawRequest(
            path: "sys/\(app)/*default/index.do",
            method: "GET",
            referer: "\(Self.baseURL)/sys/homeapp/*default/index.do",
            fields: nil
        )
    }

    // MARK: - HTTP Transport

    private func getJSON(path: String) async throws -> [String: Any] {
        let data = try await rawRequest(
            path: path,
            method: "GET",
            referer: "\(Self.baseURL)/sys/homeapp/*default/index.do",
            fields: nil
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("教务接口 \(path) 响应格式异常")
        }
        return json
    }

    private func postForm(app: String, path: String, fields: [(String, String)]) async throws -> [String: Any] {
        let data = try await rawRequest(
            path: path,
            method: "POST",
            referer: "\(Self.baseURL)/sys/\(app)/*default/index.do",
            fields: fields
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("教务接口 \(path) 响应格式异常")
        }
        return json
    }

    private func rawRequest(
        path: String,
        method: String,
        referer: String,
        fields: [(String, String)]?
    ) async throws -> Data {
        let plain = "\(Self.baseURL)/\(path)"
        let target = usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
        guard let url = URL(string: target) else {
            throw CampusAPIError.service("教务请求地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue(usingWebVPN ? WebVPNCodec.toVpnURL(referer) : referer, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let fields {
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = Self.formEncoded(fields).data(using: .utf8)
        }
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            if status == 401 || status == 403 {
                throw CampusAPIError.loginRequired
            }
            if let finalHost = http?.url?.host?.lowercased(), finalHost.contains("login.xjtu.edu.cn") {
                throw CampusAPIError.loginRequired
            }
            if status >= 500 {
                throw CampusAPIError.service("教务系统暂不可用（HTTP \(status)）")
            }
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               text.hasPrefix("<"),
               (text.contains("id=\"fm1\"") || text.contains("login.xjtu.edu.cn") || text.contains("统一身份认证")) {
                throw CampusAPIError.loginRequired
            }
            return data
        } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
            usingWebVPN = true
            return try await rawRequest(path: path, method: method, referer: referer, fields: fields)
        }
    }

    // MARK: - Tree Builder (Ported from `DegreeModels.kt`)

    private final class DraftNode {
        let id: String
        var name: String
        var required: Double
        var minCourses: Int?
        var requirementText: String?
        var officialTaken: Double?
        var officialPassed: Bool?
        var courses: [String: DegreeCourseItem] = [:]
        var children: [DraftNode] = []

        init(id: String, name: String, required: Double, minCourses: Int?, requirementText: String?) {
            self.id = id
            self.name = name
            self.required = required
            self.minCourses = minCourses
            self.requirementText = requirementText
        }
    }

    private static func buildSnapshot(
        planCode: String,
        planName: String,
        grade: String?,
        requiredCredits: Double?,
        notes: String,
        groups: [[String: Any]],
        courses: [[String: Any]],
        reportData: [String: Any]?,
        localGrades: [Grade],
        localCourses: [Course]
    ) -> DegreeProgressSnapshot {
        var warnings: [String] = []
        var drafts: [String: DraftNode] = [:]
        var groupOrder: [String] = []

        for g in groups {
            guard let id = scalarString(g["KZH"])?.nilIfBlank else { continue }
            let name = scalarString(g["KZM"])?.nilIfBlank
                ?? scalarString(g["KCLBDM_DISPLAY"])?.nilIfBlank
                ?? "未命名课组"
            let req = doubleScalar(g["ZSXDXF"]) ?? 0.0
            let minC = doubleScalar(g["ZSXDMS"]).map { Int($0) }
            let reqText = plainHTML(scalarString(g["XDYQ"]))
            if drafts[id] == nil { groupOrder.append(id) }
            drafts[id] = DraftNode(id: id, name: name, required: req, minCourses: minC, requirementText: reqText)
        }

        var roots: [DraftNode] = []
        for id in groupOrder {
            guard let draft = drafts[id],
                  let g = groups.first(where: { scalarString($0["KZH"])?.nilIfBlank == id }) else { continue }
            let parentId = scalarString(g["FKZH"])?.nilIfBlank
            if let parentId, parentId != "-1", let parent = drafts[parentId], parent !== draft {
                parent.children.append(draft)
            } else {
                roots.append(draft)
            }
        }

        // Break any cycles safely
        var reached = Set<String>()
        func mark(_ node: DraftNode) {
            guard reached.insert(node.id).inserted else { return }
            for child in node.children { mark(child) }
        }
        for r in roots { mark(r) }
        for id in groupOrder {
            guard let node = drafts[id], !reached.contains(id) else { continue }
            for otherId in groupOrder {
                drafts[otherId]?.children.removeAll { $0 === node }
            }
            roots.append(node)
            mark(node)
        }

        func ensureUnknownGroup() -> DraftNode {
            if let existing = drafts["_unknown"] { return existing }
            let unk = DraftNode(id: "_unknown", name: "未归类课程", required: 0.0, minCourses: nil, requirementText: nil)
            drafts["_unknown"] = unk
            groupOrder.append("_unknown")
            roots.append(unk)
            return unk
        }

        func keyOf(code: String, name: String) -> String {
            let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return trimmedCode.isEmpty ? "NAME:\(name.trimmingCharacters(in: .whitespacesAndNewlines))" : trimmedCode
        }

        for row in courses {
            let item = parseCourse(row)
            let groupId = scalarString(row["KZH"])?.nilIfBlank
            let target = groupId.flatMap { drafts[$0] } ?? ensureUnknownGroup()
            target.courses[keyOf(code: item.code, name: item.name)] = item
        }

        // Merge official report (`fanbx` / `fawbx`)
        let top = reportData?["fanbx"] as? [String: Any]
        let calculatedAt = scalarString(reportData?["calculatedTime"])?.nilIfBlank

        func mergeReportNode(_ nodeDict: [String: Any], parent: DraftNode?) {
            guard let id = scalarString(nodeDict["courseGroupId"])?.nilIfBlank else { return }
            let draft: DraftNode
            if let existing = drafts[id] {
                draft = existing
            } else {
                let created = DraftNode(
                    id: id,
                    name: scalarString(nodeDict["courseCategoryName"])?.nilIfBlank ?? "未命名课组",
                    required: doubleScalar(nodeDict["creditsRequired"]) ?? 0.0,
                    minCourses: nil,
                    requirementText: nil
                )
                drafts[id] = created
                groupOrder.append(id)
                if let parent { parent.children.append(created) } else { roots.append(created) }
                draft = created
            }

            if let official = doubleScalar(nodeDict["creditsRequired"]), abs(official - draft.required) > 0.01 {
                warnings.append("「\(draft.name)」培养方案要求 \(formatCredits(draft.required)) 学分，官方报告显示 \(formatCredits(official))")
            }
            draft.officialTaken = doubleScalar(nodeDict["creditsTaken"])
            if let sftg = scalarString(nodeDict["sftg"]) {
                draft.officialPassed = (sftg == "1")
            }
            if let dataRows = nodeDict["data"] as? [[String: Any]] {
                for r in dataRows {
                    var parsed = parseCourse(r)
                    let key = keyOf(code: parsed.code, name: parsed.name)
                    if let prev = draft.courses[key] {
                        if parsed.credit <= 0 {
                            parsed = DegreeCourseItem(
                                id: parsed.id,
                                code: parsed.code,
                                name: parsed.name,
                                credit: prev.credit,
                                status: parsed.status,
                                statusText: parsed.statusText,
                                score: parsed.score ?? prev.score,
                                term: parsed.term ?? prev.term,
                                plannedTerm: parsed.plannedTerm ?? prev.plannedTerm,
                                substitute: parsed.substitute ?? prev.substitute
                            )
                        }
                    }
                    draft.courses[key] = parsed
                }
            }
            if let children = nodeDict["children"] as? [[String: Any]] {
                for child in children {
                    mergeReportNode(child, parent: draft)
                }
            }
        }

        if let topChildren = top?["children"] as? [[String: Any]] {
            for child in topChildren {
                mergeReportNode(child, parent: nil)
            }
        }

        // Overlay local grades (best attempt per course)
        let groupedGrades = Dictionary(grouping: localGrades) { keyOf(code: $0.courseCode, name: $0.name) }
        var bestGrades: [String: Grade] = [:]
        for (key, attempts) in groupedGrades {
            if let best = attempts.first(where: { $0.passed }) ?? attempts.max(by: { $0.termCode < $1.termCode }) {
                bestGrades[key] = best
            }
        }

        var placedKeys = Set<String>()
        for (key, g) in bestGrades {
            if let draft = groupOrder.compactMap({ drafts[$0] }).first(where: { $0.courses[key] != nil }),
               var item = draft.courses[key] {
                if item.status != .passed {
                    item.status = g.passed ? .passed : .failed
                    item.statusText = g.passed ? "通过" : "未通过"
                    item.score = g.score
                    item.term = g.termCode
                }
                draft.courses[key] = item
                placedKeys.insert(key)
                continue
            }

            let trimmedName = g.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                for id in groupOrder {
                    guard let draft = drafts[id] else { continue }
                    if let hit = draft.courses.first(where: { $0.value.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedName }) {
                        var item = hit.value
                        if item.status != .passed {
                            item.status = g.passed ? .passed : .failed
                            item.statusText = g.passed ? "通过" : "未通过"
                            item.score = g.score
                            item.term = g.termCode
                            draft.courses[hit.key] = item
                        }
                        placedKeys.insert(key)
                        break
                    }
                }
            }
        }

        var loose: [String: DegreeLooseCourseItem] = [:]
        if let fawbx = reportData?["fawbx"] as? [[String: Any]] {
            for row in fawbx {
                let code = scalarString(row["courseId"]) ?? ""
                let name = scalarString(row["courseName"]) ?? ""
                let key = keyOf(code: code, name: name)
                loose[key] = DegreeLooseCourseItem(
                    id: key,
                    code: code,
                    name: name,
                    credit: doubleScalar(row["credit"]) ?? 0.0,
                    passed: scalarString(row["passed"]) == "true",
                    score: scalarString(row["point"]),
                    term: scalarString(row["pointSchoolYearTermCode"]),
                    inProgress: false
                )
            }
        }

        for (key, g) in bestGrades where !placedKeys.contains(key) {
            loose[key] = DegreeLooseCourseItem(
                id: key,
                code: g.courseCode,
                name: g.name,
                credit: g.credits,
                passed: g.passed,
                score: g.score,
                term: g.termCode,
                inProgress: false
            )
        }

        var passedKeysInTree = Set<String>()
        for id in groupOrder {
            guard let draft = drafts[id] else { continue }
            for (k, c) in draft.courses where c.status == .passed {
                passedKeysInTree.insert(k)
            }
        }
        for k in passedKeysInTree {
            loose.removeValue(forKey: k)
        }

        // Map general-education courses (`CORE*` / `GNED*`) into matching 通识 groups
        func findGenEdGroup(code: String) -> DraftNode? {
            let upper = code.uppercased()
            let word: String
            if upper.hasPrefix("CORE") {
                word = "核心"
            } else if upper.hasPrefix("GNED") {
                word = "选修"
            } else {
                return nil
            }
            return groupOrder.compactMap { drafts[$0] }.first { $0.name.contains("通识") && $0.name.contains(word) }
        }

        for (key, item) in Array(loose) {
            guard let group = findGenEdGroup(code: item.code) else { continue }
            group.courses[key] = DegreeCourseItem(
                id: key,
                code: item.code,
                name: item.name,
                credit: item.credit,
                status: item.passed ? .passed : .failed,
                statusText: item.passed ? "通过" : "未通过",
                score: item.score,
                term: item.term,
                plannedTerm: nil,
                substitute: nil
            )
            loose.removeValue(forKey: key)
        }

        // Overlay current-semester courses as `inProgress` if not yet graded
        var seenCurrentKeys = Set<String>()
        for cur in localCourses {
            let key = keyOf(code: cur.courseCode, name: cur.name)
            guard seenCurrentKeys.insert(key).inserted else { continue }
            let trimmedName = cur.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let attempts = localGrades.filter {
                keyOf(code: $0.courseCode, name: $0.name) == key
                    || (!trimmedName.isEmpty && $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedName)
            }
            if attempts.contains(where: { $0.passed || $0.termCode == cur.termCode }) { continue }

            var placedInProgress = false
            for id in groupOrder {
                guard let draft = drafts[id] else { continue }
                if let matchKey = (draft.courses[key] != nil ? key : draft.courses.first(where: {
                    !trimmedName.isEmpty && $0.value.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedName
                })?.key),
                   var known = draft.courses[matchKey] {
                    if known.status != .passed {
                        known.status = .inProgress
                        known.statusText = "在修"
                        known.term = cur.termCode
                        draft.courses[matchKey] = known
                    }
                    placedInProgress = true
                    break
                }
            }
            if !placedInProgress {
                if let group = findGenEdGroup(code: cur.courseCode) {
                    group.courses[key] = DegreeCourseItem(
                        id: key,
                        code: cur.courseCode,
                        name: cur.name,
                        credit: 0.0,
                        status: .inProgress,
                        statusText: "在修",
                        score: nil,
                        term: cur.termCode,
                        plannedTerm: nil,
                        substitute: nil
                    )
                } else {
                    loose[key] = DegreeLooseCourseItem(
                        id: key,
                        code: cur.courseCode,
                        name: cur.name,
                        credit: 0.0,
                        passed: false,
                        score: nil,
                        term: cur.termCode,
                        inProgress: true
                    )
                }
            }
        }

        // Bottom-up credit computation (no double-counting same course key)
        var countedKeys = Set<String>()
        func finish(_ d: DraftNode) -> DegreeGroupNode {
            let children = d.children.map { finish($0) }
            let sortedCourses = d.courses.values.sorted { lhs, rhs in
                if lhs.status != rhs.status { return statusSortOrder(lhs.status) < statusSortOrder(rhs.status) }
                return lhs.name < rhs.name
            }
            var ownEarned = 0.0
            var passedCourseCount = 0
            for (k, c) in d.courses where c.status == .passed {
                passedCourseCount += 1
                if countedKeys.insert(k).inserted {
                    ownEarned += c.credit
                }
            }
            let earned = ownEarned + children.reduce(0.0) { $0 + $1.counted }
            let counted = d.required > 0 ? min(earned, d.required) : earned
            let enoughCredits = d.required <= 0 || earned + 0.001 >= d.required
            let enoughCourses = d.minCourses.map { passedCourseCount >= $0 } ?? true
            let satisfied = enoughCredits && enoughCourses && children.allSatisfy { $0.satisfied }

            return DegreeGroupNode(
                id: d.id,
                name: d.name,
                required: d.required,
                minCourses: d.minCourses,
                requirementText: d.requirementText,
                earned: earned,
                counted: counted,
                satisfied: satisfied,
                officialTaken: d.officialTaken,
                officialPassed: d.officialPassed,
                courses: sortedCourses,
                children: children
            )
        }

        let nodes = roots.map { finish($0) }
        let totalEarned = nodes.reduce(0.0) { $0 + $1.counted }
        let totalRequired = requiredCredits
            ?? doubleScalar(top?["creditsRequired"])
            ?? nodes.reduce(0.0) { $0 + $1.required }

        let allFlat = flatten(nodes: nodes)
        let inProgressInTree = allFlat.flatMap { $0.courses }.filter { $0.status == .inProgress }
        let inProgressLoose = loose.values.filter { $0.inProgress }
        let inProgressCredits = inProgressInTree.reduce(0.0) { $0 + $1.credit }
        let inProgressCount = inProgressInTree.count + inProgressLoose.count

        return DegreeProgressSnapshot(
            planCode: planCode,
            planName: planName,
            grade: grade,
            required: totalRequired,
            earned: totalEarned,
            counted: totalRequired > 0 ? min(totalEarned, totalRequired) : totalEarned,
            officialTaken: doubleScalar(top?["creditsTaken"]),
            officialEarned: doubleScalar(top?["creditsEarned"]),
            calculatedAt: calculatedAt,
            notes: notes,
            nodes: nodes,
            unplaced: loose.values.sorted { $0.name < $1.name },
            inProgressCredits: inProgressCredits,
            inProgressCount: inProgressCount,
            warnings: warnings
        )
    }

    private static func flatten(nodes: [DegreeGroupNode]) -> [DegreeGroupNode] {
        var out: [DegreeGroupNode] = []
        for node in nodes {
            out.append(node)
            out.append(contentsOf: flatten(nodes: node.children))
        }
        return out
    }

    private static func statusSortOrder(_ status: DegreeCourseStatus) -> Int {
        switch status {
        case .failed: 0
        case .inProgress: 1
        case .notTaken: 2
        case .other: 3
        case .passed: 4
        }
    }

    private static func parseCourse(_ row: [String: Any]) -> DegreeCourseItem {
        let code = scalarString(row["KCH"]) ?? ""
        let name = scalarString(row["KCM"]) ?? ""
        let credit = doubleScalar(row["XF"]) ?? 0.0
        let zt = scalarString(row["ZT"])
        let ztDisplay = scalarString(row["ZT_DISPLAY"]) ?? ""

        let status: DegreeCourseStatus
        if zt == "01" {
            status = .passed
        } else if zt == "02" {
            status = .failed
        } else if zt == nil || zt?.isEmpty == true {
            status = .notTaken
        } else if ztDisplay.contains("未修") {
            status = .notTaken
        } else {
            status = .other
        }

        let stableID = "\(code)-\(name)-\(credit)"
        return DegreeCourseItem(
            id: stableID,
            code: code,
            name: name.isEmpty ? code : name,
            credit: credit,
            status: status,
            statusText: ztDisplay.isEmpty ? status.label : ztDisplay,
            score: scalarString(row["CJ"])?.nilIfBlank,
            term: scalarString(row["CJXNXQDM"])?.nilIfBlank ?? scalarString(row["XKXNXQDM"])?.nilIfBlank,
            plannedTerm: scalarString(row["JHXNXQDM"])?.nilIfBlank ?? scalarString(row["XNXQ"])?.nilIfBlank,
            substitute: scalarString(row["TDKCM"])?.nilIfBlank
        )
    }

    private static func formatCredits(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    private static func extractNotes(from row: [String: Any]?) -> String {
        guard let row else { return "" }
        return ["KZZD1", "KZZD2", "FATS", "XDYQ"]
            .compactMap { plainHTML(scalarString(row[$0])) }
            .joined(separator: "\n")
    }

    private static func plainHTML(_ html: String?) -> String? {
        guard let html = html?.nilIfBlank else { return nil }
        return html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
    }

    private static func extractRows(from root: [String: Any], module: String) -> [[String: Any]] {
        guard let datas = root["datas"] as? [String: Any],
              let mod = datas[module] as? [String: Any],
              let rows = mod["rows"] as? [[String: Any]] else {
            return []
        }
        return rows
    }

    private static func shouldFallbackWebVPN(_ err: URLError) -> Bool {
        switch err.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private static func formEncoded(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/?:")
        return pairs.map { key, value in
            let ek = (key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)
                .replacingOccurrences(of: "%20", with: "+")
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
                .replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCampusCookies() {
        let all = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !all.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(all))
    }

    private static func scalarString(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s == "null" ? nil : s }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    private static func doubleScalar(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

// MARK: - Store

@MainActor
final class DegreeAuditStore: ObservableObject {
    @Published private(set) var progress: DegreeProgressSnapshot?
    @Published private(set) var searchResults: [DegreePlanSummaryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isRecalculating = false
    @Published private(set) var isSearchingPlans = false
    @Published private(set) var isLoadingOtherPlan = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var comparedPlanSnapshot: DegreeProgressSnapshot?

    let api = DegreeAuditAPI()
    private var loadGeneration = 0
    private var sessionGeneration = 0
    private var searchGeneration = 0
    private var compareGeneration = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        loadGeneration += 1
        sessionGeneration += 1
        searchGeneration += 1
        compareGeneration += 1
        api.resetForLogout()
        progress = nil
        searchResults = []
        comparedPlanSnapshot = nil
        isLoading = false
        isRecalculating = false
        isSearchingPlans = false
        isLoadingOtherPlan = false
        requiresLogin = false
        errorMessage = nil
        infoMessage = nil
    }

    func load(force: Bool = false, localGrades: [Grade], localCourses: [Course]) async {
        if !force && progress != nil { return }
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let snap = try await api.fetchMyProgress(localGrades: localGrades, localCourses: localCourses)
            guard gen == loadGeneration else { return }
            progress = snap
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看培养方案与学分核查。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func recalculate(localGrades: [Grade], localCourses: [Course]) async {
        guard !isRecalculating else { return }
        let sessionGen = sessionGeneration
        isRecalculating = true
        errorMessage = nil
        infoMessage = nil
        defer { if sessionGen == sessionGeneration { isRecalculating = false } }

        do {
            let finished = try await api.recalculateOfficialReport()
            guard sessionGen == sessionGeneration else { return }
            infoMessage = finished ? "官方学业完成报告已重算完成。" : "重算请求已提交，稍后下拉刷新即可查看最新官方报告。"
            await load(force: true, localGrades: localGrades, localCourses: localCourses)
            guard sessionGen == sessionGeneration else { return }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func searchPlans(keyword: String, grade: String) async {
        searchGeneration += 1
        let gen = searchGeneration
        isSearchingPlans = true
        errorMessage = nil
        defer { if gen == searchGeneration { isSearchingPlans = false } }

        do {
            let results = try await api.searchCampusPlans(keyword: keyword, grade: grade)
            guard gen == searchGeneration else { return }
            searchResults = results
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func comparePlan(_ plan: DegreePlanSummaryItem, localGrades: [Grade], localCourses: [Course]) async {
        compareGeneration += 1
        let gen = compareGeneration
        isLoadingOtherPlan = true
        errorMessage = nil
        defer { if gen == compareGeneration { isLoadingOtherPlan = false } }

        do {
            let snapshot = try await api.fetchOtherPlan(
                plan,
                localGrades: localGrades,
                localCourses: localCourses
            )
            guard gen == compareGeneration else { return }
            comparedPlanSnapshot = snapshot
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == compareGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Views

struct DegreeAuditView: View {
    @ObservedObject var degreeStore: DegreeAuditStore
    @EnvironmentObject private var store: CampusStore
    @State private var tabIndex = 0
    @State private var courseFilter: CourseStatusFilter = .all
    @State private var planKeyword = ""
    @State private var planGrade = ""

    fileprivate enum CourseStatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case notTaken = "未修"
        case inProgress = "在修"
        case passed = "已通过"
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                if degreeStore.requiresLogin {
                    LoginPrompt(
                        title: "连接教务系统",
                        detail: "登录后可读取本人培养方案课程组树、毕业学分核查与全校专业对比。",
                        target: .jwxt
                    )
                }

                if let info = degreeStore.infoMessage {
                    InlineMessage(text: info, icon: "checkmark.circle.fill")
                }

                if let err = degreeStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                Picker("功能视图", selection: $tabIndex) {
                    Text("我的方案进度").tag(0)
                    Text("全校方案对比").tag(1)
                }
                .pickerStyle(.segmented)

                if tabIndex == 0 {
                    myPlanSection
                } else {
                    compareSection
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await degreeStore.load(force: true, localGrades: store.grades, localCourses: store.courses)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("培养方案")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await degreeStore.load(force: true, localGrades: store.grades, localCourses: store.courses)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(degreeStore.isLoading || degreeStore.isRecalculating)
                .accessibilityLabel("刷新培养方案")
            }
        }
        .task {
            await degreeStore.load(force: false, localGrades: store.grades, localCourses: store.courses)
            if planGrade.isEmpty, let g = degreeStore.progress?.grade {
                planGrade = g
            }
        }
        .sheet(item: $degreeStore.comparedPlanSnapshot) { snap in
            ComparedPlanSheet(snapshot: snap)
        }
    }

    private var heroCard: some View {
        let p = degreeStore.progress
        let earned = p?.counted ?? 0
        let required = p?.required ?? 0
        let pct = required > 0 ? min(100.0, earned / required * 100.0) : 0.0

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(p?.planName ?? "培养方案与毕业学分")
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                    if let grade = p?.grade, !grade.isEmpty {
                        Text("\(grade) 级培养方案")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.84))
                    }
                }
                Spacer()
                if p != nil {
                    Button {
                        Task { await degreeStore.recalculate(localGrades: store.grades, localCourses: store.courses) }
                    } label: {
                        HStack(spacing: 4) {
                            if degreeStore.isRecalculating {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(degreeStore.isRecalculating ? "重算中…" : "重算报告")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.20), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(degreeStore.isRecalculating)
                }
            }

            if let p {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(formatCredit(p.counted))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("/ \(formatCredit(p.required)) 学分（\(String(format: "%.1f%%", pct))）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }

                ProgressView(value: pct, total: 100)
                    .tint(.white)

                HStack(spacing: 12) {
                    if p.inProgressCount > 0 {
                        Text("本学期在修：\(p.inProgressCount) 门")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.86))
                    }
                    if let calc = p.calculatedAt {
                        Text("官方统计：\(calc)")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.86))
                    }
                }
            } else {
                Text("核查各课组修读要求、未修课程与在修抵扣")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.86))
            }
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusPurple, Color.campusBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    @ViewBuilder
    private var myPlanSection: some View {
        if degreeStore.isLoading && degreeStore.progress == nil {
            ProgressView("正在解析培养方案与成绩匹配…")
                .frame(maxWidth: .infinity)
                .padding(24)
        } else if let progress = degreeStore.progress {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CourseStatusFilter.allCases) { f in
                        let selected = courseFilter == f
                        Button {
                            courseFilter = f
                        } label: {
                            Text(f.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? .white : Color.campusInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(selected ? Color.campusPurple : Color.campusSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !progress.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(progress.warnings, id: \.self) { w in
                        InlineMessage(text: w, icon: "info.circle.fill")
                    }
                }
            }

            ForEach(progress.nodes) { node in
                DegreeGroupCard(node: node, filter: courseFilter)
            }

            if !progress.unplaced.isEmpty {
                SectionTitle(title: "方案外或暂未归类课程", subtitle: "共 \(progress.unplaced.count) 门")
                VStack(spacing: 8) {
                    ForEach(progress.unplaced) { c in
                        HStack(spacing: 10) {
                            Text(c.inProgress ? "在修" : (c.passed ? "通过" : "未通过"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(c.inProgress ? Color.campusBlue : (c.passed ? Color.campusGreen : Color.campusPink))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background((c.inProgress ? Color.campusBlue : (c.passed ? Color.campusGreen : Color.campusPink)).opacity(0.12), in: Capsule())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.campusInk)
                                Text([c.code.nilIfBlank, c.term?.nilIfBlank, c.score?.nilIfBlank].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                            }
                            Spacer()
                            if c.credit > 0 {
                                Text("\(formatCredit(c.credit)) 学分")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusMuted)
                            }
                        }
                        .padding(12)
                        .campusCard()
                    }
                }
            }

            if !progress.notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("培养方案修读说明")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                    Text(progress.notes)
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .campusCard()
            }
        } else {
            EmptyState(icon: "checklist.checked", title: "暂无培养方案数据", detail: "请下拉刷新或连接统一身份认证。")
        }
    }

    @ViewBuilder
    private var compareSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("专业/方案关键词（如 计算机）", text: $planKeyword)
                    .textFieldStyle(.roundedBorder)
                TextField("年级（如 2024）", text: $planGrade)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 96)
                    .keyboardType(.numberPad)
            }

            Button {
                Task { await degreeStore.searchPlans(keyword: planKeyword, grade: planGrade) }
            } label: {
                HStack {
                    Spacer()
                    if degreeStore.isSearchingPlans {
                        ProgressView().tint(.white)
                    } else {
                        Text("搜索全校培养方案")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                }
                .foregroundStyle(.white)
                .padding(.vertical, 10)
                .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(degreeStore.isSearchingPlans)
        }
        .padding(14)
        .campusCard()

        if degreeStore.isLoadingOtherPlan {
            ProgressView("正在比对您的已修成绩与目标方案…")
                .frame(maxWidth: .infinity)
                .padding(20)
        }

        if !degreeStore.searchResults.isEmpty {
            VStack(spacing: 10) {
                ForEach(degreeStore.searchResults) { item in
                    Button {
                        Task {
                            await degreeStore.comparePlan(
                                item,
                                localGrades: store.grades,
                                localCourses: store.courses
                            )
                        }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                    .multilineTextAlignment(.leading)
                                Text([item.grade.nilIfBlank.map { "\($0)级" }, item.college.nilIfBlank].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusMuted)
                        }
                        .padding(14)
                        .campusCard()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func formatCredit(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }
}

private struct DegreeGroupCard: View {
    let node: DegreeGroupNode
    let filter: DegreeAuditView.CourseStatusFilter
    @State private var isExpanded = false

    private var visibleCourses: [DegreeCourseItem] {
        switch filter {
        case .all:
            return node.courses
        case .notTaken:
            return node.courses.filter { $0.status == .notTaken || $0.status == .failed }
        case .inProgress:
            return node.courses.filter { $0.status == .inProgress }
        case .passed:
            return node.courses.filter { $0.status == .passed }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: node.satisfied ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(node.satisfied ? Color.campusGreen : Color.campusBlue)
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(node.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                                .multilineTextAlignment(.leading)

                            if let reqText = node.requirementText {
                                Text(reqText)
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                                    .lineLimit(isExpanded ? 4 : 1)
                            }
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            if node.required > 0 {
                                Text("\(fmt(node.earned)) / \(fmt(node.required))")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(node.satisfied ? Color.campusGreen : Color.campusInk)
                            } else {
                                Text("已修 \(fmt(node.earned)) 学分")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                            }
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }

                    if node.required > 0 {
                        let ratio = min(1.0, node.earned / node.required)
                        ProgressView(value: ratio)
                            .tint(node.satisfied ? Color.campusGreen : Color.campusBlue)
                    }
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                if !visibleCourses.isEmpty {
                    Divider()
                    VStack(spacing: 8) {
                        ForEach(visibleCourses) { c in
                            HStack(alignment: .top, spacing: 8) {
                                Text(c.status.label)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(c.status.color)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(c.status.color.opacity(0.12), in: Capsule())

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusInk)
                                    let detail = courseDetailText(c)
                                    if !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption2)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                }

                                Spacer()

                                if c.credit > 0 {
                                    Text("\(fmt(c.credit)) 学分")
                                        .font(.caption2)
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                        }
                    }
                }

                if !node.children.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(node.children) { child in
                            AnyView(DegreeGroupCard(node: child, filter: filter))
                        }
                    }
                    .padding(.leading, 10)
                }
            }
        }
        .padding(14)
        .campusCard()
    }

    private func courseDetailText(_ c: DegreeCourseItem) -> String {
        let scorePart = c.score?.nilIfBlank.map { "成绩 \($0)" }
        let termPart = c.term?.nilIfBlank ?? c.plannedTerm?.nilIfBlank.map { "计划 \($0)" }
        return [c.code.nilIfBlank, scorePart, termPart]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func fmt(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}

private struct ComparedPlanSheet: View {
    let snapshot: DegreeProgressSnapshot
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(snapshot.planName)
                            .font(.headline.bold())
                            .foregroundStyle(Color.campusInk)
                        Text("按当前已修成绩试算：可计入 \(fmt(snapshot.counted)) / \(fmt(snapshot.required)) 学分")
                            .font(.subheadline)
                            .foregroundStyle(Color.campusPurple)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .campusCard()

                    ForEach(snapshot.nodes) { node in
                        DegreeGroupCard(node: node, filter: .all)
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("目标方案比对")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func courseDetailText(_ c: DegreeCourseItem) -> String {
        let scorePart = c.score?.nilIfBlank.map { "成绩 \($0)" }
        let termPart = c.term?.nilIfBlank ?? c.plannedTerm?.nilIfBlank.map { "计划 \($0)" }
        return [c.code.nilIfBlank, scorePart, termPart]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func fmt(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}
