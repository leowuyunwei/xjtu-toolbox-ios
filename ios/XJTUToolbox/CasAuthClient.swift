import CryptoKit
import Foundation
import Security
import UIKit
import WebKit

enum CampusHTTPConstants {
    /// Fixed User-Agent shared across every native `URLSession` and `WKWebView` in the app.
    /// XJTU CAS binds `TGC` to the exact User-Agent that authenticated it, so keeping one
    /// unified User-Agent across native requests, login, JWXT, LMS, and Library prevents
    /// cross-component session invalidation.
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"
}

// MARK: - Thread-Safe Pure-Swift Cookie Jar (Replaces Broken `HTTPCookieStorage()` on iOS)

/// Foundation's parameterless `HTTPCookieStorage()` returns an unbacked stub on iOS that silently
/// drops `setCookie(_:)` calls. `CampusCookieJar` provides a deterministic, thread-safe RFC 6265
/// cookie store used by `CasAuthClient`, `CampusAPI`, and `CampusRedirectDelegate`.
final class CampusCookieJar: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: HTTPCookie] = [:]
    private var removedKeys: Set<String> = []

    static func normalizedPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" { return "/" }
        var p = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    static func jarKey(for cookie: HTTPCookie) -> String {
        let cleanDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let normPath = normalizedPath(cookie.path)
        return "\(cleanDomain)|\(normPath)|\(cookie.name)"
    }

    func setCookie(_ cookie: HTTPCookie, now: Date = .now) {
        let key = Self.jarKey(for: cookie)
        lock.lock()
        defer { lock.unlock() }
        if cookie.value.isEmpty {
            storage.removeValue(forKey: key)
            removedKeys.insert(key)
            return
        }
        if let exp = cookie.expiresDate, exp <= now {
            storage.removeValue(forKey: key)
            removedKeys.insert(key)
            return
        }
        removedKeys.remove(key)
        storage[key] = cookie
    }

    func setCookies(_ cookies: [HTTPCookie], now: Date = .now) {
        for cookie in cookies {
            setCookie(cookie, now: now)
        }
    }

    func store(from response: HTTPURLResponse, for url: URL, now: Date = .now) {
        var stringHeaders: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                stringHeaders[ks] = vs
            }
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
        guard !parsed.isEmpty else { return }

        for cookie in parsed {
            if cookie.value.isEmpty || (cookie.expiresDate != nil && cookie.expiresDate! <= now) {
                let key = Self.jarKey(for: cookie)
                lock.lock()
                storage.removeValue(forKey: key)
                removedKeys.insert(key)
                lock.unlock()
                continue
            }
            if SessionCookieVault.isCampusDomain(cookie.domain),
               let promoted = SessionCookieVault.promoteSessionCookies([cookie], now: now).first {
                setCookie(promoted, now: now)
            } else {
                setCookie(cookie, now: now)
            }
        }
    }

    func cookies(for url: URL, now: Date = .now) -> [HTTPCookie] {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return [] }
        let isHttps = url.scheme?.lowercased() == "https"
        let reqPath = url.path.isEmpty ? "/" : url.path

        lock.lock()
        let snapshot = Array(storage.values)
        lock.unlock()

        let matched = snapshot.filter { cookie in
            if let exp = cookie.expiresDate, exp <= now { return false }
            if cookie.isSecure && !isHttps { return false }
            guard Self.domainMatches(requestHost: host, cookieDomain: cookie.domain) else { return false }
            guard Self.pathMatches(requestPath: reqPath, cookiePath: cookie.path) else { return false }
            return true
        }
        // RFC 6265 Section 5.4: more specific (longer) paths first
        return matched.sorted { lhs, rhs in
            if lhs.path.count != rhs.path.count { return lhs.path.count > rhs.path.count }
            return lhs.name < rhs.name
        }
    }

    func cookieHeaderValue(for url: URL, now: Date = .now) -> String? {
        let matched = cookies(for: url, now: now)
        guard !matched.isEmpty else { return nil }
        return matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func allCookies(now: Date = .now) -> [HTTPCookie] {
        lock.lock()
        let snapshot = Array(storage.values)
        lock.unlock()
        return snapshot.filter { cookie in
            if cookie.value.isEmpty { return false }
            if let exp = cookie.expiresDate, exp <= now { return false }
            return true
        }
    }

    func clear() {
        lock.lock()
        storage.removeAll()
        removedKeys.removeAll()
        lock.unlock()
    }

    func drainRemovedKeys() -> Set<String> {
        lock.lock()
        let snapshot = removedKeys
        removedKeys.removeAll()
        lock.unlock()
        return snapshot
    }

    private static func domainMatches(requestHost: String, cookieDomain: String) -> Bool {
        let lower = cookieDomain.lowercased()
        if lower.hasPrefix(".") {
            let base = String(lower.dropFirst())
            return requestHost == base || requestHost.hasSuffix(".\(base)")
        }
        return requestHost == lower
    }

    private static func pathMatches(requestPath: String, cookiePath: String) -> Bool {
        let cPath = normalizedPath(cookiePath)
        if cPath == "/" { return true }
        let rPath = normalizedPath(requestPath)
        return rPath == cPath || rPath.hasPrefix("\(cPath)/")
    }
}

// MARK: - On-Device Keychain Credential Vault (Auto-Relogin & Device Fingerprint)

struct SavedCampusAccount: Codable, Equatable {
    var username: String
    var password: String
    var accountType: String // "undergraduate" | "postgraduate"
    var autoReloginEnabled: Bool
    var fpVisitorId: String
    var cachedRsaPublicKey: String?
    var rsaKeySavedAt: Date?
    var passwordInvalidated: Bool

    var maskedUsername: String {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return trimmed }
        let prefix = trimmed.prefix(3)
        let suffix = trimmed.suffix(3)
        return "\(prefix)****\(suffix)"
    }
}

enum CampusCredentialVault {
    private static let service = Bundle.main.bundleIdentifier ?? "cn.xjtu.toolbox.ios"
    private static let accountKey = "campus-credentials-v1"
    private static let rsaKeyTTL: TimeInterval = 24 * 3600

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey
        ]
    }

    static func load() -> SavedCampusAccount? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let decoded = try? JSONDecoder().decode(SavedCampusAccount.self, from: data) else {
            return nil
        }
        return decoded
    }

    static func save(_ account: SavedCampusAccount) {
        guard let data = try? JSONEncoder().encode(account) else { return }
        var query = baseQuery
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(query as CFDictionary, nil)
        }
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    static func markPasswordInvalidated(_ invalidated: Bool) {
        guard var saved = load() else { return }
        saved.passwordInvalidated = invalidated
        save(saved)
    }

    static func validCachedRsaPublicKey(from account: SavedCampusAccount?, now: Date = .now) -> String? {
        guard let account,
              let key = account.cachedRsaPublicKey,
              !key.isEmpty,
              let savedAt = account.rsaKeySavedAt,
              now.timeIntervalSince(savedAt) < rsaKeyTTL else {
            return nil
        }
        return key
    }

    static func updateCachedRsaPublicKey(_ key: String) {
        guard var saved = load(), !key.isEmpty else { return }
        saved.cachedRsaPublicKey = key
        saved.rsaKeySavedAt = Date()
        save(saved)
    }

    @MainActor
    static func stableFpVisitorId(for username: String) -> String {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = load(), existing.username == cleanUser, existing.fpVisitorId.count == 32 {
            return existing.fpVisitorId
        }
        let vendorId = UIDevice.current.identifierForVendor?.uuidString ?? "xjtu-ios-device"
        let model = UIDevice.current.model
        let seed = "\(vendorId)|\(model)|\(cleanUser)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(32).lowercased()
    }
}

// MARK: - Redirect & Cookie Delegate for Native URLSession

final class CampusRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var webVpnMode = false
    private var keepDirectCasHost = false

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func setWebVpnMode(_ enabled: Bool, keepDirectCasHost: Bool = false) {
        lock.lock()
        self.webVpnMode = enabled
        self.keepDirectCasHost = keepDirectCasHost
        lock.unlock()
    }

    private func modeSnapshot() -> (webVpnMode: Bool, keepDirectCasHost: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (webVpnMode, keepDirectCasHost)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let responseURL = response.url {
            cookieJar.store(from: response, for: responseURL)
        }

        let mode = modeSnapshot()
        var nextRequest = request
        nextRequest.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")

        if mode.webVpnMode, let rawURL = nextRequest.url {
            let host = rawURL.host?.lowercased() ?? ""
            let shouldKeepDirect = mode.keepDirectCasHost && host == "login.xjtu.edu.cn"
            if !shouldKeepDirect && host != WebVPNCodec.institution,
               let rewritten = URL(string: WebVPNCodec.toVpnURL(rawURL.absoluteString)) {
                nextRequest.url = rewritten
            }
            if let ref = nextRequest.value(forHTTPHeaderField: "Referer"),
               !ref.isEmpty,
               !WebVPNCodec.isWebVpnURL(ref) {
                nextRequest.setValue(WebVPNCodec.toVpnURL(ref), forHTTPHeaderField: "Referer")
            }
            if let origin = nextRequest.value(forHTTPHeaderField: "Origin"),
               !origin.isEmpty,
               !WebVPNCodec.isWebVpnURL(origin) {
                nextRequest.setValue(WebVPNCodec.gatewayOrigin, forHTTPHeaderField: "Origin")
            }
        }

        if let nextURL = nextRequest.url {
            if let cookieHeader = cookieJar.cookieHeaderValue(for: nextURL) {
                nextRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            } else {
                nextRequest.setValue(nil, forHTTPHeaderField: "Cookie")
            }
        }
        completionHandler(nextRequest)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, let url = http.url {
            cookieJar.store(from: http, for: url)
        }
        completionHandler(.allow)
    }
}

// MARK: - CAS Page Classification & HTML Field Extraction

struct CasAccountChoice: Identifiable, Equatable {
    var id: String { label }
    let name: String
    let label: String
}

enum CasMFAFlow: String, Equatable {
    case mfaDetect = "mfa"
    case safetyVerify = "sec"
}

struct CasMFAContext: Equatable {
    let flow: CasMFAFlow
    let state: String
    var secState: String?
    var mfaExecution: String?
    var safetyTriggerURL: URL?
    var safetyEventId: String = "submit"
    var safetySubmitValue: String = "Login1"
    var gid: String?
    var maskedPhone: String?
}

enum CasAuthStepResult {
    case success([HTTPCookie])
    case requireMFA(CasMFAContext)
    case requireAccountChoice([CasAccountChoice])
    case requireCaptcha(Data?)
    case failure(String, invalidCredentials: Bool)
}

enum CasLoginPages {
    static func isSafetyVerifyPage(_ html: String) -> Bool {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let secState = extractHiddenInput(html, name: "secState")
        let execution = extractHiddenInput(html, name: "execution")
        let eventId = extractHiddenInput(html, name: "_eventId")
        guard !secState.isEmpty, !execution.isEmpty, !eventId.isEmpty else { return false }
        let hasMarker = html.contains("Safety Verify")
            || html.contains("/cas/sec/initByType")
            || html.contains("\\/cas\\/sec\\/initByType")
            || html.contains("选择安全认证")
            || html.contains("二次认证")
        return hasMarker
    }

    static func isAuthFailureResponse(_ html: String) -> Bool {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if isSafetyVerifyPage(html) { return true }
        let hasLoginForm = (html.contains("id=\"fm1\"") || html.contains("id='fm1'") || html.contains("id=\"loginForm\""))
            && (html.contains("name=\"execution\"") || html.contains("name='execution'"))
        let hasMarker = html.contains("login.xjtu.edu.cn")
            || html.contains("cas/login")
            || html.contains("统一身份认证")
        return hasLoginForm && hasMarker
    }

    static func extractHiddenInput(_ html: String, name: String) -> String {
        guard let tagRegex = try? NSRegularExpression(pattern: #"<input\b[^>]*>"#, options: [.caseInsensitive]) else {
            return ""
        }
        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in tagRegex.matches(in: html, range: nsRange) {
            guard let r = Range(match.range, in: html) else { continue }
            let tag = String(html[r])
            if attributeValue(in: tag, named: "name") == name {
                if let val = attributeValue(in: tag, named: "value") {
                    return LibraryPages.unescapeEntities(val)
                }
            }
        }
        return ""
    }

    static func extractAutoSubmitForm(_ html: String, baseURL: URL) -> (actionURL: URL, fields: [String: String])? {
        guard html.contains(".submit()") else { return nil }
        guard let formRegex = try? NSRegularExpression(pattern: #"<form\b([^>]*)>([\s\S]*?)</form>"#, options: [.caseInsensitive]),
              let match = formRegex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let attrR = Range(match.range(at: 1), in: html),
              let innerR = Range(match.range(at: 2), in: html) else {
            return nil
        }
        let formHeader = String(html[attrR])
        let inner = String(html[innerR])
        guard let rawAction = attributeValue(in: formHeader, named: "action"),
              !rawAction.isEmpty,
              let actionURL = URL(string: LibraryPages.unescapeEntities(rawAction), relativeTo: baseURL)?.absoluteURL else {
            return nil
        }
        var fields: [String: String] = [:]
        if let inputRegex = try? NSRegularExpression(pattern: #"<input\b[^>]*>"#, options: [.caseInsensitive]) {
            for m in inputRegex.matches(in: inner, range: NSRange(inner.startIndex..<inner.endIndex, in: inner)) {
                guard let r = Range(m.range, in: inner) else { continue }
                let tag = String(inner[r])
                if let name = attributeValue(in: tag, named: "name"), !name.isEmpty {
                    let value = attributeValue(in: tag, named: "value").map(LibraryPages.unescapeEntities) ?? ""
                    fields[name] = value
                }
            }
        }
        guard !fields.isEmpty else { return nil }
        return (actionURL, fields)
    }

    static func extractMfaEnabled(_ html: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"\\?["']?mfaEnabled\\?["']?\s*[:=]\s*\\?["']?(true|false)\\?["']?"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return true
        }
        return html[range].lowercased() == "true"
    }

    static func extractAlertMessage(_ html: String) -> String? {
        if let regex = try? NSRegularExpression(pattern: #"<el-alert\b[^>]*>"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
           let r = Range(match.range, in: html) {
            let tag = String(html[r])
            if let title = attributeValue(in: tag, named: "title")?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return LibraryPages.unescapeEntities(title)
            }
        }
        let patterns = [
            #"<[^>]*class=["'][^"']*(?:alert-danger|errors)[^"']*["'][^>]*>([\s\S]*?)</[^>]+>"#,
            #"<[^>]*id=["']errorMessage["'][^>]*>([\s\S]*?)</[^>]+>"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
               let r = Range(match.range(at: 1), in: html) {
                let text = LmsTimeFormatter.htmlToPlainText(String(html[r]))
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    static func extractAccountChoices(_ html: String) -> [CasAccountChoice] {
        var choices: [CasAccountChoice] = []
        if let wrapRegex = try? NSRegularExpression(
            pattern: #"<div\b[^>]*class=["'][^"']*account-wrap[^"']*["'][^>]*>([\s\S]*?)</div>\s*</div>"#,
            options: [.caseInsensitive]
        ) {
            let matches = wrapRegex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html))
            for m in matches {
                guard let r = Range(m.range, in: html) else { continue }
                let block = String(html[r])
                let label = firstRegexGroup(block, pattern: #"<el-radio\b[^>]*\blabel=["']([^"']+)["']"#) ?? ""
                let name = firstRegexGroup(block, pattern: #"<div\b[^>]*class=["'][^"']*name[^"']*["'][^>]*>([\s\S]*?)</div>"#)
                    .map { LmsTimeFormatter.htmlToPlainText($0) } ?? ""
                if !label.isEmpty {
                    choices.append(CasAccountChoice(name: name.isEmpty ? label : name, label: label))
                }
            }
        }
        if !choices.isEmpty { return choices }

        if let radioRegex = try? NSRegularExpression(pattern: #"<input\b[^>]*name=["']username["'][^>]*>"#, options: [.caseInsensitive]) {
            for m in radioRegex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)) {
                guard let r = Range(m.range, in: html) else { continue }
                let tag = String(html[r])
                let inputType = attributeValue(in: tag, named: "type")?.lowercased() ?? ""
                guard inputType == "radio" else { continue }
                if let value = attributeValue(in: tag, named: "value"), !value.isEmpty {
                    choices.append(CasAccountChoice(name: value, label: value))
                }
            }
        }
        return choices
    }

    private static func attributeValue(in tag: String, named attr: String) -> String? {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: attr) + #"\s*=\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..<tag.endIndex, in: tag)) else {
            return nil
        }
        for idx in 1...2 {
            let r = match.range(at: idx)
            if r.location != NSNotFound, let sr = Range(r, in: tag) {
                return String(tag[sr])
            }
        }
        return nil
    }

    private static func firstRegexGroup(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }
}

// MARK: - Native XJTU CAS Authentication Client (XJTULogin + JwxtLogin Swift Port)

@MainActor
final class CasAuthClient {
    static let jwxtEntryURL = URL(string: "https://jwxt.xjtu.edu.cn/jwapp/sys/homeapp/index.do")!
    private static let publicKeyURL = URL(string: "https://login.xjtu.edu.cn/cas/jwt/publicKey")!
    private static let mfaDetectURL = URL(string: "https://login.xjtu.edu.cn/cas/mfa/detect")!
    private static let captchaURL = URL(string: "https://login.xjtu.edu.cn/cas/captcha.jpg")!
    private static let smsSendURL = URL(string: "https://login.xjtu.edu.cn/attest/api/guard/securephone/send")!
    private static let smsValidURL = URL(string: "https://login.xjtu.edu.cn/attest/api/guard/securephone/valid")!
    private static let casLoginURL = URL(string: "https://login.xjtu.edu.cn/cas/login")!
    static let webVpnTicketCookieName = "wengine_vpn_ticketwebvpn_xjtu_edu_cn"
    private static var lastWebVpnGatewayVerifiedAt: Date?
    private static var inflightWebVpnGatewayTask: Task<Bool, Never>?

    private let cookieJar = CampusCookieJar()
    private let redirectDelegate: CampusRedirectDelegate
    private let session: URLSession

    private var webVpnMode: Bool = false
    private var postURL: URL = CasAuthClient.casLoginURL
    private var executionInput: String = ""
    private var mfaEnabled: Bool = true
    private var failCount: Int = 0
    private var username: String = ""
    private var rawPassword: String = ""
    private var encryptedPassword: String = ""
    private var fpVisitorId: String = ""
    private var cachedRsaPublicKey: String?
    private var usedCachedRsaKey = false
    private var preferredAccountType: String = "undergraduate"
    private var chooseAccountHTML: String?
    private var lastMfaState: String = ""
    private var lastMfaRequired: Bool = false

    static func resetWebVpnCache() {
        lastWebVpnGatewayVerifiedAt = nil
        inflightWebVpnGatewayTask?.cancel()
        inflightWebVpnGatewayTask = nil
    }

    static func isCasHost(_ url: URL) -> Bool {
        if url.host?.lowercased() == "login.xjtu.edu.cn" { return true }
        if let decoded = WebVPNCodec.fromVpnURL(url.absoluteString),
           let decodedURL = URL(string: decoded),
           decodedURL.host?.lowercased() == "login.xjtu.edu.cn" {
            return true
        }
        return false
    }

    private func setWebVpnMode(_ enabled: Bool, keepDirectCasHost: Bool = false) {
        webVpnMode = enabled
        redirectDelegate.setWebVpnMode(enabled, keepDirectCasHost: keepDirectCasHost)
    }

    private func resolveCasURL(_ plain: URL) -> URL {
        guard webVpnMode else { return plain }
        return URL(string: WebVPNCodec.toVpnURL(plain.absoluteString)) ?? plain
    }

    private func hasWebVpnTicket() -> Bool {
        cookieJar.allCookies().contains {
            $0.name == Self.webVpnTicketCookieName && !$0.value.isEmpty
        }
    }

    var latestRsaPublicKey: String? { cachedRsaPublicKey }

    init() {
        let delegate = CampusRedirectDelegate(cookieJar: cookieJar)
        self.redirectDelegate = delegate
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Cookie Synchronization

    func syncCookiesFromSystem(allowWebKit: Bool = true) async {
        cookieJar.setCookies(SessionCookieVault.load())
        guard allowWebKit else { return }
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    @discardableResult
    func exportCookiesToSystem(allowWebKit: Bool = true) async -> [HTTPCookie] {
        let raw = cookieJar.allCookies()
        let promoted = SessionCookieVault.promoteSessionCookies(raw)
        let removedKeys = cookieJar.drainRemovedKeys()
        if !promoted.isEmpty || !removedKeys.isEmpty {
            SessionCookieVault.save(promoted, removingKeys: removedKeys)
            if allowWebKit {
                let wkStore = WKWebsiteDataStore.default().httpCookieStore
                for cookie in promoted {
                    await withCheckedContinuation { continuation in
                        wkStore.setCookie(cookie) { continuation.resume() }
                    }
                }
            }
        }
        return promoted
    }

    // MARK: - Silent Auto-Relogin Entry Point

    /// Silently re-authenticates CAS + JWXT using Keychain credentials and the trusted `fpVisitorId`.
    /// Never triggers SMS sending in the background; immediately stops if MFA, CAPTCHA, or
    /// invalid credentials are detected.
    static func silentRenewJwxtSession(allowWebKit: Bool = true) async -> Bool {
        guard let saved = CampusCredentialVault.load(),
              saved.autoReloginEnabled,
              !saved.passwordInvalidated,
              !saved.username.isEmpty,
              !saved.password.isEmpty else {
            return false
        }

        let client = CasAuthClient()
        let result = await client.startLogin(
            username: saved.username,
            password: saved.password,
            accountType: saved.accountType,
            silent: true,
            allowWebKit: allowWebKit
        )
        switch result {
        case .success:
            if let key = client.cachedRsaPublicKey, !key.isEmpty {
                CampusCredentialVault.updateCachedRsaPublicKey(key)
            }
            return true
        case .failure(_, let invalidCredentials):
            if invalidCredentials {
                CampusCredentialVault.markPasswordInvalidated(true)
            }
            return false
        case .requireMFA, .requireCaptcha, .requireAccountChoice:
            return false
        }
    }

    // MARK: - Shared WebVPN Gateway & Service Auth

    /// Establishes a valid `webvpn.xjtu.edu.cn` gateway session (`wengine_vpn_ticketwebvpn_xjtu_edu_cn`).
    /// Tries existing `TGC` SSO resume first; falls back to silent Keychain credential login if needed.
    static func ensureWebVpnGatewaySession(force: Bool = false, allowWebKit: Bool = true) async -> Bool {
        if !force,
           let verifiedAt = lastWebVpnGatewayVerifiedAt,
           Date().timeIntervalSince(verifiedAt) < 90,
           SessionCookieVault.load().contains(where: { $0.name == webVpnTicketCookieName && !$0.value.isEmpty }) {
            return true
        }

        if let existing = inflightWebVpnGatewayTask {
            return await existing.value
        }

        let task = Task { @MainActor () -> Bool in
            defer { inflightWebVpnGatewayTask = nil }
            let client = CasAuthClient()
            await client.syncCookiesFromSystem(allowWebKit: allowWebKit)

            // Step A: Fast SSO resume via existing TGC or live gateway ticket.
            client.setWebVpnMode(false)
            if let resp = try? await client.performRequest(URLRequest(url: WebVPNCodec.loginURL)) {
                let isGatewayReady = !WebVPNCodec.isLoginLanding(resp.url)
                    && !Self.isCasHost(resp.url)
                    && !CasLoginPages.isAuthFailureResponse(resp.body)
                    && (client.hasWebVpnTicket() || WebVPNCodec.fromVpnURL(resp.url.absoluteString) != nil)
                if isGatewayReady {
                    await client.exportCookiesToSystem(allowWebKit: allowWebKit)
                    lastWebVpnGatewayVerifiedAt = Date()
                    return true
                }
            }

            // Step B: Silent credential login using Keychain-stored credentials.
            guard let saved = CampusCredentialVault.load(),
                  saved.autoReloginEnabled,
                  !saved.passwordInvalidated,
                  !saved.username.isEmpty,
                  !saved.password.isEmpty else {
                return false
            }

            let directOk = await client.silentAuthenticate(
                entryURL: WebVPNCodec.loginURL,
                viaWebVPN: false,
                isGatewayLogin: true,
                saved: saved,
                allowWebKit: allowWebKit
            )
            if directOk {
                lastWebVpnGatewayVerifiedAt = Date()
                return true
            }

            let proxiedOk = await client.silentAuthenticate(
                entryURL: WebVPNCodec.loginURL,
                viaWebVPN: true,
                isGatewayLogin: true,
                saved: saved,
                allowWebKit: allowWebKit
            )
            if proxiedOk {
                lastWebVpnGatewayVerifiedAt = Date()
                return true
            }
            return false
        }

        inflightWebVpnGatewayTask = task
        return await task.value
    }

    /// Establishes an authenticated WebVPN-proxied session for a campus target service (`entryURL`).
    /// Solves the cookie-domain gap where `TGC` exists on `login.xjtu.edu.cn` but not yet on `webvpn.xjtu.edu.cn`.
    static func ensureWebVpnServiceSession(entryURL: URL, allowWebKit: Bool = true) async -> Bool {
        var gwOk = await ensureWebVpnGatewaySession(allowWebKit: allowWebKit)
        if !gwOk {
            gwOk = await ensureWebVpnGatewaySession(force: true, allowWebKit: allowWebKit)
        }
        guard gwOk else { return false }

        let client = CasAuthClient()
        await client.syncCookiesFromSystem(allowWebKit: allowWebKit)
        client.setWebVpnMode(true)

        var targetURL = URL(string: WebVPNCodec.toVpnURL(entryURL.absoluteString)) ?? entryURL
        var resp: (status: Int, url: URL, body: String)?
        resp = try? await client.performRequest(URLRequest(url: targetURL))

        // If gateway bounced back to bare /login landing, refresh gateway once and retry.
        if let first = resp, WebVPNCodec.isLoginLanding(first.url) {
            lastWebVpnGatewayVerifiedAt = nil
            guard await ensureWebVpnGatewaySession(force: true, allowWebKit: allowWebKit) else {
                return false
            }
            await client.syncCookiesFromSystem(allowWebKit: allowWebKit)
            client.setWebVpnMode(true)
            targetURL = URL(string: WebVPNCodec.toVpnURL(entryURL.absoluteString)) ?? entryURL
            resp = try? await client.performRequest(URLRequest(url: targetURL))
        }

        if let current = resp {
            let atTarget = !WebVPNCodec.isLoginLanding(current.url)
                && !Self.isCasHost(current.url)
                && !CasLoginPages.isAuthFailureResponse(current.body)
                && current.status < 400
            if atTarget {
                await client.exportCookiesToSystem(allowWebKit: allowWebKit)
                return true
            }

            // Tier 1: Direct TGC ticket bridge (works even without saved password, e.g. QR login).
            if Self.isCasHost(current.url),
               let decoded = WebVPNCodec.fromVpnURL(current.url.absoluteString),
               let directCasURL = URL(string: decoded),
               directCasURL.host?.lowercased() == "login.xjtu.edu.cn",
               client.cookieJar.cookies(for: directCasURL).contains(where: { $0.name == "TGC" }) {
                let bridgeClient = CasAuthClient()
                await bridgeClient.syncCookiesFromSystem(allowWebKit: allowWebKit)
                bridgeClient.setWebVpnMode(true, keepDirectCasHost: true)
                var bridgeReq = URLRequest(url: directCasURL)
                bridgeReq.cachePolicy = .reloadIgnoringLocalCacheData
                bridgeReq.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = bridgeClient.cookieJar.cookieHeaderValue(for: directCasURL) {
                    bridgeReq.setValue(header, forHTTPHeaderField: "Cookie")
                }
                if let (data, response) = try? await bridgeClient.session.data(for: bridgeReq),
                   let http = response as? HTTPURLResponse {
                    let landed = http.url ?? directCasURL
                    bridgeClient.cookieJar.store(from: http, for: landed)
                    let body = String(data: data, encoding: .utf8) ?? ""
                    let bridgeOK = !WebVPNCodec.isLoginLanding(landed)
                        && !Self.isCasHost(landed)
                        && !CasLoginPages.isAuthFailureResponse(body)
                        && http.statusCode < 400
                    if bridgeOK {
                        await bridgeClient.exportCookiesToSystem(allowWebKit: allowWebKit)
                        return true
                    }
                }
            }
        }

        // Tier 2: Silent WebVPN-proxied CAS credential login using Keychain credentials.
        guard let saved = CampusCredentialVault.load(),
              saved.autoReloginEnabled,
              !saved.passwordInvalidated,
              !saved.username.isEmpty,
              !saved.password.isEmpty else {
            return false
        }

        let authClient = CasAuthClient()
        await authClient.syncCookiesFromSystem(allowWebKit: allowWebKit)
        return await authClient.silentAuthenticate(
            entryURL: entryURL,
            viaWebVPN: true,
            isGatewayLogin: false,
            saved: saved,
            allowWebKit: allowWebKit
        )
    }

    private func silentAuthenticate(
        entryURL: URL,
        viaWebVPN: Bool,
        isGatewayLogin: Bool,
        saved: SavedCampusAccount,
        allowWebKit: Bool
    ) async -> Bool {
        setWebVpnMode(viaWebVPN)
        username = saved.username.trimmingCharacters(in: .whitespacesAndNewlines)
        rawPassword = saved.password
        preferredAccountType = saved.accountType
        fpVisitorId = CampusCredentialVault.stableFpVisitorId(for: username)
        cachedRsaPublicKey = CampusCredentialVault.validCachedRsaPublicKey(from: saved)
        usedCachedRsaKey = false
        chooseAccountHTML = nil
        failCount = 0
        lastMfaState = ""
        lastMfaRequired = false

        let requestURL = viaWebVPN ? (URL(string: WebVPNCodec.toVpnURL(entryURL.absoluteString)) ?? entryURL) : entryURL
        guard let entry = try? await performRequest(URLRequest(url: requestURL)) else {
            return false
        }

        if isGatewayLogin {
            let gatewayOK = !WebVPNCodec.isLoginLanding(entry.url)
                && !Self.isCasHost(entry.url)
                && !CasLoginPages.isAuthFailureResponse(entry.body)
                && (hasWebVpnTicket() || WebVPNCodec.fromVpnURL(entry.url.absoluteString) != nil)
            if gatewayOK {
                await exportCookiesToSystem(allowWebKit: allowWebKit)
                return true
            }
        }

        postURL = entry.url
        executionInput = CasLoginPages.extractHiddenInput(entry.body, name: "execution")

        if CasLoginPages.isSafetyVerifyPage(entry.body) {
            return false
        }

        if executionInput.isEmpty && !Self.isCasHost(entry.url) && !WebVPNCodec.isLoginLanding(entry.url) {
            if entry.status < 400 || (isGatewayLogin && hasWebVpnTicket()) {
                await exportCookiesToSystem(allowWebKit: allowWebKit)
                return true
            }
            return false
        }

        guard Self.isCasHost(entry.url), !executionInput.isEmpty else {
            return false
        }

        mfaEnabled = CasLoginPages.extractMfaEnabled(entry.body)

        do {
            encryptedPassword = try await encryptPassword(rawPassword)
        } catch {
            return false
        }

        var mfaState = ""
        if mfaEnabled {
            let detectURL = resolveCasURL(Self.mfaDetectURL)
            guard let detect = try? await performFormPost(
                url: detectURL,
                fields: [
                    "username": username,
                    "password": encryptedPassword,
                    "fpVisitorId": fpVisitorId
                ],
                referer: postURL.absoluteString
            ) else {
                return false
            }
            if let root = try? JSONSerialization.jsonObject(with: Data(detect.body.utf8)) as? [String: Any],
               let data = root["data"] as? [String: Any] {
                let state = (data["state"] as? String) ?? ""
                let need = (data["need"] as? Bool) ?? ((data["need"] as? NSNumber)?.boolValue ?? false)
                mfaState = state
                lastMfaState = state
                if need {
                    return false
                }
            }
        }

        let formURL = postURL
        guard var resp = try? await performFormPost(
            url: formURL,
            fields: [
                "username": username,
                "password": encryptedPassword,
                "execution": executionInput,
                "_eventId": "submit",
                "submit1": "Login1",
                "fpVisitorId": fpVisitorId,
                "captcha": "",
                "currentMenu": "1",
                "failN": String(failCount),
                "mfaState": mfaState,
                "geolocation": "",
                "trustAgent": ""
            ],
            referer: formURL.absoluteString
        ) else {
            return false
        }

        // Handle RSA key rotation once if cached key was rejected.
        if (resp.status == 401 || CasLoginPages.extractAlertMessage(resp.body) != nil), usedCachedRsaKey {
            let freshExec = CasLoginPages.extractHiddenInput(resp.body, name: "execution")
            if !freshExec.isEmpty && Self.isCasHost(resp.url) {
                executionInput = freshExec
                postURL = resp.url
            }
            cachedRsaPublicKey = nil
            usedCachedRsaKey = false
            if let reEncrypted = try? await encryptPassword(rawPassword),
               let retried = try? await performFormPost(
                url: postURL,
                fields: [
                    "username": username,
                    "password": reEncrypted,
                    "execution": executionInput,
                    "_eventId": "submit",
                    "submit1": "Login1",
                    "fpVisitorId": fpVisitorId,
                    "captcha": "",
                    "currentMenu": "1",
                    "failN": String(failCount),
                    "mfaState": mfaState,
                    "geolocation": "",
                    "trustAgent": ""
                ],
                referer: postURL.absoluteString
               ) {
                encryptedPassword = reEncrypted
                resp = retried
            }
        }

        if let alert = CasLoginPages.extractAlertMessage(resp.body) {
            let isLockout = alert.contains("锁定") || alert.contains("冻结") || alert.contains("频繁") || alert.contains("稍后")
            let isBadCreds = !isLockout && (alert.contains("密码") || alert.contains("用户名") || alert.contains("账号") || alert.lowercased().contains("invalid"))
            if isBadCreds {
                CampusCredentialVault.markPasswordInvalidated(true)
            }
            return false
        }

        if CasLoginPages.isSafetyVerifyPage(resp.body) {
            return false
        }

        // Handle multi-account choice silently (e.g. undergrad / postgrad).
        let choices = CasLoginPages.extractAccountChoices(resp.body)
        if !choices.isEmpty {
            let exec = CasLoginPages.extractHiddenInput(resp.body, name: "execution")
            let keyword = preferredAccountType == "postgraduate" ? "研究" : "本科"
            if let picked = choices.first(where: { $0.name.contains(keyword) }) ?? choices.first {
                let target = Self.isCasHost(resp.url) ? resp.url : postURL
                guard let chosenResp = try? await performFormPost(
                    url: target,
                    fields: [
                        "execution": exec,
                        "_eventId": "submit",
                        "geolocation": "",
                        "fpVisitorId": fpVisitorId,
                        "trustAgent": "true",
                        "username": picked.label,
                        "useDefault": "false"
                    ],
                    referer: target.absoluteString
                ) else {
                    return false
                }
                resp = chosenResp
            } else {
                return false
            }
        }

        if Self.isCasHost(resp.url) && !CasLoginPages.extractHiddenInput(resp.body, name: "execution").isEmpty {
            return false
        }

        if isGatewayLogin {
            let ok = !WebVPNCodec.isLoginLanding(resp.url)
                && !Self.isCasHost(resp.url)
                && !CasLoginPages.isAuthFailureResponse(resp.body)
                && (hasWebVpnTicket() || WebVPNCodec.fromVpnURL(resp.url.absoluteString) != nil)
            if ok {
                if let key = cachedRsaPublicKey, !key.isEmpty {
                    CampusCredentialVault.updateCachedRsaPublicKey(key)
                }
                await exportCookiesToSystem(allowWebKit: allowWebKit)
                return true
            }
            return false
        }

        if !WebVPNCodec.isLoginLanding(resp.url)
            && !Self.isCasHost(resp.url)
            && !CasLoginPages.isAuthFailureResponse(resp.body) {
            if let key = cachedRsaPublicKey, !key.isEmpty {
                CampusCredentialVault.updateCachedRsaPublicKey(key)
            }
            await exportCookiesToSystem(allowWebKit: allowWebKit)
            return true
        }
        return false
    }

    // MARK: - Login State Machine

    func startLogin(
        username rawUsername: String,
        password: String,
        accountType: String = "undergraduate",
        silent: Bool = false,
        allowWebKit: Bool = true
    ) async -> CasAuthStepResult {
        if silent {
            await syncCookiesFromSystem(allowWebKit: allowWebKit)
        } else {
            // Start interactive login with a clean cookie jar so stale or prior-account cookies
            // can never interfere with fresh authentication.
            cookieJar.clear()
        }

        let cleanUser = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !password.isEmpty else {
            return .failure("请输入学号/工号与密码。", invalidCredentials: false)
        }

        self.username = cleanUser
        self.rawPassword = password
        self.preferredAccountType = accountType
        self.fpVisitorId = CampusCredentialVault.stableFpVisitorId(for: cleanUser)
        self.cachedRsaPublicKey = CampusCredentialVault.validCachedRsaPublicKey(from: CampusCredentialVault.load())
        self.usedCachedRsaKey = false
        self.chooseAccountHTML = nil
        self.failCount = 0
        self.lastMfaState = ""
        self.lastMfaRequired = false

        // Step 1: Open JWXT entry to follow CAS redirect chain (or confirm existing SSO)
        let entry: (status: Int, url: URL, body: String)
        do {
            entry = try await performRequest(URLRequest(url: Self.jwxtEntryURL))
        } catch {
            return .failure("连接统一身份认证失败：\(error.localizedDescription)", invalidCredentials: false)
        }

        postURL = entry.url
        executionInput = CasLoginPages.extractHiddenInput(entry.body, name: "execution")

        if CasLoginPages.isSafetyVerifyPage(entry.body) {
            if var ctx = captureSafetyVerify(url: entry.url, body: entry.body) {
                if !silent {
                    ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
                }
                return .requireMFA(ctx)
            }
            return .failure("当前登录需要安全验证，请重试。", invalidCredentials: false)
        }

        // Already SSO authenticated without login form!
        if executionInput.isEmpty && entry.status < 400 {
            if entry.url.host?.lowercased() == "jwxt.xjtu.edu.cn" {
                let cookies = await exportCookiesToSystem(allowWebKit: allowWebKit)
                return .success(cookies)
            }
            if let postResult = await finishJwxtPostLogin(currentURL: entry.url, currentBody: entry.body, silent: silent) {
                return postResult
            }
            let cookies = await exportCookiesToSystem(allowWebKit: allowWebKit)
            return .success(cookies)
        }

        guard entry.url.host?.lowercased() == "login.xjtu.edu.cn", !executionInput.isEmpty else {
            return .failure("未能打开统一身份认证登录页，请检查网络后重试。", invalidCredentials: false)
        }

        mfaEnabled = CasLoginPages.extractMfaEnabled(entry.body)

        // Step 2: Encrypt password with CAS RSA public key
        do {
            encryptedPassword = try await encryptPassword(password)
        } catch {
            return .failure("加密登录凭据失败：\(error.localizedDescription)", invalidCredentials: false)
        }

        // Step 3: MFA detect
        var mfaState = ""
        if mfaEnabled {
            do {
                let detect = try await performFormPost(
                    url: Self.mfaDetectURL,
                    fields: [
                        "username": cleanUser,
                        "password": encryptedPassword,
                        "fpVisitorId": fpVisitorId
                    ],
                    referer: postURL.absoluteString
                )
                if let root = try? JSONSerialization.jsonObject(with: Data(detect.body.utf8)) as? [String: Any],
                   let data = root["data"] as? [String: Any] {
                    let state = (data["state"] as? String) ?? ""
                    let need = (data["need"] as? Bool) ?? ((data["need"] as? NSNumber)?.boolValue ?? false)
                    mfaState = state
                    lastMfaState = state
                    if need {
                        lastMfaRequired = true
                        var ctx = CasMFAContext(flow: .mfaDetect, state: state)
                        if !silent {
                            ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
                        }
                        return .requireMFA(ctx)
                    }
                }
            } catch {
                return .failure("登录安全检测失败：\(error.localizedDescription)", invalidCredentials: false)
            }
        }

        // Step 4: Submit login form
        return await submitCredentialsForm(mfaState: mfaState, mfaRequired: false, trustAgent: true, captcha: "", silent: silent, allowWebKit: allowWebKit)
    }

    func fetchCaptchaImage() async -> Data? {
        var req = URLRequest(url: Self.captchaURL)
        req.setValue(postURL.absoluteString, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let cookieHeader = cookieJar.cookieHeaderValue(for: Self.captchaURL) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        if let respURL = http.url {
            cookieJar.store(from: http, for: respURL)
        }
        return data
    }

    func submitWithCaptcha(_ captcha: String) async -> CasAuthStepResult {
        let trimmed = captcha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let img = await fetchCaptchaImage()
            return .requireCaptcha(img)
        }
        return await submitCredentialsForm(
            mfaState: lastMfaState,
            mfaRequired: lastMfaRequired,
            trustAgent: true,
            captcha: trimmed,
            silent: false
        )
    }

    func fetchMaskedPhone(context: inout CasMFAContext) async throws -> String {
        if let existing = context.maskedPhone, !existing.isEmpty, context.gid != nil {
            return existing
        }
        let queryState = context.secState ?? context.state
        var comps = URLComponents(string: "https://login.xjtu.edu.cn/cas/\(context.flow.rawValue)/initByType/securephone")!
        comps.queryItems = [URLQueryItem(name: "state", value: queryState)]
        guard let url = comps.url else {
            throw CampusAPIError.invalidResponse("短信验证接口地址无效。")
        }
        let resp = try await performRequest(URLRequest(url: url))
        guard let root = try? JSONSerialization.jsonObject(with: Data(resp.body.utf8)) as? [String: Any],
              (root["code"] as? NSNumber)?.intValue == 0,
              let data = root["data"] as? [String: Any],
              let gid = data["gid"] as? String,
              let phone = data["securePhone"] as? String else {
            let msg = (try? JSONSerialization.jsonObject(with: Data(resp.body.utf8)) as? [String: Any])?["message"] as? String
            throw CampusAPIError.service(msg ?? "获取绑定手机号失败。")
        }
        context.gid = gid
        context.maskedPhone = phone
        return phone
    }

    func sendSmsCode(context: inout CasMFAContext) async throws -> String {
        let phone = try await fetchMaskedPhone(context: &context)
        guard let gid = context.gid, !gid.isEmpty else {
            throw CampusAPIError.service("未获取到短信验证会话标识。")
        }
        let payload = try JSONSerialization.data(withJSONObject: ["gid": gid])
        var req = URLRequest(url: Self.smsSendURL)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let resp = try await performRequest(req)
        guard let root = try? JSONSerialization.jsonObject(with: Data(resp.body.utf8)) as? [String: Any],
              (root["code"] as? NSNumber)?.intValue == 0 else {
            let msg = (try? JSONSerialization.jsonObject(with: Data(resp.body.utf8)) as? [String: Any])?["message"] as? String
            throw CampusAPIError.service(msg ?? "发送短信验证码失败。")
        }
        return phone
    }

    func submitSmsCode(_ rawCode: String, context: inout CasMFAContext, trustAgent: Bool = true) async -> CasAuthStepResult {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            return .failure("请输入短信验证码。", invalidCredentials: false)
        }
        do {
            if context.gid == nil {
                _ = try await fetchMaskedPhone(context: &context)
            }
            guard let gid = context.gid, !gid.isEmpty else {
                return .failure("请先获取短信验证码。", invalidCredentials: false)
            }
            let payload = try JSONSerialization.data(withJSONObject: ["gid": gid, "code": code])
            var req = URLRequest(url: Self.smsValidURL)
            req.httpMethod = "POST"
            req.httpBody = payload
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let resp = try await performRequest(req)
            guard let root = try? JSONSerialization.jsonObject(with: Data(resp.body.utf8)) as? [String: Any],
                  (root["code"] as? NSNumber)?.intValue == 0 else {
                let msg = (try? JSONSerialization.jsonObject(with: Data(resp.body.utf8)) as? [String: Any])?["message"] as? String
                return .failure(msg ?? "短信验证码校验失败，请重试。", invalidCredentials: false)
            }
            if let data = root["data"] as? [String: Any],
               let status = data["status"] as? String,
               status != "2" {
                let msg = (root["message"] as? String) ?? "验证码验证未通过，请重新输入。"
                return .failure(msg, invalidCredentials: false)
            }

            if context.flow == .safetyVerify {
                guard let secState = context.secState,
                      let exec = context.mfaExecution,
                      let triggerURL = context.safetyTriggerURL else {
                    return .failure("安全验证上下文不完整，请重新登录。", invalidCredentials: false)
                }
                let finalResp = try await performFormPost(
                    url: triggerURL,
                    fields: [
                        "secState": secState,
                        "execution": exec,
                        "_eventId": context.safetyEventId,
                        "geolocation": "",
                        "fpVisitorId": fpVisitorId,
                        "submit": context.safetySubmitValue
                    ],
                    referer: triggerURL.absoluteString
                )
                return await processLoginResponse(finalResp, silent: false)
            } else {
                lastMfaState = context.state
                lastMfaRequired = true
                return await submitCredentialsForm(
                    mfaState: context.state,
                    mfaRequired: true,
                    trustAgent: trustAgent,
                    captcha: "",
                    silent: false
                )
            }
        } catch {
            return .failure("验证短信失败：\(error.localizedDescription)", invalidCredentials: false)
        }
    }

    func submitAccountChoice(label: String, trustAgent: Bool = true, silent: Bool = false, allowWebKit: Bool = true) async -> CasAuthStepResult {
        guard let html = chooseAccountHTML else {
            return .failure("当前无需选择账号类型。", invalidCredentials: false)
        }
        let execution = CasLoginPages.extractHiddenInput(html, name: "execution")
        let targetURL = postURL.host?.lowercased() == "login.xjtu.edu.cn" ? postURL : Self.casLoginURL
        do {
            let resp = try await performFormPost(
                url: targetURL,
                fields: [
                    "execution": execution,
                    "_eventId": "submit",
                    "geolocation": "",
                    "fpVisitorId": fpVisitorId,
                    "trustAgent": trustAgent ? "true" : "false",
                    "username": label,
                    "useDefault": "false"
                ],
                referer: targetURL.absoluteString
            )
            chooseAccountHTML = nil
            return await processLoginResponse(resp, silent: silent, allowWebKit: allowWebKit)
        } catch {
            return .failure("选择账号身份失败：\(error.localizedDescription)", invalidCredentials: false)
        }
    }

    // MARK: - Internal Helpers

    private func submitCredentialsForm(
        mfaState: String,
        mfaRequired: Bool,
        trustAgent: Bool,
        captcha: String,
        silent: Bool,
        allowWebKit: Bool = true
    ) async -> CasAuthStepResult {
        let trustStr = mfaRequired ? (trustAgent ? "true" : "false") : ""
        do {
            let resp = try await performFormPost(
                url: postURL,
                fields: [
                    "username": username,
                    "password": encryptedPassword,
                    "execution": executionInput,
                    "_eventId": "submit",
                    "submit1": "Login1",
                    "fpVisitorId": fpVisitorId,
                    "captcha": captcha,
                    "currentMenu": "1",
                    "failN": String(failCount),
                    "mfaState": mfaState,
                    "geolocation": "",
                    "trustAgent": trustStr
                ],
                referer: postURL.absoluteString
            )
            return await processLoginResponse(resp, silent: silent, allowWebKit: allowWebKit)
        } catch {
            return .failure("提交统一身份认证失败：\(error.localizedDescription)", invalidCredentials: false)
        }
    }

    private func processLoginResponse(
        _ resp: (status: Int, url: URL, body: String),
        silent: Bool,
        allowWebKit: Bool = true
    ) async -> CasAuthStepResult {
        // Refresh execution token if CAS returned a new login page so captcha/retry submissions stay valid.
        let freshExec = CasLoginPages.extractHiddenInput(resp.body, name: "execution")
        if !freshExec.isEmpty && resp.url.host?.lowercased() == "login.xjtu.edu.cn" {
            executionInput = freshExec
            postURL = resp.url
        }

        if resp.status == 401 {
            if usedCachedRsaKey, !rawPassword.isEmpty, !executionInput.isEmpty {
                cachedRsaPublicKey = nil
                usedCachedRsaKey = false
                if let reEncrypted = try? await encryptPassword(rawPassword) {
                    encryptedPassword = reEncrypted
                    return await submitCredentialsForm(
                        mfaState: lastMfaState,
                        mfaRequired: lastMfaRequired,
                        trustAgent: true,
                        captcha: "",
                        silent: silent,
                        allowWebKit: allowWebKit
                    )
                }
            }
            failCount += 1
            return .failure("学号或密码错误，请检查后重试。", invalidCredentials: true)
        }

        if let alert = CasLoginPages.extractAlertMessage(resp.body) {
            failCount += 1
            let lowered = alert.lowercased()
            if alert.contains("验证码") {
                let img = silent ? nil : await fetchCaptchaImage()
                return .requireCaptcha(img)
            }
            let isLockoutOrTransient = alert.contains("锁定") || alert.contains("冻结") || alert.contains("频繁") || alert.contains("稍后")
            let rawBadCreds = !isLockoutOrTransient && (alert.contains("密码") || alert.contains("用户名") || alert.contains("账号") || lowered.contains("invalid"))
            if rawBadCreds, usedCachedRsaKey, !rawPassword.isEmpty, !executionInput.isEmpty {
                cachedRsaPublicKey = nil
                usedCachedRsaKey = false
                if let reEncrypted = try? await encryptPassword(rawPassword) {
                    encryptedPassword = reEncrypted
                    return await submitCredentialsForm(
                        mfaState: lastMfaState,
                        mfaRequired: lastMfaRequired,
                        trustAgent: true,
                        captcha: "",
                        silent: silent,
                        allowWebKit: allowWebKit
                    )
                }
            }
            return .failure(alert, invalidCredentials: rawBadCreds)
        }

        if CasLoginPages.isSafetyVerifyPage(resp.body) {
            if var ctx = captureSafetyVerify(url: resp.url, body: resp.body) {
                if !silent {
                    ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
                }
                return .requireMFA(ctx)
            }
            return .failure("需要二次安全验证，请重试。", invalidCredentials: false)
        }

        let choices = CasLoginPages.extractAccountChoices(resp.body)
        if !choices.isEmpty {
            chooseAccountHTML = resp.body
            if silent {
                let targetKeyword = preferredAccountType == "postgraduate" ? "研究" : "本科"
                if let picked = choices.first(where: { $0.name.contains(targetKeyword) }) ?? choices.first {
                    return await submitAccountChoice(label: picked.label, trustAgent: true, silent: true, allowWebKit: allowWebKit)
                }
            }
            return .requireAccountChoice(choices)
        }

        // Still stuck on CAS login form without explicit alert
        if resp.url.host?.lowercased() == "login.xjtu.edu.cn",
           !freshExec.isEmpty {
            failCount += 1
            if resp.body.contains("captcha") && failCount >= 3 {
                let img = silent ? nil : await fetchCaptchaImage()
                return .requireCaptcha(img)
            }
            return .failure("登录未通过，请确认学号与密码正确。", invalidCredentials: false)
        }

        if let postResult = await finishJwxtPostLogin(currentURL: resp.url, currentBody: resp.body, silent: silent) {
            return postResult
        }

        let cookies = await exportCookiesToSystem(allowWebKit: allowWebKit)
        return .success(cookies)
    }

    private func finishJwxtPostLogin(currentURL: URL, currentBody: String, silent: Bool) async -> CasAuthStepResult? {
        if currentURL.host?.lowercased() == "jwxt.xjtu.edu.cn" {
            return nil
        }

        // Handle intermediate 200 OK auto-submit HTML form (e.g. CAS callbackAuthorize) if present
        if let autoForm = CasLoginPages.extractAutoSubmitForm(currentBody, baseURL: currentURL),
           let submitted = try? await performFormPost(url: autoForm.actionURL, fields: autoForm.fields, referer: currentURL.absoluteString) {
            if CasLoginPages.isSafetyVerifyPage(submitted.body),
               var ctx = captureSafetyVerify(url: submitted.url, body: submitted.body) {
                if !silent {
                    ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
                }
                return .requireMFA(ctx)
            }
            if submitted.url.host?.lowercased() == "jwxt.xjtu.edu.cn" {
                return nil
            }
        }

        // Mirror Android JwxtLogin.postLogin: re-request JWXT_URL with the freshly issued TGC
        // so CAS completes the OAuth2 redirect chain cleanly in one hop.
        guard let retry = try? await performRequest(URLRequest(url: Self.jwxtEntryURL)) else {
            return .failure("教务系统跳转失败，请检查网络后重试。", invalidCredentials: false)
        }
        if CasLoginPages.isSafetyVerifyPage(retry.body),
           var ctx = captureSafetyVerify(url: retry.url, body: retry.body) {
            if !silent {
                ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
            }
            return .requireMFA(ctx)
        }
        if retry.url.host?.lowercased() == "jwxt.xjtu.edu.cn" {
            return nil
        }
        let hostNote = retry.url.host ?? "未知地址"
        return .failure("教务系统认证尚未完成（停留在 \(hostNote)），请重试。", invalidCredentials: false)
    }

    private func captureSafetyVerify(url: URL, body: String) -> CasMFAContext? {
        let secState = CasLoginPages.extractHiddenInput(body, name: "secState")
        let exec = CasLoginPages.extractHiddenInput(body, name: "execution")
        guard !secState.isEmpty, !exec.isEmpty else { return nil }
        let eventId = CasLoginPages.extractHiddenInput(body, name: "_eventId")
        let submitVal = CasLoginPages.extractHiddenInput(body, name: "submit")
        return CasMFAContext(
            flow: .safetyVerify,
            state: secState,
            secState: secState,
            mfaExecution: exec,
            safetyTriggerURL: url,
            safetyEventId: eventId.isEmpty ? "submit" : eventId,
            safetySubmitValue: submitVal.isEmpty ? "Login1" : submitVal
        )
    }

    // MARK: - RSA PKCS#1 v1.5 Encryption (Security.framework)

    private func encryptPassword(_ password: String) async throws -> String {
        let pem: String
        if let cached = cachedRsaPublicKey, !cached.isEmpty {
            pem = cached
            usedCachedRsaKey = true
        } else {
            let fetched = try await fetchRsaPublicKey()
            cachedRsaPublicKey = fetched
            usedCachedRsaKey = false
            pem = fetched
        }

        let secKey: SecKey
        do {
            secKey = try parseRsaPublicKey(pem)
        } catch {
            let fresh = try await fetchRsaPublicKey()
            cachedRsaPublicKey = fresh
            usedCachedRsaKey = false
            secKey = try parseRsaPublicKey(fresh)
        }

        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(
            secKey,
            .rsaEncryptionPKCS1,
            Data(password.utf8) as CFData,
            &error
        ) as Data? else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "RSA 加密失败"
            throw CampusAPIError.service(reason)
        }
        return "__RSA__" + encrypted.base64EncodedString()
    }

    private func fetchRsaPublicKey() async throws -> String {
        var req = URLRequest(url: resolveCasURL(Self.publicKeyURL))
        req.setValue(postURL.absoluteString, forHTTPHeaderField: "Referer")
        let resp = try await performRequest(req)
        let body = resp.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty || body.lowercased().contains("<html") {
            throw CampusAPIError.service("无法获取统一认证加密公钥。")
        }
        return body
    }

    private func parseRsaPublicKey(_ pem: String) throws -> SecKey {
        let stripped = pem
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let derData = Data(base64Encoded: stripped, options: .ignoreUnknownCharacters), !derData.isEmpty else {
            throw CampusAPIError.invalidResponse("加密公钥格式异常。")
        }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        var error: Unmanaged<CFError>?
        if let key = SecKeyCreateWithData(derData as CFData, attrs as CFDictionary, &error) {
            return key
        }
        if let pkcs1 = Self.stripSPKIHeader(from: derData),
           let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &error) {
            return key
        }
        throw CampusAPIError.invalidResponse("无法解析统一认证 RSA 公钥。")
    }

    private static func stripSPKIHeader(from data: Data) -> Data? {
        let rsaOidAndBitString: [UInt8] = [
            0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86,
            0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03
        ]
        let bytes = [UInt8](data)
        guard bytes.count > rsaOidAndBitString.count + 4 else { return nil }
        for i in 0...(bytes.count - rsaOidAndBitString.count - 2) {
            var matched = true
            for j in 0..<rsaOidAndBitString.count where bytes[i + j] != rsaOidAndBitString[j] {
                matched = false
                break
            }
            if matched {
                var idx = i + rsaOidAndBitString.count
                guard idx < bytes.count else { return nil }
                let lenByte = bytes[idx]
                idx += 1
                if (lenByte & 0x80) != 0 {
                    let count = Int(lenByte & 0x7F)
                    idx += count
                }
                guard idx < bytes.count, bytes[idx] == 0x00 else { return nil }
                idx += 1
                guard idx < bytes.count else { return nil }
                return Data(bytes[idx...])
            }
        }
        return nil
    }

    // MARK: - HTTP Transport

    private func performFormPost(
        url: URL,
        fields: [String: String],
        referer: String?
    ) async throws -> (status: Int, url: URL, body: String) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = formEncode(fields).data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        if let referer {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        return try await performRequest(req)
    }

    private func performRequest(_ original: URLRequest) async throws -> (status: Int, url: URL, body: String) {
        var req = original
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")

        if webVpnMode {
            if let url = req.url, !WebVPNCodec.isWebVpnURL(url.absoluteString),
               let rewritten = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
                req.url = rewritten
            }
            if let ref = req.value(forHTTPHeaderField: "Referer"),
               !ref.isEmpty,
               !WebVPNCodec.isWebVpnURL(ref) {
                req.setValue(WebVPNCodec.toVpnURL(ref), forHTTPHeaderField: "Referer")
            }
            if let origin = req.value(forHTTPHeaderField: "Origin"),
               !origin.isEmpty,
               !WebVPNCodec.isWebVpnURL(origin) {
                req.setValue(WebVPNCodec.gatewayOrigin, forHTTPHeaderField: "Origin")
            } else if req.httpMethod?.uppercased() == "POST" {
                req.setValue(WebVPNCodec.gatewayOrigin, forHTTPHeaderField: "Origin")
            }
        }

        if let url = req.url, let cookieHeader = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let finalURL = http?.url ?? req.url ?? Self.casLoginURL
        if let http, let respURL = http.url {
            cookieJar.store(from: http, for: respURL)
        }
        let body = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return (http?.statusCode ?? 200, finalURL, body)
    }

    private func formEncode(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }
}
