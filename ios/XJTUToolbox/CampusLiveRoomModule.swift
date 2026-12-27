import Foundation
import SwiftUI
import WebKit

// MARK: - Live Classroom Status Models (`js.xjtu.edu.cn`)

enum LiveRoomStatus: Int, Codable {
    case unknown = 0
    case inUse = 1
    case free = 2
    case inClass = 3

    var label: String {
        switch self {
        case .free: return "空闲"
        case .inUse: return "自习使用中"
        case .inClass: return "上课中"
        case .unknown: return "未知"
        }
    }

    var tint: Color {
        switch self {
        case .free: return Color.campusGreen
        case .inUse: return Color.campusOrange
        case .inClass: return Color.campusPink
        case .unknown: return Color.campusMuted
        }
    }
}

struct LiveRoomItem: Identifiable, Codable, Equatable {
    var id: String { "\(building)|\(name)" }
    let name: String
    let building: String
    let statusRaw: Int
    let people: Int
    let seats: Int
    let course: String?
    let teacher: String?

    var status: LiveRoomStatus { LiveRoomStatus(rawValue: statusRaw) ?? .unknown }
    var isFree: Bool { status == .free }
    var occupancyRatio: Double {
        guard seats > 0 else { return 0 }
        return min(1.0, max(0.0, Double(people) / Double(seats)))
    }
}

struct LiveRoomSnapshot: Codable, Equatable {
    let campus: String
    let buildings: [String]
    let rooms: [LiveRoomItem]
    let fetchedAt: Date

    var freeCount: Int { rooms.filter { $0.status == .free }.count }
    var inUseCount: Int { rooms.filter { $0.status == .inUse }.count }
    var inClassCount: Int { rooms.filter { $0.status == .inClass }.count }
}

// MARK: - Redirect Delegate

private final class LiveRoomRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var capturedURLs: [URL] = []
    private var rewriteToWebVPN = true

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func reset() {
        lock.lock()
        capturedURLs = []
        lock.unlock()
    }

    func setRewriteToWebVPN(_ enabled: Bool) {
        lock.lock()
        rewriteToWebVPN = enabled
        lock.unlock()
    }

    func allCapturedURLs() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return capturedURLs
    }

    private func record(_ url: URL?) {
        guard let url else { return }
        lock.lock()
        capturedURLs.append(url)
        lock.unlock()
    }

    private func isRewriteEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return rewriteToWebVPN
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        saveCookies(from: response)
        if let loc = response.value(forHTTPHeaderField: "Location"),
           let locURL = URL(string: loc, relativeTo: response.url)?.absoluteURL {
            record(locURL)
        }
        var next = request
        if isRewriteEnabled(), let url = next.url {
            let host = url.host?.lowercased() ?? ""
            if host == "js.xjtu.edu.cn",
               let wrapped = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
                next.url = wrapped
            }
            if next.url?.host?.lowercased() == WebVPNCodec.institution {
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
        }
        record(next.url)
        if let targetURL = next.url {
            if let header = cookieJar.cookieHeaderValue(for: targetURL) {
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
            record(http.url)
        }
        completionHandler(.allow)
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
}

// MARK: - Live Room API (`js.xjtu.edu.cn`)

@MainActor
final class CampusLiveRoomAPI {
    static let campuses: [(appName: String, serverName: String)] = [
        ("兴庆校区", "兴庆校区"),
        ("雁塔校区", "雁塔校区"),
        ("创新港校区", "创新港")
    ]
    private static let baseURL = "https://js.xjtu.edu.cn"
    private static let serviceURL = "\(baseURL)/"
    private static let loginURL = "https://login.xjtu.edu.cn/cas/login?service=https%3A%2F%2Fjs.xjtu.edu.cn%2F"

    private let cookieJar = CampusCookieJar()
    private let delegate: LiveRoomRedirectDelegate
    private let session: URLSession

    private var authToken: String?
    private var tokenExpiresAt: Date = .distantPast
    private var usingWebVPN = true
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = LiveRoomRedirectDelegate(cookieJar: cookieJar)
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
        authToken = nil
        tokenExpiresAt = .distantPast
        usingWebVPN = true
        cookieJar.clear()
        delegate.reset()
        delegate.setRewriteToWebVPN(true)
    }

    private func resolveURL(_ plain: String) -> String {
        usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
    }

    private func ensureToken(force: Bool = false) async throws {
        if !force, let token = authToken, !token.isEmpty, Date() < tokenExpiresAt {
            return
        }
        await syncCookiesFromSystem()
        var didTryRenewal = false

        while true {
            do {
                if usingWebVPN {
                    _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
                    await syncCookiesFromSystem()
                }
                delegate.setRewriteToWebVPN(usingWebVPN)
                delegate.reset()

                guard let entryURL = URL(string: Self.loginURL) else {
                    throw CampusAPIError.service("智慧教室认证地址无效")
                }
                var req = URLRequest(url: entryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: entryURL) {
                    req.setValue(header, forHTTPHeaderField: "Cookie")
                }
                let (data, response) = try await session.data(for: req)
                var body = String(data: data, encoding: .utf8) ?? ""
                var finalURL = (response as? HTTPURLResponse)?.url ?? entryURL
                if usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
                    CasAuthClient.resetWebVpnCache()
                    throw CampusAPIError.loginRequired
                }

                var urls = delegate.allCapturedURLs()
                urls.append(finalURL)
                var ticket = Self.findTicket(in: urls)

                var hop = 0
                while ticket == nil, hop < 3,
                      let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: finalURL) {
                    hop += 1
                    delegate.reset()
                    let rawAction = auto.actionURL
                    let actionURL: URL
                    if usingWebVPN && rawAction.host?.lowercased() == "js.xjtu.edu.cn",
                       let wrapped = URL(string: WebVPNCodec.toVpnURL(rawAction.absoluteString)) {
                        actionURL = wrapped
                    } else {
                        actionURL = rawAction
                    }
                    var post = URLRequest(url: actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                    post.httpMethod = "POST"
                    post.httpBody = Self.formEncoded(auto.fields).data(using: .utf8)
                    post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    post.setValue(finalURL.absoluteString, forHTTPHeaderField: "Referer")
                    let isVpnAction = actionURL.host?.lowercased() == WebVPNCodec.institution
                    let postOrigin = isVpnAction
                        ? WebVPNCodec.gatewayOrigin
                        : actionURL.host.map { "\(actionURL.scheme ?? "https")://\($0)\(actionURL.port.map { ":\($0)" } ?? "")" } ?? Self.baseURL
                    post.setValue(postOrigin, forHTTPHeaderField: "Origin")
                    post.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                    if let header = cookieJar.cookieHeaderValue(for: actionURL) {
                        post.setValue(header, forHTTPHeaderField: "Cookie")
                    }
                    let (postData, postResp) = try await session.data(for: post)
                    body = String(data: postData, encoding: .utf8) ?? ""
                    finalURL = (postResp as? HTTPURLResponse)?.url ?? actionURL
                    var postURLs = delegate.allCapturedURLs()
                    postURLs.append(finalURL)
                    ticket = Self.findTicket(in: postURLs)
                }

                guard let validTicket = ticket else {
                    throw CampusAPIError.loginRequired
                }
                let grant = try await exchangeTicket(validTicket)
                self.authToken = grant.token
                self.tokenExpiresAt = Date().addingTimeInterval(max(300, Double(grant.timeoutSeconds - 60)))
                return
            } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
                usingWebVPN = true
                delegate.setRewriteToWebVPN(true)
            } catch CampusAPIError.loginRequired {
                if !didTryRenewal {
                    didTryRenewal = true
                    _ = await onAttemptSilentCasRenewal?()
                    if usingWebVPN {
                        _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                        if let loginURL = URL(string: Self.loginURL) {
                            _ = await CasAuthClient.ensureWebVpnServiceSession(entryURL: loginURL, allowWebKit: true)
                        }
                    }
                    await syncCookiesFromSystem()
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    private func exchangeTicket(_ ticket: String) async throws -> (token: String, timeoutSeconds: Int64) {
        guard let url = URL(string: resolveURL("\(Self.baseURL)/server/cas/loginCas")) else {
            throw CampusAPIError.service("智慧教室换票地址无效")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "ticket": ticket,
            "serviceUrl": Self.serviceURL
        ])
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("WEB", forHTTPHeaderField: "X-System")
        req.setValue(usingWebVPN ? WebVPNCodec.gatewayOrigin : Self.baseURL, forHTTPHeaderField: "Origin")
        req.setValue(resolveURL(Self.serviceURL), forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        if let finalURL = (response as? HTTPURLResponse)?.url, usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
            CasAuthClient.resetWebVpnCache()
            throw CampusAPIError.loginRequired
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            throw CampusAPIError.service("智慧教室认证失败（HTTP \(status)）")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let token = Self.strScalar(dataObj["tokenValue"]), !token.isEmpty else {
            throw CampusAPIError.loginRequired
        }
        let timeout = Self.int64Scalar(dataObj["tokenTimeout"]) ?? 36_000
        return (token, timeout > 0 ? timeout : 36_000)
    }

    func fetchCampus(campusName: String) async throws -> LiveRoomSnapshot {
        guard let serverCampus = Self.campuses.first(where: { $0.appName == campusName })?.serverName else {
            throw CampusAPIError.service("\(campusName)暂无实时状态数据")
        }
        try await ensureToken()
        var didReauth = false

        while true {
            do {
                var comps = URLComponents(string: "\(Self.baseURL)/server/classroomStatus/classroomStatusList")!
                comps.queryItems = [
                    URLQueryItem(name: "campusName", value: serverCampus),
                    URLQueryItem(name: "dayTime", value: "")
                ]
                guard let plainStr = comps.string,
                      let url = URL(string: resolveURL(plainStr)),
                      let token = authToken else {
                    throw CampusAPIError.loginRequired
                }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
                req.setValue(token, forHTTPHeaderField: "TOKEN-AUTH")
                req.setValue("WEB", forHTTPHeaderField: "X-System")
                req.setValue(resolveURL("\(Self.baseURL)/roomStatus"), forHTTPHeaderField: "Referer")
                req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: url) {
                    req.setValue(header, forHTTPHeaderField: "Cookie")
                }

                let (data, response) = try await session.data(for: req)
                if let finalURL = (response as? HTTPURLResponse)?.url, usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
                    CasAuthClient.resetWebVpnCache()
                    throw CampusAPIError.loginRequired
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                if status == 401 || status == 403 {
                    throw CampusAPIError.loginRequired
                }
                guard (200..<300).contains(status) else {
                    throw CampusAPIError.service("实时状态服务返回异常（HTTP \(status)）")
                }
                let body = String(data: data, encoding: .utf8) ?? ""
                return try Self.parseSnapshot(campus: campusName, data: data, rawText: body, fetchedAt: Date())
            } catch CampusAPIError.loginRequired {
                authToken = nil
                if !didReauth {
                    didReauth = true
                    try await ensureToken(force: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
                usingWebVPN = true
                delegate.setRewriteToWebVPN(true)
            }
        }
    }

    static func parseSnapshot(campus: String, data: Data, rawText: String, fetchedAt: Date) throws -> LiveRoomSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if rawText.contains("id=\"fm1\"") || rawText.contains("统一身份认证") {
                throw CampusAPIError.loginRequired
            }
            throw CampusAPIError.service("智慧教室返回格式异常")
        }
        let code = intScalar(root["code"])
        if code == 401 {
            throw CampusAPIError.loginRequired
        }
        if code != 0 {
            let msg = strScalar(root["message"]) ?? "code=\(code ?? -1)"
            throw CampusAPIError.service("实时状态查询失败：\(msg)")
        }
        guard let payload = root["data"] as? [String: Any],
              let byBuilding = payload["classroomStatusData"] as? [String: Any] else {
            throw CampusAPIError.service("\(campus)暂无实时教室状态数据")
        }
        let order = (payload["buildingData"] as? [Any])?.compactMap(strScalar) ?? []
        let keys = order + byBuilding.keys.filter { !order.contains($0) }

        var rooms: [LiveRoomItem] = []
        var buildingOrder: [String] = []
        var seenBuildings = Set<String>()

        for rawBuilding in keys {
            guard let arr = byBuilding[rawBuilding] as? [[String: Any]] else { continue }
            let building = liveBuildingName(campus: campus, raw: rawBuilding)
            var hasRoom = false
            for row in arr {
                guard let name = strScalar(row["classroomName"]), !name.isEmpty else { continue }
                hasRoom = true
                let statusInt = strScalar(row["status"]).flatMap(Int.init) ?? intScalar(row["status"]) ?? 0
                let people = strScalar(row["studentNum"]).flatMap(Int.init) ?? intScalar(row["studentNum"]) ?? 0
                let seats = strScalar(row["seatNum"]).flatMap(Int.init) ?? intScalar(row["seatNum"]) ?? 0
                let course = strScalar(row["course"]).flatMap { $0.isEmpty ? nil : $0 }
                let teacher = strScalar(row["teacherName"]).flatMap { $0.isEmpty ? nil : $0 }
                rooms.append(LiveRoomItem(
                    name: name,
                    building: building,
                    statusRaw: statusInt,
                    people: people,
                    seats: seats,
                    course: course,
                    teacher: teacher
                ))
            }
            if hasRoom && seenBuildings.insert(building).inserted {
                buildingOrder.append(building)
            }
        }
        guard !rooms.isEmpty else {
            throw CampusAPIError.service("\(campus)暂无实时教室数据")
        }
        return LiveRoomSnapshot(campus: campus, buildings: buildingOrder, rooms: rooms, fetchedAt: fetchedAt)
    }

    static func liveBuildingName(campus: String, raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if campus == "创新港校区", !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) {
            return "\(trimmed)号巨构"
        }
        return trimmed
    }

    private static func findTicket(in urls: [URL]) -> String? {
        for url in urls {
            let plainStr = WebVPNCodec.fromVpnURL(url.absoluteString) ?? url.absoluteString
            guard let plainURL = URL(string: plainStr),
                  plainURL.host?.lowercased() == "js.xjtu.edu.cn",
                  let ticket = URLComponents(url: plainURL, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "ticket" })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  ticket.hasPrefix("ST-") else {
                continue
            }
            return ticket
        }
        return nil
    }

    private static func shouldFallbackWebVPN(_ err: URLError) -> Bool {
        switch err.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private static func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func strScalar(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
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
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func int64Scalar(_ any: Any?) -> Int64? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.int64Value
        }
        if let s = any as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

// MARK: - Store

@MainActor
final class CampusLiveRoomStore: ObservableObject {
    @Published var selectedCampus: String = "兴庆校区"
    @Published var selectedBuilding: String = "全部"
    @Published var statusFilter: StatusFilter = .all
    @Published var searchText: String = ""
    @Published private(set) var snapshot: LiveRoomSnapshot?
    @Published private(set) var isUsingStaleCache = false
    @Published private(set) var isLoading = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case free = "空闲"
        case inUse = "使用中"
        case inClass = "上课中"
        var id: String { rawValue }
    }

    let api = CampusLiveRoomAPI()
    private var memoryCache: [String: LiveRoomSnapshot] = [:]
    private var loadGeneration = 0
    private let freshTTL: TimeInterval = 60
    private let staleTTL: TimeInterval = 2 * 3600

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    var filteredRooms: [LiveRoomItem] {
        guard let snapshot else { return [] }
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.rooms.filter { room in
            if selectedBuilding != "全部" && room.building != selectedBuilding { return false }
            switch statusFilter {
            case .all: break
            case .free: if room.status != .free { return false }
            case .inUse: if room.status != .inUse { return false }
            case .inClass: if room.status != .inClass { return false }
            }
            if !kw.isEmpty {
                let hitName = room.name.lowercased().contains(kw)
                let hitCourse = room.course?.lowercased().contains(kw) ?? false
                let hitTeacher = room.teacher?.lowercased().contains(kw) ?? false
                if !hitName && !hitCourse && !hitTeacher { return false }
            }
            return true
        }
    }

    func resetForLogout() {
        loadGeneration += 1
        api.resetForLogout()
        memoryCache.removeAll()
        snapshot = nil
        isUsingStaleCache = false
        isLoading = false
        requiresLogin = false
        errorMessage = nil
    }

    func load(campus: String? = nil, force: Bool = false) async {
        let target = campus ?? selectedCampus
        if selectedCampus != target {
            selectedCampus = target
            selectedBuilding = "全部"
        }
        if !force, let cached = readCache(campus: target, maxAge: freshTTL) {
            snapshot = cached
            isUsingStaleCache = false
            requiresLogin = false
            errorMessage = nil
            return
        }

        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let fresh = try await api.fetchCampus(campusName: target)
            guard gen == loadGeneration else { return }
            snapshot = fresh
            isUsingStaleCache = false
            writeCache(fresh)
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            if let stale = readCache(campus: target, maxAge: staleTTL) {
                snapshot = stale
                isUsingStaleCache = true
            }
            errorMessage = "请先登录统一身份认证查看智慧教室此刻人数与状态。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            if let stale = readCache(campus: target, maxAge: staleTTL) {
                snapshot = stale
                isUsingStaleCache = true
                errorMessage = "刷新失败，当前展示缓存快照：\(error.localizedDescription)"
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cacheFile(for campus: String) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("live-rooms-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = campus.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(safe).json")
    }

    private func writeCache(_ snap: LiveRoomSnapshot) {
        memoryCache[snap.campus] = snap
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: cacheFile(for: snap.campus), options: .atomic)
        }
    }

    private func readCache(campus: String, maxAge: TimeInterval) -> LiveRoomSnapshot? {
        if let mem = memoryCache[campus], Date().timeIntervalSince(mem.fetchedAt) <= maxAge {
            return mem
        }
        let url = cacheFile(for: campus)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LiveRoomSnapshot.self, from: data),
              Date().timeIntervalSince(decoded.fetchedAt) <= maxAge else {
            return nil
        }
        memoryCache[campus] = decoded
        return decoded
    }
}

// MARK: - Embedded Section View for EmptyClassroomView

struct LiveRoomSectionView: View {
    @ObservedObject var liveStore: CampusLiveRoomStore
    @ObservedObject private var favBuildings = CampusFavoriteBuildingsStore.shared
    @EnvironmentObject private var store: CampusStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !store.isAuthenticated || liveStore.requiresLogin {
                LoginPrompt(title: "登录查看实时教室人数", detail: "对接智慧教室平台，实时掌握此刻空闲、自习人数与上课详情。", target: .jwxt)
            }

            if store.isAuthenticated {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("校区", selection: $liveStore.selectedCampus) {
                        ForEach(CampusLiveRoomAPI.campuses, id: \.appName) { item in
                            Text(item.appName.replacingOccurrences(of: "校区", with: "")).tag(item.appName)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: liveStore.selectedCampus) { _, next in
                        Task { await liveStore.load(campus: next, force: false) }
                    }

                    if let snap = liveStore.snapshot {
                        HStack(spacing: 10) {
                            statBadge(label: "空闲", count: snap.freeCount, color: .campusGreen)
                            statBadge(label: "自习使用", count: snap.inUseCount, color: .campusOrange)
                            statBadge(label: "上课中", count: snap.inClassCount, color: .campusPink)
                        }

                        HStack {
                            Text("快照时间：\(snap.fetchedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(liveStore.isUsingStaleCache ? Color.campusOrange : Color.campusMuted)
                            if liveStore.isUsingStaleCache {
                                Text("离线缓存")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.campusOrange)
                            }
                            Spacer()
                            Button {
                                Task { await liveStore.load(force: true) }
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                            }
                            .disabled(liveStore.isLoading)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                if liveStore.selectedBuilding != "全部" {
                                    let isFav = favBuildings.isFavorite(liveStore.selectedBuilding)
                                    Button {
                                        favBuildings.toggle(liveStore.selectedBuilding)
                                    } label: {
                                        Image(systemName: isFav ? "star.fill" : "star")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isFav ? Color.campusOrange : Color.campusMuted)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 6)
                                            .background(isFav ? Color.campusOrange.opacity(0.14) : Color.campusCanvas, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(isFav ? "取消收藏\(liveStore.selectedBuilding)" : "收藏\(liveStore.selectedBuilding)")
                                }
                                chip(title: "全部楼栋", active: liveStore.selectedBuilding == "全部") {
                                    liveStore.selectedBuilding = "全部"
                                }
                                ForEach(favBuildings.sorted(snap.buildings), id: \.self) { b in
                                    chip(title: b, active: liveStore.selectedBuilding == b, starred: favBuildings.isFavorite(b)) {
                                        liveStore.selectedBuilding = b
                                    }
                                }
                            }
                        }

                        Picker("状态筛选", selection: $liveStore.statusFilter) {
                            ForEach(CampusLiveRoomStore.StatusFilter.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Color.campusMuted)
                            TextField("搜索教室号、课程或老师…", text: $liveStore.searchText)
                                .textFieldStyle(.plain)
                                .font(.subheadline)
                            if !liveStore.searchText.isEmpty {
                                Button { liveStore.searchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.campusMuted)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("清空搜索")
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 11))
                    }
                }
                .padding(16)
                .campusCard()

                if let err = liveStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if liveStore.isLoading && liveStore.snapshot == nil {
                    ProgressView("正在读取此刻教室状态…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if liveStore.filteredRooms.isEmpty && liveStore.snapshot != nil {
                    EmptyState(icon: "building.2", title: "当前筛选暂无教室", detail: "可尝试切换楼栋、状态筛选或清空搜索词。")
                } else {
                    ForEach(liveStore.filteredRooms.prefix(80)) { room in
                        roomCard(room)
                    }
                    if liveStore.filteredRooms.count > 80 {
                        Text("仅展示前 80 间，可选择具体教学楼或搜索教室号。")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
        .task {
            if store.isAuthenticated && liveStore.snapshot == nil {
                await liveStore.load(force: false)
            }
        }
    }

    private func statBadge(label: String, count: Int, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.headline.bold().monospacedDigit())
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Color.campusMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
    }

    private func chip(title: String, active: Bool, starred: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if starred {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(active ? .white : Color.campusOrange)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? .white : Color.campusInk)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? Color.campusBlue : Color.campusCanvas, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func roomCard(_ room: LiveRoomItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                    Text(room.building)
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
                Spacer()
                NavigationLink(destination: CampusMapView(initialQuery: room.name, initialCampus: liveStore.selectedCampus)) {
                    Image(systemName: "map")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusTeal)
                        .padding(7)
                        .background(Color.campusTeal.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在地图查看\(room.name)")

                Text(room.status.label)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(room.status.tint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(room.status.tint.opacity(0.12), in: Capsule())
            }

            if room.seats > 0 || room.people > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: room.occupancyRatio)
                        .tint(room.status.tint)
                    Text(room.seats > 0 ? "\(room.people)/\(room.seats) 人" : "\(room.people) 人")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.campusMuted)
                }
            }

            if let course = room.course, !course.isEmpty {
                let extra = room.teacher.map { " · \($0)" } ?? ""
                Text("当前课程：\(course)\(extra)")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .campusCard()
    }
}
