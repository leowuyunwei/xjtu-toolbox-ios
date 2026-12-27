import CoreImage.CIFilterBuiltins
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

// MARK: - Sports Venue Models (`202.117.17.144:8080/web`)

struct SportsVenue: Identifiable, Equatable {
    let id: Int
    let name: String
    let address: String
    let iconType: String
    let advanceDay: Int
    let advanceNum: Int

    var sportCategory: String {
        let lowerName = name.lowercased()
        let lowerIcon = iconType.lowercased()
        if lowerName.contains("羽毛") || lowerIcon.contains("badminton") { return "羽毛球" }
        if lowerName.contains("乒乓") || lowerIcon.contains("ping") || lowerIcon.contains("table") { return "乒乓球" }
        if lowerName.contains("网球") || lowerIcon.contains("tennis") { return "网球" }
        if lowerName.contains("篮球") || lowerIcon.contains("basket") { return "篮球" }
        if lowerName.contains("排球") || lowerIcon.contains("volley") { return "排球" }
        if lowerName.contains("游泳") || lowerIcon.contains("swim") { return "游泳" }
        if lowerName.contains("健身") || lowerIcon.contains("fitness") || lowerIcon.contains("gym") { return "健身" }
        if lowerName.contains("足球") || lowerIcon.contains("foot") || lowerIcon.contains("soccer") { return "足球" }
        return "其他"
    }

    var symbolName: String {
        switch sportCategory {
        case "羽毛球": return "figure.badminton"
        case "乒乓球": return "figure.table.tennis"
        case "网球": return "figure.tennis"
        case "篮球": return "figure.basketball"
        case "排球": return "figure.volleyball"
        case "游泳": return "figure.pool.swim"
        case "健身": return "dumbbell.fill"
        case "足球": return "figure.soccer"
        default: return "sportscourt.fill"
        }
    }
}

struct VenueAreaSlot: Identifiable, Equatable {
    var id: String { "\(date)|\(stockId)|\(areaDetailId)|\(timeSlot)" }
    let areaDetailId: Int64
    let areaName: String
    let stockId: Int64
    let timeSlot: String
    let price: Double
    let date: String
    let allCount: Int
    let usingNum: Int
    let surplus: Int
    let serviceId: Int

    var isAvailable: Bool { surplus > 0 }

    static func parseStartEndMinutes(_ timeSlot: String) -> (start: Int, end: Int)? {
        let normalized = timeSlot
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "~", with: "-")
            .replacingOccurrences(of: "～", with: "-")
            .replacingOccurrences(of: "至", with: "-")
        let parts = normalized.split(separator: "-", maxSplits: 1)
        guard parts.count >= 1,
              let start = parseMinutes(String(parts[0])) else {
            return nil
        }
        if parts.count >= 2, let rawEnd = parseMinutes(String(parts[1])) {
            let end = (rawEnd == 0 && start > 0) ? 24 * 60 : rawEnd
            return (start, end)
        }
        return (start, start)
    }

    private static func parseMinutes(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let comps = trimmed.split(separator: ":")
        guard comps.count >= 2,
              let hour = Int(comps[0].trimmingCharacters(in: .whitespaces)),
              let minute = Int(comps[1].trimmingCharacters(in: .whitespaces).prefix(2)) else {
            return nil
        }
        return hour * 60 + minute
    }

    var startMinuteSortKey: Int {
        Self.parseStartEndMinutes(timeSlot)?.start ?? Int.max
    }

    var endMinuteSortKey: Int {
        Self.parseStartEndMinutes(timeSlot)?.end ?? Int.max
    }

    func hasEnded(now: Date = Date()) -> Bool {
        let cal = ExamCountdown.campusCalendar
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return false }

        let nowComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let todayKey = (nowComps.year ?? 0) * 10000 + (nowComps.month ?? 0) * 100 + (nowComps.day ?? 0)
        let slotKey = parts[0] * 10000 + parts[1] * 100 + parts[2]
        if slotKey < todayKey { return true }
        if slotKey > todayKey { return false }

        guard let range = Self.parseStartEndMinutes(timeSlot) else { return false }
        let nowMinutes = (nowComps.hour ?? 0) * 60 + (nowComps.minute ?? 0)
        return range.end <= nowMinutes
    }
}

struct VenueOrderDetail: Identifiable, Codable, Equatable {
    let id: String
    let date: String
    let timeSlot: String
    let areaName: String
    let price: Double
    let serviceId: String
    let serviceName: String
}

struct VenueOrderInfo: Identifiable, Codable, Equatable {
    var id: String { orderId }
    let orderId: String
    let status: Int
    let createdAt: String
    let price: Double
    let details: [VenueOrderDetail]

    var statusText: String {
        switch status {
        case 0: return "预订中"
        case 1: return "预订成功"
        case 2: return "预订取消"
        default: return "状态 \(status)"
        }
    }

    var venueName: String {
        details.first(where: { !$0.serviceName.isEmpty })?.serviceName ?? "体育场馆订单"
    }

    var canPay: Bool { status == 0 }
    var canCancel: Bool { status == 0 || status == 1 }
    var canShowEntryQR: Bool {
        !orderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && status != 0 && status != 2
    }

    func hasStarted(now: Date = Date()) -> Bool {
        let cal = ExamCountdown.campusCalendar
        var earliest: Date?
        for detail in details {
            let normalizedDate = ExamCountdown.extractNormalizedDateString(from: detail.date) ?? detail.date
            let dateParts = normalizedDate.split(separator: "-").compactMap { Int($0) }
            guard dateParts.count == 3,
                  let range = VenueAreaSlot.parseStartEndMinutes(detail.timeSlot) else {
                continue
            }
            var comps = DateComponents()
            comps.calendar = cal
            comps.timeZone = cal.timeZone
            comps.year = dateParts[0]
            comps.month = dateParts[1]
            comps.day = dateParts[2]
            comps.hour = range.start / 60
            comps.minute = range.start % 60
            if let dt = cal.date(from: comps) {
                if let current = earliest {
                    if dt < current { earliest = dt }
                } else {
                    earliest = dt
                }
            }
        }
        guard let earliest else { return false }
        return now >= earliest
    }
}

struct VenueBookedSlot: Identifiable, Equatable {
    let id: String
    let orderId: String
    let status: Int
    let venueName: String
    let areaName: String
    let dateString: String
    let startMinute: Int
    let endMinute: Int
    let price: Double

    var isPendingPayment: Bool { status == 0 }
    var canShowEntryQR: Bool {
        !orderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isPendingPayment
    }

    var timeRangeText: String {
        let sh = max(0, min(23, startMinute / 60))
        let sm = max(0, min(59, startMinute % 60))
        let endStr: String
        if endMinute >= 24 * 60 {
            endStr = "24:00"
        } else {
            let eh = max(0, min(23, endMinute / 60))
            let em = max(0, min(59, endMinute % 60))
            endStr = String(format: "%02d:%02d", eh, em)
        }
        return String(format: "%02d:%02d-%@", sh, sm, endStr)
    }

    static func extractActiveSlots(from orders: [VenueOrderInfo]) -> [VenueBookedSlot] {
        var merged: [VenueBookedSlot] = []
        for order in orders where order.status == 0 || order.status == 1 {
            var orderSlots: [VenueBookedSlot] = []
            for detail in order.details {
                let rawDate = ExamCountdown.extractNormalizedDateString(from: detail.date)
                    ?? detail.date.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawDate.isEmpty,
                      let range = VenueAreaSlot.parseStartEndMinutes(detail.timeSlot) else {
                    continue
                }
                let start = max(0, min(24 * 60 - 1, range.start))
                let end = range.end > start ? min(24 * 60, range.end) : min(24 * 60, start + 60)
                let venueName = detail.serviceName.nilIfBlank ?? order.venueName
                let areaName = detail.areaName.trimmingCharacters(in: .whitespacesAndNewlines)
                orderSlots.append(VenueBookedSlot(
                    id: "\(order.orderId)|\(rawDate)|\(start)-\(end)|\(areaName)",
                    orderId: order.orderId,
                    status: order.status,
                    venueName: venueName,
                    areaName: areaName,
                    dateString: rawDate,
                    startMinute: start,
                    endMinute: end,
                    price: detail.price > 0 ? detail.price : order.price
                ))
            }
            orderSlots.sort { a, b in
                if a.dateString != b.dateString { return a.dateString < b.dateString }
                if a.venueName != b.venueName { return a.venueName < b.venueName }
                if a.areaName != b.areaName { return a.areaName < b.areaName }
                return a.startMinute < b.startMinute
            }
            var combined: [VenueBookedSlot] = []
            for slot in orderSlots {
                if let last = combined.last,
                   last.orderId == slot.orderId,
                   last.dateString == slot.dateString,
                   last.venueName == slot.venueName,
                   last.areaName == slot.areaName,
                   last.endMinute == slot.startMinute {
                    let newEnd = slot.endMinute
                    combined[combined.count - 1] = VenueBookedSlot(
                        id: "\(last.orderId)|\(last.dateString)|\(last.startMinute)-\(newEnd)|\(last.areaName)",
                        orderId: last.orderId,
                        status: last.status,
                        venueName: last.venueName,
                        areaName: last.areaName,
                        dateString: last.dateString,
                        startMinute: last.startMinute,
                        endMinute: newEnd,
                        price: last.price + slot.price
                    )
                } else {
                    combined.append(slot)
                }
            }
            merged.append(contentsOf: combined)
        }
        var seen = Set<String>()
        return merged
            .filter { seen.insert($0.id).inserted }
            .sorted { a, b in
                if a.dateString != b.dateString { return a.dateString < b.dateString }
                if a.startMinute != b.startMinute { return a.startMinute < b.startMinute }
                return a.venueName < b.venueName
            }
    }
}

struct VenueOrderPage: Equatable {
    let orders: [VenueOrderInfo]
    let page: Int
    let pageSize: Int
    let total: Int?
    let hasMore: Bool
}

struct VenueActionResult: Equatable {
    let success: Bool
    let message: String
}

// MARK: - Redirect Delegate

private final class VenueRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var rewriteToWebVPN = true
    private var onlyRewriteVenueHost = true

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func setRewriteToWebVPN(_ enabled: Bool, onlyRewriteVenueHost: Bool = true) {
        lock.lock()
        rewriteToWebVPN = enabled
        self.onlyRewriteVenueHost = onlyRewriteVenueHost
        lock.unlock()
    }

    private func rewriteConfig() -> (enabled: Bool, onlyVenueHost: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (rewriteToWebVPN, onlyRewriteVenueHost)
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
        let cfg = rewriteConfig()
        if cfg.enabled, let url = next.url {
            let host = url.host?.lowercased() ?? ""
            let shouldRewrite = cfg.onlyVenueHost ? (host == "202.117.17.144") : (host != WebVPNCodec.institution)
            if shouldRewrite, let rewritten = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
                next.url = rewritten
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

// MARK: - Venue API (`202.117.17.144:8080/web`)

@MainActor
final class CampusVenueAPI {
    static let directRoot = "http://202.117.17.144:8080"
    static let directBase = "http://202.117.17.144:8080/web"
    static let oauthLoginURL = "https://org.xjtu.edu.cn/openplatform/oauth/authorize?responseType=code&scope=user_info&appId=1659&state=1&redirectUri=http://202.117.17.144:8080/web/cas/oauth2url.html"

    private let cookieJar = CampusCookieJar()
    private let delegate: VenueRedirectDelegate
    private let session: URLSession

    var usingWebVPN = true
    private var isSessionReady = false
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    private static let gbkEncoding: String.Encoding = {
        let cfEnc = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return String.Encoding(rawValue: cfEnc)
    }()

    init() {
        let del = VenueRedirectDelegate(cookieJar: cookieJar)
        del.setRewriteToWebVPN(true)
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

    var portalWebURL: URL {
        URL(string: resolveURL("\(Self.directBase)/index.html")) ?? URL(string: Self.oauthLoginURL)!
    }

    func venueWebBookingURL(serviceId: Int) -> URL {
        URL(string: resolveURL("\(Self.directBase)/product/show.html?id=\(serviceId)")) ?? portalWebURL
    }

    func orderWebPaymentURL(orderId: String) -> URL {
        let encoded = Self.formPercentEncode(orderId)
        return URL(string: resolveURL("\(Self.directBase)/pay/show.html?id=\(encoded)")) ?? portalWebURL
    }

    func resetForLogout() {
        usingWebVPN = true
        isSessionReady = false
        cookieJar.clear()
        delegate.setRewriteToWebVPN(true)
    }

    private func resolveURL(_ plain: String) -> String {
        usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
    }

    // MARK: - Auth Session

    func ensureAuthenticated(forceRefresh: Bool = false) async throws {
        if !forceRefresh && isSessionReady {
            return
        }

        await syncCookiesFromSystem()
        delegate.setRewriteToWebVPN(usingWebVPN, onlyRewriteVenueHost: true)

        if usingWebVPN {
            _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
            await syncCookiesFromSystem()
        }

        if !forceRefresh, (try? await verifyAuthenticatedSession()) == true {
            isSessionReady = true
            await persistVenueCookies()
            return
        }

        var didTryRenewal = false
        while true {
            do {
                try await performOAuthBridge()
                if try await verifyAuthenticatedSession() {
                    isSessionReady = true
                    await persistVenueCookies()
                    return
                }

                if !didTryRenewal {
                    didTryRenewal = true
                    if usingWebVPN {
                        _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                    }
                    _ = await onAttemptSilentCasRenewal?()
                    await syncCookiesFromSystem()
                    try? await performOAuthBridge()
                    if (try? await verifyAuthenticatedSession()) == true {
                        isSessionReady = true
                        await persistVenueCookies()
                        return
                    }
                    if usingWebVPN, let oauthURL = URL(string: Self.oauthLoginURL) {
                        _ = await CasAuthClient.ensureWebVpnServiceSession(entryURL: oauthURL, allowWebKit: true)
                        await syncCookiesFromSystem()
                        if (try? await verifyAuthenticatedSession()) == true {
                            isSessionReady = true
                            await persistVenueCookies()
                            return
                        }
                    }
                }
                throw CampusAPIError.loginRequired
            } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
                usingWebVPN = true
                delegate.setRewriteToWebVPN(true, onlyRewriteVenueHost: true)
            } catch CampusAPIError.loginRequired {
                if !didTryRenewal {
                    didTryRenewal = true
                    if usingWebVPN {
                        _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                    }
                    _ = await onAttemptSilentCasRenewal?()
                    await syncCookiesFromSystem()
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    private func performOAuthBridge() async throws {
        delegate.setRewriteToWebVPN(usingWebVPN, onlyRewriteVenueHost: true)
        var resp = try await rawGET(
            urlString: Self.oauthLoginURL,
            referer: "https://org.xjtu.edu.cn/",
            ajax: false
        )

        // Follow up to 3 CAS auto-submit forms (callbackAuthorize), rewriting only 202.117.17.144 to WebVPN.
        var hop = 0
        while hop < 3, let auto = CasLoginPages.extractAutoSubmitForm(resp.body, baseURL: resp.finalURL) {
            hop += 1
            let rawAction = auto.actionURL
            let actionURL: URL
            if usingWebVPN && rawAction.host?.lowercased() == "202.117.17.144",
               let wrapped = URL(string: WebVPNCodec.toVpnURL(rawAction.absoluteString)) {
                actionURL = wrapped
            } else {
                actionURL = rawAction
            }
            let referer = resp.finalURL.absoluteString
            resp = try await rawRequest(
                method: "POST",
                urlString: actionURL.absoluteString,
                referer: referer,
                ajax: false,
                formBody: Self.formEncoded(auto.fields)
            )
        }

        // Follow JS/meta redirect to oauth2url.html?code=... if the response body stopped before redirecting.
        let decodedFinal = WebVPNCodec.fromVpnURL(resp.finalURL.absoluteString) ?? resp.finalURL.absoluteString
        if !decodedFinal.contains("202.117.17.144"),
           let callbackRange = resp.body.range(
               of: #"https?://202\.117\.17\.144:8080/web/cas/oauth2url\.html\?[^"'<>\s]+"#,
               options: .regularExpression
           ) {
            let plainCallback = String(resp.body[callbackRange]).replacingOccurrences(of: "&amp;", with: "&")
            if plainCallback.contains("code=") {
                _ = try await rawGET(
                    urlString: resolveURL(plainCallback),
                    referer: resp.finalURL.absoluteString,
                    ajax: false
                )
            }
        }
    }

    private func verifyAuthenticatedSession() async throws -> Bool {
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let probeURL = resolveURL("\(Self.directBase)/yyuser/searchorder.html?page=1&rows=1&_=\(ts)")
        let resp = try await rawGET(
            urlString: probeURL,
            referer: resolveURL("\(Self.directBase)/yyuser/searchorder.html"),
            ajax: true
        )
        if WebVPNCodec.isLoginLanding(resp.finalURL) {
            CasAuthClient.resetWebVpnCache()
            return false
        }
        if Self.isAuthFailure(statusCode: resp.statusCode, finalURL: resp.finalURL, contentType: resp.contentType, body: resp.body) {
            return false
        }
        guard (200..<300).contains(resp.statusCode) else { return false }
        let trimmed = resp.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("[") || trimmed.hasPrefix("{")
    }

    // MARK: - Venue & Slots API

    func fetchVenueList() async throws -> [SportsVenue] {
        try await ensureAuthenticated()

        var venues: [SportsVenue] = []
        var page = 1
        let pageSize = 8
        while page <= 20 {
            let plain = "\(Self.directBase)/product/productData.html?page=\(page)&rows=\(pageSize)&merccode=100001&remark=defaultProList"
            let body = try await requestJsonText(
                method: "GET",
                plainURL: plain,
                plainReferer: "\(Self.directBase)/index.html",
                ajax: true
            )
            guard let data = body.data(using: .utf8),
                  let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                break
            }
            if array.isEmpty { break }

            for item in array {
                let id = Self.intValue(item["id"])
                guard id > 0 else { continue }
                let advDay = Self.intValue(item["advanceday"])
                let advNum = Self.intValue(item["advancenum"])
                venues.append(SportsVenue(
                    id: id,
                    name: Self.stringValue(item["name"]).map(Self.fixGbkIfLatin1) ?? "未命名场馆",
                    address: Self.stringValue(item["address"]).map(Self.fixGbkIfLatin1) ?? "",
                    iconType: Self.stringValue(item["icon"]) ?? "",
                    advanceDay: advDay > 0 ? advDay : 7,
                    advanceNum: advNum > 0 ? advNum : 8
                ))
            }
            if array.count < pageSize { break }
            page += 1
        }
        return venues
    }

    func fetchAvailableSlots(serviceId: Int, date: String) async throws -> [VenueAreaSlot] {
        try await ensureAuthenticated()

        let ok = try await fetchSlotGroup(action: "findOkArea", serviceId: serviceId, date: date)
        let locked = (try? await fetchSlotGroup(action: "findLockArea", serviceId: serviceId, date: date)) ?? []

        // Deduplicate by (stockId, areaDetailId, timeSlot), preferring available entries from findOkArea.
        var byKey: [String: VenueAreaSlot] = [:]
        for slot in ok + locked {
            let key = "\(slot.stockId)|\(slot.areaDetailId)|\(slot.timeSlot)"
            if let existing = byKey[key] {
                if !existing.isAvailable && slot.isAvailable {
                    byKey[key] = slot
                }
            } else {
                byKey[key] = slot
            }
        }

        return byKey.values.sorted { lhs, rhs in
            if lhs.startMinuteSortKey != rhs.startMinuteSortKey {
                return lhs.startMinuteSortKey < rhs.startMinuteSortKey
            }
            if lhs.endMinuteSortKey != rhs.endMinuteSortKey {
                return lhs.endMinuteSortKey < rhs.endMinuteSortKey
            }
            if lhs.timeSlot != rhs.timeSlot {
                return lhs.timeSlot < rhs.timeSlot
            }
            return lhs.areaName < rhs.areaName
        }
    }

    private func fetchSlotGroup(action: String, serviceId: Int, date: String) async throws -> [VenueAreaSlot] {
        let encodedDate = Self.formPercentEncode(date)
        let cacheBust = Int(Date().timeIntervalSince1970 * 1000)
        let plain = "\(Self.directBase)/product/\(action).html?s_date=\(encodedDate)&serviceid=\(serviceId)&_=\(cacheBust)"
        let referer = "\(Self.directBase)/product/show.html?id=\(serviceId)"
        let body = try await requestJsonText(method: "GET", plainURL: plain, plainReferer: referer, ajax: true)

        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["object"] as? [[String: Any]] else {
            return []
        }

        return items.map { item in
            let stock = item["stock"] as? [String: Any]
            let allCount = Self.intValue(stock?["all_count"])
            let usingNum = Self.intValue(stock?["using_num"])
            let status = Self.intValue(item["status"])
            let areaName = Self.stringValue(item["sname"]).map(Self.fixGbkIfLatin1)?.nilIfBlank ?? "预订"
            return VenueAreaSlot(
                areaDetailId: Self.int64Value(item["id"]),
                areaName: areaName,
                stockId: Self.int64Value(item["stockid"]),
                timeSlot: Self.stringValue(stock?["time_no"]) ?? "",
                price: Self.doubleValue(stock?["price"]),
                date: date,
                allCount: allCount,
                usingNum: usingNum,
                surplus: status == 1 ? max(1, allCount - usingNum) : 0,
                serviceId: serviceId
            )
        }
    }

    // MARK: - Orders API

    func fetchOrders(page: Int = 1, pageSize: Int = 20) async throws -> VenueOrderPage {
        try await ensureAuthenticated()

        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let plain = "\(Self.directBase)/yyuser/searchorder.html?page=\(max(1, page))&rows=\(max(1, min(100, pageSize)))&status=&iscomment=&stockSDate=&stockEDate=&_=\(ts)"
        let body = try await requestJsonText(
            method: "GET",
            plainURL: plain,
            plainReferer: "\(Self.directBase)/yyuser/searchorder.html",
            ajax: true
        )

        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return VenueOrderPage(orders: [], page: page, pageSize: pageSize, total: 0, hasMore: false)
        }

        guard let data = body.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            throw CampusAPIError.service("订单接口返回格式异常，请稍后再试。")
        }

        if let array = Self.findOrderArray(in: parsed) {
            let orders = array.map(Self.parseOrder).filter { !$0.orderId.isEmpty }
            let total = Self.findTotal(in: parsed)
            let hasMore = total.map { page * pageSize < $0 } ?? (orders.count >= pageSize)
            return VenueOrderPage(orders: orders, page: page, pageSize: pageSize, total: total, hasMore: hasMore)
        }

        if let dict = parsed as? [String: Any] {
            let emptyAllNull = dict.values.allSatisfy { $0 is NSNull }
            let totalZero = Self.findTotal(in: parsed) == 0
            let hasNullPayloadKey = ["object", "rows", "data", "list", "orders"].contains { key in
                dict[key] is NSNull
            }
            if emptyAllNull || totalZero || hasNullPayloadKey {
                return VenueOrderPage(orders: [], page: page, pageSize: pageSize, total: 0, hasMore: false)
            }
        }

        throw CampusAPIError.service("未解析到场馆订单数据。")
    }

    func cancelOrder(orderId: String) async throws -> VenueActionResult {
        try await ensureAuthenticated()

        let plain = "\(Self.directBase)/order/delorder.html"
        let referer = "\(Self.directBase)/yyuser/searchorder.html"
        let encodedOrderId = Self.formPercentEncode(orderId)
        let formBody = "orderid=\(encodedOrderId)&json=true"

        let body = try await requestJsonText(
            method: "POST",
            plainURL: plain,
            plainReferer: referer,
            ajax: true,
            formBody: formBody
        )

        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return VenueActionResult(success: false, message: "取消请求未返回有效结果")
        }

        let result = (Self.firstString(in: obj, keys: ["result", "code", "success"]) ?? "").lowercased()
        let message = Self.firstString(in: obj, keys: ["message", "msg", "notice"]).map(Self.fixGbkIfLatin1)?.nilIfBlank
            ?? (["1", "true", "success", "ok"].contains(result) ? "已取消订单" : "取消订单失败")
        let success = ["1", "true", "success", "ok"].contains(result) || (result == "100" && message.contains("成功"))
        return VenueActionResult(success: success, message: message)
    }

    // MARK: - HTTP Core

    private func requestJsonText(
        method: String,
        plainURL: String,
        plainReferer: String,
        ajax: Bool,
        formBody: String? = nil
    ) async throws -> String {
        var didReauth = false
        while true {
            do {
                let resp = try await rawRequest(
                    method: method,
                    urlString: resolveURL(plainURL),
                    referer: resolveURL(plainReferer),
                    ajax: ajax,
                    formBody: formBody
                )

                if Self.isAuthFailure(statusCode: resp.statusCode, finalURL: resp.finalURL, contentType: resp.contentType, body: resp.body) {
                    if WebVPNCodec.isLoginLanding(resp.finalURL) {
                        CasAuthClient.resetWebVpnCache()
                    }
                    throw CampusAPIError.loginRequired
                }
                if resp.statusCode < 200 || resp.statusCode >= 300 {
                    throw CampusAPIError.service("场馆服务返回异常（HTTP \(resp.statusCode)）")
                }

                let trimmed = resp.body.trimmingCharacters(in: .whitespacesAndNewlines)
                let looksHtml = !resp.contentType.contains("json") && (trimmed.hasPrefix("<") || resp.contentType.contains("html"))
                if looksHtml {
                    throw CampusAPIError.service(Self.extractHtmlNotice(resp.body))
                }
                return resp.body
            } catch CampusAPIError.loginRequired {
                isSessionReady = false
                if !didReauth {
                    didReauth = true
                    try await ensureAuthenticated(forceRefresh: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
                usingWebVPN = true
                delegate.setRewriteToWebVPN(true, onlyRewriteVenueHost: true)
                isSessionReady = false
                try await ensureAuthenticated(forceRefresh: true)
            }
        }
    }

    private func rawGET(urlString: String, referer: String, ajax: Bool) async throws -> (statusCode: Int, finalURL: URL, contentType: String, body: String) {
        try await rawRequest(method: "GET", urlString: urlString, referer: referer, ajax: ajax, formBody: nil)
    }

    private func rawRequest(
        method: String,
        urlString: String,
        referer: String,
        ajax: Bool,
        formBody: String?
    ) async throws -> (statusCode: Int, finalURL: URL, contentType: String, body: String) {
        guard let url = URL(string: urlString) else {
            throw CampusAPIError.service("体育场馆请求地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = method
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if ajax {
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        if let formBody {
            req.httpBody = formBody.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            let isVpn = url.host?.lowercased() == WebVPNCodec.institution
            let reqOrigin = isVpn
                ? WebVPNCodec.gatewayOrigin
                : url.host.map { "\(url.scheme ?? "https")://\($0)\(url.port.map { ":\($0)" } ?? "")" } ?? Self.directRoot
            req.setValue(reqOrigin, forHTTPHeaderField: "Origin")
        }
        if let cookieHeader = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let finalURL = http?.url ?? url
        let contentType = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let body = Self.decodeBody(data)
        return (status, finalURL, contentType, body)
    }

    // MARK: - Helpers

    private static func decodeBody(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let gbk = String(data: data, encoding: gbkEncoding) { return gbk }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func fixGbkIfLatin1(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var hasHighLatin1 = false
        for scalar in text.unicodeScalars {
            if scalar.value > 0xFF { return text }
            if scalar.value >= 0x80 { hasHighLatin1 = true }
        }
        guard hasHighLatin1, let rawData = text.data(using: .isoLatin1),
              let decoded = String(data: rawData, encoding: gbkEncoding),
              !decoded.contains("\u{FFFD}") else {
            return text
        }
        return decoded
    }

    private static func isAuthFailure(statusCode: Int, finalURL: URL, contentType: String, body: String) -> Bool {
        if statusCode == 401 || statusCode == 403 {
            return true
        }
        if WebVPNCodec.isLoginLanding(finalURL) {
            return true
        }
        let decoded = WebVPNCodec.fromVpnURL(finalURL.absoluteString) ?? finalURL.absoluteString
        let decodedURL = URL(string: decoded)
        let decodedLower = decoded.lowercased()
        if decodedLower.contains("/web/login/")
            || decodedLower.contains("/login/pre.html")
            || decodedURL?.host?.lowercased() == "login.xjtu.edu.cn" {
            return true
        }
        if body.contains("USERNOTLOGINYET") {
            return true
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<") || contentType.contains("html") else { return false }
        let lower = trimmed.lowercased()
        return lower.contains("id=\"fm1\"")
            || lower.contains("login.xjtu.edu.cn/cas/login")
            || trimmed.contains("统一身份认证")
            || lower.contains("<title>登录</title>")
            || lower.contains("/web/login/")
            || lower.contains("login/login.html")
    }

    private static func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func extractHtmlNotice(_ html: String) -> String {
        if let titleRange = html.range(of: #"<title[^>]*>(.*?)</title>"#, options: [.regularExpression, .caseInsensitive]) {
            let tag = String(html[titleRange])
            let stripped = tag.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let cleaned = fixGbkIfLatin1(stripped).nilIfBlank {
                return String(cleaned.prefix(80))
            }
        }
        let plain = html
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return fixGbkIfLatin1(plain).nilIfBlank.map { String($0.prefix(80)) } ?? "当前不在场馆可预订时段"
    }

    private static func parseOrder(_ dict: [String: Any]) -> VenueOrderInfo {
        var details: [VenueOrderDetail] = []
        let rawDetails = firstValue(in: dict, keys: ["orderdetail", "orderDetail", "details", "items"])
        let detailList: [[String: Any]]
        if let arr = rawDetails as? [[String: Any]] {
            detailList = arr
        } else if let obj = rawDetails as? [String: Any] {
            detailList = [obj]
        } else {
            detailList = []
        }

        for (index, detail) in detailList.enumerated() {
            let stock = firstValue(in: detail, keys: ["stock"]) as? [String: Any]
            let stockDetail = firstValue(in: detail, keys: ["stockdetail", "stockDetail"]) as? [String: Any]
            let service = firstValue(in: detail, keys: ["service", "venue", "product"]) as? [String: Any]

            let date = firstString(in: stock, keys: ["s_date", "sDate", "date", "stockSDate"]) ?? ""
            let timeSlot = firstString(in: stock, keys: ["time_no", "timeNo", "time", "timeSlot"]) ?? ""
            let areaName = firstString(in: stockDetail, keys: ["sname", "name", "areaName", "area"]).map(fixGbkIfLatin1) ?? ""
            let serviceId = firstString(in: detail, keys: ["serviceid", "serviceId", "id"]) ?? ""
            let serviceName = firstString(in: service, keys: ["name", "serviceName", "servicename"]).map(fixGbkIfLatin1) ?? ""
            let price = firstDouble(in: detail, keys: ["price", "amount", "money"])

            details.append(VenueOrderDetail(
                id: "\(index)-\(date)-\(timeSlot)-\(areaName)",
                date: date,
                timeSlot: timeSlot,
                areaName: areaName,
                price: price,
                serviceId: serviceId,
                serviceName: serviceName
            ))
        }

        return VenueOrderInfo(
            orderId: firstString(in: dict, keys: ["orderid", "orderId", "id"]) ?? "",
            status: firstInt(in: dict, keys: ["status", "orderStatus", "state"]),
            createdAt: firstString(in: dict, keys: ["createdate", "createDate", "created_at", "orderDate"]) ?? "",
            price: firstDouble(in: dict, keys: ["price", "amount", "money"]),
            details: details
        )
    }

    private static func findOrderArray(in element: Any, depth: Int = 0) -> [[String: Any]]? {
        guard depth <= 4 else { return nil }
        if let arr = element as? [Any] {
            if arr.isEmpty { return [] }
            let dicts = arr.compactMap { $0 as? [String: Any] }
            let looksLikeOrder = dicts.contains { cand in
                firstValue(in: cand, keys: ["orderid", "orderId", "orderStatus", "createdate", "createDate"]) != nil
            }
            if looksLikeOrder { return dicts }
            for child in arr {
                if let found = findOrderArray(in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        guard let dict = element as? [String: Any] else { return nil }
        for key in ["object", "rows", "data", "list", "orders", "orderList"] {
            if let child = dict[key], let found = findOrderArray(in: child, depth: depth + 1) {
                return found
            }
        }
        for (_, child) in dict {
            if let found = findOrderArray(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func findTotal(in element: Any, depth: Int = 0) -> Int? {
        guard depth <= 3, let dict = element as? [String: Any] else { return nil }
        for key in ["total", "totalCount", "records", "count"] {
            if let raw = dict[key], !(raw is NSNull) {
                let parsed = intValue(raw)
                if parsed > 0 || stringValue(raw) == "0" { return parsed }
            }
        }
        for key in ["object", "data", "result"] {
            if let child = dict[key], let found = findTotal(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func firstValue(in dict: [String: Any]?, keys: [String]) -> Any? {
        guard let dict else { return nil }
        for key in keys {
            if let direct = dict[key], !(direct is NSNull) { return direct }
        }
        for (k, v) in dict where !(v is NSNull) {
            if keys.contains(where: { $0.caseInsensitiveCompare(k) == .orderedSame }) {
                return v
            }
        }
        return nil
    }

    private static func firstString(in dict: [String: Any]?, keys: [String]) -> String? {
        stringValue(firstValue(in: dict, keys: keys))
    }

    private static func firstInt(in dict: [String: Any]?, keys: [String]) -> Int {
        intValue(firstValue(in: dict, keys: keys))
    }

    private static func firstDouble(in dict: [String: Any]?, keys: [String]) -> Double {
        doubleValue(firstValue(in: dict, keys: keys))
    }

    private static func stringValue(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return 0 }
            return n.intValue
        }
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return Int(trimmed) ?? Int(Double(trimmed) ?? 0)
        }
        return 0
    }

    private static func int64Value(_ any: Any?) -> Int64 {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return 0 }
            return n.int64Value
        }
        if let s = any as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }

    private static func doubleValue(_ any: Any?) -> Double {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return 0 }
            return n.doubleValue
        }
        if let s = any as? String {
            let cleaned = s
                .replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: "¥", with: "")
                .replacingOccurrences(of: "￥", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(cleaned) ?? 0
        }
        return 0
    }

    private static func formPercentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func shouldFallbackWebVPN(_ err: URLError) -> Bool {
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

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistVenueCookies() async {
        let all = cookieJar.allCookies()
        let toSave = all.filter { SessionCookieVault.isCampusDomain($0.domain) }
        if !toSave.isEmpty {
            SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(toSave))
        }
        let shareToWK = SessionCookieVault.promoteSessionCookies(all.filter { cookie in
            let dom = cookie.domain.lowercased()
            return dom.contains("202.117.17.144") || dom.contains("webvpn.xjtu.edu.cn") || dom.contains("org.xjtu.edu.cn")
        })
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in shareToWK {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    func syncCookiesToWebKit() async {
        await persistVenueCookies()
    }
}

// MARK: - Store

@MainActor
final class CampusVenueStore: ObservableObject {
    @Published private(set) var venues: [SportsVenue] = []
    @Published var selectedCategory: String = "全部"
    @Published var searchText: String = ""
    @Published private(set) var favoriteVenueIDs: Set<Int>
    @Published var autoSyncToAgenda: Bool {
        didSet {
            UserDefaults.standard.set(autoSyncToAgenda, forKey: Self.autoSyncAgendaKey)
            onOrdersUpdated?()
        }
    }

    @Published private(set) var orders: [VenueOrderInfo] = []
    @Published private(set) var ordersPage = 1
    @Published private(set) var ordersHasMore = false

    @Published private(set) var isLoadingVenues = false
    @Published private(set) var isLoadingOrders = false
    @Published private(set) var isLoadingMoreOrders = false
    @Published private(set) var cancelingOrderId: String?

    @Published private(set) var requiresLogin = false
    @Published private(set) var usingWebVPN = true
    @Published var errorMessage: String?
    @Published var statusBanner: String?

    let api = CampusVenueAPI()
    private let favoritesKey = "xjtu.venue.favorites.v1"
    private static let autoSyncAgendaKey = "xjtu.venue.autoSyncAgenda.v1"
    private static let cachedOrdersKey = "xjtu.venue.cachedOrders.v1"
    private var venuesLoadGeneration = 0
    private var ordersLoadGeneration = 0
    private var sessionGeneration = 0
    private var lastSilentOrdersSyncAt: Date?
    private var hasLoadedOrdersFromNetwork = false

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }
    var onOrdersUpdated: (() -> Void)?

    var activeBookedSlots: [VenueBookedSlot] {
        autoSyncToAgenda ? VenueBookedSlot.extractActiveSlots(from: orders) : []
    }

    var todayUpcomingEntrySlot: VenueBookedSlot? {
        let now = Date()
        let cal = ExamCountdown.campusCalendar
        let todayKey = XjtuBellTime.campusTodayString(offsetDays: 0, now: now)
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        return VenueBookedSlot.extractActiveSlots(from: orders)
            .filter { $0.canShowEntryQR && $0.dateString == todayKey && nowMin < $0.endMinute }
            .sorted { $0.startMinute < $1.startMinute }
            .first
    }

    init() {
        let saved = UserDefaults.standard.array(forKey: "xjtu.venue.favorites.v1") as? [Int] ?? []
        self.favoriteVenueIDs = Set(saved)
        if UserDefaults.standard.object(forKey: Self.autoSyncAgendaKey) != nil {
            self.autoSyncToAgenda = UserDefaults.standard.bool(forKey: Self.autoSyncAgendaKey)
        } else {
            self.autoSyncToAgenda = true
        }
        if let data = UserDefaults.standard.data(forKey: Self.cachedOrdersKey),
           let cached = try? JSONDecoder().decode([VenueOrderInfo].self, from: data) {
            self.orders = cached
        }
    }

    private func persistCachedOrders() {
        if let data = try? JSONEncoder().encode(orders) {
            UserDefaults.standard.set(data, forKey: Self.cachedOrdersKey)
        }
    }

    var availableCategories: [String] {
        var ordered = ["全部"]
        if !favoriteVenueIDs.isEmpty {
            ordered.append("常用")
        }
        let cats = Set(venues.map(\.sportCategory))
        for cat in ["羽毛球", "乒乓球", "网球", "篮球", "排球", "游泳", "健身", "足球", "其他"] where cats.contains(cat) {
            ordered.append(cat)
        }
        return ordered
    }

    var filteredVenues: [SportsVenue] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = venues.filter { venue in
            if selectedCategory == "常用" && !favoriteVenueIDs.contains(venue.id) {
                return false
            } else if selectedCategory != "全部" && selectedCategory != "常用" && venue.sportCategory != selectedCategory {
                return false
            }
            if !kw.isEmpty {
                return venue.name.lowercased().contains(kw) || venue.address.lowercased().contains(kw)
            }
            return true
        }
        return list.sorted { a, b in
            let fa = favoriteVenueIDs.contains(a.id)
            let fb = favoriteVenueIDs.contains(b.id)
            if fa != fb { return fa && !fb }
            return a.id < b.id
        }
    }

    func toggleFavorite(_ venueId: Int) {
        if favoriteVenueIDs.contains(venueId) {
            favoriteVenueIDs.remove(venueId)
        } else {
            favoriteVenueIDs.insert(venueId)
        }
        UserDefaults.standard.set(Array(favoriteVenueIDs), forKey: favoritesKey)
        if selectedCategory == "常用" && favoriteVenueIDs.isEmpty {
            selectedCategory = "全部"
        }
    }

    func toggleWebVPN(_ enabled: Bool) async {
        venuesLoadGeneration += 1
        ordersLoadGeneration += 1
        sessionGeneration += 1
        usingWebVPN = true
        api.usingWebVPN = true
        orders = []
        ordersPage = 1
        ordersHasMore = false
        cancelingOrderId = nil
        lastSilentOrdersSyncAt = nil
        hasLoadedOrdersFromNetwork = false
        api.resetForLogout()
        onOrdersUpdated?()
        await loadVenues(force: true)
    }

    func resetForLogout() {
        venuesLoadGeneration += 1
        ordersLoadGeneration += 1
        sessionGeneration += 1
        api.resetForLogout()
        venues = []
        orders = []
        ordersPage = 1
        ordersHasMore = false
        isLoadingVenues = false
        isLoadingOrders = false
        isLoadingMoreOrders = false
        cancelingOrderId = nil
        lastSilentOrdersSyncAt = nil
        hasLoadedOrdersFromNetwork = false
        UserDefaults.standard.removeObject(forKey: Self.cachedOrdersKey)
        requiresLogin = false
        errorMessage = nil
        statusBanner = nil
        onOrdersUpdated?()
    }

    func loadVenues(force: Bool = false) async {
        if !force && !venues.isEmpty { return }
        venuesLoadGeneration += 1
        let gen = venuesLoadGeneration
        isLoadingVenues = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == venuesLoadGeneration { isLoadingVenues = false } }

        do {
            let list = try await api.fetchVenueList()
            guard gen == venuesLoadGeneration else { return }
            venues = list
            usingWebVPN = api.usingWebVPN
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == venuesLoadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看体育场馆。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == venuesLoadGeneration else { return }
            usingWebVPN = api.usingWebVPN
            errorMessage = error.localizedDescription
        }
    }

    func loadSlots(for serviceId: Int, date: String) async throws -> [VenueAreaSlot] {
        do {
            let slots = try await api.fetchAvailableSlots(serviceId: serviceId, date: date)
            usingWebVPN = api.usingWebVPN
            return slots
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            requiresLogin = true
            throw CampusAPIError.loginRequired
        }
    }

    func refreshOrdersSilently(force: Bool = false) async {
        guard !isLoadingOrders else { return }
        if !force, let last = lastSilentOrdersSyncAt, Date().timeIntervalSince(last) < 300 {
            return
        }
        ordersLoadGeneration += 1
        let gen = ordersLoadGeneration
        do {
            let pageData = try await api.fetchOrders(page: 1, pageSize: 20)
            guard gen == ordersLoadGeneration else { return }
            orders = pageData.orders
            ordersPage = 1
            ordersHasMore = pageData.hasMore
            usingWebVPN = api.usingWebVPN
            lastSilentOrdersSyncAt = Date()
            hasLoadedOrdersFromNetwork = true
            persistCachedOrders()
            onOrdersUpdated?()
        } catch {
            // Silent background refresh never surfaces login/network banners
        }
    }

    func loadOrders(force: Bool = false) async {
        if !force && hasLoadedOrdersFromNetwork && !orders.isEmpty { return }
        ordersLoadGeneration += 1
        let gen = ordersLoadGeneration
        isLoadingOrders = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == ordersLoadGeneration { isLoadingOrders = false } }

        do {
            let pageData = try await api.fetchOrders(page: 1, pageSize: 20)
            guard gen == ordersLoadGeneration else { return }
            orders = pageData.orders
            ordersPage = 1
            ordersHasMore = pageData.hasMore
            usingWebVPN = api.usingWebVPN
            lastSilentOrdersSyncAt = Date()
            hasLoadedOrdersFromNetwork = true
            persistCachedOrders()
            onOrdersUpdated?()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == ordersLoadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看场馆订单。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == ordersLoadGeneration else { return }
            usingWebVPN = api.usingWebVPN
            errorMessage = error.localizedDescription
        }
    }

    func loadMoreOrders() async {
        guard !isLoadingOrders, !isLoadingMoreOrders, ordersHasMore else { return }
        let gen = ordersLoadGeneration
        isLoadingMoreOrders = true
        defer { if gen == ordersLoadGeneration { isLoadingMoreOrders = false } }

        let nextPage = ordersPage + 1
        do {
            let pageData = try await api.fetchOrders(page: nextPage, pageSize: 20)
            guard gen == ordersLoadGeneration else { return }
            let existingIDs = Set(orders.map(\.orderId))
            let unique = pageData.orders.filter { !existingIDs.contains($0.orderId) }
            orders.append(contentsOf: unique)
            ordersPage = nextPage
            ordersHasMore = pageData.hasMore
            persistCachedOrders()
            onOrdersUpdated?()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == ordersLoadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func cancelOrder(_ order: VenueOrderInfo) async {
        guard cancelingOrderId == nil else { return }
        let sessionGen = sessionGeneration
        cancelingOrderId = order.orderId
        statusBanner = nil
        errorMessage = nil
        defer { if sessionGen == sessionGeneration { cancelingOrderId = nil } }

        do {
            let res = try await api.cancelOrder(orderId: order.orderId)
            guard sessionGen == sessionGeneration else { return }
            if res.success {
                statusBanner = res.message
                await loadOrders(force: true)
            } else {
                errorMessage = res.message
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard sessionGen == sessionGeneration else { return }
            requiresLogin = true
            errorMessage = "会话已过期，请重新登录统一身份认证。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Venue Entry QR Code Sheet

struct VenueEntryQRPayload: Identifiable, Equatable {
    var id: String { orderId }
    let orderId: String
    let venueName: String
    let dateText: String
    let timeRangeText: String
    let areaName: String
    let statusText: String
    let extraSlots: [String]

    init(order: VenueOrderInfo) {
        self.orderId = order.orderId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.venueName = order.venueName
        let first = order.details.first
        self.dateText = first?.date ?? ""
        self.timeRangeText = first?.timeSlot ?? ""
        self.areaName = first?.areaName ?? ""
        self.statusText = order.statusText
        self.extraSlots = order.details.map { detail in
            [detail.date, detail.timeSlot, detail.areaName]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }.filter { !$0.isEmpty }
    }

    init(slot: VenueBookedSlot) {
        self.orderId = slot.orderId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.venueName = slot.venueName
        self.dateText = slot.dateString
        self.timeRangeText = slot.timeRangeText
        self.areaName = slot.areaName
        self.statusText = slot.isPendingPayment ? "待支付" : "预订成功"
        self.extraSlots = []
    }
}

struct VenueEntryQRSheet: View {
    let payload: VenueEntryQRPayload
    let venueAPI: CampusVenueAPI
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var qrImage: UIImage?
    @State private var copied = false
    @State private var previousBrightness: CGFloat?
    @State private var webFallbackTarget: VenueIdentifiableURL?
    @State private var copyResetTask: Task<Void, Never>?

    private static let sharedCIContext = CIContext()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 14) {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode")
                                .foregroundStyle(Color.campusTeal)
                            Text("入场核验码")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            if !payload.statusText.isEmpty {
                                Text(payload.statusText)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.campusGreen)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.campusGreen.opacity(0.12), in: Capsule())
                            }
                        }

                        Button {
                            UIPasteboard.general.string = payload.orderId
                            copied = true
                            copyResetTask?.cancel()
                            copyResetTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                                if !Task.isCancelled { copied = false }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(payload.orderId)
                                    .font(.title3.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Color.campusInk)
                                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(copied ? Color.campusGreen : Color.campusMuted)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("复制订单号")

                        if copied {
                            Text("已复制订单号")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.campusGreen)
                        }

                        if let qrImage {
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 224, height: 224)
                                .padding(16)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                                )
                        } else {
                            ProgressView("正在生成入场码…")
                                .frame(width: 224, height: 224)
                        }

                        VStack(spacing: 6) {
                            Text(payload.venueName)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(Color.campusTeal)
                                .multilineTextAlignment(.center)

                            if !payload.dateText.isEmpty {
                                Text(payload.dateText)
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(Color.campusBlue)
                            }

                            let detailLine = [payload.timeRangeText, payload.areaName]
                                .filter { !$0.isEmpty }
                                .joined(separator: " · ")
                            if !detailLine.isEmpty {
                                Label(detailLine, systemImage: "clock")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.campusInk)
                            }
                        }

                        if payload.extraSlots.count > 1 {
                            Divider()
                            VStack(alignment: .leading, spacing: 4) {
                                Text("全部时段明细")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.campusMuted)
                                ForEach(Array(payload.extraSlots.enumerated()), id: \.offset) { _, line in
                                    Text("• \(line)")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusInk.opacity(0.85))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Text("静态核验二维码（纠错级别 H），入场时向管理员出示即可")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(22)
                    .campusCard()

                    Button {
                        Task {
                            await venueAPI.syncCookiesToWebKit()
                            webFallbackTarget = VenueIdentifiableURL(
                                title: "体育场馆官网",
                                url: venueAPI.portalWebURL
                            )
                        }
                    } label: {
                        Label("在场馆官网查看原订单", systemImage: "safari")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.campusBlue.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("场馆入场码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $webFallbackTarget) { item in
                SharedSessionWebSheet(url: item.url, title: item.title)
            }
            .onAppear {
                if qrImage == nil {
                    qrImage = Self.renderQRCode(text: payload.orderId)
                }
                if previousBrightness == nil {
                    previousBrightness = UIScreen.main.brightness
                }
                if UIScreen.main.brightness < 0.85 {
                    UIScreen.main.brightness = 0.85
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    let base = previousBrightness ?? UIScreen.main.brightness
                    if UIScreen.main.brightness < max(base, 0.85) {
                        UIScreen.main.brightness = max(base, 0.85)
                    }
                case .inactive, .background:
                    if let prev = previousBrightness {
                        UIScreen.main.brightness = prev
                    }
                @unknown default:
                    break
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                if let prev = previousBrightness {
                    UIScreen.main.brightness = prev
                    previousBrightness = nil
                }
            }
        }
    }

    private static func renderQRCode(text: String) -> UIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(trimmed.utf8)
        filter.correctionLevel = "H"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = sharedCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Views

private struct VenueIdentifiableURL: Identifiable {
    var id: String { url.absoluteString }
    let title: String
    let url: URL
}

struct CampusVenueView: View {
    @ObservedObject var venueStore: CampusVenueStore
    @State private var activeTab: Int
    @State private var selectedVenue: SportsVenue?
    @State private var webSheetTarget: VenueIdentifiableURL?
    @State private var entryQRTarget: VenueEntryQRPayload?
    @State private var cancelTargetOrder: VenueOrderInfo?

    init(venueStore: CampusVenueStore, initialTab: Int = 0) {
        self.venueStore = venueStore
        _activeTab = State(initialValue: initialTab)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                Picker("场馆视图", selection: $activeTab) {
                    Text("场馆余位").tag(0)
                    Text("我的订单").tag(1)
                }
                .pickerStyle(.segmented)

                if venueStore.requiresLogin {
                    LoginPrompt(
                        title: "连接统一身份认证",
                        detail: "登录后即可查看校园体育场馆实时余位与个人预订订单。",
                        target: .jwxt
                    )
                }

                if let banner = venueStore.statusBanner {
                    InlineMessage(text: banner, icon: "checkmark.circle.fill")
                }

                if let err = venueStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if activeTab == 0 {
                    venuesSection
                } else {
                    ordersSection
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("体育场馆")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await venueStore.api.syncCookiesToWebKit()
                        webSheetTarget = VenueIdentifiableURL(
                            title: "体育场馆官网",
                            url: venueStore.api.portalWebURL
                        )
                    }
                } label: {
                    Image(systemName: "safari")
                }
                .accessibilityLabel("打开体育场馆官方网站")
            }
        }
        .safeRefreshable {
            if activeTab == 0 {
                await venueStore.loadVenues(force: true)
            } else {
                await venueStore.loadOrders(force: true)
            }
        }
        .task {
            if activeTab == 0 {
                await venueStore.loadVenues()
                Task { await venueStore.refreshOrdersSilently(force: false) }
            } else {
                await venueStore.loadOrders()
            }
        }
        .onChange(of: activeTab) { _, newTab in
            if newTab == 1 {
                Task { await venueStore.loadOrders() }
            }
        }
        .sheet(item: $selectedVenue) { venue in
            VenueSlotDetailSheet(venue: venue, venueStore: venueStore)
        }
        .sheet(item: $webSheetTarget, onDismiss: {
            Task { await venueStore.loadOrders(force: true) }
        }) { item in
            SharedSessionWebSheet(url: item.url, title: item.title)
        }
        .sheet(item: $entryQRTarget) { payload in
            VenueEntryQRSheet(payload: payload, venueAPI: venueStore.api)
        }
        .alert("确认取消该订单？", isPresented: Binding(
            get: { cancelTargetOrder != nil },
            set: { if !$0 { cancelTargetOrder = nil } }
        )) {
            Button("取消订单", role: .destructive) {
                if let order = cancelTargetOrder {
                    cancelTargetOrder = nil
                    Task { await venueStore.cancelOrder(order) }
                }
            }
            Button("暂不取消", role: .cancel) {
                cancelTargetOrder = nil
            }
        } message: {
            if let order = cancelTargetOrder {
                Text("\(order.venueName)（订单号 \(order.orderId)），取消后该时段将释放。")
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("体育场馆服务")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Spacer()
                Label("WebVPN", systemImage: "network.badge.shield.half.filled")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.22), in: Capsule())
            }
            Text("实时查看各校区场馆可订时段与个人订单，一键跳转官方页面选场预订")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusGreen, Color.campusTeal],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    @ViewBuilder
    private var venuesSection: some View {
        if let todaySlot = venueStore.todayUpcomingEntrySlot {
            HStack(spacing: 12) {
                Image(systemName: "qrcode")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Color.campusTeal, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("今日预约入场码")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.campusInk)
                    Text([todaySlot.venueName, todaySlot.timeRangeText, todaySlot.areaName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    entryQRTarget = VenueEntryQRPayload(slot: todaySlot)
                } label: {
                    Text("出示二维码")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.campusTeal, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .campusCard()
        }

        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.campusMuted)
            TextField("搜索场馆名称或地点", text: $venueStore.searchText)
                .textFieldStyle(.plain)
            if !venueStore.searchText.isEmpty {
                Button {
                    venueStore.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.campusMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .campusCard()

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(venueStore.availableCategories, id: \.self) { category in
                    let isSelected = venueStore.selectedCategory == category
                    Button {
                        venueStore.selectedCategory = category
                    } label: {
                        Text(category)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .white : Color.campusInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Color.campusGreen : Color.campusSurface,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if venueStore.isLoadingVenues && venueStore.venues.isEmpty {
            ProgressView("正在加载场馆列表…")
                .frame(maxWidth: .infinity)
                .padding(24)
        } else if venueStore.filteredVenues.isEmpty {
            EmptyState(
                icon: "sportscourt",
                title: "暂无匹配场馆",
                detail: "可尝试清除搜索关键词或下拉刷新。"
            )
        } else {
            SectionTitle(title: "可查询场馆", subtitle: "共 \(venueStore.filteredVenues.count) 个")
            VStack(spacing: 10) {
                ForEach(venueStore.filteredVenues) { venue in
                    VenueListRowCard(
                        venue: venue,
                        isFavorite: venueStore.favoriteVenueIDs.contains(venue.id),
                        onToggleFavorite: { venueStore.toggleFavorite(venue.id) },
                        onSelect: { selectedVenue = venue }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var ordersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $venueStore.autoSyncToAgenda) {
                Text("预约自动加入日程")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
            }
            .tint(Color.campusTeal)

            Text(
                venueStore.autoSyncToAgenda
                    ? "已自动同步 \(venueStore.activeBookedSlots.count) 项有效场馆预约到日程、首页与提醒"
                    : "已关闭自动同步，场馆订单不再显示在日程中"
            )
            .font(.caption2)
            .foregroundStyle(Color.campusMuted)
        }
        .padding(14)
        .campusCard()

        if venueStore.isLoadingOrders && venueStore.orders.isEmpty {
            ProgressView("正在加载场馆订单…")
                .frame(maxWidth: .infinity)
                .padding(24)
        } else if venueStore.orders.isEmpty {
            EmptyState(
                icon: "ticket",
                title: "暂无场馆订单",
                detail: "预订场地后可在此查看订单明细、去支付或退订。"
            )
        } else {
            SectionTitle(title: "预订记录", subtitle: "已加载 \(venueStore.orders.count) 条")
            VStack(spacing: 10) {
                ForEach(venueStore.orders) { order in
                    VenueOrderRowCard(
                        order: order,
                        isCanceling: venueStore.cancelingOrderId == order.orderId,
                        onShowQR: {
                            entryQRTarget = VenueEntryQRPayload(order: order)
                        },
                        onPay: {
                            Task {
                                await venueStore.api.syncCookiesToWebKit()
                                webSheetTarget = VenueIdentifiableURL(
                                    title: "订单支付",
                                    url: venueStore.api.orderWebPaymentURL(orderId: order.orderId)
                                )
                            }
                        },
                        onCancel: {
                            cancelTargetOrder = order
                        }
                    )
                }
            }

            if venueStore.ordersHasMore {
                Button {
                    Task { await venueStore.loadMoreOrders() }
                } label: {
                    HStack {
                        Spacer()
                        if venueStore.isLoadingMoreOrders {
                            ProgressView()
                        } else {
                            Text("加载更多订单")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusBlue)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 12)
                    .campusCard()
                }
                .buttonStyle(.plain)
                .disabled(venueStore.isLoadingMoreOrders)
            }
        }
    }
}

private struct VenueListRowCard: View {
    let venue: SportsVenue
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    Image(systemName: venue.symbolName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.campusGreen)
                        .frame(width: 42, height: 42)
                        .background(Color.campusGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(venue.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(1)
                        Text(venue.address.nilIfBlank ?? "\(venue.sportCategory) · 可提前 \(venue.advanceDay) 天")
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                            .lineLimit(1)
                    }

                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 16))
                    .foregroundStyle(isFavorite ? Color.campusOrange : Color.campusMuted)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? "取消常用场馆" : "设为常用场馆")

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.campusMuted)
        }
        .padding(14)
        .campusCard()
    }
}

private struct VenueOrderRowCard: View {
    let order: VenueOrderInfo
    let isCanceling: Bool
    let onShowQR: () -> Void
    let onPay: () -> Void
    let onCancel: () -> Void

    private var statusColor: Color {
        switch order.status {
        case 0: return Color.campusOrange
        case 1: return Color.campusGreen
        default: return Color.campusMuted
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(order.venueName)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                Spacer()
                Text(order.statusText)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusColor.opacity(0.12), in: Capsule())
            }

            if order.details.isEmpty {
                Text("暂无场地明细")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(order.details) { detail in
                        let summary = [detail.date, detail.timeSlot, detail.areaName]
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")
                        Text(summary.isEmpty ? "场馆时段明细" : summary)
                            .font(.caption)
                            .foregroundStyle(Color.campusInk.opacity(0.85))
                    }
                }
            }

            HStack {
                if order.price > 0 {
                    Text(String(format: "¥%.2f", order.price))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.campusOrange)
                }
                if !order.createdAt.isEmpty {
                    Text(order.createdAt)
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
                Spacer()

                if order.canShowEntryQR {
                    Button(action: onShowQR) {
                        Label("入场码", systemImage: "qrcode")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color.campusTeal, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if order.canPay {
                    Button(action: onPay) {
                        Text("去官方支付")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.campusBlue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if order.canCancel && !order.hasStarted() {
                    Button(action: onCancel) {
                        if isCanceling {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("取消订单")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusOrange)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.campusOrange.opacity(0.12), in: Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isCanceling)
                }
            }
        }
        .padding(14)
        .campusCard()
    }
}

struct VenueSlotDetailSheet: View {
    let venue: SportsVenue
    @ObservedObject var venueStore: CampusVenueStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDate: String = ""
    @State private var slots: [VenueAreaSlot] = []
    @State private var isLoading = false
    @State private var onlyAvailable = false
    @State private var errorText: String?
    @State private var webBookingTarget: VenueIdentifiableURL?
    @State private var slotLoadGeneration = 0

    private static let apiDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "M/d"
        return f
    }()

    private static let labelDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "M/d E"
        return f
    }()

    private var dateOptions: [(apiDate: String, label: String)] {
        let cal = ExamCountdown.campusCalendar
        let maxOffset = min(max(venue.advanceDay, 1), 14)
        return (0...maxOffset).compactMap { offset in
            guard let date = cal.date(byAdding: .day, value: offset, to: Date()) else { return nil }
            let apiDate = Self.apiDateFormatter.string(from: date)
            let md = Self.monthDayFormatter.string(from: date)
            let label: String
            switch offset {
            case 0: label = "今天 \(md)"
            case 1: label = "明天 \(md)"
            case 2: label = "后天 \(md)"
            default: label = Self.labelDateFormatter.string(from: date)
            }
            return (apiDate, label)
        }
    }

    private var groupedSlots: [(timeSlot: String, items: [VenueAreaSlot])] {
        let visible = slots.filter { slot in
            if onlyAvailable && (!slot.isAvailable || slot.hasEnded()) {
                return false
            }
            return true
        }
        let dict = Dictionary(grouping: visible, by: { $0.timeSlot.isEmpty ? "全天" : $0.timeSlot })
        return dict
            .map { key, items in
                let sortedItems = items.sorted { $0.areaName < $1.areaName }
                let sortStart = sortedItems.map(\.startMinuteSortKey).min() ?? Int.max
                let sortEnd = sortedItems.map(\.endMinuteSortKey).min() ?? Int.max
                return (timeSlot: key, items: sortedItems, sortStart: sortStart, sortEnd: sortEnd)
            }
            .sorted { lhs, rhs in
                if lhs.sortStart != rhs.sortStart { return lhs.sortStart < rhs.sortStart }
                if lhs.sortEnd != rhs.sortEnd { return lhs.sortEnd < rhs.sortEnd }
                return lhs.timeSlot < rhs.timeSlot
            }
            .map { ($0.timeSlot, $0.items) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Image(systemName: venue.symbolName)
                                .font(.title2)
                                .foregroundStyle(.white)
                            Text(venue.name)
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                        }
                        if !venue.address.isEmpty {
                            Text(venue.address)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(
                        LinearGradient(
                            colors: [Color.campusGreen, Color.campusTeal],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 18)
                    )

                    ScrollViewReader { dateProxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(dateOptions, id: \.apiDate) { option in
                                    let active = selectedDate == option.apiDate
                                    Button {
                                        selectedDate = option.apiDate
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            dateProxy.scrollTo(option.apiDate, anchor: .center)
                                        }
                                        Task { await fetchSlots() }
                                    } label: {
                                        Text(option.label)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(active ? .white : Color.campusInk)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(active ? Color.campusGreen : Color.campusSurface, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .id(option.apiDate)
                                }
                            }
                        }
                        .onChange(of: selectedDate) { _, newDate in
                            guard !newDate.isEmpty else { return }
                            withAnimation(.easeInOut(duration: 0.2)) {
                                dateProxy.scrollTo(newDate, anchor: .center)
                            }
                        }
                    }

                    Toggle("仅看可订时段", isOn: $onlyAvailable)
                        .font(.subheadline)
                        .padding(12)
                        .campusCard()

                    if let errorText {
                        InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                    }

                    if isLoading {
                        ProgressView("正在查询当日余位…")
                            .frame(maxWidth: .infinity)
                            .padding(24)
                    } else if groupedSlots.isEmpty {
                        EmptyState(
                            icon: "calendar.badge.exclamationmark",
                            title: "暂无可展示时段",
                            detail: onlyAvailable ? "可关闭「仅看可订时段」查看已满或已结束场次，或切换日期。" : "当前日期暂无开放场次数据。"
                        )
                    } else {
                        VStack(spacing: 10) {
                            ForEach(groupedSlots, id: \.timeSlot) { group in
                                VenueSlotGroupCard(timeSlot: group.timeSlot, items: group.items)
                            }
                        }
                    }

                    Button {
                        Task {
                            await venueStore.api.syncCookiesToWebKit()
                            webBookingTarget = VenueIdentifiableURL(
                                title: venue.name,
                                url: venueStore.api.venueWebBookingURL(serviceId: venue.id)
                            )
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Label("前往官方页面选场预订", systemImage: "safari.fill")
                                .font(.headline)
                            Spacer()
                        }
                        .foregroundStyle(.white)
                        .padding(.vertical, 14)
                        .background(Color.campusGreen, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("场馆时段余位")
            .navigationBarTitleDisplayMode(.inline)
            .safeRefreshable {
                await fetchSlots()
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await fetchSlots() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新时段余位")

                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $webBookingTarget, onDismiss: {
                Task { await venueStore.loadOrders(force: true) }
            }) { item in
                SharedSessionWebSheet(url: item.url, title: item.title)
            }
            .task {
                if selectedDate.isEmpty, let first = dateOptions.first?.apiDate {
                    selectedDate = first
                }
                await fetchSlots()
            }
        }
    }

    private func fetchSlots() async {
        let targetDate = selectedDate
        guard !targetDate.isEmpty else { return }
        slotLoadGeneration += 1
        let gen = slotLoadGeneration
        isLoading = true
        errorText = nil
        defer { if gen == slotLoadGeneration { isLoading = false } }
        do {
            let fetched = try await venueStore.loadSlots(for: venue.id, date: targetDate)
            guard gen == slotLoadGeneration, selectedDate == targetDate else { return }
            slots = fetched
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == slotLoadGeneration, selectedDate == targetDate else { return }
            slots = []
            errorText = error.localizedDescription
        }
    }
}

private struct VenueSlotGroupCard: View {
    let timeSlot: String
    let items: [VenueAreaSlot]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(timeSlot)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.campusInk)

            ForEach(items) { slot in
                let ended = slot.hasEnded()
                HStack {
                    Text(slot.areaName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.campusInk)
                    Spacer()
                    if slot.price > 0 {
                        Text(String(format: "¥%.0f", slot.price))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusOrange)
                    }
                    Text(ended ? "已结束" : (slot.isAvailable ? "余 \(slot.surplus)" : "已满"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(ended || !slot.isAvailable ? Color.campusMuted : Color.campusGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (ended || !slot.isAvailable ? Color.campusMuted : Color.campusGreen).opacity(0.12),
                            in: Capsule()
                        )
                }
            }
        }
        .padding(14)
        .campusCard()
    }
}
