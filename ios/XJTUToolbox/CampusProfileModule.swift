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

// MARK: - Student Profile Model (`hello.xjtu.edu.cn`)
// Privacy note: deliberately excludes `idNumber` and `examNumber`.

struct CampusStudentProfile: Codable, Equatable {
    var name: String = ""
    var sno: String = ""
    /// 1 = 男, 2 = 女, other = 未知
    var sex: Int = 0
    var birthdate: String = ""
    var grade: Int = 0
    var campusName: String = ""
    var academyName: String = ""
    var departmentName: String = ""
    var professionName: String = ""
    var className: String = ""
    var schoolingLen: Int = 0
    var enterSchoolDate: String = ""
    var cardId: String = ""
    var pictureUrl: String = ""
    var classTeacherName: String = ""
    var classTeacherPhone: String = ""
    var counselorName: String = ""
    var counselorPhone: String = ""
    var counselorOffice: String = ""
    var fetchedAt: Date = Date()

    var hasContent: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !departmentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !className.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasMentor: Bool {
        !counselorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !classTeacherName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var sexText: String {
        switch sex {
        case 1: return "男"
        case 2: return "女"
        default: return ""
        }
    }

    var affiliationSummary: String {
        [academyName.nilIfBlank, departmentName.nilIfBlank, className.nilIfBlank]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

// MARK: - Redirect Delegate (`hello.xjtu.edu.cn`)

private final class HelloRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var capturedLandingURL: URL?
    private var capturedToken: String?
    private var rewriteHelloToWebVPN = true

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func resetLanding() {
        lock.lock()
        capturedLandingURL = nil
        capturedToken = nil
        lock.unlock()
    }

    func setRewriteToWebVPN(_ enabled: Bool) {
        lock.lock()
        rewriteHelloToWebVPN = enabled
        lock.unlock()
    }

    func lastLandingURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return capturedLandingURL
    }

    func lastCapturedToken() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return capturedToken
    }

    private func isRewriteEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return rewriteHelloToWebVPN
    }

    private func recordLanding(_ url: URL?) {
        guard let url else { return }
        let extractedToken: String? = {
            guard WebVPNCodec.isAtTargetSite(url.absoluteString, targetHost: "hello.xjtu.edu.cn") else {
                return nil
            }
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "token" })?
                .value?
                .nilIfBlank
        }()
        lock.lock()
        capturedLandingURL = url
        if let extractedToken {
            capturedToken = extractedToken
        }
        lock.unlock()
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
        if isRewriteEnabled(),
           let url = next.url,
           url.host?.lowercased() == "hello.xjtu.edu.cn",
           let rewritten = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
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
        recordLanding(next.url)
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
            recordLanding(http.url)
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

// MARK: - Profile API (`hello.xjtu.edu.cn`)

@MainActor
final class CampusProfileAPI {
    static let baseHost = "hello.xjtu.edu.cn"
    static let baseURL = "http://hello.xjtu.edu.cn"
    static let loginURL = "https://org.xjtu.edu.cn/openplatform/oauth/authorize?appId=966&redirectUri=http://hello.xjtu.edu.cn/yingxin/login/xjtu/oauth/pc&responseType=code&scope=user_info&state=pc"
    private static let defaultSystemType = "yingxin_student_pc"
    private static let maxAvatarBytes = 8_000_000

    private let cookieJar = CampusCookieJar()
    private let delegate: HelloRedirectDelegate
    private let session: URLSession

    private var accessToken: String?
    private var systemType: String = defaultSystemType
    var usingWebVPN = true
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    var webPortalURL: URL {
        URL(string: WebVPNCodec.toVpnURL("\(Self.baseURL)/yingxin-pc/")) ?? URL(string: Self.loginURL)!
    }

    init() {
        let del = HelloRedirectDelegate(cookieJar: cookieJar)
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

    func resetForLogout() {
        accessToken = nil
        systemType = Self.defaultSystemType
        usingWebVPN = true
        cookieJar.clear()
        delegate.resetLanding()
        delegate.setRewriteToWebVPN(true)
    }

    private func resolveURL(_ plain: String) -> String {
        WebVPNCodec.toVpnURL(plain)
    }

    // MARK: - OAuth Token Exchange

    func ensureAccessToken(forceRefresh: Bool = false) async throws {
        if !forceRefresh, let token = accessToken, !token.isEmpty {
            return
        }

        usingWebVPN = true
        delegate.setRewriteToWebVPN(true)
        _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
        await syncCookiesFromSystem()

        var didResetGateway = false
        var didTryRenewal = false
        var didTryVpnEntry = false

        while true {
            delegate.resetLanding()
            let requestURL: String
            let referer: String
            if didTryVpnEntry {
                requestURL = WebVPNCodec.toVpnURL(Self.loginURL)
                referer = WebVPNCodec.gatewayOrigin
            } else {
                requestURL = Self.loginURL
                referer = "https://org.xjtu.edu.cn/"
            }

            var (data, response) = try await rawGET(
                urlString: requestURL,
                headers: ["Referer": referer]
            )
            var landedURL = response?.url ?? delegate.lastLandingURL()
            if let currentURL = landedURL,
               let html = String(data: data, encoding: .utf8),
               let auto = CasLoginPages.extractAutoSubmitForm(html, baseURL: currentURL) {
                let target = auto.actionURL.host?.lowercased() == Self.baseHost
                    ? (URL(string: WebVPNCodec.toVpnURL(auto.actionURL.absoluteString)) ?? auto.actionURL)
                    : auto.actionURL
                let postRes = try await rawPOSTForm(
                    url: target,
                    fields: auto.fields,
                    referer: currentURL.absoluteString
                )
                data = postRes.0
                response = postRes.1
                landedURL = response?.url ?? delegate.lastLandingURL()
            }

            guard let finalURL = landedURL else {
                throw CampusAPIError.loginRequired
            }

            if WebVPNCodec.isLoginLanding(finalURL) {
                if !didResetGateway {
                    didResetGateway = true
                    CasAuthClient.resetWebVpnCache()
                    _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                    await syncCookiesFromSystem()
                    continue
                }
            }

            let token = delegate.lastCapturedToken()
                ?? URLComponents(url: finalURL, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name == "token" })?
                    .value?
                    .nilIfBlank
                ?? delegate.lastLandingURL()
                    .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value?.nilIfBlank }

            if WebVPNCodec.isAtTargetSite(finalURL.absoluteString, targetHost: Self.baseHost),
               let token, !token.isEmpty {
                self.accessToken = token
                self.systemType = Self.parseSystemType(fromJWT: token)
                await persistCampusCookies()
                return
            }

            if !didTryRenewal {
                didTryRenewal = true
                _ = await onAttemptSilentCasRenewal?()
                _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                await syncCookiesFromSystem()
                continue
            }

            if !didTryVpnEntry {
                didTryVpnEntry = true
                if let oauthURL = URL(string: Self.loginURL) {
                    _ = await CasAuthClient.ensureWebVpnServiceSession(entryURL: oauthURL, allowWebKit: true)
                }
                await syncCookiesFromSystem()
                continue
            }

            throw CampusAPIError.loginRequired
        }
    }

    // MARK: - Public Endpoints

    func fetchProfile() async throws -> CampusStudentProfile {
        try await ensureAccessToken()

        var didReauth = false
        while true {
            do {
                let token = accessToken ?? ""
                let urlString = resolveURL("\(Self.baseURL)/yingxin/user/afterLogin?synAccessSource=pc")
                let headers: [String: String] = [
                    "access-token": token,
                    "access_token": token,
                    "systemtype": systemType,
                    "synAccessSource": "pc",
                    "Referer": resolveURL("\(Self.baseURL)/yingxin-pc/"),
                    "Accept": "application/json, text/plain, */*"
                ]
                let (data, response) = try await rawGET(urlString: urlString, headers: headers)
                if let finalURL = response?.url, WebVPNCodec.isLoginLanding(finalURL) {
                    CasAuthClient.resetWebVpnCache()
                    throw CampusAPIError.loginRequired
                }
                let status = response?.statusCode ?? 200
                if status == 401 || status == 403 {
                    throw CampusAPIError.loginRequired
                }
                if status < 200 || status >= 300 {
                    throw CampusAPIError.service("学籍信息服务返回异常（HTTP \(status)）")
                }

                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CampusAPIError.loginRequired
                }
                let state = Self.intValue(json["state"])
                if state != 200 {
                    let msg = Self.stringValue(json["message"])
                    let isAuthErr = state == 401 || state == 403
                        || msg.contains("登录")
                        || msg.contains("过期")
                        || msg.contains("失效")
                        || msg.lowercased().contains("token")
                    if isAuthErr || !didReauth {
                        throw CampusAPIError.loginRequired
                    }
                    throw CampusAPIError.service(msg.isEmpty ? "学籍档案接口返回状态 \(state)" : "学籍档案接口返回：\(msg)")
                }
                guard let dataObj = json["data"] as? [String: Any],
                      let stu = dataObj["studentBean"] as? [String: Any] else {
                    throw CampusAPIError.service("未获取到学生档案数据。")
                }
                let teacher = stu["teacherBean"] as? [String: Any]
                let rawSno = Self.stringValue(stu["sno"])
                let fallbackAccount = Self.stringValue(stu["account"])

                await persistCampusCookies()
                return CampusStudentProfile(
                    name: Self.stringValue(stu["name"]),
                    sno: rawSno.isEmpty ? fallbackAccount : rawSno,
                    sex: Self.intValue(stu["sex"]),
                    birthdate: Self.stringValue(stu["birthdate"]),
                    grade: Self.intValue(stu["grade"]),
                    campusName: Self.stringValue(stu["campusName"]),
                    academyName: Self.stringValue(stu["academyName"]),
                    departmentName: Self.stringValue(stu["departmentName"]),
                    professionName: Self.stripLeadingCode(Self.stringValue(stu["professionName"])),
                    className: Self.stringValue(stu["className"]),
                    schoolingLen: Self.intValue(stu["schoolingLen"]),
                    enterSchoolDate: Self.stringValue(stu["enterSchoolDate"]),
                    cardId: Self.stringValue(stu["cardId"]),
                    pictureUrl: Self.stringValue(dataObj["studentPictureUrl"]),
                    classTeacherName: Self.stringValue(teacher?["classTeaName"]),
                    classTeacherPhone: Self.stringValue(teacher?["classTeaPhone"]),
                    counselorName: Self.stringValue(teacher?["counselorName"]),
                    counselorPhone: Self.stringValue(teacher?["counselorPhone"]),
                    counselorOffice: Self.stringValue(teacher?["counselorOffLoca"]),
                    fetchedAt: Date()
                )
            } catch CampusAPIError.loginRequired {
                accessToken = nil
                if !didReauth {
                    didReauth = true
                    try await ensureAccessToken(forceRefresh: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    func fetchAvatarData(urlString: String) async -> Data? {
        guard let trimmed = urlString.nilIfBlank else { return nil }
        let fullPlain: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            fullPlain = trimmed
        } else if trimmed.hasPrefix("/") {
            fullPlain = "\(Self.baseURL)\(trimmed)"
        } else {
            fullPlain = "\(Self.baseURL)/\(trimmed)"
        }

        let target: String
        if usingWebVPN, fullPlain.lowercased().contains(Self.baseHost) {
            target = WebVPNCodec.toVpnURL(fullPlain)
        } else {
            target = fullPlain
        }

        var headers: [String: String] = ["Referer": resolveURL("\(Self.baseURL)/yingxin-pc/")]
        if let token = accessToken, !token.isEmpty {
            headers["access-token"] = token
            headers["access_token"] = token
        }

        guard let (data, response) = try? await rawGET(urlString: target, headers: headers),
              let http = response,
              (200...299).contains(http.statusCode),
              data.count > 200,
              data.count <= Self.maxAvatarBytes,
              UIImage(data: data) != nil else {
            return nil
        }
        return data
    }

    // MARK: - HTTP & Helpers

    private func rawGET(urlString: String, headers: [String: String]) async throws -> (Data, HTTPURLResponse?) {
        guard let url = URL(string: urlString) else {
            throw CampusAPIError.service("个人信息请求地址无效")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "GET"
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        return (data, response as? HTTPURLResponse)
    }

    private func rawPOSTForm(
        url: URL,
        fields: [String: String],
        referer: String
    ) async throws -> (Data, HTTPURLResponse?) {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        let encoded = fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "POST"
        req.httpBody = encoded.data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        return (data, response as? HTTPURLResponse)
    }

    private static func parseSystemType(fromJWT jwt: String) -> String {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return defaultSystemType }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let payloadData = Data(base64Encoded: base64),
              let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let value = stringValue(obj["systemType"]).nilIfBlank else {
            return defaultSystemType
        }
        return value
    }

    private static func stripLeadingCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"^\d+"#, options: .regularExpression),
              range.upperBound < trimmed.endIndex else {
            return trimmed
        }
        let stripped = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }

    private static func stringValue(_ any: Any?) -> String {
        guard let any, !(any is NSNull) else { return "" }
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }

    private static func intValue(_ any: Any?) -> Int {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }

    private static func shouldFallbackWebVPN(_ err: URLError) -> Bool {
        switch err.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed:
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

    private func persistCampusCookies() async {
        let all = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !all.isEmpty else { return }
        let promoted = SessionCookieVault.promoteSessionCookies(all)
        SessionCookieVault.save(promoted)
        let wkStore = WKWebsiteDataStore.default().httpCookieStore
        for cookie in promoted where cookie.domain.lowercased().contains("hello.xjtu.edu.cn")
            || cookie.domain.lowercased().contains("webvpn.xjtu.edu.cn") {
            await withCheckedContinuation { continuation in
                wkStore.setCookie(cookie) { continuation.resume() }
            }
        }
    }
}

// MARK: - Store

@MainActor
final class CampusProfileStore: ObservableObject {
    @Published private(set) var profile: CampusStudentProfile?
    @Published private(set) var avatarImageData: Data?
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var requiresLogin = false

    let api = CampusProfileAPI()
    private let defaultsKey = "xjtu.profile.snapshot.v1"
    private let cacheTTLSeconds: TimeInterval = 6 * 3600
    private var loadGeneration = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    private var avatarCacheURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("xjtu_profile_avatar.dat")
    }

    init() {
        loadPersistedSnapshot()
    }

    func load(force: Bool = false, silent: Bool = false) async {
        if !force, let current = profile, Date().timeIntervalSince(current.fetchedAt) < cacheTTLSeconds {
            return
        }
        if !force && isLoading { return }
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        if !silent {
            errorMessage = nil
        }
        requiresLogin = false
        defer {
            if gen == loadGeneration {
                isLoading = false
            }
        }

        do {
            let fresh = try await api.fetchProfile()
            guard gen == loadGeneration else { return }
            profile = fresh
            saveProfileSnapshot(fresh)

            if let data = await api.fetchAvatarData(urlString: fresh.pictureUrl) {
                guard gen == loadGeneration else { return }
                avatarImageData = data
                try? data.write(to: avatarCacheURL, options: .atomic)
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            if !silent {
                requiresLogin = true
                errorMessage = "请先登录统一身份认证后查看学籍档案。"
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            if !silent {
                errorMessage = error.localizedDescription
            }
        }
    }

    func resetForLogout() {
        loadGeneration += 1
        api.resetForLogout()
        profile = nil
        avatarImageData = nil
        isLoading = false
        errorMessage = nil
        requiresLogin = false
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        try? FileManager.default.removeItem(at: avatarCacheURL)
    }

    private func loadPersistedSnapshot() {
        if let raw = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(CampusStudentProfile.self, from: raw) {
            profile = decoded
        }
        if let imgData = try? Data(contentsOf: avatarCacheURL), imgData.count > 200 {
            avatarImageData = imgData
        }
    }

    private func saveProfileSnapshot(_ snapshot: CampusStudentProfile) {
        if let encoded = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(encoded, forKey: defaultsKey)
        }
    }
}

// MARK: - Views

private struct ProfileAvatarView: View {
    let imageData: Data?
    let fallbackName: String
    let size: CGFloat

    var body: some View {
        if let imageData, let uiImage = UIImage(data: imageData) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.campusBlue.opacity(0.22), lineWidth: 2))
        } else if let initial = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines).first {
            Text(String(initial))
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(
                    LinearGradient(
                        colors: [Color.campusBlue, Color.campusTeal],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: Circle()
                )
        } else {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: size))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color.campusBlue)
        }
    }
}

struct StudentProfileHeaderCard: View {
    @ObservedObject var profileStore: CampusProfileStore
    @Binding var showLogoutConfirm: Bool
    @EnvironmentObject private var store: CampusStore

    private var profile: CampusStudentProfile? {
        guard let p = profileStore.profile, p.hasContent else { return nil }
        return p
    }

    var body: some View {
        VStack(spacing: 12) {
            ProfileAvatarView(
                imageData: store.isAuthenticated ? profileStore.avatarImageData : nil,
                fallbackName: store.isAuthenticated ? (profile?.name ?? "") : "",
                size: 72
            )

            Text(displayTitle)
                .font(.title2.bold())
                .foregroundStyle(Color.campusInk)

            Text(displaySubtitle)
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)

            if store.isAuthenticated, let profile {
                HStack(spacing: 8) {
                    if let campus = profile.campusName.nilIfBlank {
                        badge(campus, color: Color.campusTeal)
                    }
                    if profile.grade > 0 {
                        badge("\(profile.grade) 级", color: Color.campusBlue)
                    }
                    if store.hasAutoReloginEnabled {
                        badge("长期登录", color: Color.campusGreen)
                    }
                }
            }

            HStack(spacing: 10) {
                Button { store.loginRequest = .jwxt } label: {
                    Label(store.isAuthenticated ? "切换或重登" : "登录校园账号", systemImage: "person.badge.key.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color.campusBlue, in: Capsule())
                }
                if store.isAuthenticated || store.savedAccountName != nil {
                    Button { showLogoutConfirm = true } label: {
                        Text("退出登录")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusPink)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(Color.campusPink.opacity(0.10), in: Capsule())
                    }
                }
            }

            HStack(spacing: 10) {
                Button { store.loginRequest = .campusCard } label: {
                    Label(store.isCardPortalConnected ? "继续查看校园卡" : "打开校园卡", systemImage: "creditcard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.campusBlue.opacity(0.08), in: Capsule())
                }

                if store.isAuthenticated {
                    NavigationLink(destination: CampusStudentArchiveDetailView(profileStore: profileStore)) {
                        Label("学籍档案", systemImage: "person.text.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusTeal)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.campusTeal.opacity(0.10), in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .campusCard()
    }

    private var displayTitle: String {
        if store.isAuthenticated, let name = profile?.name.nilIfBlank {
            return name
        }
        return store.isAuthenticated ? "校园账号已登录" : "尚未登录校园账号"
    }

    private var displaySubtitle: String {
        if store.isAuthenticated, let aff = profile?.affiliationSummary.nilIfBlank {
            return aff
        }
        if let acct = store.savedAccountName, !acct.isEmpty {
            return store.hasAutoReloginEnabled ? "\(acct) · 长期登录已开启" : acct
        }
        return store.isAuthenticated ? "西安交通大学统一身份认证" : "登录后同步你的校园数据"
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
    }
}

struct CampusStudentArchiveDetailView: View {
    @ObservedObject var profileStore: CampusProfileStore
    @State private var copiedToast: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var showPortalWeb = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let toast = copiedToast {
                    InlineMessage(text: toast, icon: "checkmark.circle.fill")
                }

                if profileStore.requiresLogin {
                    LoginPrompt(
                        title: "连接统一身份认证",
                        detail: "登录后即可查看书院、学院、班级与辅导员联系方式。",
                        target: .jwxt
                    )
                }

                if let err = profileStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if profileStore.isLoading && profileStore.profile == nil {
                    ProgressView("正在读取学籍档案…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if let profile = profileStore.profile, profile.hasContent {
                    heroCard(profile)
                    archiveDetailsCard(profile)
                    if profile.hasMentor {
                        mentorCard(profile)
                    }
                } else {
                    EmptyState(
                        icon: "person.text.rectangle",
                        title: "暂无学籍档案数据",
                        detail: "请下拉刷新或确认已登录统一身份认证。"
                    )
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("学籍档案")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showPortalWeb = true
                } label: {
                    Image(systemName: "safari")
                }
                .accessibilityLabel("在网页版打开学籍档案")

                Button {
                    Task { await profileStore.load(force: true, silent: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新学籍档案")
            }
        }
        .sheet(isPresented: $showPortalWeb) {
            SharedSessionWebSheet(url: profileStore.api.webPortalURL, title: "学籍档案（迎新系统）")
        }
        .safeRefreshable {
            await profileStore.load(force: true, silent: false)
        }
        .task {
            await profileStore.load(force: false, silent: false)
        }
        .onDisappear {
            toastDismissTask?.cancel()
            toastDismissTask = nil
        }
    }

    private func heroCard(_ profile: CampusStudentProfile) -> some View {
        HStack(spacing: 14) {
            ProfileAvatarView(
                imageData: profileStore.avatarImageData,
                fallbackName: profile.name,
                size: 64
            )
            VStack(alignment: .leading, spacing: 5) {
                Text(profile.name.nilIfBlank ?? "交大学生")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                if let sno = profile.sno.nilIfBlank {
                    Button {
                        copyText(sno, label: "学号")
                    } label: {
                        Label(sno, systemImage: "doc.on.doc")
                            .font(.caption.monospaced())
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制学号")
                }
                HStack(spacing: 6) {
                    if let campus = profile.campusName.nilIfBlank {
                        heroTag(campus)
                    }
                    if profile.grade > 0 {
                        heroTag("\(profile.grade) 级")
                    }
                    if let sex = profile.sexText.nilIfBlank {
                        heroTag(sex)
                    }
                }
            }
            Spacer()
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusBlue, Color.campusTeal],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private func heroTag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.22), in: Capsule())
    }

    private func archiveDetailsCard(_ profile: CampusStudentProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("基本信息")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.campusInk)

            copyableRow(label: "学号", value: profile.sno)
            if let academy = profile.academyName.nilIfBlank {
                Divider()
                infoRow(label: "书院", value: academy)
            }
            if let dept = profile.departmentName.nilIfBlank {
                Divider()
                infoRow(label: "学院", value: dept)
            }
            if let prof = profile.professionName.nilIfBlank {
                Divider()
                infoRow(label: "专业", value: prof)
            }
            if let cls = profile.className.nilIfBlank {
                Divider()
                infoRow(label: "班级", value: cls)
            }
            if profile.schoolingLen > 0 {
                Divider()
                infoRow(label: "学制", value: "\(profile.schoolingLen) 年")
            }
            if let enter = profile.enterSchoolDate.nilIfBlank {
                Divider()
                infoRow(label: "入学日期", value: enter)
            }
            if let card = profile.cardId.nilIfBlank {
                Divider()
                copyableRow(label: "校园卡号", value: card)
            }
        }
        .padding(16)
        .campusCard()
    }

    private func mentorCard(_ profile: CampusStudentProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("辅导员与班主任")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.campusInk)

            if let name = profile.counselorName.nilIfBlank {
                mentorRow(
                    role: "辅导员",
                    name: name,
                    office: profile.counselorOffice,
                    phone: profile.counselorPhone
                )
            }

            if profile.counselorName.nilIfBlank != nil && profile.classTeacherName.nilIfBlank != nil {
                Divider()
            }

            if let name = profile.classTeacherName.nilIfBlank {
                mentorRow(
                    role: "班主任",
                    name: name,
                    office: "",
                    phone: profile.classTeacherPhone
                )
            }
        }
        .padding(16)
        .campusCard()
    }

    private func mentorRow(role: String, name: String, office: String, phone: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(role)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.campusTeal)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.campusTeal.opacity(0.12), in: Capsule())
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
            }
            if let loc = office.nilIfBlank {
                Label(loc, systemImage: "mappin.and.ellipse")
                    .font(.caption)
                    .foregroundStyle(Color.campusMuted)
            }
            if let tel = phone.nilIfBlank {
                HStack(spacing: 10) {
                    Label(tel, systemImage: "phone.fill")
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.campusInk)
                    Spacer()
                    Button {
                        copyText(tel, label: "\(role)电话")
                    } label: {
                        Text("复制")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.campusBlue.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if let dialURL = dialableURL(from: tel) {
                        Link(destination: dialURL) {
                            Text("拨号")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.campusGreen, in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(Color.campusInk)
            Spacer()
        }
    }

    private func copyableRow(label: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
                .frame(width: 68, alignment: .leading)
            Text(value.nilIfBlank ?? "—")
                .font(.subheadline.monospaced())
                .foregroundStyle(Color.campusInk)
            Spacer()
            if let v = value.nilIfBlank {
                Button {
                    copyText(v, label: label)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(Color.campusBlue)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制\(label)")
            }
        }
    }

    private func copyText(_ value: String, label: String) {
        UIPasteboard.general.string = value
        copiedToast = "已复制\(label)"
        toastDismissTask?.cancel()
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled {
                copiedToast = nil
            }
        }
    }

    private func dialableURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let extRegex = try? NSRegularExpression(pattern: "(?:转|分机|ext\\.?)", options: [.caseInsensitive])
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let mainPart: String
        let extPart: String
        if let match = extRegex?.firstMatch(in: trimmed, range: fullRange),
           let range = Range(match.range, in: trimmed) {
            mainPart = String(trimmed[..<range.lowerBound])
            extPart = String(trimmed[range.upperBound...])
        } else {
            mainPart = trimmed
            extPart = ""
        }
        let cleanedMain = mainPart.filter { $0.isNumber || $0 == "+" || $0 == "-" }
        let mainDigits = cleanedMain.filter(\.isNumber)
        guard mainDigits.count >= 4 else { return nil }
        let extDigits = extPart.filter(\.isNumber)
        let dialString = extDigits.isEmpty ? cleanedMain : "\(cleanedMain),\(extDigits)"
        return URL(string: "tel://\(dialString)")
    }
}
