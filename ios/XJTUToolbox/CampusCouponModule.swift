import Foundation
import SwiftUI
import WebKit

// MARK: - Campus Coupon / Meal Voucher Models (`egc.xjtu.edu.cn`)

enum CampusCouponFilter: String, CaseIterable, Identifiable {
    case available
    case usable
    case usedUp
    case expired

    var id: String { rawValue }

    var label: String {
        switch self {
        case .available: return "可领取"
        case .usable: return "可使用"
        case .usedUp: return "已用完"
        case .expired: return "已过期"
        }
    }

    var statusParam: String {
        switch self {
        case .available: return "0"
        case .usable: return "1"
        case .usedUp: return ""
        case .expired: return ""
        }
    }

    var countParam: String {
        switch self {
        case .available: return ""
        case .usable: return "1"
        case .usedUp: return "0"
        case .expired: return "1"
        }
    }

    var expiredParam: String {
        switch self {
        case .available: return "3"
        case .usable: return "3"
        case .usedUp: return ""
        case .expired: return "2"
        }
    }

    var emptyTitle: String {
        switch self {
        case .available: return "暂无可领取加餐券"
        case .usable: return "暂无可使用加餐券"
        case .usedUp: return "暂无已用完加餐券"
        case .expired: return "暂无已过期加餐券"
        }
    }

    var tint: Color {
        switch self {
        case .available: return Color.campusOrange
        case .usable: return Color.campusGreen
        case .usedUp: return Color.campusMuted
        case .expired: return Color.campusPink
        }
    }
}

struct CampusCouponRecord: Identifiable, Equatable {
    var id: String { showCardId.isEmpty ? sendId : showCardId }
    let sendId: String
    let showCardId: String
    let voucherName: String
    let typeName: String
    let amountFen: Int64
    let leftAmountFen: Int64
    let leftCount: Int
    let startDate: String
    let endDate: String
    let imageUrl: String

    var amountYuan: Double { Double(amountFen) / 100.0 }
    var leftAmountYuan: Double { Double(leftAmountFen) / 100.0 }
}

struct CampusCouponDetail: Equatable {
    let showCardId: String
    let voucherName: String
    let title: String
    let description: String
    let amountFen: Int64
    let leftAmountFen: Int64
    let startDate: String
    let endDate: String
    let batchId: String

    var amountYuan: Double { Double(amountFen) / 100.0 }
    var leftAmountYuan: Double { Double(leftAmountFen) / 100.0 }
}

struct CampusCouponPage: Equatable {
    let records: [CampusCouponRecord]
    let total: Int
}

// MARK: - Redirect Delegate

private final class CouponRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var capturedURLs: [URL] = []
    private var rewriteToWebVPN = true
    private var onlyRewriteTargetHost = true

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func reset() {
        lock.lock()
        capturedURLs = []
        lock.unlock()
    }

    func setRewriteToWebVPN(_ enabled: Bool, onlyRewriteTargetHost: Bool = true) {
        lock.lock()
        rewriteToWebVPN = enabled
        self.onlyRewriteTargetHost = onlyRewriteTargetHost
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

    private func rewriteConfig() -> (enabled: Bool, onlyTarget: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (rewriteToWebVPN, onlyRewriteTargetHost)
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
            let shouldRewrite = cfg.onlyTarget
                ? (host == "egc.xjtu.edu.cn")
                : (host != WebVPNCodec.institution)
            if shouldRewrite, let wrapped = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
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

// MARK: - Coupon API (`egc.xjtu.edu.cn`)

@MainActor
final class CampusCouponAPI {
    private static let baseURL = "https://egc.xjtu.edu.cn"
    private static let receiveURL = "\(baseURL)/page/cas/receiveCas.html?version=SAFT_VERSION"
    private static let ssoLoginBase = "\(baseURL)/sso/login"
    private static let pageListURL = "\(baseURL)/app/voucher/query.page.list"
    private static let detailURL = "\(baseURL)/app/voucher/query.details"
    private static let activateURL = "\(baseURL)/app/voucher/activate"
    private static let oauthURL: String = {
        let orgRedirect = "https://org.xjtu.edu.cn/openplatform/oauth/authorizesw?redirect_uri=base64aHR0cHM6Ly9lZ2MueGp0dS5lZHUuY24vcGFnZS9jYXMvcmVjZWl2ZUNhcy5odG1sP3ZlcnNpb249U0FGVF9WRVJTSU9O"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = orgRedirect.addingPercentEncoding(withAllowedCharacters: allowed) ?? orgRedirect
        return "https://login.xjtu.edu.cn/cas/oauth2.0/authorize?response_type=code&client_id=1596&redirect_uri=\(encoded)&state=1995"
    }()

    private static let jwtRegex = try? NSRegularExpression(pattern: #"eyJ[A-Za-z0-9_\-.]+"#)
    private static let kvRegex = try? NSRegularExpression(pattern: #"[?&#](code|userType|employeeNo)=([^&#"']*)"#)

    private let cookieJar = CampusCookieJar()
    private let delegate: CouponRedirectDelegate
    private let session: URLSession

    private var authToken: String?
    private var usingWebVPN = true
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = CouponRedirectDelegate(cookieJar: cookieJar)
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
        authToken = nil
        usingWebVPN = true
        cookieJar.clear()
        delegate.reset()
        delegate.setRewriteToWebVPN(true)
    }

    private func resolveURL(_ plain: String) -> String {
        usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
    }

    func ensureToken(force: Bool = false) async throws {
        if !force, let token = authToken, !token.isEmpty {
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
                delegate.setRewriteToWebVPN(usingWebVPN, onlyRewriteTargetHost: true)
                delegate.reset()

                guard let entryURL = URL(string: Self.oauthURL) else {
                    throw CampusAPIError.service("加餐券认证地址无效")
                }
                var req = URLRequest(url: entryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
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

                var candidateTexts = delegate.allCapturedURLs().map { WebVPNCodec.fromVpnURL($0.absoluteString) ?? $0.absoluteString }
                candidateTexts.append(WebVPNCodec.fromVpnURL(finalURL.absoluteString) ?? finalURL.absoluteString)
                candidateTexts.append(body)

                var params = candidateTexts.lazy.compactMap(Self.extractCallbackParams(from:)).first
                var hop = 0
                while params == nil, hop < 3, let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: finalURL) {
                    hop += 1
                    delegate.reset()
                    let rawAction = auto.actionURL
                    let actionURL: URL
                    if usingWebVPN && rawAction.host?.lowercased() == "egc.xjtu.edu.cn",
                       let wrapped = URL(string: WebVPNCodec.toVpnURL(rawAction.absoluteString)) {
                        actionURL = wrapped
                    } else {
                        actionURL = rawAction
                    }
                    var post = URLRequest(url: actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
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
                    var postCandidates = delegate.allCapturedURLs().map { WebVPNCodec.fromVpnURL($0.absoluteString) ?? $0.absoluteString }
                    postCandidates.append(WebVPNCodec.fromVpnURL(finalURL.absoluteString) ?? finalURL.absoluteString)
                    postCandidates.append(body)
                    params = postCandidates.lazy.compactMap(Self.extractCallbackParams(from:)).first
                }

                guard let resolvedParams = params else {
                    throw CampusAPIError.loginRequired
                }

                let token = try await exchangeCodeForToken(params: resolvedParams)
                self.authToken = token
                return
            } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
                usingWebVPN = true
                delegate.setRewriteToWebVPN(true, onlyRewriteTargetHost: true)
            } catch CampusAPIError.loginRequired {
                if !didTryRenewal {
                    didTryRenewal = true
                    _ = await onAttemptSilentCasRenewal?()
                    if usingWebVPN {
                        _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                        if let oauthURL = URL(string: Self.oauthURL) {
                            _ = await CasAuthClient.ensureWebVpnServiceSession(entryURL: oauthURL, allowWebKit: true)
                        }
                    }
                    await syncCookiesFromSystem()
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    private struct CallbackParams {
        let code: String
        let userType: String
        let employeeNo: String
    }

    private func exchangeCodeForToken(params: CallbackParams) async throws -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encCode = params.code.addingPercentEncoding(withAllowedCharacters: allowed) ?? params.code
        let encType = params.userType.addingPercentEncoding(withAllowedCharacters: allowed) ?? params.userType
        let encEmp = params.employeeNo.addingPercentEncoding(withAllowedCharacters: allowed) ?? params.employeeNo
        let plain = "\(Self.ssoLoginBase)?code=\(encCode)&userType=\(encType)&employeeNo=\(encEmp)"
        guard let url = URL(string: resolveURL(plain)) else {
            throw CampusAPIError.service("加餐券换票地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.httpBody = #"{"json":true}"#.data(using: .utf8)
        req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(usingWebVPN ? WebVPNCodec.gatewayOrigin : Self.baseURL, forHTTPHeaderField: "Origin")
        req.setValue(resolveURL(Self.receiveURL), forHTTPHeaderField: "Referer")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        if let finalURL = http?.url, usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
            CasAuthClient.resetWebVpnCache()
            throw CampusAPIError.loginRequired
        }
        if let status = http?.statusCode, status == 401 || status == 403 {
            throw CampusAPIError.loginRequired
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        if let headerAuth = http?.value(forHTTPHeaderField: "Authorization") {
            let norm = Self.normalizeToken(headerAuth)
            if !norm.isEmpty { return norm }
        }
        if let root = try? JSONSerialization.jsonObject(with: data),
           let token = Self.findToken(in: root) {
            return token
        }
        if let jwtRegex = Self.jwtRegex,
           let m = jwtRegex.firstMatch(in: body, range: NSRange(body.startIndex..<body.endIndex, in: body)),
           let r = Range(m.range, in: body) {
            return Self.normalizeToken(String(body[r]))
        }
        throw CampusAPIError.service("未能获取加餐券登录令牌，请稍后重试。")
    }

    func queryCoupons(filter: CampusCouponFilter, page: Int = 1, pageSize: Int = 20) async throws -> CampusCouponPage {
        let payload: [String: Any] = [
            "pageNum": page,
            "pageSize": pageSize,
            "obj": [
                "typeId": 4,
                "status": filter.statusParam,
                "count": filter.countParam,
                "expired": filter.expiredParam
            ],
            "json": true
        ]
        let root = try await postVoucherJSON(plainURL: Self.pageListURL, payload: payload)
        guard let data = root["data"] as? [String: Any] else {
            return CampusCouponPage(records: [], total: 0)
        }
        let total = Self.intScalar(data["total"]) ?? 0
        let rawRows = data["records"] as? [[String: Any]] ?? []
        let records: [CampusCouponRecord] = rawRows.map { row in
            CampusCouponRecord(
                sendId: Self.strScalar(row["sendId"]) ?? "",
                showCardId: Self.strScalar(row["showCardId"]) ?? "",
                voucherName: Self.strScalar(row["voucherName"]).flatMap { $0.isEmpty ? nil : $0 } ?? "加餐券",
                typeName: Self.strScalar(row["typeName"]).flatMap { $0.isEmpty ? nil : $0 } ?? "加餐券",
                amountFen: Self.int64Scalar(row["tranamt"]) ?? 0,
                leftAmountFen: Self.int64Scalar(row["ltranamt"]) ?? 0,
                leftCount: Self.intScalar(row["lknumber"]) ?? 0,
                startDate: Self.strScalar(row["startDate"]) ?? "",
                endDate: Self.strScalar(row["endDate"]) ?? "",
                imageUrl: Self.normalizeImageURL(Self.strScalar(row["pic"]) ?? "")
            )
        }
        return CampusCouponPage(records: records, total: total)
    }

    func fetchDetail(showCardId: String) async throws -> CampusCouponDetail {
        let root = try await postVoucherJSON(plainURL: Self.detailURL, payload: ["cardId": showCardId, "json": true])
        let data = root["data"] as? [String: Any] ?? [:]
        return CampusCouponDetail(
            showCardId: showCardId,
            voucherName: Self.strScalar(data["voucherName"]).flatMap { $0.isEmpty ? nil : $0 } ?? "加餐券",
            title: Self.strScalar(data["destitle"]) ?? "",
            description: Self.strScalar(data["describes"]) ?? "",
            amountFen: Self.int64Scalar(data["tranamt"]) ?? 0,
            leftAmountFen: Self.int64Scalar(data["ltranamt"]) ?? 0,
            startDate: Self.strScalar(data["startDate"]) ?? "",
            endDate: Self.strScalar(data["endDate"]) ?? "",
            batchId: Self.strScalar(data["batchId"]) ?? ""
        )
    }

    func activateCoupon(showCardId: String) async throws {
        _ = try await postVoucherJSON(plainURL: Self.activateURL, payload: ["cardId": showCardId, "json": true])
    }

    private func postVoucherJSON(plainURL: String, payload: [String: Any]) async throws -> [String: Any] {
        try await ensureToken()
        var didReauth = false

        while true {
            do {
                let target = resolveURL(plainURL)
                guard let url = URL(string: target), let token = authToken, !token.isEmpty else {
                    throw CampusAPIError.loginRequired
                }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                req.httpMethod = "POST"
                req.httpBody = try JSONSerialization.data(withJSONObject: payload)
                req.setValue(token, forHTTPHeaderField: "Authorization")
                req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
                req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
                req.setValue(usingWebVPN ? WebVPNCodec.gatewayOrigin : Self.baseURL, forHTTPHeaderField: "Origin")
                req.setValue(resolveURL(Self.receiveURL), forHTTPHeaderField: "Referer")
                req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
                req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: url) {
                    req.setValue(header, forHTTPHeaderField: "Cookie")
                }

                let (data, response) = try await session.data(for: req)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                if status == 401 || status == 403 {
                    throw CampusAPIError.loginRequired
                }
                if let finalURL = http?.url, usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
                    CasAuthClient.resetWebVpnCache()
                    throw CampusAPIError.loginRequired
                }
                guard (200..<300).contains(status) else {
                    throw CampusAPIError.service("加餐券服务暂不可用（HTTP \(status)）")
                }
                let text = String(data: data, encoding: .utf8) ?? ""
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw CampusAPIError.service("服务器返回空数据")
                }
                if text.lowercased().contains("<html") {
                    throw CampusAPIError.loginRequired
                }
                guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CampusAPIError.service("加餐券返回了异常数据，请稍后重试。")
                }
                if let code = Self.intScalar(root["code"]), code != 200 {
                    let msg = Self.strScalar(root["msg"]) ?? Self.strScalar(root["message"]) ?? "加餐券接口返回错误 \(code)"
                    if code == 401 || code == 403 || msg.contains("令牌") || msg.contains("登录") {
                        throw CampusAPIError.loginRequired
                    }
                    throw CampusAPIError.service(msg)
                }
                return root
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

    // MARK: - Helpers

    private static func extractCallbackParams(from text: String) -> CallbackParams? {
        guard !text.isEmpty else { return nil }
        let decoded = text.removingPercentEncoding ?? text
        var dict: [String: String] = [:]
        if let regex = kvRegex {
            let ns = decoded as NSString
            for match in regex.matches(in: decoded, range: NSRange(location: 0, length: ns.length)) {
                guard match.numberOfRanges >= 3 else { continue }
                let k = ns.substring(with: match.range(at: 1))
                let v = ns.substring(with: match.range(at: 2)).removingPercentEncoding ?? ns.substring(with: match.range(at: 2))
                if !v.isEmpty, dict[k] == nil {
                    dict[k] = v
                }
            }
        }
        guard let code = dict["code"], !code.isEmpty else { return nil }
        return CallbackParams(code: code, userType: dict["userType"] ?? "", employeeNo: dict["employeeNo"] ?? "")
    }

    private static func findToken(in element: Any) -> String? {
        if let s = element as? String {
            let norm = normalizeToken(s)
            return norm.hasPrefix("eyJ") ? norm : nil
        }
        if let dict = element as? [String: Any] {
            for key in ["Authorization", "authorization", "token", "accessToken", "access_token", "jwt", "data"] {
                if let val = dict[key], let found = findToken(in: val) {
                    return found
                }
            }
            for (_, val) in dict {
                if let found = findToken(in: val) { return found }
            }
        }
        if let arr = element as? [Any] {
            for val in arr {
                if let found = findToken(in: val) { return found }
            }
        }
        return nil
    }

    private static func normalizeToken(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("bearer ") {
            t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    private static func normalizeImageURL(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        if t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://") { return t }
        return t.hasPrefix("/") ? "\(baseURL)\(t)" : "\(baseURL)/\(t)"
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
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return Int64(trimmed) ?? Double(trimmed).map { Int64($0) }
        }
        return nil
    }
}

// MARK: - Store

@MainActor
final class CampusCouponStore: ObservableObject {
    @Published var selectedFilter: CampusCouponFilter = .available
    @Published private(set) var records: [CampusCouponRecord] = []
    @Published private(set) var totalCount: Int = 0
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var activatingId: String?
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?
    @Published var statusBanner: String?

    let api = CampusCouponAPI()
    private var currentPage = 1
    private let pageSize = 20
    private var loadGeneration = 0
    private var sessionGeneration = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    var canLoadMore: Bool { records.count < totalCount }

    func resetForLogout() {
        loadGeneration += 1
        sessionGeneration += 1
        api.resetForLogout()
        records = []
        totalCount = 0
        currentPage = 1
        isLoading = false
        isLoadingMore = false
        activatingId = nil
        requiresLogin = false
        errorMessage = nil
        statusBanner = nil
    }

    func load(filter: CampusCouponFilter? = nil, force: Bool = true) async {
        let target = filter ?? selectedFilter
        selectedFilter = target
        if !force && !records.isEmpty { return }
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let page = try await api.queryCoupons(filter: target, page: 1, pageSize: pageSize)
            guard gen == loadGeneration else { return }
            currentPage = 1
            totalCount = page.total
            records = page.records
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看校园加餐券。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, canLoadMore else { return }
        let gen = loadGeneration
        let target = selectedFilter
        isLoadingMore = true
        defer { if gen == loadGeneration { isLoadingMore = false } }

        let nextPage = currentPage + 1
        do {
            let page = try await api.queryCoupons(filter: target, page: nextPage, pageSize: pageSize)
            guard gen == loadGeneration else { return }
            currentPage = nextPage
            totalCount = page.total
            let existing = Set(records.map(\.id))
            records.append(contentsOf: page.records.filter { !existing.contains($0.id) })
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func activate(_ record: CampusCouponRecord) async {
        guard activatingId == nil, !record.showCardId.isEmpty else { return }
        let sGen = sessionGeneration
        activatingId = record.showCardId
        errorMessage = nil
        statusBanner = nil
        defer { if sGen == sessionGeneration { activatingId = nil } }

        do {
            try await api.activateCoupon(showCardId: record.showCardId)
            guard sGen == sessionGeneration else { return }
            statusBanner = "已成功领取「\(record.voucherName)」，可前往「可使用」或付款码查看！"
            await load(filter: selectedFilter, force: true)
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard sGen == sessionGeneration else { return }
            requiresLogin = true
            errorMessage = "登录状态已过期，请重新登录。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sGen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func fetchDetail(for record: CampusCouponRecord) async throws -> CampusCouponDetail {
        try await api.fetchDetail(showCardId: record.showCardId)
    }
}

// MARK: - Views

struct CampusCouponView: View {
    @EnvironmentObject private var store: CampusStore
    @ObservedObject var couponStore: CampusCouponStore
    @State private var selectedRecord: CampusCouponRecord?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                Picker("券状态", selection: $couponStore.selectedFilter) {
                    ForEach(CampusCouponFilter.allCases) { f in
                        Text(f.label).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: couponStore.selectedFilter) { _, newFilter in
                    Task { await couponStore.load(filter: newFilter, force: true) }
                }

                if couponStore.requiresLogin {
                    LoginPrompt(title: "连接统一身份认证", detail: "登录后查看可领取、可使用及历史校园加餐券。", target: .jwxt)
                }

                if let banner = couponStore.statusBanner {
                    InlineMessage(text: banner, icon: "checkmark.circle.fill")
                }

                if let err = couponStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if couponStore.isLoading && couponStore.records.isEmpty {
                    ProgressView("正在同步加餐券…")
                        .frame(maxWidth: .infinity)
                        .padding(28)
                } else if couponStore.records.isEmpty {
                    EmptyState(
                        icon: "ticket.fill",
                        title: couponStore.selectedFilter.emptyTitle,
                        detail: "可切换上方分类查看其他状态的餐券，或下拉刷新重试。"
                    )
                } else {
                    ForEach(couponStore.records) { rec in
                        couponTicketCard(rec)
                    }

                    if couponStore.canLoadMore {
                        Button {
                            Task { await couponStore.loadMore() }
                        } label: {
                            HStack(spacing: 8) {
                                if couponStore.isLoadingMore { ProgressView().controlSize(.small) }
                                Text(couponStore.isLoadingMore ? "正在加载…" : "加载更多加餐券")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color.campusOrange)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.campusOrange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(couponStore.isLoadingMore)
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await couponStore.load(force: true)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("加餐券中心")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await couponStore.load(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(couponStore.isLoading)
                .accessibilityLabel("刷新加餐券")
            }
        }
        .task {
            if couponStore.records.isEmpty {
                await couponStore.load(force: true)
            }
        }
        .onChange(of: store.isAuthenticated) { _, authed in
            if authed {
                Task { await couponStore.load(force: true) }
            }
        }
        .sheet(item: $selectedRecord) { rec in
            CampusCouponDetailSheet(record: rec, couponStore: couponStore)
        }
    }

    private var heroCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("校园加餐券 / 餐补券")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Text("一键领取活动餐券，并在校园卡付款码中自动抵扣")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.88))
            }
            Spacer()
            Image(systemName: "ticket.fill")
                .font(.system(size: 38))
                .foregroundStyle(.white.opacity(0.28))
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [Color.campusOrange, Color.campusWarm],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private func couponTicketCard(_ rec: CampusCouponRecord) -> some View {
        let tint = couponStore.selectedFilter.tint
        let isAvailable = couponStore.selectedFilter == .available
        let isActivating = couponStore.activatingId == rec.showCardId

        return Button {
            selectedRecord = rec
        } label: {
            HStack(spacing: 0) {
                VStack(spacing: 4) {
                    Text(String(format: "¥%.0f", rec.amountYuan))
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(.white)
                    Text(couponStore.selectedFilter == .usable ? String(format: "余 ¥%.2f", rec.leftAmountYuan) : rec.typeName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                }
                .frame(width: 92)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 16)
                .background(tint)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(rec.voucherName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(1)
                        Spacer()
                        if isAvailable {
                            Button {
                                Task { await couponStore.activate(rec) }
                            } label: {
                                Group {
                                    if isActivating {
                                        ProgressView().controlSize(.mini).tint(.white)
                                    } else {
                                        Text("立即领取")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(Color.campusOrange, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isActivating)
                        } else if rec.leftCount > 0 && couponStore.selectedFilter == .usable {
                            Text("剩 \(rec.leftCount) 次")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.campusGreen)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.campusGreen.opacity(0.12), in: Capsule())
                        }
                    }

                    Text("有效期：\(rec.startDate) 至 \(rec.endDate)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)

                    Text("轻点查看使用规则与详情 ›")
                        .font(.caption2)
                        .foregroundStyle(tint)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.campusSurface)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.campusHairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct CampusCouponDetailSheet: View {
    let record: CampusCouponRecord
    @ObservedObject var couponStore: CampusCouponStore
    @Environment(\.dismiss) private var dismiss

    @State private var detail: CampusCouponDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 8) {
                        Text(record.voucherName)
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                        Text(String(format: "面额 ¥%.2f", record.amountYuan))
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("有效期 \(record.startDate) ~ \(record.endDate)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(22)
                    .background(
                        LinearGradient(colors: [Color.campusOrange, Color.campusWarm], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 20)
                    )

                    if isLoading {
                        ProgressView("正在加载餐券详情…")
                            .frame(maxWidth: .infinity)
                            .padding(20)
                    } else if let errorMessage {
                        InlineMessage(text: errorMessage, icon: "exclamationmark.triangle.fill")
                    } else if let detail {
                        VStack(alignment: .leading, spacing: 10) {
                            if !detail.title.isEmpty {
                                Text(detail.title)
                                    .font(.headline)
                                    .foregroundStyle(Color.campusInk)
                            }
                            if !detail.description.isEmpty {
                                Text(detail.description)
                                    .font(.subheadline)
                                    .foregroundStyle(Color.campusMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Divider()
                            row("当前剩余", String(format: "¥%.2f", detail.leftAmountYuan))
                            row("券编号", detail.showCardId)
                            if !detail.batchId.isEmpty {
                                row("批次号", detail.batchId)
                            }
                        }
                        .padding(16)
                        .campusCard()
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("加餐券详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                isLoading = true
                do {
                    detail = try await couponStore.fetchDetail(for: record)
                } catch where CampusAPI.isCancellationError(error) {
                    return
                } catch {
                    errorMessage = error.localizedDescription
                }
                isLoading = false
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(Color.campusMuted)
            Spacer()
            Text(value).font(.caption.monospacedDigit()).foregroundStyle(Color.campusInk)
        }
    }
}
