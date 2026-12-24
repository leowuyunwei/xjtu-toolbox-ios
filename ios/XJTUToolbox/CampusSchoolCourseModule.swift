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

// MARK: - Whole-School Course Models (`jwxt.xjtu.edu.cn/jwapp/sys/kcbcx`)

struct SchoolTermOption: Identifiable, Hashable {
    var id: String { code }
    let code: String
    let name: String
}

struct SchoolDepartmentOption: Identifiable, Hashable {
    var id: String { code }
    let code: String
    let name: String
}

struct SchoolCourseItem: Identifiable, Equatable {
    var id: String {
        let base = teachingClassId.nilIfBlank ?? "\(termCode)|\(courseCode)|\(sectionNumber)"
        return "\(base)|\(teacher)|\(scheduleLocation)"
    }
    let courseCode: String
    let courseName: String
    let sectionNumber: String
    let teacher: String
    let department: String
    let credit: Double
    let totalHours: Double
    let lectureHours: Double
    let labHours: Double
    let practiceHours: Double
    let enrollCount: Int
    let capacity: Int
    let className: String
    let scheduleLocation: String
    let campus: String
    let isPublicElective: Bool
    let electiveCategory: String
    let weeklyHours: Double
    let maleEnrollCount: Int
    let femaleEnrollCount: Int
    let teachingClassId: String
    let termCode: String
}

struct SchoolCoursePageResult: Equatable {
    let totalSize: Int
    let pageNumber: Int
    let pageSize: Int
    let courses: [SchoolCourseItem]
}

struct SchoolCourseQueryFilter: Equatable {
    var termCode: String = ""
    var courseName: String = ""
    var courseCode: String = ""
    var teacher: String = ""
    var className: String = ""
    var departmentCode: String = ""
    var campusCode: String = ""
    var onlyPublicElective: Bool = false
    var electiveCategoryCode: String = ""
    var weekday: Int? = nil
    var startSection: Int? = nil
    var endSection: Int? = nil
}

enum SchoolCourseCatalogConstants {
    static let campuses: [(code: String, name: String)] = [
        ("1", "兴庆校区"),
        ("2", "雁塔校区"),
        ("3", "曲江校区"),
        ("4", "苏州校区"),
        ("5", "创新港校区")
    ]

    static let electiveCategories: [(code: String, name: String)] = [
        ("06", "基础通识类选修课"),
        ("07", "基础通识类核心课"),
        ("08", "钱学森学院特色课")
    ]

    static let weekdayLabels: [(day: Int, label: String)] = [
        (1, "周一"),
        (2, "周二"),
        (3, "周三"),
        (4, "周四"),
        (5, "周五"),
        (6, "周六"),
        (7, "周日")
    ]
}

// MARK: - Redirect & Cookie Delegate

private final class SchoolCourseRedirectDelegate: NSObject, URLSessionDataDelegate {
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
        if let nextURL = next.url,
           let header = cookieJar.cookieHeaderValue(for: nextURL) {
            next.setValue(header, forHTTPHeaderField: "Cookie")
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
        let fields = http.allHeaderFields as? [String: String] ?? [:]
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        if !incoming.isEmpty {
            cookieJar.setCookies(incoming)
        }
    }
}

// MARK: - Whole-School Course API (`jwxt.xjtu.edu.cn/jwapp/sys/kcbcx`)

@MainActor
final class CampusSchoolCourseAPI {
    private static let baseURL = "https://jwxt.xjtu.edu.cn/jwapp"
    private static let kcbcxReferer = "https://jwxt.xjtu.edu.cn/jwapp/sys/kcbcx/*default/index.do"

    private let cookieJar = CampusCookieJar()
    private let delegate: SchoolCourseRedirectDelegate
    private let session: URLSession
    private var isAppReady = false

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = SchoolCourseRedirectDelegate(cookieJar: cookieJar)
        self.delegate = del
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        cfg.timeoutIntervalForRequest = 18
        cfg.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func resetForLogout() {
        isAppReady = false
        cookieJar.clear()
    }

    // MARK: - Public Endpoints

    func fetchMetadata() async throws -> (currentTerm: String, terms: [SchoolTermOption], departments: [SchoolDepartmentOption]) {
        try await withAuthRetry {
            try await ensureKcbcxReady()

            let currentRoot = try await postForm(path: "sys/kcbcx/modules/bjkcb/dqxnxq.do", fields: [])
            let currentTerm = Self.extractRows(from: currentRoot, module: "dqxnxq")
                .first
                .flatMap { Self.scalarString($0["DM"])?.nilIfBlank } ?? ""

            let termsRoot = try await postForm(
                path: "sys/kcbcx/modules/bjkcb/xnxqcx.do",
                fields: [("*order", "-DM")]
            )
            let terms = Self.extractRows(from: termsRoot, module: "xnxqcx").compactMap { row -> SchoolTermOption? in
                guard let code = Self.scalarString(row["DM"])?.nilIfBlank else { return nil }
                let name = Self.scalarString(row["MC"])?.nilIfBlank ?? code
                return SchoolTermOption(code: code, name: name)
            }

            let deptRoot = try await postForm(
                path: "code/44e02e19-e31b-4916-91b2-0a04380cbd3a.do",
                fields: []
            )
            let departments = Self.extractRows(from: deptRoot, module: "code").compactMap { row -> SchoolDepartmentOption? in
                guard let code = Self.scalarString(row["id"])?.nilIfBlank else { return nil }
                let name = Self.scalarString(row["name"])?.nilIfBlank ?? code
                return SchoolDepartmentOption(code: code, name: name)
            }.sorted { $0.name < $1.name }

            return (currentTerm, terms, departments)
        }
    }

    func queryCourses(
        filter: SchoolCourseQueryFilter,
        pageNumber: Int = 1,
        pageSize: Int = 20
    ) async throws -> SchoolCoursePageResult {
        try await withAuthRetry {
            try await ensureKcbcxReady()

            let querySetting = try Self.buildQuerySettingJSON(filter: filter)
            let fields: [(String, String)] = [
                ("querySetting", querySetting),
                ("*order", "+KKDWDM,+KCH,+KXH"),
                ("SKXQ", filter.weekday.map(String.init) ?? ""),
                ("KSJC", filter.startSection.map(String.init) ?? ""),
                ("JSJC", filter.endSection.map(String.init) ?? ""),
                ("pageSize", String(pageSize)),
                ("pageNumber", String(max(1, pageNumber)))
            ]

            let root = try await postForm(
                path: "sys/kcbcx/modules/qxkcb/qxfbkccx.do",
                fields: fields
            )
            let datas = root["datas"] as? [String: Any]
            let module = datas?["qxfbkccx"] as? [String: Any]
            let totalSize = Self.intScalar(module?["totalSize"]) ?? 0
            let rows = (module?["rows"] as? [[String: Any]]) ?? []
            let courses = rows.map(Self.parseCourseRow)

            return SchoolCoursePageResult(
                totalSize: totalSize,
                pageNumber: pageNumber,
                pageSize: pageSize,
                courses: courses
            )
        }
    }

    // MARK: - Auth & Session Handling

    private func withAuthRetry<T>(_ work: () async throws -> T) async throws -> T {
        await syncCookiesFromSystem()
        do {
            let result = try await work()
            persistCampusCookies()
            return result
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            isAppReady = false
            if await onAttemptSilentCasRenewal?() == true {
                await syncCookiesFromSystem()
                let result = try await work()
                persistCampusCookies()
                return result
            }
            throw CampusAPIError.loginRequired
        }
    }

    private func ensureKcbcxReady() async throws {
        if isAppReady { return }
        if let userJSON = try? await getJSON(path: "sys/homeapp/api/home/currentUser.do"),
           let datas = userJSON["datas"] as? [String: Any],
           let groups = datas["userGroups"] as? [[String: Any]],
           let student = groups.first(where: { Self.scalarString($0["roleName"]) == "学生" }),
           let roleId = Self.scalarString(student["roleId"])?.nilIfBlank {
            let isCurrent = (student["currentRole"] as? Bool) ?? false
            if !isCurrent {
                _ = try? await postForm(
                    path: "sys/homeapp/api/home/changeAppRole.do",
                    fields: [("appRole", roleId)],
                    referer: "\(Self.baseURL)/sys/homeapp/*default/index.do"
                )
            }
            _ = try? await postForm(
                path: "sys/jwpubapp/pub/setJwCommonAppRole.do",
                fields: [("ROLEID", roleId)]
            )
        }
        _ = try await rawRequest(
            path: "sys/kcbcx/*default/index.do",
            method: "GET",
            referer: "\(Self.baseURL)/sys/homeapp/*default/index.do",
            fields: nil
        )
        isAppReady = true
    }

    private func getJSON(path: String) async throws -> [String: Any] {
        let data = try await rawRequest(
            path: path,
            method: "GET",
            referer: "\(Self.baseURL)/sys/homeapp/*default/index.do",
            fields: nil
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("教务接口响应格式异常")
        }
        return json
    }

    private func postForm(
        path: String,
        fields: [(String, String)],
        referer: String = kcbcxReferer
    ) async throws -> [String: Any] {
        let data = try await rawRequest(
            path: path,
            method: "POST",
            referer: referer,
            fields: fields
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("全校课表接口返回格式异常")
        }
        return json
    }

    private func rawRequest(
        path: String,
        method: String,
        referer: String,
        fields: [(String, String)]?
    ) async throws -> Data {
        guard let url = URL(string: "\(Self.baseURL)/\(path)") else {
            throw CampusAPIError.service("请求地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if method == "POST" {
            req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            let bodyString = (fields ?? []).map {
                "\(Self.formPercentEncode($0.0))=\(Self.formPercentEncode($0.1))"
            }.joined(separator: "&")
            req.httpBody = bodyString.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        } else {
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        }

        if let cookieHeader = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        if status == 401 || status == 403 {
            throw CampusAPIError.loginRequired
        }
        if status >= 500 {
            throw CampusAPIError.service("教务系统服务异常（HTTP \(status)）")
        }
        if let finalHost = http?.url?.host?.lowercased(), finalHost.contains("login.xjtu.edu.cn") {
            throw CampusAPIError.loginRequired
        }
        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if method == "POST", trimmed.hasPrefix("<") {
                throw CampusAPIError.loginRequired
            }
            if trimmed.contains("id=\"fm1\"") || trimmed.contains("统一身份认证") {
                throw CampusAPIError.loginRequired
            }
        }
        return data
    }

    // MARK: - Helpers

    private static func buildQuerySettingJSON(filter: SchoolCourseQueryFilter) throws -> String {
        var queryParts: [Any] = []

        if let v = filter.courseName.nilIfBlank {
            queryParts.append(stringCondition(name: "KCM", caption: "课程名", builder: "include", value: v))
        }
        if let v = filter.courseCode.nilIfBlank {
            queryParts.append(stringCondition(name: "KCH", caption: "课程号", builder: "include", value: v))
        }
        if let v = filter.teacher.nilIfBlank {
            queryParts.append(stringCondition(name: "SKJS", caption: "上课教师", builder: "include", value: v))
        }
        if let v = filter.departmentCode.nilIfBlank {
            queryParts.append(stringCondition(name: "KKDWDM", caption: "开课单位", builder: "equal", value: v))
        }
        if let v = filter.className.nilIfBlank {
            queryParts.append(stringCondition(name: "SKBJ", caption: "上课班级", builder: "include", value: v))
        }
        if let v = filter.campusCode.nilIfBlank {
            queryParts.append(stringCondition(name: "XXXQDM", caption: "学校校区", builder: "equal", value: v))
        }
        if filter.onlyPublicElective {
            queryParts.append(stringCondition(name: "SFXGXK", caption: "是否校公选课", builder: "equal", value: "1"))
        }
        if let v = filter.electiveCategoryCode.nilIfBlank {
            queryParts.append([
                "name": "XGXKLBDM",
                "caption": "校公选课类别",
                "linkOpt": "AND",
                "builderList": "cbl_m_List",
                "builder": "m_value_equal",
                "value": v
            ])
        }

        let termGroup: [Any] = [
            [
                "name": "XNXQDM",
                "value": filter.termCode,
                "linkOpt": "and",
                "builder": "equal"
            ],
            [
                [
                    "name": "RWZTDM",
                    "value": "1",
                    "linkOpt": "and",
                    "builder": "equal"
                ],
                [
                    "name": "RWZTDM",
                    "linkOpt": "or",
                    "builder": "isNull"
                ]
            ]
        ]
        queryParts.append(termGroup)

        queryParts.append([
            "name": "*order",
            "value": "+KKDWDM,+KCH,+KXH",
            "linkOpt": "AND",
            "builder": "m_value_equal"
        ])

        let data = try JSONSerialization.data(withJSONObject: queryParts)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    private static func stringCondition(
        name: String,
        caption: String,
        builder: String,
        value: String
    ) -> [String: Any] {
        [
            "name": name,
            "caption": caption,
            "linkOpt": "AND",
            "builderList": "cbl_String",
            "builder": builder,
            "value": value
        ]
    }

    private static func parseCourseRow(_ row: [String: Any]) -> SchoolCourseItem {
        SchoolCourseItem(
            courseCode: scalarString(row["KCH"]) ?? "",
            courseName: scalarString(row["KCM"])?.nilIfBlank ?? "未命名课程",
            sectionNumber: scalarString(row["KXH"]) ?? "",
            teacher: scalarString(row["SKJS"]) ?? "",
            department: scalarString(row["KKDWDM_DISPLAY"]) ?? "",
            credit: doubleScalar(row["XF"]) ?? 0,
            totalHours: doubleScalar(row["XS"]) ?? 0,
            lectureHours: doubleScalar(row["SKXS"]) ?? 0,
            labHours: doubleScalar(row["SYXS"]) ?? 0,
            practiceHours: doubleScalar(row["SJXS"]) ?? 0,
            enrollCount: intScalar(row["XKZRS"]) ?? 0,
            capacity: intScalar(row["KRL"]) ?? 0,
            className: scalarString(row["SKBJ"]) ?? "",
            scheduleLocation: scalarString(row["YPSJDD"]) ?? "",
            campus: scalarString(row["XXXQDM_DISPLAY"]) ?? "",
            isPublicElective: scalarString(row["SFXGXK"]) == "1",
            electiveCategory: scalarString(row["XGXKLBDM_DISPLAY"]) ?? "",
            weeklyHours: doubleScalar(row["KNZXS"]) ?? 0,
            maleEnrollCount: intScalar(row["NSXKRS"]) ?? 0,
            femaleEnrollCount: intScalar(row["NVSXKRS"]) ?? 0,
            teachingClassId: scalarString(row["JXBID"]) ?? "",
            termCode: scalarString(row["XNXQDM"]) ?? ""
        )
    }

    private static func extractRows(from root: [String: Any], module: String) -> [[String: Any]] {
        let datas = root["datas"] as? [String: Any]
        let mod = datas?[module] as? [String: Any]
        return (mod?["rows"] as? [[String: Any]]) ?? []
    }

    private static func scalarString(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intScalar(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return Int(trimmed) ?? Int(Double(trimmed) ?? 0)
        }
        return nil
    }

    private static func doubleScalar(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func formPercentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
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
}

// MARK: - Store

@MainActor
final class CampusSchoolCourseStore: ObservableObject {
    @Published private(set) var currentTerm = ""
    @Published private(set) var terms: [SchoolTermOption] = []
    @Published private(set) var departments: [SchoolDepartmentOption] = []

    @Published var filter = SchoolCourseQueryFilter()
    @Published private(set) var courses: [SchoolCourseItem] = []
    @Published private(set) var totalSize = 0
    @Published private(set) var currentPage = 1
    @Published private(set) var hasMore = false
    @Published private(set) var hasSearched = false

    @Published private(set) var isLoadingMetadata = false
    @Published private(set) var isSearching = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    let api = CampusSchoolCourseAPI()
    private var searchGeneration = 0
    private let pageSize = 20

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        searchGeneration += 1
        api.resetForLogout()
        currentTerm = ""
        terms = []
        departments = []
        filter = SchoolCourseQueryFilter()
        courses = []
        totalSize = 0
        currentPage = 1
        hasMore = false
        hasSearched = false
        isLoadingMetadata = false
        isSearching = false
        isLoadingMore = false
        requiresLogin = false
        errorMessage = nil
    }

    func loadMetadataIfNeeded() async {
        guard terms.isEmpty, !isLoadingMetadata else { return }
        let gen = searchGeneration
        isLoadingMetadata = true
        requiresLogin = false
        errorMessage = nil
        defer { if gen == searchGeneration { isLoadingMetadata = false } }

        do {
            let meta = try await api.fetchMetadata()
            guard gen == searchGeneration else { return }
            currentTerm = meta.currentTerm
            terms = meta.terms
            departments = meta.departments
            if filter.termCode.isEmpty {
                filter.termCode = meta.currentTerm.nilIfBlank ?? meta.terms.first?.code ?? ""
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == searchGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后检索全校课表。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func search() async {
        await loadMetadataIfNeeded()
        if requiresLogin { return }
        guard !filter.termCode.isEmpty else {
            errorMessage = "暂未获取到可选学期，请稍后重试。"
            return
        }

        searchGeneration += 1
        let gen = searchGeneration
        isSearching = true
        errorMessage = nil
        requiresLogin = false
        currentPage = 1
        hasSearched = true
        defer { if gen == searchGeneration { isSearching = false } }

        do {
            let result = try await api.queryCourses(filter: filter, pageNumber: 1, pageSize: pageSize)
            guard gen == searchGeneration else { return }
            var seen = Set<String>()
            let unique = result.courses.filter { seen.insert($0.id).inserted }
            courses = unique
            totalSize = result.totalSize
            hasMore = result.pageNumber * result.pageSize < result.totalSize && !result.courses.isEmpty
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == searchGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后检索全校课表。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadNextPage() async {
        guard !isSearching, !isLoadingMore, hasMore else { return }

        let gen = searchGeneration
        let nextPage = currentPage + 1
        isLoadingMore = true
        defer { if gen == searchGeneration { isLoadingMore = false } }

        do {
            let result = try await api.queryCourses(filter: filter, pageNumber: nextPage, pageSize: pageSize)
            guard gen == searchGeneration else { return }
            let existingIDs = Set(courses.map(\.id))
            let uniqueMore = result.courses.filter { !existingIDs.contains($0.id) }
            courses.append(contentsOf: uniqueMore)
            currentPage = nextPage
            totalSize = result.totalSize
            hasMore = nextPage * pageSize < result.totalSize && !result.courses.isEmpty
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func applyTodayElectivesPreset() async {
        let weekdayIndex = ExamCountdown.campusCalendar.component(.weekday, from: Date())
        let today = weekdayIndex == 1 ? 7 : weekdayIndex - 1
        filter.onlyPublicElective = true
        filter.weekday = today
        filter.electiveCategoryCode = ""
        await search()
    }

    func applyCoreElectivesPreset() async {
        filter.onlyPublicElective = true
        filter.electiveCategoryCode = "07"
        filter.weekday = nil
        await search()
    }

    func resetFilters() {
        let preservedTerm = filter.termCode.nilIfBlank ?? currentTerm
        filter = SchoolCourseQueryFilter(termCode: preservedTerm)
    }
}

// MARK: - Views

struct SchoolCourseSearchView: View {
    @ObservedObject var courseStore: CampusSchoolCourseStore
    @State private var showAdvancedFilters = false
    @State private var selectedCourse: SchoolCourseItem?

    private var selectedTermLabel: String {
        courseStore.terms.first(where: { $0.code == courseStore.filter.termCode })?.name
            ?? courseStore.filter.termCode.nilIfBlank
            ?? "选择学期"
    }

    private var selectedDepartmentLabel: String {
        courseStore.departments.first(where: { $0.code == courseStore.filter.departmentCode })?.name
            ?? "全部学院"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                searchCard

                filterControlsSection

                if courseStore.requiresLogin {
                    LoginPrompt(
                        title: "连接统一身份认证",
                        detail: "登录后即可按课程、教师、院系与节次查询全校开课目录。",
                        target: .jwxt
                    )
                }

                if let err = courseStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if !courseStore.hasSearched {
                    quickPresetsSection
                } else if courseStore.isSearching && courseStore.courses.isEmpty {
                    ProgressView("正在检索全校开课数据…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if courseStore.courses.isEmpty {
                    EmptyState(
                        icon: "text.magnifyingglass",
                        title: "未找到匹配课程",
                        detail: "请尝试放宽关键词、更改校区或调整节次筛选。"
                    )
                } else {
                    SectionTitle(
                        title: "查询结果",
                        subtitle: "共 \(courseStore.totalSize) 门 · 已加载 \(courseStore.courses.count)"
                    )
                    VStack(spacing: 10) {
                        ForEach(courseStore.courses) { item in
                            Button {
                                selectedCourse = item
                            } label: {
                                SchoolCourseRowCard(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if courseStore.hasMore {
                        Button {
                            Task { await courseStore.loadNextPage() }
                        } label: {
                            HStack {
                                Spacer()
                                if courseStore.isLoadingMore {
                                    ProgressView()
                                } else {
                                    Text("加载更多课程")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.campusBlue)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .campusCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(courseStore.isLoadingMore)
                    }
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("全校课表")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await courseStore.loadMetadataIfNeeded()
        }
        .sheet(item: $selectedCourse) { item in
            SchoolCourseDetailSheet(item: item)
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("全校开课检索")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("支持按课程名、教师、院系、校区与周次节次查找开课班与余量")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusBlue, Color.campusPurple],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private var searchCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "book.closed")
                    .foregroundStyle(Color.campusMuted)
                TextField("课程名称（支持模糊匹配）", text: $courseStore.filter.courseName)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .onSubmit { Task { await courseStore.search() } }
                if !courseStore.filter.courseName.isEmpty {
                    Button {
                        courseStore.filter.courseName = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.campusMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空课程名")
                }
            }
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "person")
                    .foregroundStyle(Color.campusMuted)
                TextField("授课教师姓名（可选）", text: $courseStore.filter.teacher)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .onSubmit { Task { await courseStore.search() } }
                if !courseStore.filter.teacher.isEmpty {
                    Button {
                        courseStore.filter.teacher = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.campusMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空教师姓名")
                }
            }
            Divider()
            HStack(spacing: 10) {
                Button {
                    courseStore.resetFilters()
                } label: {
                    Text("重置条件")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.campusMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.campusSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    Task { await courseStore.search() }
                } label: {
                    Label("检索全校课程", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.campusBlue, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(courseStore.isSearching || courseStore.isLoadingMetadata)
            }
        }
        .padding(14)
        .campusCard()
    }

    private var filterControlsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(courseStore.terms) { term in
                        Button {
                            courseStore.filter.termCode = term.code
                        } label: {
                            HStack {
                                Text(term.name)
                                if term.code == courseStore.filter.termCode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                        Text(selectedTermLabel)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.campusSurface, in: Capsule())
                }

                Button {
                    courseStore.filter.onlyPublicElective.toggle()
                } label: {
                    Text("仅看通识公选")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(courseStore.filter.onlyPublicElective ? .white : Color.campusInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            courseStore.filter.onlyPublicElective ? Color.campusPurple : Color.campusSurface,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showAdvancedFilters.toggle()
                    }
                } label: {
                    Label(
                        showAdvancedFilters ? "收起筛选" : "更多筛选",
                        systemImage: showAdvancedFilters ? "chevron.up" : "slider.horizontal.3"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusBlue)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    campusChip(code: "", title: "全部校区")
                    ForEach(SchoolCourseCatalogConstants.campuses, id: \.code) { campus in
                        campusChip(code: campus.code, title: campus.name)
                    }
                }
            }

            if showAdvancedFilters {
                advancedFilterCard
            }
        }
    }

    private func campusChip(code: String, title: String) -> some View {
        let active = courseStore.filter.campusCode == code
        return Button {
            courseStore.filter.campusCode = code
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? .white : Color.campusInk)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var advancedFilterCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("课程号（可选，如 COMP）", text: $courseStore.filter.courseCode)
                .textFieldStyle(.plain)
            Divider()
            TextField("上课班级（可选）", text: $courseStore.filter.className)
                .textFieldStyle(.plain)
            Divider()

            HStack {
                Text("开课院系")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                Spacer()
                Menu {
                    Button("全部学院") { courseStore.filter.departmentCode = "" }
                    ForEach(courseStore.departments) { dept in
                        Button(dept.name) { courseStore.filter.departmentCode = dept.code }
                    }
                } label: {
                    Text(selectedDepartmentLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .lineLimit(1)
                }
            }

            Divider()

            HStack {
                Text("通识类别")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                Spacer()
                Menu {
                    Button("不限") { courseStore.filter.electiveCategoryCode = "" }
                    ForEach(SchoolCourseCatalogConstants.electiveCategories, id: \.code) { cat in
                        Button(cat.name) { courseStore.filter.electiveCategoryCode = cat.code }
                    }
                } label: {
                    let catLabel = SchoolCourseCatalogConstants.electiveCategories
                        .first(where: { $0.code == courseStore.filter.electiveCategoryCode })?.name ?? "不限"
                    Text(catLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                }
            }

            Divider()

            HStack(spacing: 12) {
                Menu {
                    Button("不限星期") { courseStore.filter.weekday = nil }
                    ForEach(SchoolCourseCatalogConstants.weekdayLabels, id: \.day) { item in
                        Button(item.label) { courseStore.filter.weekday = item.day }
                    }
                } label: {
                    let wdLabel = courseStore.filter.weekday.flatMap { d in
                        SchoolCourseCatalogConstants.weekdayLabels.first(where: { $0.day == d })?.label
                    } ?? "星期不限"
                    Text(wdLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.campusSurface, in: Capsule())
                }

                Menu {
                    Button("不限开始节") { courseStore.filter.startSection = nil }
                    ForEach(1...11, id: \.self) { sec in
                        Button("第 \(sec) 节起") { courseStore.filter.startSection = sec }
                    }
                } label: {
                    Text(courseStore.filter.startSection.map { "第 \($0) 节起" } ?? "开始节次")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.campusSurface, in: Capsule())
                }

                Menu {
                    Button("不限结束节") { courseStore.filter.endSection = nil }
                    ForEach(1...11, id: \.self) { sec in
                        Button("到第 \(sec) 节") { courseStore.filter.endSection = sec }
                    }
                } label: {
                    Text(courseStore.filter.endSection.map { "到第 \($0) 节" } ?? "结束节次")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.campusSurface, in: Capsule())
                }
            }
        }
        .padding(14)
        .campusCard()
    }

    private var quickPresetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "常用发现", subtitle: "一键查看全校公选与核心课")
            HStack(spacing: 10) {
                Button {
                    Task { await courseStore.applyTodayElectivesPreset() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("今日通识公选", systemImage: "sparkles")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusPurple)
                        Text("按今天星期筛选全校通识课")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .campusCard()
                }
                .buttonStyle(.plain)

                Button {
                    Task { await courseStore.applyCoreElectivesPreset() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("通识核心课", systemImage: "star.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusBlue)
                        Text("浏览本学期通识核心课程")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .campusCard()
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct SchoolCourseRowCard: View {
    let item: SchoolCourseItem

    private var subtitleLine: String {
        [
            item.teacher.nilIfBlank,
            item.department.nilIfBlank,
            item.credit > 0 ? String(format: "%.1f学分", item.credit) : nil
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.courseName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                        .multilineTextAlignment(.leading)
                    if !subtitleLine.isEmpty {
                        Text(subtitleLine)
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if item.isPublicElective {
                    Text(item.electiveCategory.nilIfBlank ?? "通识公选")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.campusPurple)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.campusPurple.opacity(0.12), in: Capsule())
                } else if let campus = item.campus.nilIfBlank {
                    Text(campus)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.campusBlue.opacity(0.12), in: Capsule())
                }
            }

            if let loc = item.scheduleLocation.nilIfBlank {
                Label(loc, systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(Color.campusInk.opacity(0.85))
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                if let code = item.courseCode.nilIfBlank {
                    let sec = item.sectionNumber.nilIfBlank.map { "-\($0)" } ?? ""
                    Text("\(code)\(sec)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.campusMuted)
                }
                Spacer()
                if item.capacity > 0 {
                    Text("选课 \(item.enrollCount)/\(item.capacity)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.enrollCount >= item.capacity ? Color.campusOrange : Color.campusGreen)
                }
            }
        }
        .padding(14)
        .campusCard()
    }
}

struct SchoolCourseDetailSheet: View {
    let item: SchoolCourseItem
    @EnvironmentObject private var store: CampusStore
    @Environment(\.dismiss) private var dismiss
    @State private var copiedBanner = false
    @State private var copyResetTask: Task<Void, Never>?

    private var cleanedCourseName: String {
        let stripped = item.courseName
            .replacingOccurrences(of: #"（[^）]*）"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? item.courseName : stripped
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if let code = item.courseCode.nilIfBlank {
                                Text("\(code)\(item.sectionNumber.nilIfBlank.map { "-\($0)" } ?? "")")
                                    .font(.caption2.monospaced().bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.22), in: Capsule())
                            }
                            if item.isPublicElective {
                                Text(item.electiveCategory.nilIfBlank ?? "校公选课")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.22), in: Capsule())
                            }
                        }

                        Text(item.courseName)
                            .font(.title2.bold())
                            .foregroundStyle(.white)

                        if let teacher = item.teacher.nilIfBlank {
                            Label(teacher, systemImage: "person.fill")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.92))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(
                        LinearGradient(
                            colors: [Color.campusBlue, Color.campusPurple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 20)
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("上课时间与地点")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            if let loc = item.scheduleLocation.nilIfBlank {
                                Button {
                                    UIPasteboard.general.string = "\(item.courseName) \(loc)"
                                    copiedBanner = true
                                    copyResetTask?.cancel()
                                    copyResetTask = Task {
                                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                                        if !Task.isCancelled {
                                            copiedBanner = false
                                        }
                                    }
                                } label: {
                                    Label(copiedBanner ? "已复制" : "复制", systemImage: copiedBanner ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusBlue)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text(item.scheduleLocation.nilIfBlank ?? "未安排固定时间地点")
                            .font(.subheadline)
                            .foregroundStyle(Color.campusInk.opacity(0.88))
                            .textSelection(.enabled)
                    }
                    .padding(16)
                    .campusCard()

                    VStack(alignment: .leading, spacing: 10) {
                        detailPair("开课学院", item.department.nilIfBlank ?? "—")
                        Divider()
                        detailPair("校区", item.campus.nilIfBlank ?? "—")
                        Divider()
                        detailPair("学分 / 总学时", String(format: "%.1f 学分 · %.0f 学时", item.credit, item.totalHours))
                        if item.lectureHours > 0 || item.labHours > 0 || item.practiceHours > 0 {
                            Divider()
                            detailPair(
                                "学时构成",
                                String(format: "讲课 %.0f · 实验 %.0f · 实践 %.0f", item.lectureHours, item.labHours, item.practiceHours)
                            )
                        }
                        Divider()
                        let genderNote = (item.maleEnrollCount + item.femaleEnrollCount > 0)
                            ? "（男 \(item.maleEnrollCount) / 女 \(item.femaleEnrollCount)）"
                            : ""
                        detailPair("选课人数 / 容量", "\(item.enrollCount) / \(item.capacity)\(genderNote)")
                        if let classes = item.className.nilIfBlank {
                            Divider()
                            detailPair("面向班级", classes)
                        }
                    }
                    .padding(16)
                    .campusCard()

                    NavigationLink {
                        CampusTextbookView(textbookStore: store.textbook, initialQuery: cleanedCourseName)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "books.vertical.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .background(Color.campusOrange, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("查找该课程电子教材")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text("在交大教材教参库检索「\(cleanedCourseName)」")
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusMuted)
                        }
                        .padding(15)
                        .campusCard()
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("课程详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
        }
    }

    private func detailPair(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(Color.campusInk)
        }
    }
}
