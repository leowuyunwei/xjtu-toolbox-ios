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

// MARK: - Course Attendance & Leave Models (`kq.xjtu.edu.cn`)

enum AttendanceStatus: String, CaseIterable {
    case normal
    case late
    case absent
    case leave
    case unknown

    init(code: String?) {
        switch code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "NORMAL", "PRESENT", "1":
            self = .normal
        case "LATE", "2":
            self = .late
        case "ABSENCE", "ABSENT", "3":
            self = .absent
        case "LEAVE", "5":
            self = .leave
        default:
            self = .unknown
        }
    }

    var label: String {
        switch self {
        case .normal: "正常"
        case .late: "迟到"
        case .absent: "缺勤"
        case .leave: "请假"
        case .unknown: "未知"
        }
    }

    var color: Color {
        switch self {
        case .normal: Color.campusGreen
        case .late: Color.campusOrange
        case .absent: Color.campusPink
        case .leave: Color.campusBlue
        case .unknown: Color.campusMuted
        }
    }
}

struct AttendanceTerm: Identifiable, Equatable {
    let id: String
    let name: String
    let startDate: String
    let endDate: String
    let code: String
}

struct AttendanceRecordItem: Identifiable, Equatable {
    let id: String
    let date: String
    let startSection: Int
    let endSection: Int
    let week: Int
    let courseName: String
    let courseCode: String
    let teacher: String
    let location: String
    let status: AttendanceStatus
}

struct AttendanceCourseStatItem: Identifiable, Equatable {
    let id: String
    let courseName: String
    let courseCode: String
    let normalCount: Int
    let lateCount: Int
    let absentCount: Int
    let leaveCount: Int

    var total: Int {
        normalCount + lateCount + absentCount + leaveCount
    }

    var attendedCount: Int {
        normalCount + leaveCount
    }

    var ratePercent: Double {
        guard total > 0 else { return 100.0 }
        return Double(attendedCount) / Double(total) * 100.0
    }
}

struct AttendanceSwipeStream: Identifiable, Equatable {
    let id: String
    let location: String
    let collectTime: String
    let effective: Bool
}

struct AttendanceLeaveItem: Identifiable, Equatable {
    let id: String
    let leaveType: String
    let reason: String
    let applyTime: String
    let startTime: String
    let endTime: String
    let displayStatus: String
    let durationText: String
    let withdrawable: Bool
    let cancellable: Bool
    let affectedCourses: [String]
}

enum CampusCourseCheckInState: Equatable {
    case checkedIn(badge: String, detail: String, status: AttendanceStatus)
    case absent(detail: String)
    case uncheckedUrgent(badge: String, detail: String)
    case uncheckedUpcoming(detail: String)
    case syncing
    case unavailable(detail: String)

    var isCheckedIn: Bool {
        if case .checkedIn = self { return true }
        return false
    }
}

// MARK: - Redirect & Session Helper

private final class KqRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var intendedHost: String?
    private var usingWebVPN = true
    private var capturedLandingURL: URL?

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func prepare(intendedHost: String?, usingWebVPN: Bool = true) {
        lock.lock()
        self.intendedHost = intendedHost
        self.usingWebVPN = usingWebVPN
        self.capturedLandingURL = nil
        lock.unlock()
    }

    var lastLandingURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return capturedLandingURL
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
        let state = currentState()
        if let rawURL = next.url {
            let normalized = Self.normalizeRedirect(
                url: rawURL,
                intendedHost: state.intendedHost,
                usingWebVPN: state.usingWebVPN
            )
            next.url = normalized
            lock.lock()
            capturedLandingURL = normalized
            lock.unlock()
            if state.usingWebVPN && normalized.host?.lowercased() == WebVPNCodec.institution {
                if let ref = next.value(forHTTPHeaderField: "Referer"),
                   !ref.isEmpty,
                   !WebVPNCodec.isWebVpnURL(ref) {
                    next.setValue(WebVPNCodec.toVpnURL(ref), forHTTPHeaderField: "Referer")
                }
                if let origin = next.value(forHTTPHeaderField: "Origin"),
                   !origin.isEmpty,
                   !WebVPNCodec.isWebVpnURL(origin) {
                    next.setValue(WebVPNCodec.gatewayOrigin, forHTTPHeaderField: "Origin")
                }
            }
            if let header = cookieJar.cookieHeaderValue(for: normalized) {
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
            if let url = http.url {
                lock.lock()
                capturedLandingURL = url
                lock.unlock()
            }
        }
        completionHandler(.allow)
    }

    private func currentState() -> (intendedHost: String?, usingWebVPN: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (intendedHost, usingWebVPN)
    }

    private func saveCookies(from http: HTTPURLResponse) {
        guard let url = http.url else { return }
        cookieJar.store(from: http, for: url)
        guard url.host?.lowercased() == WebVPNCodec.institution else { return }
        let parts = url.path.split(separator: "/").prefix(2)
        guard parts.count == 2 else { return }
        let vpnPrefix = "/\(parts.joined(separator: "/"))"
        var stringHeaders: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                stringHeaders[ks] = vs
            }
        }
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
        for cookie in incoming where cookie.domain.lowercased().contains(WebVPNCodec.institution)
            && !cookie.value.isEmpty
            && cookie.path != "/"
            && !url.path.hasPrefix(cookie.path) {
            var props = cookie.properties ?? [:]
            let suffix = cookie.path.hasPrefix("/") ? cookie.path : "/\(cookie.path)"
            props[.path] = "\(vpnPrefix)\(suffix)"
            if let remapped = HTTPCookie(properties: props),
               let promoted = SessionCookieVault.promoteSessionCookies([remapped]).first {
                cookieJar.setCookie(promoted)
            }
        }
    }

    private static func normalizeRedirect(url: URL, intendedHost: String?, usingWebVPN: Bool) -> URL {
        let legacyHost = "202.117.22.36"
        let fallbackHost = intendedHost ?? "kq.xjtu.edu.cn"
        let plainString = WebVPNCodec.fromVpnURL(url.absoluteString) ?? url.absoluteString
        let plainURL = URL(string: plainString) ?? url
        guard var comps = URLComponents(url: plainURL, resolvingAgainstBaseURL: false) else { return url }

        var mutatedLegacy = false
        if comps.host?.lowercased() == legacyHost {
            comps.scheme = "https"
            comps.host = fallbackHost
            comps.port = nil
            mutatedLegacy = true
        }

        if let items = comps.queryItems,
           let idx = items.firstIndex(where: { $0.name == "service" }),
           let svc = items[idx].value,
           svc.contains(legacyHost) {
            var nextItems = items
            nextItems[idx].value = svc
                .replacingOccurrences(of: "https://\(legacyHost)", with: "https://\(fallbackHost)")
                .replacingOccurrences(of: "http://\(legacyHost)", with: "https://\(fallbackHost)")
            comps.queryItems = nextItems
            mutatedLegacy = true
        }

        let normalizedPlain = comps.url ?? plainURL
        if usingWebVPN {
            if normalizedPlain.host?.lowercased() == "login.xjtu.edu.cn" {
                return normalizedPlain
            }
            if !mutatedLegacy && url.host?.lowercased() == WebVPNCodec.institution {
                return url
            }
            if normalizedPlain.host?.lowercased() != WebVPNCodec.institution,
               let wrapped = URL(string: WebVPNCodec.toVpnURL(normalizedPlain.absoluteString)) {
                return wrapped
            }
        }
        return normalizedPlain
    }
}

// MARK: - Attendance & Leave API (`kq.xjtu.edu.cn` / `bk-kq` / `yjs-kq`)

@MainActor
final class CampusAttendanceAPI {
    private static let portalHost = "kq.xjtu.edu.cn"
    private static let undergradHost = "bk-kq.xjtu.edu.cn"
    private static let gradHost = "yjs-kq.xjtu.edu.cn"
    private static let nonResultStatuses: Set<String> = ["NOT_REQUIRED", "PENDING"]

    private let cookieJar = CampusCookieJar()
    private let delegate: KqRedirectDelegate
    private let session: URLSession

    private var authToken: String?
    private var resolvedBaseURL: String?
    private(set) var resolvedPortalName: String = "课程考勤"
    var usingWebVPN = true
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    private static let dayDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init() {
        let del = KqRedirectDelegate(cookieJar: cookieJar)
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

    var webPortalURL: URL {
        let host = resolvedBaseURL.flatMap { URL(string: $0)?.host } ?? Self.portalHost
        let plain = "https://\(host)/"
        let target = usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
        return URL(string: target) ?? URL(string: "https://kq.xjtu.edu.cn/")!
    }

    func resetForLogout() {
        authToken = nil
        resolvedBaseURL = nil
        resolvedPortalName = "课程考勤"
        usingWebVPN = true
        cookieJar.clear()
        delegate.prepare(intendedHost: nil, usingWebVPN: true)
    }

    // MARK: - Auth Flow

    private func ensureAuthenticated(forceRefresh: Bool = false) async throws {
        if !forceRefresh, let token = authToken, !token.isEmpty, resolvedBaseURL != nil {
            return
        }
        await syncCookiesFromSystem()

        var didTryRenewal = false
        var didSwitchWebVPN = false
        while true {
            if usingWebVPN {
                _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
                await syncCookiesFromSystem()
            }
            do {
                try await authenticateOnce()
                await persistCampusCookies()
                return
            } catch let err as URLError where !usingWebVPN && !didSwitchWebVPN && Self.shouldFallbackToWebVPN(err) {
                didSwitchWebVPN = true
                usingWebVPN = true
                continue
            } catch CampusAPIError.loginRequired where !didTryRenewal {
                didTryRenewal = true
                let renewed: Bool
                if usingWebVPN {
                    let entry = URL(string: "https://\(Self.portalHost)/sa/auth/cas/login/pc")!
                    let vpnOk = await CasAuthClient.ensureWebVpnServiceSession(entryURL: entry, allowWebKit: true)
                    if vpnOk {
                        renewed = true
                    } else {
                        let casOk = (await onAttemptSilentCasRenewal?()) ?? false
                        if casOk {
                            renewed = await CasAuthClient.ensureWebVpnServiceSession(entryURL: entry, allowWebKit: true)
                        } else {
                            renewed = false
                        }
                    }
                } else {
                    renewed = (await onAttemptSilentCasRenewal?()) ?? false
                }
                if renewed {
                    await syncCookiesFromSystem()
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    private func authenticateOnce() async throws {
        authToken = nil
        resolvedBaseURL = nil
        let portalBase = "https://\(Self.portalHost)/sa"
        let entry = "\(portalBase)/auth/cas/login/pc"

        guard let (requestId, ticket, landing) = try await fetchCasTicket(entryURL: entry, intendedHost: nil) else {
            throw CampusAPIError.loginRequired
        }

        rememberBaseIfMatched(landing, intendedHost: nil)
        let activeBase = resolvedBaseURL ?? portalBase
        let exchangeData = try await exchangeTicket(baseURL: activeBase, loginRequestId: requestId, ticket: ticket)

        if let token = Self.scalarString(exchangeData["tokenValue"])?.nilIfBlank {
            authToken = token
            if resolvedBaseURL == nil { resolvedBaseURL = activeBase }
            return
        }

        if Self.boolScalar(exchangeData["systemSelectionRequired"]) {
            let terminal = Self.scalarString(exchangeData["terminal"]) ?? ""
            let channel = Self.scalarString(exchangeData["entryChannel"]) ?? ""
            let role = terminal.caseInsensitiveCompare("TEACHER") == .orderedSame ? "teacher" : "student"
            let suffix = channel.caseInsensitiveCompare("H5") == .orderedSame ? "h5" : "pc"
            let target = "\(role)-\(suffix)"

            let context = try await fetchPortalContext(portalBase: portalBase)
            let choices: [(key: String, host: String, title: String)] = [
                ("undergraduate", Self.undergradHost, "本科考勤"),
                ("graduate", Self.gradHost, "研究生考勤")
            ]
            var unavailableMessages: [String] = []
            var lastSubError: Error?

            for choice in choices {
                guard let node = context[choice.key] as? [String: Any] else { continue }
                let available = Self.boolScalar(node["available"])
                if !available {
                    if let msg = Self.scalarString(node["message"])?.nilIfBlank {
                        unavailableMessages.append(msg)
                    }
                    continue
                }

                let subBase = "https://\(choice.host)/sa"
                let subEntry = "\(subBase)/auth/cas/login/\(target)"
                do {
                    guard let (subReqId, subTicket, subLanding) = try await fetchCasTicket(entryURL: subEntry, intendedHost: choice.host) else {
                        continue
                    }
                    rememberBaseIfMatched(subLanding, intendedHost: choice.host)
                    let subData = try await exchangeTicket(baseURL: subBase, loginRequestId: subReqId, ticket: subTicket)
                    if let token = Self.scalarString(subData["tokenValue"])?.nilIfBlank {
                        authToken = token
                        resolvedBaseURL = subBase
                        resolvedPortalName = choice.title
                        return
                    }
                } catch {
                    lastSubError = error
                }
            }

            if !unavailableMessages.isEmpty {
                let unique = Array(NSOrderedSet(array: unavailableMessages).compactMap { $0 as? String })
                throw CampusAPIError.service(unique.joined(separator: "；"))
            }
            if let lastSubError {
                throw lastSubError
            }
            throw CampusAPIError.service("考勤系统暂未对当前账号开通，可在网页端确认开通状态。")
        }

        let msg = Self.scalarString(exchangeData["message"])?.nilIfBlank ?? "考勤系统未返回业务令牌"
        throw CampusAPIError.service("考勤系统登录失败：\(msg)")
    }

    private func fetchCasTicket(
        entryURL: String,
        intendedHost: String?
    ) async throws -> (loginRequestId: String, ticket: String, landingURL: URL)? {
        delegate.prepare(intendedHost: intendedHost ?? Self.portalHost, usingWebVPN: usingWebVPN)
        let targetString = usingWebVPN ? WebVPNCodec.toVpnURL(entryURL) : entryURL
        guard let url = URL(string: targetString) else {
            throw CampusAPIError.service("考勤入口地址无效")
        }

        let timeout: TimeInterval = usingWebVPN ? 18 : 6
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(targetString, forHTTPHeaderField: "Referer")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        var http = response as? HTTPURLResponse
        var landed = http?.url ?? delegate.lastLandingURL ?? url
        var body = String(data: data, encoding: .utf8) ?? ""

        var hop = 0
        while hop < 3 {
            if usingWebVPN && WebVPNCodec.isLoginLanding(landed) {
                CasAuthClient.resetWebVpnCache()
                return nil
            }
            let curUnwrapped = WebVPNCodec.fromVpnURL(landed.absoluteString) ?? landed.absoluteString
            if let curPlain = URL(string: curUnwrapped),
               let comps = URLComponents(url: curPlain, resolvingAgainstBaseURL: false),
               let reqId = comps.queryItems?.first(where: { $0.name == "loginRequestId" })?.value?.nilIfBlank,
               let ticket = comps.queryItems?.first(where: { $0.name == "ticket" })?.value?.nilIfBlank {
                return (reqId, ticket, curPlain)
            }
            guard let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: landed) else {
                break
            }
            hop += 1
            let rawAction = auto.actionURL
            let actionURL: URL
            if usingWebVPN,
               let host = rawAction.host?.lowercased(),
               host != "login.xjtu.edu.cn",
               host != WebVPNCodec.institution,
               let wrapped = URL(string: WebVPNCodec.toVpnURL(rawAction.absoluteString)) {
                actionURL = wrapped
            } else {
                actionURL = rawAction
            }
            var post = URLRequest(url: actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            post.httpMethod = "POST"
            post.httpBody = Self.formEncoded(auto.fields).data(using: .utf8)
            post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            post.setValue(landed.absoluteString, forHTTPHeaderField: "Referer")
            let isVpnAction = actionURL.host?.lowercased() == WebVPNCodec.institution
            let postOrigin = isVpnAction
                ? WebVPNCodec.gatewayOrigin
                : actionURL.host.map { "\(actionURL.scheme ?? "https")://\($0)\(actionURL.port.map { ":\($0)" } ?? "")" } ?? "https://\(Self.portalHost)"
            post.setValue(postOrigin, forHTTPHeaderField: "Origin")
            post.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: actionURL) {
                post.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (postData, postResp) = try await session.data(for: post)
            http = postResp as? HTTPURLResponse
            landed = http?.url ?? delegate.lastLandingURL ?? actionURL
            body = String(data: postData, encoding: .utf8) ?? ""
        }

        if usingWebVPN && WebVPNCodec.isLoginLanding(landed) {
            CasAuthClient.resetWebVpnCache()
            return nil
        }

        let unwrappedString = WebVPNCodec.fromVpnURL(landed.absoluteString) ?? landed.absoluteString
        let plainLanding = URL(string: unwrappedString) ?? landed

        if let comps = URLComponents(url: plainLanding, resolvingAgainstBaseURL: false),
           let reqId = comps.queryItems?.first(where: { $0.name == "loginRequestId" })?.value?.nilIfBlank,
           let ticket = comps.queryItems?.first(where: { $0.name == "ticket" })?.value?.nilIfBlank {
            return (reqId, ticket, plainLanding)
        }

        if body.contains("id=\"fm1\"") || body.contains("统一身份认证") || plainLanding.host?.lowercased().contains("login.xjtu.edu.cn") == true {
            return nil
        }

        return nil
    }

    private static func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func fetchPortalContext(portalBase: String) async throws -> [String: Any] {
        let json = try await rawJSONRequest(
            baseURL: portalBase,
            path: "/auth/portal/context",
            method: "GET",
            query: [:],
            bodyObject: nil,
            includeToken: false
        )
        let code = Self.intScalar(json["code"]) ?? -1
        guard code == 0, let data = json["data"] as? [String: Any] else {
            let msg = Self.scalarString(json["message"])?.nilIfBlank ?? "响应异常"
            throw CampusAPIError.service("考勤门户读取失败：\(msg)")
        }
        return data
    }

    private func exchangeTicket(baseURL: String, loginRequestId: String, ticket: String) async throws -> [String: Any] {
        let json = try await rawJSONRequest(
            baseURL: baseURL,
            path: "/auth/cas/exchange",
            method: "POST",
            query: [:],
            bodyObject: [
                "loginRequestId": loginRequestId,
                "ticket": ticket
            ],
            includeToken: false
        )
        let code = Self.intScalar(json["code"]) ?? -1
        guard code == 0, let data = json["data"] as? [String: Any] else {
            let msg = Self.scalarString(json["message"])?.nilIfBlank ?? "code=\(code)"
            throw CampusAPIError.service(Self.friendlyExchangeError(code: code, message: msg))
        }
        return data
    }

    private func rememberBaseIfMatched(_ url: URL, intendedHost: String?) {
        if let intendedHost, !intendedHost.isEmpty {
            resolvedBaseURL = "https://\(intendedHost)/sa"
            resolvedPortalName = intendedHost == Self.gradHost ? "研究生考勤" : "本科考勤"
            return
        }
        guard let host = url.host?.lowercased() else { return }
        if host.hasSuffix(".xjtu.edu.cn"), let sub = host.split(separator: ".").first, sub.contains("kq") {
            resolvedBaseURL = "https://\(host)/sa"
            if host == Self.undergradHost {
                resolvedPortalName = "本科考勤"
            } else if host == Self.gradHost {
                resolvedPortalName = "研究生考勤"
            }
        }
    }

    // MARK: - Business APIs

    func fetchTerms() async throws -> [AttendanceTerm] {
        let root = try await apiRequest(path: "/student/service/timetable/semesters", method: "GET")
        let rows = Self.extractRows(from: root["data"]).isEmpty
            ? Self.extractRows(from: root)
            : Self.extractRows(from: root["data"])

        var seenIds = Set<String>()
        let terms: [AttendanceTerm] = rows.compactMap { row in
            guard let bh = Self.firstString(in: row, keys: ["semesterId", "termId", "id", "semesterCode", "termNo"]) else {
                return nil
            }
            guard seenIds.insert(bh).inserted else { return nil }
            let year = Self.firstString(in: row, keys: ["academicYear", "schoolYear", "year"]) ?? ""
            let semName = Self.firstString(in: row, keys: ["semesterName", "termName", "name"]) ?? ""
            let displayName: String = {
                if !year.isEmpty && !semName.isEmpty { return "\(year) \(semName)" }
                if let explicit = Self.firstString(in: row, keys: ["name", "displayName"]) { return explicit }
                return semName.isEmpty ? bh : semName
            }()
            let start = Self.normalizeDate(Self.firstString(in: row, keys: ["startDate", "beginDate", "startTime"]) ?? "")
            let end = Self.normalizeDate(Self.firstString(in: row, keys: ["endDate", "finishDate", "endTime"]) ?? "")
            let code = Self.buildTermCode(year: year, semesterName: semName)
            return AttendanceTerm(id: bh, name: displayName, startDate: start, endDate: end, code: code)
        }
        return terms.sorted { $0.startDate > $1.startDate }
    }

    func fetchRecords(term: AttendanceTerm) async throws -> [AttendanceRecordItem] {
        let start = term.startDate
        let end = Self.todayString()
        let filter: [String: Any] = [
            "startDate": start,
            "endDate": end,
            "courseName": "",
            "courseCode": "",
            "attendanceStatus": "",
            "semesterId": term.id
        ]
        let rows = try await fetchAllPages(path: "/student/pc/attendance-records/page", filter: filter)
        return Self.parseRecordRows(rows, term: term)
    }

    func fetchTodayRecords(dateString: String, preferredTerm: AttendanceTerm?) async throws -> [AttendanceRecordItem] {
        let term: AttendanceTerm?
        if let preferredTerm {
            term = preferredTerm
        } else {
            term = try await fetchTerms().first
        }
        guard let term else { return [] }
        let filter: [String: Any] = [
            "startDate": dateString,
            "endDate": dateString,
            "courseName": "",
            "courseCode": "",
            "attendanceStatus": "",
            "semesterId": term.id
        ]
        let rows = try await fetchAllPages(path: "/student/pc/attendance-records/page", filter: filter, maxPages: 3)
        return Self.parseRecordRows(rows, term: term)
    }

    private static func parseRecordRows(_ rows: [[String: Any]], term: AttendanceTerm) -> [AttendanceRecordItem] {
        let items: [AttendanceRecordItem] = rows.compactMap { row in
            let rawStatus = (Self.firstString(in: row, keys: ["attendanceStatus", "status"]) ?? "").uppercased()
            if Self.nonResultStatuses.contains(rawStatus) { return nil }

            let courseName = Self.firstString(in: row, keys: ["courseName", "course"]) ?? ""
            let courseCode = Self.firstString(in: row, keys: ["courseCode", "courseNo"]) ?? ""
            guard !courseName.isEmpty || !courseCode.isEmpty else { return nil }

            let date = Self.normalizeDate(
                Self.firstString(in: row, keys: ["courseDate", "date", "attendanceDate", "checkDate"])
                    ?? Self.firstString(in: row, keys: ["collectTime", "attendanceTime"])
                    ?? ""
            )

            let startSecRaw = Self.firstInt(in: row, keys: ["startSection", "startJc"])
            let startSec = startSecRaw > 0
                ? startSecRaw
                : Self.sectionFromTime(Self.firstString(in: row, keys: ["startTime", "beginTime"]) ?? "")

            let endSecRaw = Self.firstInt(in: row, keys: ["endSection", "endJc"])
            let endSec = endSecRaw > 0
                ? endSecRaw
                : Self.sectionFromTime(Self.firstString(in: row, keys: ["endTime", "finishTime"]) ?? "")

            let id = Self.firstString(in: row, keys: ["resultId", "id", "recordId"])
                ?? "\(term.id)|\(date)|\(courseCode)|\(courseName)|\(startSec)"

            return AttendanceRecordItem(
                id: id,
                date: date,
                startSection: startSec,
                endSection: max(startSec, endSec),
                week: Self.weekOf(termStart: term.startDate, dateText: date),
                courseName: courseName.isEmpty ? courseCode : courseName,
                courseCode: courseCode,
                teacher: Self.firstString(in: row, keys: ["teacherName", "teacher"]) ?? "",
                location: Self.firstString(in: row, keys: ["classroomName", "classroom", "location"]) ?? "",
                status: AttendanceStatus(code: rawStatus)
            )
        }

        return items.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.startSection > rhs.startSection
        }
    }

    func fetchStreams(daysBack: Int = 14) async throws -> [AttendanceSwipeStream] {
        let now = Date()
        let start = ExamCountdown.campusCalendar.date(byAdding: .day, value: -max(1, daysBack), to: now) ?? now
        let filter: [String: Any] = [
            "startDate": Self.dayDateFormatter.string(from: start),
            "endDate": Self.dayDateFormatter.string(from: now)
        ]
        let rows = try await fetchAllPages(path: "/student/pc/attendance-streams/page", filter: filter, maxPages: 10)
        return rows.enumerated().map { idx, row in
            let id = Self.firstString(in: row, keys: ["id", "streamId"]) ?? "stream-\(idx)-\(Self.scalarString(row["collectTime"]) ?? "")"
            return AttendanceSwipeStream(
                id: id,
                location: Self.firstString(in: row, keys: ["classroomName", "classroom", "location"]) ?? "未知地点",
                collectTime: Self.firstString(in: row, keys: ["collectTime", "time"]) ?? "",
                effective: Self.firstBool(in: row, keys: ["effective", "isEffective"]) ?? true
            )
        }
    }

    func fetchLeaves() async throws -> [AttendanceLeaveItem] {
        let payload: [String: Any] = [
            "pageNum": 1,
            "pageSize": 50,
            "data": [String: Any]()
        ]
        let root = try await apiRequest(path: "/student/leaves/page", method: "POST", bodyObject: payload)
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let rows = Self.extractRows(from: dataObj["rows"]).isEmpty
            ? Self.extractRows(from: dataObj)
            : Self.extractRows(from: dataObj["rows"])

        return rows.compactMap { row in
            guard let id = Self.firstString(in: row, keys: ["leaveId", "id"]) else { return nil }
            let status = Self.firstString(in: row, keys: ["status", "approvalStatus"]) ?? ""
            let cancelStatus = Self.firstString(in: row, keys: ["cancelStatus"]) ?? ""
            let display = Self.firstString(in: row, keys: ["displayStatus"]) ?? ""
            let effectiveStatus: String = {
                if cancelStatus.caseInsensitiveCompare("CANCELLED") == .orderedSame { return "已销假" }
                if !display.isEmpty { return display }
                switch status.uppercased() {
                case "PENDING": return "审批中"
                case "APPROVED": return "已通过"
                case "REJECTED": return "已驳回"
                case "WITHDRAWN": return "已撤回"
                default: return status.isEmpty ? "处理中" : status
                }
            }()

            let withdrawable = Self.firstBool(in: row, keys: ["withdrawable", "canWithdraw"])
                ?? (status.caseInsensitiveCompare("PENDING") == .orderedSame)
            let cancellable = Self.firstBool(in: row, keys: ["cancellable", "canCancel"])
                ?? (status.caseInsensitiveCompare("APPROVED") == .orderedSame && cancelStatus.caseInsensitiveCompare("CANCELLED") != .orderedSame)

            let courses = Self.extractRows(from: row["courses"]).compactMap { c -> String? in
                let name = Self.firstString(in: c, keys: ["courseName", "name"]) ?? ""
                let date = Self.firstString(in: c, keys: ["courseDate", "date"]) ?? ""
                guard !name.isEmpty else { return nil }
                return date.isEmpty ? name : "\(date) · \(name)"
            }

            return AttendanceLeaveItem(
                id: id,
                leaveType: Self.firstString(in: row, keys: ["leaveType", "type"]) ?? "请假申请",
                reason: Self.firstString(in: row, keys: ["reason", "leaveReason"]) ?? "—",
                applyTime: Self.firstString(in: row, keys: ["applyTime", "createTime"]) ?? "",
                startTime: Self.firstString(in: row, keys: ["startTime", "leaveStartTime"]) ?? "",
                endTime: Self.firstString(in: row, keys: ["endTime", "leaveEndTime"]) ?? "",
                displayStatus: effectiveStatus,
                durationText: Self.firstString(in: row, keys: ["durationText", "duration"]) ?? "",
                withdrawable: withdrawable,
                cancellable: cancellable,
                affectedCourses: courses
            )
        }
    }

    func withdrawLeave(leaveId: String, reason: String) async throws {
        let encoded = Self.encodePathSegment(leaveId)
        _ = try await apiRequest(
            path: "/student/leaves/\(encoded)/withdraw",
            method: "POST",
            bodyObject: [
                "requestId": UUID().uuidString,
                "reason": reason.nilIfBlank ?? "学生主动撤回"
            ],
            retryable: false
        )
    }

    func cancelLeave(leaveId: String) async throws {
        let encoded = Self.encodePathSegment(leaveId)
        _ = try await apiRequest(
            path: "/student/leaves/\(encoded)/cancel",
            method: "POST",
            bodyObject: ["requestId": UUID().uuidString],
            retryable: false
        )
    }

    // MARK: - Pagination & HTTP Transport

    private func fetchAllPages(path: String, filter: [String: Any], maxPages: Int = 20) async throws -> [[String: Any]] {
        let pageSize = 50
        var result: [[String: Any]] = []
        for page in 1...maxPages {
            let body: [String: Any] = [
                "pageNum": page,
                "pageSize": pageSize,
                "data": filter
            ]
            let root = try await apiRequest(path: path, method: "POST", bodyObject: body)
            let dataEl = root["data"]
            let rowsInData = Self.extractRows(from: dataEl)
            let rows = rowsInData.isEmpty ? Self.extractRows(from: root) : rowsInData
            result.append(contentsOf: rows)
            let total = Self.firstInt(in: (dataEl as? [String: Any]) ?? [:], keys: ["total", "totalCount", "count"])
            if rows.isEmpty || (total > 0 && result.count >= total) || rows.count < pageSize {
                break
            }
        }
        return result
    }

    private func apiRequest(
        path: String,
        method: String,
        query: [String: String] = [:],
        bodyObject: [String: Any]? = nil,
        retryable: Bool = true
    ) async throws -> [String: Any] {
        try await ensureAuthenticated()
        guard let base = resolvedBaseURL else {
            throw CampusAPIError.loginRequired
        }

        let maxAttempts = retryable ? 2 : 1
        var didRefreshToken = false

        for attempt in 0..<maxAttempts {
            do {
                let json = try await rawJSONRequest(
                    baseURL: base,
                    path: path,
                    method: method,
                    query: query,
                    bodyObject: bodyObject,
                    includeToken: true
                )
                let apiCode = Self.intScalar(json["code"])
                if apiCode == 4001 {
                    if !didRefreshToken {
                        didRefreshToken = true
                        try await ensureAuthenticated(forceRefresh: true)
                        continue
                    }
                    throw CampusAPIError.loginRequired
                }
                if let apiCode, apiCode != 0 {
                    let msg = Self.scalarString(json["message"])?.nilIfBlank ?? "考勤接口返回 code=\(apiCode)"
                    throw CampusAPIError.service(msg)
                }
                return json
            } catch CampusAPIError.loginRequired where !didRefreshToken {
                didRefreshToken = true
                try await ensureAuthenticated(forceRefresh: true)
            } catch let err as URLError where attempt + 1 < maxAttempts {
                if !usingWebVPN && Self.shouldFallbackToWebVPN(err) {
                    usingWebVPN = true
                    try await ensureAuthenticated(forceRefresh: true)
                }
            }
        }

        return try await rawJSONRequest(
            baseURL: resolvedBaseURL ?? base,
            path: path,
            method: method,
            query: query,
            bodyObject: bodyObject,
            includeToken: true
        )
    }

    private func rawJSONRequest(
        baseURL: String,
        path: String,
        method: String,
        query: [String: String],
        bodyObject: [String: Any]?,
        includeToken: Bool
    ) async throws -> [String: Any] {
        var plainURL = "\(baseURL)\(path)"
        if !query.isEmpty, var comps = URLComponents(string: plainURL) {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            plainURL = comps.string ?? plainURL
        }

        let targetURLString = usingWebVPN ? WebVPNCodec.toVpnURL(plainURL) : plainURL
        guard let url = URL(string: targetURLString) else {
            throw CampusAPIError.service("无效考勤请求地址")
        }

        delegate.prepare(intendedHost: URL(string: baseURL)?.host ?? Self.portalHost, usingWebVPN: usingWebVPN)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("WEB", forHTTPHeaderField: "X-System")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(usingWebVPN ? WebVPNCodec.toVpnURL("\(baseURL)/") : "\(baseURL)/", forHTTPHeaderField: "Referer")
        if method.uppercased() != "GET" {
            let plainOrigin = URL(string: baseURL).flatMap { "\($0.scheme ?? "https")://\($0.host ?? Self.portalHost)" } ?? "https://\(Self.portalHost)"
            req.setValue(usingWebVPN ? WebVPNCodec.gatewayOrigin : plainOrigin, forHTTPHeaderField: "Origin")
        }
        if includeToken, let token = authToken, !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-Business-Token")
        }
        if let bodyObject {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: bodyObject)
        }
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let finalURL = http?.url ?? url
        if usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
            CasAuthClient.resetWebVpnCache()
            throw CampusAPIError.loginRequired
        }

        if status == 401 || status == 403 {
            throw CampusAPIError.loginRequired
        }
        if status >= 500 {
            throw CampusAPIError.service("考勤系统响应异常（HTTP \(status)）")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.hasPrefix("<") && (text.contains("login.xjtu.edu.cn") || text.contains("id=\"fm1\"") || text.contains("统一身份认证")) {
                throw CampusAPIError.loginRequired
            }
            throw CampusAPIError.service("考勤接口响应格式异常（HTTP \(status)）")
        }
        return json
    }

    // MARK: - Helpers

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCampusCookies() async {
        let all = cookieJar.allCookies().filter { SessionCookieVault.isCampusDomain($0.domain) }
        guard !all.isEmpty else { return }
        let promoted = SessionCookieVault.promoteSessionCookies(all)
        SessionCookieVault.save(promoted)
        let wkStore = WKWebsiteDataStore.default().httpCookieStore
        for cookie in promoted where cookie.domain.lowercased().contains("kq.xjtu.edu.cn")
            || cookie.domain.lowercased().contains("webvpn.xjtu.edu.cn") {
            await withCheckedContinuation { continuation in
                wkStore.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    private static func shouldFallbackToWebVPN(_ err: URLError) -> Bool {
        switch err.code {
        case .timedOut,
             .cannotConnectToHost,
             .cannotFindHost,
             .networkConnectionLost,
             .dnsLookupFailed,
             .cannotLoadFromNetwork,
             .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            return true
        default:
            return false
        }
    }

    private static func friendlyExchangeError(code: Int, message: String) -> String {
        if message.contains("绑定无效") || message.contains("已失效") {
            return "考勤登录票据已失效，请退出页面后重新进入。"
        }
        if code == 104 || (message.contains("身份") && message.contains("不一致")) {
            return "学校考勤系统暂未录入你的账号数据，这不是登录失败，开通后即可查询。"
        }
        if code >= 500 || message.contains("暂时不可用") {
            return "考勤系统暂时不可用（服务端 \(code)），可点击右上角「网页版」确认开通状态。"
        }
        return "考勤系统登录失败：\(message)"
    }

    private static func todayString() -> String {
        dayDateFormatter.string(from: .now)
    }

    private static func normalizeDate(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return String(trimmed.prefix(10))
    }

    private static func buildTermCode(year: String, semesterName: String) -> String {
        let cleanedYear = year.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedYear.isEmpty else { return "" }
        let idx: String = {
            if semesterName.contains("一") || semesterName.contains("秋") || semesterName == "1" { return "1" }
            if semesterName.contains("二") || semesterName.contains("春") || semesterName == "2" { return "2" }
            if semesterName.contains("三") || semesterName.contains("夏") || semesterName == "3" { return "3" }
            return ""
        }()
        return idx.isEmpty ? cleanedYear : "\(cleanedYear)-\(idx)"
    }

    private static func weekOf(termStart: String, dateText: String) -> Int {
        guard let s = dayDateFormatter.date(from: normalizeDate(termStart)),
              let d = dayDateFormatter.date(from: normalizeDate(dateText)) else { return 0 }
        let days = ExamCountdown.campusCalendar.dateComponents([.day], from: s, to: d).day ?? -1
        guard days >= 0 else { return 0 }
        return days / 7 + 1
    }

    private static func sectionFromTime(_ raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let hmPart = trimmed.split(separator: " ").last.map(String.init) ?? trimmed
        let comps = hmPart.prefix(5).split(separator: ":")
        guard comps.count == 2, let hour = Int(comps[0]), let minute = Int(comps[1]) else { return 0 }
        let targetMinutes = hour * 60 + minute
        var bestSection = 0
        var bestDiff = Int.max
        for section in 1...11 {
            guard let slot = XjtuBellTime.slot(for: section) else { continue }
            let diff = abs(slot.startMinuteOfDay - targetMinutes)
            if diff < bestDiff {
                bestDiff = diff
                bestSection = section
            }
        }
        return bestSection
    }

    private static func encodePathSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
    }

    private static func extractRows(from element: Any?) -> [[String: Any]] {
        guard let element, !(element is NSNull) else { return [] }
        if let arr = element as? [[String: Any]] { return arr }
        if let dict = element as? [String: Any] {
            for key in ["rows", "records", "list", "items", "content"] {
                if let child = dict[key] as? [[String: Any]] {
                    return child
                }
            }
        }
        return []
    }

    private static func firstString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = scalarString(dict[key])?.nilIfBlank {
                return value
            }
        }
        return nil
    }

    private static func firstInt(in dict: [String: Any], keys: [String]) -> Int {
        for key in keys {
            if let value = intScalar(dict[key]) {
                return value
            }
        }
        return 0
    }

    private static func firstBool(in dict: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            if let val = dict[key], !(val is NSNull) {
                if let b = val as? Bool { return b }
                if let n = val as? NSNumber { return n.boolValue }
                if let s = val as? String {
                    let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if ["1", "true", "yes", "y"].contains(lower) { return true }
                    if ["0", "false", "no", "n"].contains(lower) { return false }
                }
            }
        }
        return nil
    }

    private static func scalarString(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    private static func intScalar(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = any as? String {
            if let exact = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return exact }
            if let dbl = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return Int(dbl) }
        }
        return nil
    }

    private static func boolScalar(_ any: Any?) -> Bool {
        guard let any, !(any is NSNull) else { return false }
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String {
            return ["1", "true", "yes"].contains(s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return false
    }
}

// MARK: - Store

@MainActor
final class CampusAttendanceStore: ObservableObject {
    @Published private(set) var terms: [AttendanceTerm] = []
    @Published private(set) var selectedTermId: String?
    @Published private(set) var records: [AttendanceRecordItem] = []
    @Published private(set) var courseStats: [AttendanceCourseStatItem] = []
    @Published private(set) var streams: [AttendanceSwipeStream] = []
    @Published private(set) var leaves: [AttendanceLeaveItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isMutating = false
    @Published private(set) var requiresLogin = false
    @Published private(set) var usingWebVPN = true
    @Published private(set) var resolvedPortalName = "课程考勤"
    @Published private(set) var todayDateString: String = ""
    @Published private(set) var todayRecords: [AttendanceRecordItem] = []
    @Published private(set) var todayStreams: [AttendanceSwipeStream] = []
    @Published private(set) var lastTodaySyncAt: Date?
    @Published private(set) var isSyncingToday = false
    @Published private(set) var todaySyncError: String?
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    let api = CampusAttendanceAPI()
    private var loadGeneration = 0
    private var todaySyncGeneration = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    var webPortalURL: URL {
        api.webPortalURL
    }

    var overallSummary: (normal: Int, late: Int, absent: Int, leave: Int, ratePercent: Double) {
        let normal = records.filter { $0.status == .normal }.count
        let late = records.filter { $0.status == .late }.count
        let absent = records.filter { $0.status == .absent }.count
        let leave = records.filter { $0.status == .leave }.count
        let total = normal + late + absent + leave
        let rate = total > 0 ? Double(normal + leave) / Double(total) * 100.0 : 100.0
        return (normal, late, absent, leave, rate)
    }

    private var sessionGeneration = 0

    func resetForLogout() {
        loadGeneration += 1
        todaySyncGeneration += 1
        sessionGeneration += 1
        api.resetForLogout()
        terms = []
        selectedTermId = nil
        records = []
        courseStats = []
        streams = []
        leaves = []
        todayDateString = ""
        todayRecords = []
        todayStreams = []
        lastTodaySyncAt = nil
        isSyncingToday = false
        todaySyncError = nil
        isLoading = false
        isMutating = false
        requiresLogin = false
        usingWebVPN = true
        resolvedPortalName = "课程考勤"
        errorMessage = nil
        infoMessage = nil
    }

    func loadInitial(force: Bool = false) async {
        if !force && !terms.isEmpty && !records.isEmpty { return }
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let fetchedTerms = try await api.fetchTerms()
            guard gen == loadGeneration else { return }
            terms = fetchedTerms
            usingWebVPN = api.usingWebVPN
            resolvedPortalName = api.resolvedPortalName

            let chosen = terms.first(where: { $0.id == selectedTermId }) ?? terms.first
            selectedTermId = chosen?.id

            if let chosen {
                let fetchedRecords = try await api.fetchRecords(term: chosen)
                guard gen == loadGeneration else { return }
                records = fetchedRecords
                courseStats = Self.computeStats(from: fetchedRecords)
                let todayStr = CampusStore.campusDateString(from: .now)
                todayDateString = todayStr
                todayRecords = fetchedRecords.filter { $0.date == todayStr }
                lastTodaySyncAt = Date()
            } else {
                records = []
                courseStats = []
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看课程考勤。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            usingWebVPN = api.usingWebVPN
            errorMessage = error.localizedDescription
        }
    }

    func selectTerm(_ termId: String) async {
        guard let term = terms.first(where: { $0.id == termId }) else { return }
        selectedTermId = term.id
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let fetched = try await api.fetchRecords(term: term)
            guard gen == loadGeneration else { return }
            records = fetched
            courseStats = Self.computeStats(from: fetched)
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "考勤会话已过期，请重新认证。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadStreams() async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        defer { if gen == loadGeneration { isLoading = false } }
        do {
            let fetched = try await api.fetchStreams(daysBack: 21)
            guard gen == loadGeneration else { return }
            streams = fetched
            usingWebVPN = api.usingWebVPN
            let todayStr = CampusStore.campusDateString(from: .now)
            todayDateString = todayStr
            todayStreams = fetched.filter { $0.collectTime.hasPrefix(todayStr) }
            lastTodaySyncAt = Date()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录后查看刷卡记录。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadLeaves() async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        defer { if gen == loadGeneration { isLoading = false } }
        do {
            let fetched = try await api.fetchLeaves()
            guard gen == loadGeneration else { return }
            leaves = fetched
            usingWebVPN = api.usingWebVPN
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录后查看请假记录。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func withdrawLeave(_ item: AttendanceLeaveItem, reason: String) async {
        guard !isMutating else { return }
        let sessionGen = sessionGeneration
        isMutating = true
        errorMessage = nil
        infoMessage = nil
        defer { if sessionGen == sessionGeneration { isMutating = false } }
        do {
            try await api.withdrawLeave(leaveId: item.id, reason: reason)
            guard sessionGen == sessionGeneration else { return }
            infoMessage = "已撤回请假申请"
            await loadLeaves()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func cancelLeave(_ item: AttendanceLeaveItem) async {
        guard !isMutating else { return }
        let sessionGen = sessionGeneration
        isMutating = true
        errorMessage = nil
        infoMessage = nil
        defer { if sessionGen == sessionGeneration { isMutating = false } }
        do {
            try await api.cancelLeave(leaveId: item.id)
            guard sessionGen == sessionGeneration else { return }
            infoMessage = "已完成销假提交"
            await loadLeaves()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func toggleWebVPN() async {
        sessionGeneration += 1
        isMutating = false
        api.usingWebVPN = true
        usingWebVPN = true
        streams = []
        leaves = []
        api.resetForLogout()
        await loadInitial(force: true)
    }

    func refreshTodayStatus(force: Bool = false) async {
        let todayStr = CampusStore.campusDateString(from: .now)
        if !force {
            if isSyncingToday { return }
            if todayDateString == todayStr,
               let synced = lastTodaySyncAt,
               Date().timeIntervalSince(synced) < 60 {
                return
            }
        }
        todaySyncGeneration += 1
        let gen = todaySyncGeneration
        isSyncingToday = true
        todaySyncError = nil
        defer {
            if gen == todaySyncGeneration {
                isSyncingToday = false
            }
        }

        do {
            let fetchedStreams = try await api.fetchStreams(daysBack: 1)
            guard gen == todaySyncGeneration else { return }
            let filteredStreams = fetchedStreams.filter { $0.collectTime.hasPrefix(todayStr) }
            todayStreams = filteredStreams
            todayDateString = todayStr
            todaySyncError = nil
            lastTodaySyncAt = Date()

            let preferredTerm = terms.first(where: { $0.id == selectedTermId }) ?? terms.first
            if let fetchedTodayRecords = try? await api.fetchTodayRecords(dateString: todayStr, preferredTerm: preferredTerm),
               gen == todaySyncGeneration {
                todayRecords = fetchedTodayRecords.filter { $0.date == todayStr }
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == todaySyncGeneration else { return }
            todaySyncError = "考勤会话需重新登录"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == todaySyncGeneration else { return }
            todaySyncError = "暂无法同步考勤"
        }
    }

    func isCourseCheckedInToday(_ course: Course, now: Date = .now) -> Bool {
        checkInState(for: course, now: now).isCheckedIn
    }

    func checkInState(for course: Course, now: Date = .now) -> CampusCourseCheckInState {
        let cal = ExamCountdown.campusCalendar
        let todayStr = CampusStore.campusDateString(from: now)
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let summer = XjtuBellTime.isSummerTime(now: now)
        let courseStartMin = XjtuBellTime.slot(for: course.start, summer: summer)?.startMinuteOfDay ?? (course.start * 60)
        let courseEndMin = XjtuBellTime.slot(for: max(course.start, course.end), summer: summer)?.endMinuteOfDay ?? (courseStartMin + 50)

        // 1. Check settled attendance records first
        let recordPool = todayDateString == todayStr
            ? todayRecords
            : records.filter { $0.date == todayStr }
        if let matched = recordPool.first(where: { rec in
            guard rec.date == todayStr else { return false }
            let sectionsOverlap = rec.startSection == 0 || (rec.startSection <= course.end && rec.endSection >= course.start)
            guard sectionsOverlap else { return false }
            return Self.courseMatches(recordName: rec.courseName, recordCode: rec.courseCode, course: course)
        }) {
            switch matched.status {
            case .normal:
                return .checkedIn(badge: "已考勤 · 正常", detail: matched.location.isEmpty ? "本节已确认出勤" : matched.location, status: .normal)
            case .late:
                return .checkedIn(badge: "已考勤 · 迟到", detail: matched.location.isEmpty ? "已记录签到" : matched.location, status: .late)
            case .leave:
                return .checkedIn(badge: "已请假", detail: "本节请假已生效", status: .leave)
            case .absent:
                return .absent(detail: "系统记为缺勤，如有误请检查打卡")
            case .unknown:
                break
            }
        }

        // 2. Check real-time effective swipe streams in [start - 30m, end]
        let streamPool = todayDateString == todayStr
            ? todayStreams
            : streams.filter { $0.collectTime.hasPrefix(todayStr) }
        let roomToken = CampusMaps.buildingOf(course.room).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let windowSwipes: [(stream: AttendanceSwipeStream, minute: Int)] = streamPool.compactMap { s in
            guard s.effective, let m = Self.minuteOfDay(from: s.collectTime) else { return nil }
            guard m >= courseStartMin - 30 && m <= courseEndMin else { return nil }
            return (s, m)
        }
        if !windowSwipes.isEmpty {
            let preferred = windowSwipes
                .filter { entry in
                    roomToken.count >= 2 && entry.stream.location.lowercased().contains(roomToken)
                }
                .max(by: { $0.minute < $1.minute })
                ?? windowSwipes.max(by: { $0.minute < $1.minute })
            if let hit = preferred {
                let clock = String(format: "%02d:%02d", hit.minute / 60, hit.minute % 60)
                let loc = hit.stream.location.isEmpty ? "考勤结果结算中" : hit.stream.location
                return .checkedIn(badge: "已打卡 \(clock)", detail: loc, status: .normal)
            }
        }

        // 3. No record or swipe matched yet
        if isSyncingToday && (lastTodaySyncAt == nil || todayDateString != todayStr) {
            return .syncing
        }
        guard lastTodaySyncAt != nil && todayDateString == todayStr else {
            return .unavailable(detail: todaySyncError ?? "点击刷新核验本节考勤")
        }

        let delta = nowMin - courseStartMin
        if delta >= 3 && nowMin <= courseEndMin {
            return .uncheckedUrgent(badge: "开课未考勤", detail: "已开课超过 3 分钟，请立即确认打卡")
        }
        if delta >= -5 && delta < 3 {
            let msg = delta < 0 ? "距上课不足 5 分钟，请尽快打卡" : "已开课，尚未检测到打卡"
            return .uncheckedUrgent(badge: "课前未考勤", detail: msg)
        }
        if delta < -5 {
            return .uncheckedUpcoming(detail: "尚未打卡（课前 30 分钟可刷卡）")
        }
        return .uncheckedUpcoming(detail: "暂未查询到本节考勤记录")
    }

    private static func courseMatches(recordName: String, recordCode: String, course: Course) -> Bool {
        let rc = recordCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cc = course.courseCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !rc.isEmpty && !cc.isEmpty && rc == cc {
            return true
        }
        let rn = recordName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cn = course.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !rn.isEmpty, !cn.isEmpty else { return false }
        if rn == cn { return true }
        return min(rn.count, cn.count) >= 2 && (rn.contains(cn) || cn.contains(rn))
    }

    private static func minuteOfDay(from collectTime: String) -> Int? {
        let trimmed = collectTime.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let timePart = trimmed.split(separator: " ").last.map(String.init) ?? trimmed
        let comps = timePart.split(separator: ":")
        guard comps.count >= 2,
              let hour = Int(comps[0]), (0...23).contains(hour),
              let minute = Int(comps[1]), (0...59).contains(minute) else {
            return nil
        }
        return hour * 60 + minute
    }

    private static func computeStats(from records: [AttendanceRecordItem]) -> [AttendanceCourseStatItem] {
        let grouped = Dictionary(grouping: records) { rec in
            rec.courseCode.isEmpty ? rec.courseName : rec.courseCode
        }
        return grouped.compactMap { key, list in
            guard !key.isEmpty, let first = list.first else { return nil }
            let normal = list.filter { $0.status == .normal }.count
            let late = list.filter { $0.status == .late }.count
            let absent = list.filter { $0.status == .absent }.count
            let leave = list.filter { $0.status == .leave }.count
            return AttendanceCourseStatItem(
                id: key,
                courseName: first.courseName,
                courseCode: first.courseCode,
                normalCount: normal,
                lateCount: late,
                absentCount: absent,
                leaveCount: leave
            )
        }
        .sorted { lhs, rhs in
            let lhsAbnormal = lhs.lateCount + lhs.absentCount
            let rhsAbnormal = rhs.lateCount + rhs.absentCount
            if lhsAbnormal != rhsAbnormal { return lhsAbnormal > rhsAbnormal }
            return lhs.total > rhs.total
        }
    }
}

// MARK: - Views

struct CampusAttendanceView: View {
    @EnvironmentObject private var store: CampusStore
    @ObservedObject var attendanceStore: CampusAttendanceStore
    @State private var activeTab = 0
    @State private var recordFilter: RecordFilter = .all
    @State private var showPortalWeb = false
    @State private var cancelTarget: AttendanceLeaveItem?
    @State private var withdrawTarget: AttendanceLeaveItem?
    @State private var withdrawReason = ""

    private enum RecordFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case abnormal = "异常"
        case normal = "正常"
        case leave = "请假"
        var id: String { rawValue }
    }

    private var filteredRecords: [AttendanceRecordItem] {
        switch recordFilter {
        case .all:
            return attendanceStore.records
        case .abnormal:
            return attendanceStore.records.filter { $0.status == .late || $0.status == .absent }
        case .normal:
            return attendanceStore.records.filter { $0.status == .normal }
        case .leave:
            return attendanceStore.records.filter { $0.status == .leave }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                NavigationLink(destination: CampusIclassfaceView(faceStore: store.iclassface)) {
                    HStack(spacing: 12) {
                        Image(systemName: "faceid")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("快速人脸签到流水")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Text("直查当日刷脸/刷卡原始记录，比结算考勤更快一步")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                                .lineLimit(1)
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

                if !attendanceStore.terms.isEmpty {
                    termSelectorStrip
                }

                if attendanceStore.requiresLogin {
                    LoginPrompt(
                        title: "连接统一身份认证",
                        detail: "登录后可同步课程考勤统计、刷卡记录与请假审批状态。",
                        target: .jwxt
                    )
                }

                if let info = attendanceStore.infoMessage {
                    InlineMessage(text: info, icon: "checkmark.circle.fill")
                }

                if let err = attendanceStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                Picker("考勤分类", selection: $activeTab) {
                    Text("按课程").tag(0)
                    Text("考勤流水").tag(1)
                    Text("打卡记录").tag(2)
                    Text("请假记录").tag(3)
                }
                .pickerStyle(.segmented)

                switch activeTab {
                case 0:
                    courseStatsSection
                case 1:
                    recordsSection
                case 2:
                    streamsSection
                default:
                    leavesSection
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await refreshActiveTab()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("课程考勤")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    Button {
                        showPortalWeb = true
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("打开考勤网页版")

                    Button {
                        Task { await refreshActiveTab() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(attendanceStore.isLoading)
                    .accessibilityLabel("刷新考勤数据")
                }
            }
        }
        .task {
            await attendanceStore.loadInitial(force: false)
        }
        .onChange(of: activeTab) { _, newTab in
            if newTab == 2 && attendanceStore.streams.isEmpty {
                Task { await attendanceStore.loadStreams() }
            } else if newTab == 3 && attendanceStore.leaves.isEmpty {
                Task { await attendanceStore.loadLeaves() }
            }
        }
        .sheet(isPresented: $showPortalWeb) {
            SharedSessionWebSheet(url: attendanceStore.webPortalURL, title: "课程考勤系统")
        }
        .alert("确认提交销假？", isPresented: Binding(
            get: { cancelTarget != nil },
            set: { if !$0 { cancelTarget = nil } }
        )) {
            Button("确认销假", role: .destructive) {
                if let target = cancelTarget {
                    Task { await attendanceStore.cancelLeave(target) }
                }
                cancelTarget = nil
            }
            Button("取消", role: .cancel) {
                cancelTarget = nil
            }
        } message: {
            Text("提交后系统将把该条已批准请假标记为已销假。")
        }
        .alert("撤回请假申请", isPresented: Binding(
            get: { withdrawTarget != nil },
            set: { if !$0 { withdrawTarget = nil } }
        )) {
            TextField("撤回原因（可选）", text: $withdrawReason)
            Button("确认撤回", role: .destructive) {
                if let target = withdrawTarget {
                    let reason = withdrawReason
                    withdrawReason = ""
                    Task { await attendanceStore.withdrawLeave(target, reason: reason) }
                }
                withdrawTarget = nil
            }
            Button("取消", role: .cancel) {
                withdrawReason = ""
                withdrawTarget = nil
            }
        } message: {
            Text("撤回审批中的请假申请后无法恢复。")
        }
    }

    private func refreshActiveTab() async {
        switch activeTab {
        case 2:
            await attendanceStore.loadStreams()
        case 3:
            await attendanceStore.loadLeaves()
        default:
            await attendanceStore.loadInitial(force: true)
        }
    }

    private var heroCard: some View {
        let sum = attendanceStore.overallSummary
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(attendanceStore.resolvedPortalName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))
                    Text(attendanceStore.records.isEmpty ? "—" : String(format: "%.1f%%", sum.ratePercent))
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("学期有效出勤率")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                }
                Spacer()
                Label("WebVPN", systemImage: "network.badge.shield.half.filled")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.20), in: Capsule())
            }

            HStack(spacing: 10) {
                heroBadge(title: "正常", value: sum.normal)
                heroBadge(title: "请假", value: sum.leave)
                heroBadge(title: "迟到", value: sum.late)
                heroBadge(title: "缺勤", value: sum.absent)
            }
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusTeal, Color.campusBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private func heroBadge(title: String, value: Int) -> some View {
        VStack(spacing: 3) {
            Text("\(value)")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.82))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }

    private var termSelectorStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attendanceStore.terms) { term in
                    let isSelected = attendanceStore.selectedTermId == term.id
                    Button {
                        Task { await attendanceStore.selectTerm(term.id) }
                    } label: {
                        Text(term.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .white : Color.campusInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? Color.campusBlue : Color.campusSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var courseStatsSection: some View {
        if attendanceStore.isLoading && attendanceStore.courseStats.isEmpty {
            ProgressView("正在同步课程考勤…").frame(maxWidth: .infinity).padding(24)
        } else if attendanceStore.courseStats.isEmpty {
            EmptyState(icon: "checkmark.seal", title: "暂无课程考勤统计", detail: "当前学期尚无已结算的考勤记录。")
        } else {
            VStack(spacing: 10) {
                ForEach(attendanceStore.courseStats) { stat in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stat.courseName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                if !stat.courseCode.isEmpty {
                                    Text(stat.courseCode)
                                        .font(.caption2)
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                            Spacer()
                            Text(String(format: "%.0f%%", stat.ratePercent))
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle((stat.lateCount + stat.absentCount) > 0 ? Color.campusOrange : Color.campusGreen)
                        }

                        ProgressView(value: stat.ratePercent, total: 100)
                            .tint((stat.lateCount + stat.absentCount) > 0 ? Color.campusOrange : Color.campusGreen)

                        HStack(spacing: 10) {
                            miniCountPill("正常 \(stat.normalCount)", color: Color.campusGreen)
                            if stat.leaveCount > 0 { miniCountPill("请假 \(stat.leaveCount)", color: Color.campusBlue) }
                            if stat.lateCount > 0 { miniCountPill("迟到 \(stat.lateCount)", color: Color.campusOrange) }
                            if stat.absentCount > 0 { miniCountPill("缺勤 \(stat.absentCount)", color: Color.campusPink) }
                            Spacer()
                            Text("共 \(stat.total) 次")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    .padding(14)
                    .campusCard()
                }
            }
        }
    }

    @ViewBuilder
    private var recordsSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(RecordFilter.allCases) { f in
                    let selected = recordFilter == f
                    Button {
                        recordFilter = f
                    } label: {
                        Text(f.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selected ? .white : Color.campusInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? Color.campusTeal : Color.campusSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if attendanceStore.isLoading && attendanceStore.records.isEmpty {
            ProgressView("正在拉取考勤流水…").frame(maxWidth: .infinity).padding(24)
        } else if filteredRecords.isEmpty {
            EmptyState(icon: "list.bullet.clipboard", title: "暂无符合条件的流水", detail: "可切换上方状态标签或学期查看历史记录。")
        } else {
            VStack(spacing: 10) {
                ForEach(filteredRecords) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Text(item.status.label)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(item.status.color)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(item.status.color.opacity(0.12), in: Capsule())

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.courseName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            let meta = [
                                item.date,
                                item.week > 0 ? "第\(item.week)周" : nil,
                                item.startSection > 0 ? "第\(item.startSection)-\(item.endSection)节" : nil,
                                item.location.nilIfBlank
                            ]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                            Text(meta)
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .campusCard()
                }
            }
        }
    }

    @ViewBuilder
    private var streamsSection: some View {
        if attendanceStore.isLoading && attendanceStore.streams.isEmpty {
            ProgressView("正在读取最近刷卡/打卡记录…").frame(maxWidth: .infinity).padding(24)
        } else if attendanceStore.streams.isEmpty {
            EmptyState(icon: "creditcard.viewfinder", title: "最近暂无打卡流水", detail: "近 21 天未查询到原始考勤打卡流水。")
        } else {
            VStack(spacing: 10) {
                ForEach(attendanceStore.streams) { stream in
                    HStack(spacing: 12) {
                        Image(systemName: stream.effective ? "checkmark.circle.fill" : "clock.badge.exclamationmark")
                            .font(.system(size: 18))
                            .foregroundStyle(stream.effective ? Color.campusGreen : Color.campusMuted)
                            .frame(width: 36, height: 36)
                            .background((stream.effective ? Color.campusGreen : Color.campusMuted).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stream.location)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Text(stream.collectTime)
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                        Text(stream.effective ? "有效" : "无效")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(stream.effective ? Color.campusGreen : Color.campusMuted)
                    }
                    .padding(14)
                    .campusCard()
                }
            }
        }
    }

    @ViewBuilder
    private var leavesSection: some View {
        if attendanceStore.isLoading && attendanceStore.leaves.isEmpty {
            ProgressView("正在读取请假记录…").frame(maxWidth: .infinity).padding(24)
        } else if attendanceStore.leaves.isEmpty {
            EmptyState(icon: "doc.badge.clock", title: "暂无请假记录", detail: "如需新建请假并上传证明附件，可点击右上角浏览器图标进入官方网页提交。")
        } else {
            VStack(spacing: 10) {
                ForEach(attendanceStore.leaves) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(item.leaveType)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            Text(item.displayStatus)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.campusBlue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.campusBlue.opacity(0.12), in: Capsule())
                        }

                        Text(item.reason)
                            .font(.caption)
                            .foregroundStyle(Color.campusInk)

                        if !item.startTime.isEmpty || !item.endTime.isEmpty {
                            Text("时段：\(item.startTime) 至 \(item.endTime)\(item.durationText.isEmpty ? "" : "（\(item.durationText)）")")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }

                        if !item.affectedCourses.isEmpty {
                            Text("涉及课程：" + item.affectedCourses.joined(separator: "、"))
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }

                        if item.withdrawable || item.cancellable {
                            HStack(spacing: 10) {
                                Spacer()
                                if item.withdrawable {
                                    Button("撤回申请") {
                                        withdrawReason = ""
                                        withdrawTarget = item
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusOrange)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color.campusOrange.opacity(0.12), in: Capsule())
                                    .disabled(attendanceStore.isMutating)
                                }
                                if item.cancellable {
                                    Button("提交销假") {
                                        cancelTarget = item
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusBlue)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color.campusBlue.opacity(0.12), in: Capsule())
                                    .disabled(attendanceStore.isMutating)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .campusCard()
                }
            }
        }
    }

    private func miniCountPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.10), in: Capsule())
    }
}
