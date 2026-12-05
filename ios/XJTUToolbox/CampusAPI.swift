import Foundation
import Security
import SwiftUI
import WebKit

enum CampusAPIError: LocalizedError {
    case loginRequired
    case authenticationFailure(String)
    case invalidResponse(String)
    case service(String)

    var errorDescription: String? {
        switch self {
        case .loginRequired: "请先登录西安交通大学统一身份认证。"
        case .authenticationFailure(let message), .invalidResponse(let message), .service(let message): message
        }
    }
}

struct TermScheduleMeta: Codable, Equatable {
    let termCode: String
    let startDate: String
    let currentWeek: Int
    let totalWeeks: Int
}

struct DirectEmptyRoomRow: Identifiable, Equatable {
    var id: String { "\(campusName)-\(buildingName)-\(name)" }
    let name: String
    let buildingName: String
    let roomType: String
    let capacity: Int
    let examCapacity: Int
    let campusName: String
}

@MainActor
final class CampusAPI: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private let jwxtHome = URL(string: "https://jwxt.xjtu.edu.cn/jwapp/sys/homeapp/index.do")!
    private let jwxtBase = URL(string: "https://jwxt.xjtu.edu.cn")!
    private var pageWaiters: [CheckedContinuation<Void, Error>] = []
    private var isNavigatingToJwxt = false
    private var didRetryJwxtNavigation = false
    private var didFollowTicketCleanNavigation = false
    private var hasLoadedJwxtPage = false
    private var navigationTimeoutTask: Task<Void, Never>?

    private var roleEnsuredStudent = false
    private var cachedDirectCampusCodes: [(name: String, code: String)] = []
    private var cachedDirectBuildingCodes: [(name: String, code: String)] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        // Share the same WebKit cookie store across login, JWXT, Library, and LMS.
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    // MARK: - Persistent Cookie Management & Keep-Alive

    func importCookies(_ webCookies: [HTTPCookie]) async {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let promoted = SessionCookieVault.promoteSessionCookies(webCookies)
        for cookie in promoted {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
        hasLoadedJwxtPage = false
        roleEnsuredStudent = false
        if isNavigatingToJwxt {
            webView.stopLoading()
            finishPageNavigation(.failure(CampusAPIError.loginRequired))
        }
        await persistCookies()
    }

    /// Reads all current WebKit cookies, promotes session-only campus cookies to persistent ones
    /// so iOS WebKit does not discard `TGC` / `WEU` / `JSESSIONID` on background process suspension,
    /// and saves the merged set into Keychain.
    func persistCookies() async {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let allCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let promoted = SessionCookieVault.promoteSessionCookies(allCookies)
        for cookie in promoted {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
        SessionCookieVault.save(allCookies)
    }

    func restorePersistedCookies() async {
        let restored = SessionCookieVault.load()
        guard !restored.isEmpty else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in restored {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    /// Ensures any cookies saved in Keychain are present in `WKHTTPCookieStore` without overwriting
    /// newer cookies that WebKit already holds in memory.
    func restoreMissingCookiesIfNeeded() async {
        let saved = SessionCookieVault.load()
        guard !saved.isEmpty else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let existing: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let existingKeys = Set(existing.map { SessionCookieVault.cookieKey($0) })
        for cookie in saved where !existingKeys.contains(SessionCookieVault.cookieKey(cookie)) {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    /// Silent heartbeat: restores evicted cookies if iOS recycled WebKit's network process,
    /// touches JWXT (auto-renewing via CAS `TGC` if JWXT idled out), and saves updated cookies.
    func keepAlive() async -> Bool {
        await restoreMissingCookiesIfNeeded()
        do {
            _ = try await currentTerm()
            await persistCookies()
            return true
        } catch {
            return false
        }
    }

    func hasValidJwxtSession() async -> Bool {
        do {
            _ = try await currentTerm()
            await persistCookies()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Top-level JWXT + Silent CAS SSO Navigation

    private func ensureJwxtPage(forceReload: Bool = false) async throws {
        if !forceReload, hasLoadedJwxtPage, webView.url?.host == jwxtBase.host {
            return
        }
        try await withCheckedThrowingContinuation { continuation in
            pageWaiters.append(continuation)
            guard !isNavigatingToJwxt else { return }
            isNavigatingToJwxt = true
            hasLoadedJwxtPage = false
            didRetryJwxtNavigation = false
            didFollowTicketCleanNavigation = false
            startJwxtNavigationLoad()
        }
    }

    private func startJwxtNavigationLoad() {
        navigationTimeoutTask?.cancel()
        webView.load(URLRequest(url: jwxtHome, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18))
        navigationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, self.isNavigatingToJwxt else { return }
            self.webView.stopLoading()
            self.finishPageNavigation(.failure(CampusAPIError.service("连接教务系统超时，请检查网络后重试。")))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isNavigatingToJwxt else { return }
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil

        guard let url = webView.url else {
            retryOrFailPageNavigation()
            return
        }

        // Landed on CAS login form -> TGC is missing or expired on the school server.
        if url.host == "login.xjtu.edu.cn" || url.path.contains("/cas/login") {
            hasLoadedJwxtPage = false
            finishPageNavigation(.failure(CampusAPIError.loginRequired))
            return
        }

        if url.host == jwxtBase.host {
            // Revisit entry once after ticket callback so JWXT finalizes its session cookie.
            if url.query?.contains("ticket=") == true, !didFollowTicketCleanNavigation {
                didFollowTicketCleanNavigation = true
                startJwxtNavigationLoad()
                return
            }
            Task { @MainActor in
                let hasLoginForm = (try? await webView.evaluateJavaScript("Boolean(document.getElementById('loginForm'))") as? Bool) ?? false
                guard self.isNavigatingToJwxt else { return }
                if hasLoginForm {
                    self.hasLoadedJwxtPage = false
                    self.finishPageNavigation(.failure(CampusAPIError.loginRequired))
                } else {
                    self.hasLoadedJwxtPage = true
                    self.finishPageNavigation(.success(()))
                }
            }
        } else {
            retryOrFailPageNavigation()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard isNavigatingToJwxt else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        retryOrFailPageNavigation(error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard isNavigatingToJwxt else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        retryOrFailPageNavigation(error: error)
    }

    private func retryOrFailPageNavigation(error: Error = CampusAPIError.loginRequired) {
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        if !didRetryJwxtNavigation {
            didRetryJwxtNavigation = true
            startJwxtNavigationLoad()
        } else {
            hasLoadedJwxtPage = false
            finishPageNavigation(.failure(error))
        }
    }

    private func finishPageNavigation(_ result: Result<Void, Error>) {
        isNavigatingToJwxt = false
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        let waiters = pageWaiters
        pageWaiters.removeAll()
        waiters.forEach { $0.resume(with: result) }
    }

    // MARK: - JWXT Academic Endpoints

    func currentTerm() async throws -> String {
        let url = jwxtBase.appending(path: "/jwapp/sys/wdkb/modules/jshkcb/dqxnxq.do")
        let data = try await send(formRequest(url, fields: [:]))
        let root = try object(data, label: "当前学期")
        let rows = nestedObjects(root, keys: ["datas", "dqxnxq", "rows"])
        guard let code = stringValue(rows.first?["DM"]), !code.isEmpty else {
            throw CampusAPIError.invalidResponse("教务系统没有返回当前学期。")
        }
        return code
    }

    func termMeta(term: String, now: Date = .now) async throws -> TermScheduleMeta {
        let parts = term.split(separator: "-")
        guard parts.count == 3 else {
            throw CampusAPIError.invalidResponse("当前学期代码格式无法识别：\(term)")
        }
        let url = jwxtBase.appending(path: "/jwapp/sys/wdkb/modules/jshkcb/cxjcs.do")
        let data = try await send(formRequest(url, fields: [
            "XN": "\(parts[0])-\(parts[1])",
            "XQ": String(parts[2])
        ]))
        let root = try object(data, label: "学期起始日期")
        let rows = nestedObjects(root, keys: ["datas", "cxjcs", "rows"])
        guard let row = rows.first,
              let rawStart = stringValue(row["XQKSRQ"])?.prefix(10),
              let startDate = Self.campusDate(String(rawStart)) else {
            throw CampusAPIError.invalidResponse("教务系统没有返回学期起始日期。")
        }
        let startString = String(rawStart)
        let rawTotalWeeks = intValue(row["ZZC"]) ?? 0
        let totalWeeks = (1...30).contains(rawTotalWeeks) ? rawTotalWeeks : 20

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let weekday = calendar.component(.weekday, from: startDate)
        let daysSinceMonday = (weekday + 5) % 7
        guard let termMonday = calendar.date(byAdding: .day, value: -daysSinceMonday, to: calendar.startOfDay(for: startDate)) else {
            throw CampusAPIError.invalidResponse("无法计算学期周次。")
        }
        let days = calendar.dateComponents([.day], from: termMonday, to: calendar.startOfDay(for: now)).day ?? 0
        let computedWeek = Int(floor(Double(days) / 7.0)) + 1
        let activeWeek = computedWeek > 0 ? computedWeek : 0
        return TermScheduleMeta(
            termCode: term,
            startDate: startString,
            currentWeek: activeWeek,
            totalWeeks: totalWeeks
        )
    }

    func currentWeek(term: String, now: Date = .now) async throws -> Int {
        try await termMeta(term: term, now: now).currentWeek
    }

    func schedule(term: String) async throws -> [Course] {
        let url = jwxtBase.appending(path: "/jwapp/sys/wdkb/modules/xskcb/xskcb.do")
        let data = try await send(formRequest(url, fields: ["XNXQDM": term]))
        let root = try object(data, label: "课表")
        let rows = nestedObjects(root, keys: ["datas", "xskcb", "rows"])
        return rows.compactMap { row in
            guard let name = stringValue(row["KCM"])?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let day = intValue(row["SKXQ"]), (1...7).contains(day) else { return nil }
            let start = intValue(row["KSJC"]) ?? 1
            let end = intValue(row["JSJC"]) ?? start
            let courseType = stringValue(row["KCXZMC"])?.nonEmpty
                ?? stringValue(row["KCXZDM_DISPLAY"])?.nonEmpty
                ?? stringValue(row["KCFLMC"]) ?? ""
            return Course(
                name: name,
                teacher: stringValue(row["SKJS"]) ?? "",
                room: stringValue(row["JASMC"]) ?? "",
                start: start,
                end: end,
                weekday: day,
                weekBits: stringValue(row["SKZC"]) ?? "",
                weeksText: stringValue(row["ZCMC"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                    ?? Self.weeksLabel(fromBitString: stringValue(row["SKZC"])),
                termCode: term,
                courseCode: stringValue(row["KCH"]) ?? "",
                courseType: courseType
            )
        }
    }

    func exams(term: String) async throws -> [Exam] {
        let url = jwxtBase.appending(path: "/jwapp/sys/studentWdksapApp/modules/wdksap/wdksap.do")
        let data = try await send(formRequest(url, fields: [
            "XNXQDM": term,
            "*order": "-KSRQ,-KSSJMS"
        ]))
        let root = try object(data, label: "考试安排")
        let rows = nestedObjects(root, keys: ["datas", "wdksap", "rows"])
        return rows.compactMap { row in
            let courseName = stringValue(row["KCM"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KCMC"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KCH"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            guard let courseName else { return nil }
            let rawDate = stringValue(row["KSRQ"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let examDate = rawDate.split(separator: " ").first.map(String.init) ?? rawDate
            let rawTimeDesc = stringValue(row["KSSJMS"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var cleanedTime = rawTimeDesc
                .replacingOccurrences(of: examDate, with: "")
                .replacingOccurrences(of: rawDate, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "- "))
            if cleanedTime.isEmpty { cleanedTime = rawTimeDesc }
            return Exam(
                courseName: courseName,
                courseCode: stringValue(row["KCH"]) ?? "",
                examDate: examDate,
                examTime: cleanedTime,
                location: stringValue(row["JASMC"]) ?? "",
                seatNumber: stringValue(row["ZWH"]) ?? "",
                termCode: term
            )
        }
    }

    func grades() async throws -> [Grade] {
        let url = jwxtBase.appending(path: "/jwapp/sys/cjcx/modules/cjcx/xscjcx.do")
        let sessionURL = jwxtBase.appending(path: "/jwapp/sys/cjcx/*default/index.do")
        do {
            _ = try await send(URLRequest(url: sessionURL))
        } catch CampusAPIError.loginRequired {
            throw CampusAPIError.loginRequired
        } catch {
            // 教务偶尔会让初始化页返回非 JSON，但成绩查询接口本身仍可用。
        }
        let querySetting = #"[{"name":"SFYX","caption":"是否有效","linkOpt":"AND","builderList":"cbl_m_List","builder":"m_value_equal","value":"1","value_display":"是"}]"#
        var all: [Grade] = []
        var page = 1
        let pageSize = 100

        while page <= 40 {
            let data = try await send(formRequest(url, fields: [
                "querySetting": querySetting,
                "pageSize": String(pageSize),
                "pageNumber": String(page)
            ]))
            let root = try object(data, label: "成绩")
            guard stringValue(root["code"]) == "0" else {
                throw CampusAPIError.service(stringValue(root["msg"]) ?? "教务系统成绩查询失败。")
            }
            guard let report = root["datas"] as? [String: Any],
                  let result = report["xscjcx"] as? [String: Any],
                  let rows = result["rows"] as? [[String: Any]] else {
                throw CampusAPIError.invalidResponse("成绩数据格式发生变化。")
            }

            for row in rows {
                guard let name = stringValue(row["KCM"])?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                      let term = stringValue(row["XNXQDM"]) else { continue }
                let numericScore = doubleValue(row["ZCJ"])
                let levelDisplay = stringValue(row["DJCJMC"])?.nonEmpty ?? stringValue(row["DJCJMC_DISPLAY"])?.nonEmpty
                let scoreText = levelDisplay ?? stringValue(row["ZCJ"]) ?? "—"
                let regularScore = doubleValue(row["PSCJ"]).flatMap { $0 >= 0 ? $0 : nil }
                let rawRegularRatio = stringValue(row["PSCJXS"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let regularRatio: String? = (rawRegularRatio.isEmpty || rawRegularRatio == "0") ? nil : rawRegularRatio
                let finalScore = doubleValue(row["QMCJ"]).flatMap { $0 >= 0 ? $0 : nil }
                let rawFinalRatio = stringValue(row["QMCJXS"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let finalRatio: String? = (rawFinalRatio.isEmpty || rawFinalRatio == "0") ? nil : rawFinalRatio
                let passRaw = stringValue(row["SFJG"])
                all.append(Grade(
                    name: name,
                    courseCode: stringValue(row["KCH"]) ?? "",
                    termCode: term,
                    score: scoreText,
                    numericScore: numericScore,
                    credits: doubleValue(row["XF"]) ?? 0,
                    points: doubleValue(row["XFJD"]) ?? 0,
                    regularScore: regularScore,
                    regularRatio: regularRatio,
                    finalScore: finalScore,
                    finalRatio: finalRatio,
                    category: stringValue(row["KCLBDM_DISPLAY"]) ?? "",
                    examProp: stringValue(row["CXCKDM_DISPLAY"]) ?? "",
                    passed: passRaw == nil ? true : (passRaw == "1")
                ))
            }

            let total = intValue(result["totalSize"]) ?? all.count
            if all.count >= total || rows.count < pageSize { break }
            page += 1
        }
        return all.sorted { $0.termCode > $1.termCode }
    }

    // MARK: - Direct JWXT Empty Classroom Endpoints

    private func ensureStudentRoleIfNeeded() async {
        guard !roleEnsuredStudent else { return }
        let userURL = jwxtBase.appending(path: "/jwapp/sys/homeapp/api/home/currentUser.do")
        var getReq = URLRequest(url: userURL)
        getReq.httpMethod = "GET"
        getReq.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        guard let data = try? await send(getReq),
              let root = try? object(data, label: "用户角色"),
              let datas = root["datas"] as? [String: Any],
              let groups = datas["userGroups"] as? [[String: Any]] else {
            return
        }
        var currentRoleName: String?
        var studentRoleId: String?
        for item in groups {
            let roleName = stringValue(item["roleName"])
            let roleId = stringValue(item["roleId"])
            let isCurrent = (item["currentRole"] as? Bool) == true
                || stringValue(item["currentRole"])?.lowercased() == "true"
            if isCurrent { currentRoleName = roleName }
            if roleName == "学生" { studentRoleId = roleId }
        }
        if currentRoleName != "学生", let studentRoleId, !studentRoleId.isEmpty {
            let switchURL = jwxtBase.appending(path: "/jwapp/sys/homeapp/api/home/changeAppRole.do")
            _ = try? await send(formRequest(switchURL, fields: ["appRole": studentRoleId]))
        }
        roleEnsuredStudent = true
    }

    func fetchDirectEmptyRoomCodes() async throws -> (campuses: [(name: String, code: String)], buildings: [(name: String, code: String)]) {
        if !cachedDirectCampusCodes.isEmpty, !cachedDirectBuildingCodes.isEmpty {
            return (cachedDirectCampusCodes, cachedDirectBuildingCodes)
        }
        await ensureStudentRoleIfNeeded()
        let referer = "https://jwxt.xjtu.edu.cn/jwapp/sys/kxjas/*default/index.do"
        let campusURL = jwxtBase.appending(path: "/jwapp/code/83a986fc-e677-400e-99a4-c7bb39c2ca35.do")
        let buildingURL = jwxtBase.appending(path: "/jwapp/code/551fbcc3-cf07-4566-af1e-fc7ce272ddc1.do")

        let campusData = try await send(formRequest(campusURL, fields: [:], referer: referer))
        let buildingData = try await send(formRequest(buildingURL, fields: [:], referer: referer))
        let campuses = parseJwxtCodeRows(try object(campusData, label: "校区代码"))
        let buildings = parseJwxtCodeRows(try object(buildingData, label: "教学楼代码"))
        guard !campuses.isEmpty, !buildings.isEmpty else {
            throw CampusAPIError.invalidResponse("教务系统未返回校区或教学楼代码列表。")
        }
        cachedDirectCampusCodes = campuses
        cachedDirectBuildingCodes = buildings
        return (campuses, buildings)
    }

    func queryDirectEmptyRooms(
        campusCode: String,
        buildingCode: String,
        date: String,
        startSection: Int,
        endSection: Int
    ) async throws -> [DirectEmptyRoomRow] {
        await ensureStudentRoleIfNeeded()
        let referer = "https://jwxt.xjtu.edu.cn/jwapp/sys/kxjas/*default/index.do"
        let url = jwxtBase.appending(path: "/jwapp/sys/kxjas/modules/kxjscx/cxkxjs.do")
        let data = try await send(formRequest(url, fields: [
            "XXXQDM": campusCode,
            "JXLDM": buildingCode,
            "KXRQ": date,
            "KSJC": String(startSection),
            "JSJC": String(endSection),
            "pageSize": "500",
            "pageNumber": "1"
        ], referer: referer))
        let root = try object(data, label: "空闲教室")
        let rows = nestedObjects(root, keys: ["datas", "cxkxjs", "rows"])
        return rows.compactMap { row in
            if row["JASLXDM"] is NSNull { return nil }
            guard let name = stringValue(row["JASMC"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  !name.contains("测试专用") else { return nil }
            return DirectEmptyRoomRow(
                name: name,
                buildingName: stringValue(row["JXLDM_DISPLAY"]) ?? "",
                roomType: stringValue(row["JASLXDM_DISPLAY"]) ?? "普通教室",
                capacity: intValue(row["SKZWS"]) ?? 0,
                examCapacity: intValue(row["KSZWS"]) ?? 0,
                campusName: stringValue(row["XXXQDM_DISPLAY"]) ?? ""
            )
        }.sorted { $0.name < $1.name }
    }

    private func parseJwxtCodeRows(_ root: [String: Any]) -> [(name: String, code: String)] {
        let rows = nestedObjects(root, keys: ["datas", "code", "rows"])
        var out: [(name: String, code: String)] = []
        for row in rows {
            let name = ["name", "NAME", "text", "label", "MC", "DM_DISPLAY"]
                .compactMap { stringValue(row[$0])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
                .first
            let code = ["id", "ID", "value", "code", "DM"]
                .compactMap { stringValue(row[$0])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
                .first
            if let name, let code {
                out.append((name, code))
            }
        }
        return out
    }

    // MARK: - Internal Transport & Re-Auth

    private static func weeksLabel(fromBitString bits: String?) -> String {
        guard let bits, !bits.isEmpty else { return "" }
        guard bits.allSatisfy({ $0 == "0" || $0 == "1" }) else { return bits }
        let weeks = bits.enumerated().compactMap { index, bit in bit == "1" ? index + 1 : nil }
        guard !weeks.isEmpty else { return bits }
        var ranges: [String] = []
        var start = weeks[0]
        var previous = start
        for week in weeks.dropFirst() {
            if week == previous + 1 {
                previous = week
            } else {
                ranges.append(start == previous ? "\(start)" : "\(start)-\(previous)")
                start = week
                previous = week
            }
        }
        ranges.append(start == previous ? "\(start)" : "\(start)-\(previous)")
        return ranges.joined(separator: ", ") + "周"
    }

    private func formRequest(_ url: URL, fields: [String: String], referer: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = formEncoded(fields).data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(referer ?? jwxtHome.absoluteString, forHTTPHeaderField: "Referer")
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        try await ensureJwxtPage(forceReload: false)
        do {
            return try await performFetch(request)
        } catch let error as CampusAPIError {
            switch error {
            case .loginRequired, .authenticationFailure:
                // Attempt silent CAS SSO renewal via top-level WebView navigation using TGC cookie!
                hasLoadedJwxtPage = false
                try await ensureJwxtPage(forceReload: true)
                await persistCookies()
                return try await performFetch(request)
            case .service(let msg) where msg.contains("无法读取接口响应"):
                // Cross-origin 302 to login.xjtu.edu.cn inside fetch() triggers CORS status 0 -> renew via top-level CAS SSO!
                hasLoadedJwxtPage = false
                try await ensureJwxtPage(forceReload: true)
                await persistCookies()
                return try await performFetch(request)
            default:
                throw error
            }
        }
    }

    private func performFetch(_ request: URLRequest) async throws -> Data {
        do {
            guard let url = request.url else {
                throw CampusAPIError.invalidResponse("学校系统请求地址无效。")
            }
            let method = request.httpMethod ?? "GET"
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let referrer = request.value(forHTTPHeaderField: "Referer") ?? jwxtHome.absoluteString
            let headers = (request.allHTTPHeaderFields ?? [:]).filter { name, _ in
                !["cookie", "referer", "origin", "host", "content-length"].contains(name.lowercased())
            }
            let result = try await webView.callAsyncJavaScript(
                """
                let options = { method, headers, credentials: 'include', cache: 'no-store' };
                if (referrer) options.referrer = referrer;
                if (method !== 'GET' && method !== 'HEAD') options.body = body;
                try {
                    const response = await fetch(url, options);
                    return { status: response.status, url: response.url, body: await response.text(), error: '' };
                } catch (error) {
                    return { status: 0, url: location.href, body: '', error: String(error) };
                }
                """,
                arguments: [
                    "url": url.absoluteString,
                    "method": method,
                    "headers": headers,
                    "referrer": referrer,
                    "body": body
                ],
                in: nil,
                contentWorld: .page
            )
            guard let response = result as? [String: Any],
                  let status = (response["status"] as? NSNumber)?.intValue,
                  let responseURL = URL(string: response["url"] as? String ?? ""),
                  let text = response["body"] as? String else {
                throw CampusAPIError.invalidResponse("教务系统没有返回有效的页面数据。")
            }
            if responseURL.host == "login.xjtu.edu.cn" {
                throw CampusAPIError.authenticationFailure("教务接口 \(url.path) 被重定向到统一认证页面。")
            }
            if status == 401 || status == 403 {
                throw CampusAPIError.authenticationFailure("教务接口 \(url.path) 返回 HTTP \(status)。")
            }
            if status == 0 {
                let detail = response["error"] as? String ?? "未知错误"
                throw CampusAPIError.service("教务页面无法读取接口响应：\(detail)")
            }
            guard (200..<300).contains(status) else {
                throw CampusAPIError.service("学校系统暂时不可用（HTTP \(status)）。")
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                throw CampusAPIError.authenticationFailure("教务接口 \(url.path) 返回了网页内容，未返回 JSON 数据。")
            }
            return Data(text.utf8)
        } catch let error as CampusAPIError {
            throw error
        } catch {
            throw CampusAPIError.service("连接学校系统失败：\(error.localizedDescription)")
        }
    }

    private func object(_ data: Data, label: String) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: data), let result = value as? [String: Any] else {
            throw CampusAPIError.invalidResponse("\(label)数据格式无法识别。")
        }
        return result
    }

    static func campusDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }

    private func nestedObjects(_ root: [String: Any], keys: [String]) -> [[String: Any]] {
        var value: Any = root
        for key in keys {
            guard let object = value as? [String: Any], let next = object[key] else { return [] }
            value = next
        }
        return value as? [[String: Any]] ?? []
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
    }
}

struct CampusAPIWebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private func stringValue(_ value: Any?) -> String? {
    guard let value else { return nil }
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

private func intValue(_ value: Any?) -> Int? {
    guard let value else { return nil }
    return (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init)
}

private func doubleValue(_ value: Any?) -> Double? {
    guard let value else { return nil }
    return (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

enum SessionCookieVault {
    private static let service = Bundle.main.bundleIdentifier ?? "cn.xjtu.toolbox.ios"
    private static let account = "campus-web-session"
    private static let rollingLifetime: TimeInterval = 30 * 86_400

    static func isCampusDomain(_ rawDomain: String) -> Bool {
        let clean = rawDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return clean == "xjtu.edu.cn" || clean.hasSuffix(".xjtu.edu.cn")
    }

    static func cookieKey(_ cookie: HTTPCookie) -> String {
        let cleanDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(cleanDomain)|\(cookie.path)|\(cookie.name)"
    }

    private static func recordKey(_ record: [String: Any]) -> String? {
        guard let domain = (record[HTTPCookiePropertyKey.domain.rawValue] as? String)?
            .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              let path = record[HTTPCookiePropertyKey.path.rawValue] as? String,
              let name = record[HTTPCookiePropertyKey.name.rawValue] as? String else {
            return nil
        }
        return "\(domain)|\(path)|\(name)"
    }

    /// Promotes session-only `.xjtu.edu.cn` cookies to persistent cookies with a rolling 30-day
    /// client-side expiry so iOS WebKit does not wipe `TGC` / `WEU` / `JSESSIONID` when suspending
    /// background processes. Server-side session expiry is still respected when the server rejects them.
    static func promoteSessionCookies(_ cookies: [HTTPCookie], now: Date = .now) -> [HTTPCookie] {
        let rollingExpiry = now.addingTimeInterval(rollingLifetime)
        return cookies.compactMap { cookie in
            guard isCampusDomain(cookie.domain) else { return nil }
            if cookie.value.isEmpty { return nil }
            if let exp = cookie.expiresDate, exp <= now { return nil }

            var props = cookie.properties ?? [:]
            props[HTTPCookiePropertyKey.name] = cookie.name
            props[HTTPCookiePropertyKey.value] = cookie.value
            props[HTTPCookiePropertyKey.domain] = cookie.domain
            props[HTTPCookiePropertyKey.path] = cookie.path
            props.removeValue(forKey: HTTPCookiePropertyKey.discard)
            props.removeValue(forKey: HTTPCookiePropertyKey("SessionOnly"))
            if cookie.isSessionOnly || props[HTTPCookiePropertyKey.expires] == nil {
                props[HTTPCookiePropertyKey.expires] = rollingExpiry
            }
            return HTTPCookie(properties: props) ?? cookie
        }
    }

    static func save(_ cookies: [HTTPCookie], now: Date = .now) {
        let rollingExpiry = now.addingTimeInterval(rollingLifetime)
        var mergedByKey: [String: [String: Any]] = [:]

        for oldRecord in loadRawRecords() {
            guard let key = recordKey(oldRecord) else { continue }
            if let exp = oldRecord[HTTPCookiePropertyKey.expires.rawValue] as? Date, exp <= now {
                continue
            }
            mergedByKey[key] = oldRecord
        }

        for cookie in cookies where isCampusDomain(cookie.domain) {
            let key = cookieKey(cookie)
            if cookie.value.isEmpty {
                mergedByKey.removeValue(forKey: key)
                continue
            }
            if let exp = cookie.expiresDate, exp <= now {
                mergedByKey.removeValue(forKey: key)
                continue
            }

            var record: [String: Any] = [
                HTTPCookiePropertyKey.name.rawValue: cookie.name,
                HTTPCookiePropertyKey.value.rawValue: cookie.value,
                HTTPCookiePropertyKey.domain.rawValue: cookie.domain,
                HTTPCookiePropertyKey.path.rawValue: cookie.path
            ]
            for (propKey, value) in cookie.properties ?? [:] where
                value is String || value is Date || value is NSNumber || value is Data {
                if propKey == .discard || propKey.rawValue == "SessionOnly" { continue }
                record[propKey.rawValue] = value
            }
            if cookie.isSessionOnly || record[HTTPCookiePropertyKey.expires.rawValue] == nil {
                record[HTTPCookiePropertyKey.expires.rawValue] = rollingExpiry
            }
            mergedByKey[key] = record
        }

        let records = Array(mergedByKey.values)
        guard !records.isEmpty,
              let data = try? PropertyListSerialization.data(fromPropertyList: records, format: .binary, options: 0) else {
            return
        }

        var query = baseQuery
        let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(query as CFDictionary, nil)
        }
    }

    static func load(now: Date = .now) -> [HTTPCookie] {
        loadRawRecords().compactMap { record in
            if let exp = record[HTTPCookiePropertyKey.expires.rawValue] as? Date, exp <= now {
                return nil
            }
            var properties = record.reduce(into: [HTTPCookiePropertyKey: Any]()) { result, entry in
                if entry.key == HTTPCookiePropertyKey.discard.rawValue || entry.key == "SessionOnly" { return }
                result[HTTPCookiePropertyKey(entry.key)] = entry.value
            }
            if properties[HTTPCookiePropertyKey.expires] == nil {
                properties[HTTPCookiePropertyKey.expires] = now.addingTimeInterval(rollingLifetime)
            }
            return HTTPCookie(properties: properties)
        }
    }

    private static func loadRawRecords() -> [[String: Any]] {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let records = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
            return []
        }
        return records
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
