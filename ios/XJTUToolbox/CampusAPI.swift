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

enum SessionCheckResult: Equatable {
    case valid
    case loginRequired
    case transientError(String)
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
    private let cookieJar = CampusCookieJar()
    private let redirectDelegate: CampusRedirectDelegate
    private let httpSession: URLSession

    private let jwxtHome = URL(string: "https://jwxt.xjtu.edu.cn/jwapp/sys/homeapp/index.do")!
    private let jwxtBase = URL(string: "https://jwxt.xjtu.edu.cn")!

    private var pageWaiters: [CheckedContinuation<Void, Error>] = []
    private var isNavigatingToJwxt = false
    private var didRetryJwxtNavigation = false
    private var didFollowTicketCleanNavigation = false
    private var hasLoadedJwxtPage = false
    private var navigationTimeoutTask: Task<Void, Never>?

    private var roleEnsuredStudent = false
    private var cachedStudentRoleId: String?
    private var subAppReadyAt: [String: Date] = [:]
    private let subAppTTL: TimeInterval = 5 * 60
    private var cachedDirectCampusCodes: [(name: String, code: String)] = []
    private var cachedDirectBuildingCodes: [(name: String, code: String)] = []
    private var inflightTgcRefreshTask: Task<Bool, Never>?
    private var inflightSilentCasTask: Task<Bool, Never>?

    override init() {
        let configuration = WKWebViewConfiguration()
        // Share the same WebKit cookie store across login, JWXT, Library, and LMS.
        configuration.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: configuration)
        wv.customUserAgent = CampusHTTPConstants.userAgent
        self.webView = wv

        let delegate = CampusRedirectDelegate(cookieJar: cookieJar)
        self.redirectDelegate = delegate
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.httpCookieStorage = nil
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        sessionConfig.timeoutIntervalForRequest = 20
        sessionConfig.timeoutIntervalForResource = 30
        self.httpSession = URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)

        super.init()
        webView.navigationDelegate = self
    }

    deinit {
        httpSession.invalidateAndCancel()
    }

    private func jwxtURL(_ path: String) -> URL {
        URL(string: "https://jwxt.xjtu.edu.cn\(path)")!
    }

    // MARK: - Persistent Cookie Management & Keep-Alive

    func importCookies(_ webCookies: [HTTPCookie]) async {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let promoted = SessionCookieVault.promoteSessionCookies(webCookies)
        cookieJar.setCookies(promoted)
        for cookie in promoted {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
        resetSubAppCaches()
        hasLoadedJwxtPage = false
        if isNavigatingToJwxt {
            webView.stopLoading()
            finishPageNavigation(.failure(CampusAPIError.loginRequired))
        }
        await persistCookies()
    }

    /// Merges cookies from Keychain and `WKHTTPCookieStore` into the native `CampusCookieJar`.
    func syncCookiesToHTTPStorage(allowWebKit: Bool = true) async {
        cookieJar.setCookies(SessionCookieVault.load())
        guard allowWebKit else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    /// Writes any new cookies captured by native `URLSession` back to Keychain and `WKHTTPCookieStore`.
    private func syncCookiesFromHTTPStorageToSystem(allowWebKit: Bool = true) async {
        let nativeCookies = SessionCookieVault.promoteSessionCookies(cookieJar.allCookies())
        let removedKeys = cookieJar.drainRemovedKeys()
        if !nativeCookies.isEmpty || !removedKeys.isEmpty {
            SessionCookieVault.save(nativeCookies, removingKeys: removedKeys)
        }
        guard allowWebKit else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in nativeCookies {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    /// Reads all current WebKit + native HTTP cookies, promotes session-only campus cookies to
    /// 30-day rolling persistent cookies, and saves the merged set into Keychain.
    func persistCookies() async {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let nativeCookies = cookieJar.allCookies()
        let removedKeys = cookieJar.drainRemovedKeys()
        let combined = wkCookies + nativeCookies
        let promoted = SessionCookieVault.promoteSessionCookies(combined)
        cookieJar.setCookies(promoted)
        for cookie in promoted {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
        SessionCookieVault.save(combined, removingKeys: removedKeys)
    }

    func restorePersistedCookies() async {
        let restored = SessionCookieVault.load()
        guard !restored.isEmpty else { return }
        cookieJar.setCookies(restored)
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in restored {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    func restoreMissingCookiesIfNeeded() async {
        let saved = SessionCookieVault.load()
        guard !saved.isEmpty else { return }
        cookieJar.setCookies(saved)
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

    func clearAllSessionData() async {
        CampusCredentialVault.clear()
        SessionCookieVault.clear()
        cookieJar.clear()
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let all: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        for cookie in all where SessionCookieVault.isCampusDomain(cookie.domain) {
            await withCheckedContinuation { continuation in
                store.delete(cookie) { continuation.resume() }
            }
        }
        resetSubAppCaches()
        cachedDirectCampusCodes = []
        cachedDirectBuildingCodes = []
        hasLoadedJwxtPage = false
        CasAuthClient.resetWebVpnCache()
    }

    private func resetSubAppCaches() {
        roleEnsuredStudent = false
        cachedStudentRoleId = nil
        subAppReadyAt.removeAll()
    }

    /// Silent CAS renewal using Keychain-saved credentials (if enabled and not password-latched).
    /// Coalesced via `inflightSilentCasTask` so concurrent callers share a single CAS flow.
    func attemptSilentCasRenewal(allowWebKit: Bool = true) async -> Bool {
        if let existing = inflightSilentCasTask {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] in
            let renewed = await CasAuthClient.silentRenewJwxtSession(allowWebKit: allowWebKit)
            guard let self else { return renewed }
            defer { self.inflightSilentCasTask = nil }
            if renewed {
                await self.syncCookiesToHTTPStorage(allowWebKit: allowWebKit)
                self.resetSubAppCaches()
                self.hasLoadedJwxtPage = false
                if allowWebKit {
                    await self.persistCookies()
                }
            }
            return renewed
        }
        inflightSilentCasTask = task
        return await task.value
    }

    /// Silent heartbeat: restores evicted cookies, touches JWXT (auto-renewing via TGC or Keychain
    /// credentials if needed), and saves updated cookies.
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

    /// Lightweight pure-native heartbeat for `BGAppRefreshTask` (strictly zero `WKWebView` / WebKit IPC).
    func backgroundKeepAlive() async -> Bool {
        cookieJar.setCookies(SessionCookieVault.load())
        do {
            _ = try await currentTerm(allowWebKit: false)
            let nativeCookies = SessionCookieVault.promoteSessionCookies(cookieJar.allCookies())
            let removedKeys = cookieJar.drainRemovedKeys()
            if !nativeCookies.isEmpty || !removedKeys.isEmpty {
                SessionCookieVault.save(nativeCookies, removingKeys: removedKeys)
            }
            return true
        } catch {
            return false
        }
    }

    func checkSessionStatus() async -> SessionCheckResult {
        await restoreMissingCookiesIfNeeded()
        do {
            _ = try await currentTerm()
            await persistCookies()
            return .valid
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            return .loginRequired
        } catch {
            return .transientError(error.localizedDescription)
        }
    }

    func hasValidJwxtSession() async -> Bool {
        await checkSessionStatus() == .valid
    }

    // MARK: - Top-level JWXT WebView Fallback (for JS auto-submit CAS forms)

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

        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        if host == "login.xjtu.edu.cn" || path.contains("/cas/login")
            || (host == "org.xjtu.edu.cn" && (path.contains("openplatform/login") || path.contains("login"))) {
            hasLoadedJwxtPage = false
            finishPageNavigation(.failure(CampusAPIError.loginRequired))
            return
        }

        if host == jwxtBase.host?.lowercased() {
            if url.query?.contains("ticket=") == true, !didFollowTicketCleanNavigation {
                didFollowTicketCleanNavigation = true
                startJwxtNavigationLoad()
                return
            }
            Task { @MainActor in
                let hasLoginForm = (try? await webView.evaluateJavaScript(
                    "Boolean(document.getElementById('loginForm') || document.getElementById('fm1') || document.querySelector('input[name=\"secState\"]'))"
                ) as? Bool) ?? false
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

    // MARK: - Wisedu Emap Sub-App Role & Session Initialization

    private func ensureStudentRoleIfNeeded(force: Bool = false) async {
        if !force, roleEnsuredStudent { return }
        let userURL = jwxtURL("/jwapp/sys/homeapp/api/home/currentUser.do")
        var getReq = URLRequest(url: userURL)
        getReq.httpMethod = "GET"
        getReq.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        getReq.setValue("https://jwxt.xjtu.edu.cn/jwapp/sys/homeapp/home/index.html?av=&contextPath=/jwapp", forHTTPHeaderField: "Referer")
        guard let data = try? await send(getReq, expectJSON: true),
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
        cachedStudentRoleId = studentRoleId
        if currentRoleName != "学生", let studentRoleId, !studentRoleId.isEmpty {
            let switchURL = jwxtURL("/jwapp/sys/homeapp/api/home/changeAppRole.do")
            _ = try? await send(formRequest(switchURL, fields: ["appRole": studentRoleId]), expectJSON: false)
        }
        roleEnsuredStudent = true
    }

    /// Initializes a Wisedu Emap sub-app (such as `cjcx`, `studentWdksapApp`, or `kxjas`) by ensuring
    /// the student role and visiting `/*default/index.do` so the sub-app `_WEU` session is established.
    private func enterSubApp(_ app: String, force: Bool = false) async throws {
        if !force, let ts = subAppReadyAt[app], Date().timeIntervalSince(ts) < subAppTTL {
            return
        }
        await ensureStudentRoleIfNeeded(force: force)
        let appIndex = jwxtURL("/jwapp/sys/\(app)/*default/index.do")
        if let roleId = cachedStudentRoleId, !roleId.isEmpty {
            let setRoleURL = jwxtURL("/jwapp/sys/jwpubapp/pub/setJwCommonAppRole.do")
            _ = try? await send(
                formRequest(setRoleURL, fields: ["ROLEID": roleId], referer: appIndex.absoluteString),
                expectJSON: false
            )
        }
        var initReq = URLRequest(url: appIndex)
        initReq.httpMethod = "GET"
        initReq.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        initReq.setValue(jwxtHome.absoluteString, forHTTPHeaderField: "Referer")
        _ = try await send(initReq, expectJSON: false)
        subAppReadyAt[app] = Date()
    }

    // MARK: - JWXT Academic Endpoints

    func currentTerm(allowWebKit: Bool = true) async throws -> String {
        let url = jwxtURL("/jwapp/sys/wdkb/modules/jshkcb/dqxnxq.do")
        let data = try await send(formRequest(url, fields: [:], referer: "https://jwxt.xjtu.edu.cn/jwapp/sys/wdkb/*default/index.do"), allowWebKit: allowWebKit)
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
        let url = jwxtURL("/jwapp/sys/wdkb/modules/jshkcb/cxjcs.do")
        let data = try await send(formRequest(url, fields: [
            "XN": "\(parts[0])-\(parts[1])",
            "XQ": String(parts[2])
        ], referer: "https://jwxt.xjtu.edu.cn/jwapp/sys/wdkb/*default/index.do"))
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
        let activeWeek = (1...totalWeeks).contains(computedWeek) ? computedWeek : 0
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

    struct JwxtScheduleBundle {
        let courses: [Course]
        let changes: [ScheduleChangeEvent]
        let unscheduled: [UnscheduledCourse]
    }

    func scheduleWithChanges(term: String) async throws -> JwxtScheduleBundle {
        try await enterSubApp("wdkb")
        let rows: [[String: Any]]
        do {
            rows = try await fetchScheduleRows(term: term)
        } catch CampusAPIError.authenticationFailure {
            subAppReadyAt.removeValue(forKey: "wdkb")
            roleEnsuredStudent = false
            try await enterSubApp("wdkb", force: true)
            rows = try await fetchScheduleRows(term: term)
        }

        var baseCourses: [Course] = []
        var seenIds = Set<String>()
        for row in rows {
            guard let name = stringValue(row["KCM"])?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let day = intValue(row["SKXQ"]), (1...7).contains(day) else { continue }
            let start = max(1, intValue(row["KSJC"]) ?? 1)
            let end = max(start, intValue(row["JSJC"]) ?? start)
            let courseType = stringValue(row["KCXZMC"])?.nonEmpty
                ?? stringValue(row["KCXZDM_DISPLAY"])?.nonEmpty
                ?? stringValue(row["KCFLMC"]) ?? ""
            let c = Course(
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
                jxbid: stringValue(row["JXBID"]) ?? "",
                courseCode: stringValue(row["KCH"]) ?? "",
                courseType: courseType
            )
            if !seenIds.contains(c.id) {
                seenIds.insert(c.id)
                baseCourses.append(c)
            }
        }

        let rawChanges = (try? await fetchRawScheduleChanges(term: term)) ?? []
        let unscheduled = (try? await fetchUnscheduledCourses(term: term)) ?? []
        let (mergedCourses, events) = Self.applyScheduleChanges(courses: baseCourses, rawChanges: rawChanges, term: term)
        return JwxtScheduleBundle(courses: mergedCourses, changes: events, unscheduled: unscheduled)
    }

    func schedule(term: String) async throws -> [Course] {
        try await scheduleWithChanges(term: term).courses
    }

    private func fetchScheduleRows(term: String) async throws -> [[String: Any]] {
        let url = jwxtURL("/jwapp/sys/wdkb/modules/xskcb/xskcb.do")
        let data = try await send(formRequest(
            url,
            fields: ["XNXQDM": term],
            referer: "https://jwxt.xjtu.edu.cn/jwapp/sys/wdkb/*default/index.do"
        ))
        let root = try object(data, label: "课表")
        return nestedObjects(root, keys: ["datas", "xskcb", "rows"])
    }

    private func fetchRawScheduleChanges(term: String) async throws -> [RawScheduleChange] {
        let url = jwxtURL("/jwapp/sys/wdkb/modules/xskcb/xsdkkc.do")
        let data = try await send(formRequest(
            url,
            fields: ["XNXQDM": term],
            referer: "https://jwxt.xjtu.edu.cn/jwapp/sys/wdkb/*default/index.do"
        ))
        let root = try object(data, label: "调停课")
        let rows = nestedObjects(root, keys: ["datas", "xsdkkc", "rows"])
        return rows.compactMap { row in
            let rawType = (stringValue(row["TKLXDM"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedType = rawType.drop(while: { $0 == "0" })
            let kind: ScheduleChangeKind
            switch normalizedType {
            case "1": kind = .moved
            case "2": kind = .cancelled
            case "3": kind = .added
            default: return nil
            }
            return RawScheduleChange(
                kind: kind,
                jxbid: stringValue(row["JXBID"]) ?? "",
                courseName: stringValue(row["KCM"]) ?? "",
                courseCode: stringValue(row["KCH"]) ?? "",
                weeks: stringValue(row["SKZC"]) ?? "",
                day: intValue(row["SKXQ"]) ?? 0,
                start: intValue(row["KSJC"]) ?? 0,
                end: intValue(row["JSJC"]) ?? 0,
                location: stringValue(row["JASMC"]) ?? "",
                teacher: Self.cleanChangeTeacherNames(stringValue(row["YSKJS"]) ?? ""),
                toWeeks: stringValue(row["XSKZC"]) ?? "",
                toDay: intValue(row["XSKXQ"]) ?? 0,
                toStart: intValue(row["XKSJC"]) ?? 0,
                toEnd: intValue(row["XJSJC"]) ?? 0,
                toLocation: stringValue(row["XJASMC"]) ?? "",
                toTeacher: Self.cleanChangeTeacherNames(stringValue(row["XSKJS"]) ?? ""),
                appliedAt: stringValue(row["SQSJ"]) ?? ""
            )
        }
    }

    private func fetchUnscheduledCourses(term: String) async throws -> [UnscheduledCourse] {
        let url = jwxtURL("/jwapp/sys/wdkb/modules/xskcb/xswpkc.do")
        let data = try await send(formRequest(
            url,
            fields: ["XNXQDM": term],
            referer: "https://jwxt.xjtu.edu.cn/jwapp/sys/wdkb/*default/index.do"
        ))
        let root = try object(data, label: "未排课")
        let rows = nestedObjects(root, keys: ["datas", "xswpkc", "rows"])
        return rows.compactMap { row in
            guard let name = stringValue(row["KCM"])?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return nil
            }
            return UnscheduledCourse(
                courseName: name,
                courseCode: stringValue(row["KCH"]) ?? "",
                teacher: stringValue(row["SKJS"]) ?? "",
                weeksText: stringValue(row["ZCMC"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                    ?? Self.weeksLabel(fromBitString: stringValue(row["SKZC"])),
                credits: stringValue(row["XF"]) ?? ""
            )
        }
    }

    private struct RawScheduleChange {
        let kind: ScheduleChangeKind
        let jxbid: String
        let courseName: String
        let courseCode: String
        let weeks: String
        let day: Int
        let start: Int
        let end: Int
        let location: String
        let teacher: String
        let toWeeks: String
        let toDay: Int
        let toStart: Int
        let toEnd: Int
        let toLocation: String
        let toTeacher: String
        let appliedAt: String
    }

    private static func cleanChangeTeacherNames(_ raw: String) -> String {
        raw.split(separator: ",")
            .map { $0.split(separator: "/", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            .filter { !$0.isEmpty }
            .joined(separator: ",")
    }

    private static func applyScheduleChanges(
        courses: [Course],
        rawChanges: [RawScheduleChange],
        term: String
    ) -> (courses: [Course], events: [ScheduleChangeEvent]) {
        guard !rawChanges.isEmpty else { return (courses, []) }
        var result = courses
        var events: [ScheduleChangeEvent] = []

        for c in rawChanges.sorted(by: { $0.appliedAt < $1.appliedAt }) {
            var origin: Course?
            if c.kind != .added {
                let hitIndices = result.indices.filter { idx in
                    let item = result[idx]
                    return !c.jxbid.isEmpty && item.jxbid == c.jxbid && courseCoversChange(item, change: c)
                }
                if let firstIdx = hitIndices.first {
                    origin = result[firstIdx]
                }
                for idx in hitIndices.reversed() {
                    let hit = result.remove(at: idx)
                    result.append(contentsOf: carveCourse(hit, change: c))
                }
            }

            if c.kind != .cancelled,
               (1...7).contains(c.toDay),
               c.toStart > 0,
               c.toEnd >= c.toStart,
               c.toWeeks.contains("1") {
                let base = origin ?? result.first(where: { !c.jxbid.isEmpty && $0.jxbid == c.jxbid })
                let teacher = (base != nil && c.toTeacher == c.teacher) ? (base?.teacher ?? "") : c.toTeacher
                let resolvedTeacher = teacher.isEmpty ? (base?.teacher ?? "") : teacher
                let resolvedRoom = c.toLocation.isEmpty ? (c.location.isEmpty ? (base?.room ?? "") : c.location) : c.toLocation
                let resolvedName = c.courseName.isEmpty ? (base?.name ?? "") : c.courseName
                result.append(Course(
                    name: resolvedName,
                    teacher: resolvedTeacher,
                    room: resolvedRoom,
                    start: c.toStart,
                    end: c.toEnd,
                    weekday: c.toDay,
                    weekBits: c.toWeeks,
                    weeksText: Self.weeksLabel(fromBitString: c.toWeeks),
                    termCode: term,
                    jxbid: c.jxbid,
                    courseCode: c.courseCode.isEmpty ? (base?.courseCode ?? "") : c.courseCode,
                    courseType: base?.courseType ?? ""
                ))
            }

            events.append(ScheduleChangeEvent(
                kind: c.kind,
                courseName: c.courseName,
                courseCode: c.courseCode,
                fromDay: c.day,
                fromStart: c.start,
                fromEnd: c.end,
                fromLocation: c.location,
                toDay: c.toDay,
                toStart: c.toStart,
                toEnd: c.toEnd,
                toLocation: c.toLocation,
                appliedAt: c.appliedAt
            ))
        }

        return (mergeSameSlotCourses(result), events)
    }

    private static func courseCoversChange(_ course: Course, change: RawScheduleChange) -> Bool {
        guard course.weekday == change.day,
              course.start <= change.start,
              course.end >= change.end else { return false }
        let cChars = Array(course.weekBits)
        let chChars = Array(change.weeks)
        let n = min(cChars.count, chChars.count)
        for i in 0..<n where cChars[i] == "1" && chChars[i] == "1" {
            return true
        }
        return false
    }

    private static func carveCourse(_ course: Course, change: RawScheduleChange) -> [Course] {
        let a = Array(course.weekBits)
        let b = Array(change.weeks)
        let len = max(a.count, b.count)
        var keptChars: [Character] = []
        var removedChars: [Character] = []
        keptChars.reserveCapacity(len)
        removedChars.reserveCapacity(len)
        for i in 0..<len {
            let own = i < a.count ? a[i] == "1" : false
            let gone = i < b.count ? b[i] == "1" : false
            keptChars.append((own && !gone) ? "1" : "0")
            removedChars.append((own && gone) ? "1" : "0")
        }
        let kept = String(keptChars)
        let removed = String(removedChars)
        var pieces: [Course] = []
        if kept.contains("1") {
            pieces.append(Course(
                name: course.name,
                teacher: course.teacher,
                room: course.room,
                start: course.start,
                end: course.end,
                weekday: course.weekday,
                weekBits: kept,
                weeksText: Self.weeksLabel(fromBitString: kept),
                termCode: course.termCode,
                jxbid: course.jxbid,
                courseCode: course.courseCode,
                courseType: course.courseType
            ))
        }
        if course.start < change.start {
            pieces.append(Course(
                name: course.name,
                teacher: course.teacher,
                room: course.room,
                start: course.start,
                end: change.start - 1,
                weekday: course.weekday,
                weekBits: removed,
                weeksText: Self.weeksLabel(fromBitString: removed),
                termCode: course.termCode,
                jxbid: course.jxbid,
                courseCode: course.courseCode,
                courseType: course.courseType
            ))
        }
        if course.end > change.end {
            pieces.append(Course(
                name: course.name,
                teacher: course.teacher,
                room: course.room,
                start: change.end + 1,
                end: course.end,
                weekday: course.weekday,
                weekBits: removed,
                weeksText: Self.weeksLabel(fromBitString: removed),
                termCode: course.termCode,
                jxbid: course.jxbid,
                courseCode: course.courseCode,
                courseType: course.courseType
            ))
        }
        return pieces
    }

    private static func mergeSameSlotCourses(_ list: [Course]) -> [Course] {
        var groups: [String: [Course]] = [:]
        var order: [String] = []
        for c in list {
            let key = "\(c.termCode)|\(c.weekday)|\(c.start)|\(c.end)|\(c.name)|\(c.room)|\(c.teacher)|\(c.jxbid)|\(c.courseCode)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(c)
        }
        return order.compactMap { key -> Course? in
            guard let group = groups[key], let first = group.first else { return nil }
            if group.count == 1 { return first }
            let maxLen = group.map(\.weekBits.count).max() ?? 0
            let mergedBits = (0..<maxLen).map { idx -> Character in
                let active = group.contains { item in
                    let arr = Array(item.weekBits)
                    return idx < arr.count && arr[idx] == "1"
                }
                return active ? "1" : "0"
            }
            let bitStr = String(mergedBits)
            return Course(
                name: first.name,
                teacher: first.teacher,
                room: first.room,
                start: first.start,
                end: first.end,
                weekday: first.weekday,
                weekBits: bitStr,
                weeksText: Self.weeksLabel(fromBitString: bitStr),
                termCode: first.termCode,
                jxbid: first.jxbid,
                courseCode: first.courseCode,
                courseType: first.courseType
            )
        }
    }

    func exams(term: String) async throws -> [Exam] {
        try await enterSubApp("studentWdksapApp")
        let rows: [[String: Any]]
        do {
            rows = try await fetchExamRows(term: term)
        } catch CampusAPIError.authenticationFailure {
            subAppReadyAt.removeValue(forKey: "studentWdksapApp")
            roleEnsuredStudent = false
            try await enterSubApp("studentWdksapApp", force: true)
            rows = try await fetchExamRows(term: term)
        }

        let cal = ExamCountdown.campusCalendar
        let today = cal.startOfDay(for: .now)
        var effectiveRows = rows

        // Fallback: if querying with `XNXQDM` yielded 0 rows, try without term filter and retain only
        // matching-term or upcoming rows so past-semester exams never pollute the agenda.
        if effectiveRows.isEmpty {
            let unfiltered = (try? await fetchExamRows(term: nil)) ?? []
            effectiveRows = unfiltered.filter { row in
                let rowTerm = stringValue(row["XNXQDM"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !rowTerm.isEmpty && rowTerm == term { return true }
                let rawDate = stringValue(row["KSRQ"]) ?? ""
                let rawTime = stringValue(row["KSSJMS"]) ?? stringValue(row["KSSJ"]) ?? ""
                if let d = ExamCountdown.parseDate(rawDate) ?? ExamCountdown.parseDate(rawTime) {
                    return cal.startOfDay(for: d) >= today
                }
                return rowTerm.isEmpty
            }
        }

        var seenKeys = Set<String>()
        var parsed: [Exam] = []
        for row in effectiveRows {
            let courseName = stringValue(row["KCM"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KCMC"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KCH"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            guard let courseName else { continue }

            let rawDate = stringValue(row["KSRQ"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTimeDesc = stringValue(row["KSSJMS"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KSSJ"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KSSJ_DISPLAY"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""

            let normalizedDate = ExamCountdown.extractNormalizedDateString(from: rawDate)
                ?? ExamCountdown.extractNormalizedDateString(from: rawTimeDesc)
                ?? (rawDate.split(separator: " ").first.map(String.init) ?? rawDate)

            let cleanedTime = Self.cleanExamTime(rawTimeDesc: rawTimeDesc, rawDate: rawDate, normalizedDate: normalizedDate)
            let location = stringValue(row["JASMC"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KSDD"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KCJSMC"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
            let seat = stringValue(row["ZWH"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? stringValue(row["KSZWH"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
            let rowTerm = stringValue(row["XNXQDM"])?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? term

            let dedupKey = "\(courseName)_\(normalizedDate)_\(cleanedTime)"
            if seenKeys.contains(dedupKey) { continue }
            seenKeys.insert(dedupKey)

            parsed.append(Exam(
                courseName: courseName,
                courseCode: stringValue(row["KCH"]) ?? "",
                examDate: normalizedDate,
                examTime: cleanedTime,
                location: location,
                seatNumber: seat,
                termCode: rowTerm
            ))
        }
        return parsed
    }

    private func fetchExamRows(term: String?) async throws -> [[String: Any]] {
        let referer = "https://jwxt.xjtu.edu.cn/jwapp/sys/studentWdksapApp/*default/index.do"
        let url = jwxtURL("/jwapp/sys/studentWdksapApp/modules/wdksap/wdksap.do")
        var fields: [String: String] = [
            "*order": "-KSRQ,-KSSJMS",
            "pageSize": "100",
            "pageNumber": "1"
        ]
        if let term, !term.isEmpty {
            fields["XNXQDM"] = term
        }
        let data = try await send(formRequest(url, fields: fields, referer: referer))
        let root = try object(data, label: "考试安排")
        return nestedObjects(root, keys: ["datas", "wdksap", "rows"])
    }

    private static func cleanExamTime(rawTimeDesc: String, rawDate: String, normalizedDate: String) -> String {
        guard !rawTimeDesc.isEmpty else { return "" }
        // If there is an explicit HH:mm-HH:mm range inside KSSJMS, preserve it cleanly.
        let rangePattern = #"(\d{1,2}[:：]\d{2}\s*[-~～—–至到]+\s*\d{1,2}[:：]\d{2})"#
        if let regex = try? NSRegularExpression(pattern: rangePattern),
           let match = regex.firstMatch(in: rawTimeDesc, range: NSRange(rawTimeDesc.startIndex..<rawTimeDesc.endIndex, in: rawTimeDesc)),
           let r = Range(match.range(at: 1), in: rawTimeDesc) {
            return String(rawTimeDesc[r])
                .replacingOccurrences(of: "：", with: ":")
                .replacingOccurrences(of: " ", with: "")
        }
        var cleaned = rawTimeDesc
            .replacingOccurrences(of: normalizedDate, with: "")
            .replacingOccurrences(of: rawDate, with: "")
            .replacingOccurrences(of: #"\d{4}[-/\.年]\d{1,2}[-/\.月]\d{1,2}日?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[（(]\s*(?:星期|周)[一二三四五六日天]\s*[）)]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "- ()（）\t\n "))
        if cleaned.isEmpty { cleaned = rawTimeDesc }
        return cleaned
    }

    func grades() async throws -> [Grade] {
        try await enterSubApp("cjcx")
        do {
            return try await fetchAllGradePages()
        } catch CampusAPIError.authenticationFailure {
            roleEnsuredStudent = false
            subAppReadyAt.removeValue(forKey: "cjcx")
            try await enterSubApp("cjcx", force: true)
            return try await fetchAllGradePages()
        }
    }

    private func fetchAllGradePages() async throws -> [Grade] {
        let url = jwxtURL("/jwapp/sys/cjcx/modules/cjcx/xscjcx.do")
        let referer = "https://jwxt.xjtu.edu.cn/jwapp/sys/cjcx/*default/index.do"
        let querySetting = #"[{"name":"SFYX","caption":"是否有效","linkOpt":"AND","builderList":"cbl_m_List","builder":"m_value_equal","value":"1","value_display":"是"}]"#
        var all: [Grade] = []
        var page = 1
        let pageSize = 100

        while page <= 40 {
            let data = try await send(formRequest(url, fields: [
                "querySetting": querySetting,
                "pageSize": String(pageSize),
                "pageNumber": String(page)
            ], referer: referer))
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
                let isPassed = passRaw == nil ? true : (passRaw == "1")
                let rawPoints = doubleValue(row["XFJD"])
                let countsTowardGPA = rawPoints != nil || (!isPassed && numericScore != nil)
                all.append(Grade(
                    name: name,
                    courseCode: stringValue(row["KCH"]) ?? "",
                    termCode: term,
                    score: scoreText,
                    numericScore: numericScore,
                    credits: doubleValue(row["XF"]) ?? 0,
                    points: rawPoints ?? 0,
                    countsTowardGPA: countsTowardGPA,
                    regularScore: regularScore,
                    regularRatio: regularRatio,
                    finalScore: finalScore,
                    finalRatio: finalRatio,
                    category: stringValue(row["KCLBDM_DISPLAY"]) ?? "",
                    examProp: stringValue(row["CXCKDM_DISPLAY"]) ?? "",
                    passed: isPassed
                ))
            }

            let total = intValue(result["totalSize"]) ?? all.count
            if all.count >= total || rows.count < pageSize { break }
            page += 1
        }
        return all.sorted { $0.termCode > $1.termCode }
    }

    // MARK: - Direct JWXT Empty Classroom Endpoints (Single-Range & Full-Day 1..11 Matrix)

    func fetchDirectEmptyRoomCodes() async throws -> (campuses: [(name: String, code: String)], buildings: [(name: String, code: String)]) {
        if !cachedDirectCampusCodes.isEmpty, !cachedDirectBuildingCodes.isEmpty {
            return (cachedDirectCampusCodes, cachedDirectBuildingCodes)
        }
        try await enterSubApp("kxjas")
        do {
            return try await fetchDirectEmptyRoomCodesRaw()
        } catch CampusAPIError.authenticationFailure {
            subAppReadyAt.removeValue(forKey: "kxjas")
            roleEnsuredStudent = false
            try await enterSubApp("kxjas", force: true)
            return try await fetchDirectEmptyRoomCodesRaw()
        }
    }

    private func fetchDirectEmptyRoomCodesRaw() async throws -> (campuses: [(name: String, code: String)], buildings: [(name: String, code: String)]) {
        let referer = "https://jwxt.xjtu.edu.cn/jwapp/sys/kxjas/*default/index.do"
        let campusURL = jwxtURL("/jwapp/code/83a986fc-e677-400e-99a4-c7bb39c2ca35.do")
        let buildingURL = jwxtURL("/jwapp/code/551fbcc3-cf07-4566-af1e-fc7ce272ddc1.do")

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
        try await enterSubApp("kxjas")
        let referer = "https://jwxt.xjtu.edu.cn/jwapp/sys/kxjas/*default/index.do"
        let url = jwxtURL("/jwapp/sys/kxjas/modules/kxjscx/cxkxjs.do")
        let req = formRequest(url, fields: [
            "XXXQDM": campusCode,
            "JXLDM": buildingCode,
            "KXRQ": date,
            "KSJC": String(startSection),
            "JSJC": String(endSection),
            "pageSize": "500",
            "pageNumber": "1"
        ], referer: referer)
        let data: Data
        do {
            data = try await send(req)
        } catch CampusAPIError.authenticationFailure {
            subAppReadyAt.removeValue(forKey: "kxjas")
            roleEnsuredStudent = false
            try await enterSubApp("kxjas", force: true)
            data = try await send(req)
        }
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

    /// Mirrors Android `EmptyRoomDirectQuery.queryDay`: builds a complete 1..11 section status
    /// matrix directly from JWXT `cxkxjs.do` when the public CDN daily snapshot is unavailable.
    func queryFullDayEmptyRooms(
        campusName: String,
        buildingName: String,
        date: String,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> [EmptyRoomInfo] {
        let codes = try await fetchDirectEmptyRoomCodes()
        let strippedCampus = campusName.replacingOccurrences(of: "校区", with: "")
        let campusCode = codes.campuses.first(where: { $0.name == campusName })?.code
            ?? codes.campuses.first(where: { $0.name.contains(strippedCampus) || strippedCampus.contains($0.name) })?.code
        guard let campusCode else {
            throw CampusAPIError.service("教务系统未找到校区：\(campusName)")
        }
        let buildingCode = codes.buildings.first(where: { $0.name == buildingName })?.code
            ?? codes.buildings.first(where: { $0.name.replacingOccurrences(of: " ", with: "") == buildingName.replacingOccurrences(of: " ", with: "") })?.code
            ?? codes.buildings.first(where: { $0.name.contains(buildingName) || buildingName.contains($0.name) })?.code
        guard let buildingCode else {
            throw CampusAPIError.service("教务系统暂无该教学楼（\(buildingName)）的教室数据。")
        }

        // Step 1: startSection=0, endSection=0 returns all rooms in the building (default occupied = 1)
        let allRows = try await queryDirectEmptyRooms(
            campusCode: campusCode,
            buildingCode: buildingCode,
            date: date,
            startSection: 0,
            endSection: 0
        )
        var statusByRoom: [String: (seats: Int, status: [Int])] = [:]
        for row in allRows {
            statusByRoom[row.name] = (row.capacity, Array(repeating: 1, count: 11))
        }

        // Step 2: Query periods 1...11 in small concurrent batches of up to 3 using `async let`
        let batches: [[Int]] = [[1, 2, 3], [4, 5, 6], [7, 8, 9], [10, 11]]
        var completed = 0
        for batch in batches {
            let batchResults: [(Int, [DirectEmptyRoomRow])]
            if batch.count == 3 {
                async let r0 = queryDirectEmptyRooms(campusCode: campusCode, buildingCode: buildingCode, date: date, startSection: batch[0], endSection: batch[0])
                async let r1 = queryDirectEmptyRooms(campusCode: campusCode, buildingCode: buildingCode, date: date, startSection: batch[1], endSection: batch[1])
                async let r2 = queryDirectEmptyRooms(campusCode: campusCode, buildingCode: buildingCode, date: date, startSection: batch[2], endSection: batch[2])
                batchResults = [
                    (batch[0], try await r0),
                    (batch[1], try await r1),
                    (batch[2], try await r2)
                ]
            } else if batch.count == 2 {
                async let r0 = queryDirectEmptyRooms(campusCode: campusCode, buildingCode: buildingCode, date: date, startSection: batch[0], endSection: batch[0])
                async let r1 = queryDirectEmptyRooms(campusCode: campusCode, buildingCode: buildingCode, date: date, startSection: batch[1], endSection: batch[1])
                batchResults = [
                    (batch[0], try await r0),
                    (batch[1], try await r1)
                ]
            } else {
                var single: [(Int, [DirectEmptyRoomRow])] = []
                for p in batch {
                    let rows = try await queryDirectEmptyRooms(campusCode: campusCode, buildingCode: buildingCode, date: date, startSection: p, endSection: p)
                    single.append((p, rows))
                }
                batchResults = single
            }
            for (period, freeRows) in batchResults {
                for row in freeRows {
                    if var existing = statusByRoom[row.name] {
                        existing.status[period - 1] = 0
                        statusByRoom[row.name] = existing
                    } else {
                        var arr = Array(repeating: 1, count: 11)
                        arr[period - 1] = 0
                        statusByRoom[row.name] = (row.capacity, arr)
                    }
                }
                completed += 1
            }
            onProgress?(completed, 11)
        }

        return statusByRoom.map { name, info in
            EmptyRoomInfo(name: name, building: buildingName, seats: info.seats, status: info.status)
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

    // MARK: - Native HTTP Transport & Two-Tier Silent Re-Auth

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

    private func send(_ request: URLRequest, expectJSON: Bool = true, allowWebKit: Bool = true) async throws -> Data {
        await syncCookiesToHTTPStorage(allowWebKit: allowWebKit)
        do {
            return try await performNativeHTTP(request, expectJSON: expectJSON, allowWebKit: allowWebKit)
        } catch let error as CampusAPIError {
            switch error {
            case .loginRequired, .authenticationFailure:
                // Tier 1: Renew JWXT session via existing CAS TGC cookie (native + optional WebView fallback)
                let tgcOK = await attemptTgcSsoRefresh(allowWebKit: allowWebKit)
                if tgcOK {
                    if let retryData = try? await performNativeHTTP(request, expectJSON: expectJSON, allowWebKit: allowWebKit) {
                        return retryData
                    }
                }
                // Tier 2: TGC itself expired on school server -> attempt silent native credential re-login
                let credOK = await attemptSilentCasRenewal(allowWebKit: allowWebKit)
                if credOK {
                    return try await performNativeHTTP(request, expectJSON: expectJSON, allowWebKit: allowWebKit)
                }
                throw CampusAPIError.loginRequired
            default:
                throw error
            }
        }
    }

    private func attemptTgcSsoRefresh(allowWebKit: Bool = true) async -> Bool {
        if let existing = inflightTgcRefreshTask {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer { self.inflightTgcRefreshTask = nil }

            var req = URLRequest(url: self.jwxtHome)
            req.httpMethod = "GET"
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            if let result = try? await self.executeNativeRequest(req) {
                if (200..<300).contains(result.statusCode),
                   result.finalURL.host?.lowercased() == self.jwxtBase.host,
                   !CasLoginPages.isAuthFailureResponse(result.body) {
                    self.resetSubAppCaches()
                    await self.syncCookiesFromHTTPStorageToSystem(allowWebKit: allowWebKit)
                    return true
                }
                // If CAS returned an intermediate non-login page (e.g., callbackAuthorize auto-submit form),
                // let one more native GET or hidden WKWebView navigation complete the OAuth handshake.
                if result.finalURL.host?.lowercased() == "login.xjtu.edu.cn",
                   !CasLoginPages.isAuthFailureResponse(result.body),
                   CasLoginPages.extractHiddenInput(result.body, name: "execution").isEmpty {
                    if let second = try? await self.executeNativeRequest(req),
                       (200..<300).contains(second.statusCode),
                       second.finalURL.host?.lowercased() == self.jwxtBase.host,
                       !CasLoginPages.isAuthFailureResponse(second.body) {
                        self.resetSubAppCaches()
                        await self.syncCookiesFromHTTPStorageToSystem(allowWebKit: allowWebKit)
                        return true
                    }
                }
            }

            guard allowWebKit else { return false }

            // Last resort for TGC renewal: top-level WKWebView navigation handles JS redirects cleanly
            do {
                self.hasLoadedJwxtPage = false
                try await self.ensureJwxtPage(forceReload: true)
                await self.syncCookiesToHTTPStorage(allowWebKit: true)
                self.resetSubAppCaches()
                await self.persistCookies()
                return true
            } catch {
                return false
            }
        }
        inflightTgcRefreshTask = task
        return await task.value
    }

    static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if (error as? URLError)?.code == .cancelled { return true }
        if (error as NSError).code == NSURLErrorCancelled { return true }
        if case CampusAPIError.service(let message) = error {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = trimmed.lowercased()
            if trimmed == "已取消" || trimmed.hasSuffix("：已取消") || trimmed.hasSuffix(": 已取消")
                || lowered == "cancelled" || lowered == "canceled"
                || lowered.hasSuffix(": cancelled") || lowered.hasSuffix(": canceled") {
                return true
            }
        }
        return false
    }

    private func performNativeHTTP(_ request: URLRequest, expectJSON: Bool, allowWebKit: Bool = true) async throws -> Data {
        do {
            let result = try await executeNativeRequest(request)
            let path = request.url?.path ?? ""

            if result.finalURL.host?.lowercased() == "login.xjtu.edu.cn"
                || result.finalURL.path.contains("/cas/login") {
                throw CampusAPIError.authenticationFailure("教务接口 \(path) 需要重新认证。")
            }
            if result.statusCode == 401 || result.statusCode == 403 {
                throw CampusAPIError.authenticationFailure("教务接口 \(path) 返回 HTTP \(result.statusCode)。")
            }
            guard (200..<300).contains(result.statusCode) else {
                throw CampusAPIError.service("学校系统暂时不可用（HTTP \(result.statusCode)）。")
            }
            if CasLoginPages.isAuthFailureResponse(result.body) {
                throw CampusAPIError.authenticationFailure("教务会话已过期。")
            }
            if expectJSON, result.body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                throw CampusAPIError.authenticationFailure("教务接口 \(path) 返回了网页内容。")
            }
            await syncCookiesFromHTTPStorageToSystem(allowWebKit: allowWebKit)
            return result.data
        } catch let error as CampusAPIError {
            throw error
        } catch where Self.isCancellationError(error) {
            throw CancellationError()
        } catch {
            throw CampusAPIError.service("连接学校系统失败：\(error.localizedDescription)")
        }
    }

    private func executeNativeRequest(_ original: URLRequest) async throws -> (data: Data, statusCode: Int, finalURL: URL, body: String) {
        var req = original
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let url = req.url, let cookieHeader = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await httpSession.data(for: req)
        let http = response as? HTTPURLResponse
        let finalURL = http?.url ?? req.url ?? jwxtHome
        if let http, let respURL = http.url {
            cookieJar.store(from: http, for: respURL)
        }
        let body = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return (data, http?.statusCode ?? 200, finalURL, body)
    }

    private func object(_ data: Data, label: String) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: data), let result = value as? [String: Any] else {
            throw CampusAPIError.invalidResponse("\(label)数据格式无法识别。")
        }
        return result
    }

    private static let campusDayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func campusDate(_ text: String) -> Date? {
        campusDayParser.date(from: text)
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
    if let number = value as? NSNumber {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return number.stringValue
    }
    return nil
}

private func intValue(_ value: Any?) -> Int? {
    guard let value else { return nil }
    if let number = value as? NSNumber {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return number.intValue
    }
    return (value as? String).flatMap(Int.init)
}

private func doubleValue(_ value: Any?) -> Double? {
    guard let value else { return nil }
    if let number = value as? NSNumber {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return number.doubleValue
    }
    return (value as? String).flatMap(Double.init)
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
        return clean == "xjtu.edu.cn"
            || clean.hasSuffix(".xjtu.edu.cn")
            || clean == "202.117.17.144"
            || clean == "chaoxing.com"
            || clean.hasSuffix(".chaoxing.com")
    }

    static func cookieKey(_ cookie: HTTPCookie) -> String {
        let cleanDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let normPath = CampusCookieJar.normalizedPath(cookie.path)
        return "\(cleanDomain)|\(normPath)|\(cookie.name)"
    }

    private static func recordKey(_ record: [String: Any]) -> String? {
        guard let domain = (record[HTTPCookiePropertyKey.domain.rawValue] as? String)?
            .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              let path = record[HTTPCookiePropertyKey.path.rawValue] as? String,
              let name = record[HTTPCookiePropertyKey.name.rawValue] as? String else {
            return nil
        }
        let normPath = CampusCookieJar.normalizedPath(path)
        return "\(domain)|\(normPath)|\(name)"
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

    static func save(_ cookies: [HTTPCookie], removingKeys: Set<String> = [], now: Date = .now) {
        let rollingExpiry = now.addingTimeInterval(rollingLifetime)
        var mergedByKey: [String: [String: Any]] = [:]

        for oldRecord in loadRawRecords() {
            guard let key = recordKey(oldRecord) else { continue }
            if removingKeys.contains(key) { continue }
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
        if records.isEmpty {
            clear()
            return
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: records, format: .binary, options: 0) else {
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

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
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
