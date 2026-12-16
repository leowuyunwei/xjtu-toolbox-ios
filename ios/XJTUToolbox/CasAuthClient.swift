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

final class CampusRedirectDelegate: NSObject, URLSessionTaskDelegate {
    let cookieStorage: HTTPCookieStorage

    init(cookieStorage: HTTPCookieStorage) {
        self.cookieStorage = cookieStorage
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let responseURL = response.url {
            var stringHeaders: [String: String] = [:]
            for (k, v) in response.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    stringHeaders[ks] = vs
                }
            }
            let received = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: responseURL)
            let promoted = SessionCookieVault.promoteSessionCookies(received)
            for cookie in promoted {
                cookieStorage.setCookie(cookie)
            }
        }

        var nextRequest = request
        nextRequest.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let nextURL = nextRequest.url {
            let matching = cookieStorage.cookies(for: nextURL) ?? []
            if !matching.isEmpty {
                let cookieHeader = HTTPCookie.requestHeaderFields(with: matching)
                for (k, v) in cookieHeader {
                    nextRequest.setValue(v, forHTTPHeaderField: k)
                }
            }
        }
        completionHandler(nextRequest)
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
    case requireCaptcha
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

    static func extractMfaEnabled(_ html: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"["']?mfaEnabled["']?\s*[:=]\s*["']?(true|false)["']?"#, options: [.caseInsensitive]),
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
                guard inputType == "radio" || inputType == "hidden" else { continue }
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
    private static let smsSendURL = URL(string: "https://login.xjtu.edu.cn/attest/api/guard/securephone/send")!
    private static let smsValidURL = URL(string: "https://login.xjtu.edu.cn/attest/api/guard/securephone/valid")!
    private static let casLoginURL = URL(string: "https://login.xjtu.edu.cn/cas/login")!

    private let cookieStorage: HTTPCookieStorage
    private let redirectDelegate: CampusRedirectDelegate
    private let session: URLSession

    private var postURL: URL = CasAuthClient.casLoginURL
    private var executionInput: String = ""
    private var mfaEnabled: Bool = true
    private var failCount: Int = 0
    private var username: String = ""
    private var encryptedPassword: String = ""
    private var fpVisitorId: String = ""
    private var cachedRsaPublicKey: String?
    private var preferredAccountType: String = "undergraduate"
    private var chooseAccountHTML: String?
    private var pendingSafetyResponse: (status: Int, url: URL, body: String)?

    init() {
        let storage = HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
        self.cookieStorage = storage
        let delegate = CampusRedirectDelegate(cookieStorage: storage)
        self.redirectDelegate = delegate
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = storage
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    // MARK: - Cookie Synchronization

    func syncCookiesFromSystem() async {
        for cookie in SessionCookieVault.load() {
            cookieStorage.setCookie(cookie)
        }
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        for cookie in SessionCookieVault.promoteSessionCookies(wkCookies) {
            cookieStorage.setCookie(cookie)
        }
    }

    @discardableResult
    func exportCookiesToSystem() async -> [HTTPCookie] {
        let raw = cookieStorage.cookies ?? []
        let promoted = SessionCookieVault.promoteSessionCookies(raw)
        if !promoted.isEmpty {
            SessionCookieVault.save(promoted)
            let wkStore = WKWebsiteDataStore.default().httpCookieStore
            for cookie in promoted {
                await withCheckedContinuation { continuation in
                    wkStore.setCookie(cookie) { continuation.resume() }
                }
            }
        }
        return promoted
    }

    // MARK: - Silent Auto-Relogin Entry Point

    /// Silently re-authenticates CAS + JWXT using Keychain credentials and the trusted `fpVisitorId`.
    /// Never triggers SMS sending in the background; immediately stops if MFA, CAPTCHA, or
    /// invalid credentials are detected.
    static func silentRenewJwxtSession() async -> Bool {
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
            silent: true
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

    // MARK: - Login State Machine

    func startLogin(
        username rawUsername: String,
        password: String,
        accountType: String = "undergraduate",
        silent: Bool = false
    ) async -> CasAuthStepResult {
        await syncCookiesFromSystem()

        let cleanUser = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !password.isEmpty else {
            return .failure("请输入学号/工号与密码。", invalidCredentials: false)
        }

        self.username = cleanUser
        self.preferredAccountType = accountType
        self.fpVisitorId = CampusCredentialVault.stableFpVisitorId(for: cleanUser)
        self.cachedRsaPublicKey = CampusCredentialVault.validCachedRsaPublicKey(from: CampusCredentialVault.load())
        self.chooseAccountHTML = nil
        self.pendingSafetyResponse = nil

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
            if let ctx = captureSafetyVerify(url: entry.url, body: entry.body) {
                return .requireMFA(ctx)
            }
            return .failure("当前登录需要安全验证，请切换网页登录完成认证。", invalidCredentials: false)
        }

        // Already SSO authenticated without login form!
        if executionInput.isEmpty && entry.status < 400 && entry.url.host?.lowercased() == "jwxt.xjtu.edu.cn" {
            let cookies = await exportCookiesToSystem()
            return .success(cookies)
        }

        // Re-check if CAS already established TGC and stopped on callbackAuthorize
        if executionInput.isEmpty && entry.status < 400 && entry.url.host?.lowercased() != "login.xjtu.edu.cn" {
            if let postResult = await finishJwxtPostLogin(currentURL: entry.url, currentBody: entry.body, silent: silent) {
                return postResult
            }
        }

        guard entry.url.host?.lowercased() == "login.xjtu.edu.cn", !executionInput.isEmpty else {
            return .failure("未能打开统一身份认证登录页，请检查网络或切换网页登录。", invalidCredentials: false)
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
                    if need {
                        var ctx = CasMFAContext(flow: .mfaDetect, state: state)
                        if !silent {
                            ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
                        }
                        return .requireMFA(ctx)
                    }
                }
            } catch {
                // If detect fails due to network, report cleanly rather than blindly posting
                return .failure("登录安全检测失败：\(error.localizedDescription)", invalidCredentials: false)
            }
        }

        // Step 4: Submit login form
        return await submitCredentialsForm(mfaState: mfaState, mfaRequired: false, trustAgent: true, silent: silent)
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
                return await submitCredentialsForm(
                    mfaState: context.state,
                    mfaRequired: true,
                    trustAgent: trustAgent,
                    silent: false
                )
            }
        } catch {
            return .failure("验证短信失败：\(error.localizedDescription)", invalidCredentials: false)
        }
    }

    func submitAccountChoice(label: String, trustAgent: Bool = true) async -> CasAuthStepResult {
        guard let html = chooseAccountHTML else {
            return .failure("当前无需选择账号类型。", invalidCredentials: false)
        }
        let execution = CasLoginPages.extractHiddenInput(html, name: "execution")
        do {
            let resp = try await performFormPost(
                url: Self.casLoginURL,
                fields: [
                    "execution": execution,
                    "_eventId": "submit",
                    "geolocation": "",
                    "fpVisitorId": fpVisitorId,
                    "trustAgent": trustAgent ? "true" : "false",
                    "username": label,
                    "useDefault": "false"
                ],
                referer: Self.casLoginURL.absoluteString
            )
            chooseAccountHTML = nil
            if let postResult = await finishJwxtPostLogin(currentURL: resp.url, currentBody: resp.body, silent: false) {
                return postResult
            }
            let cookies = await exportCookiesToSystem()
            return .success(cookies)
        } catch {
            return .failure("选择账号身份失败：\(error.localizedDescription)", invalidCredentials: false)
        }
    }

    // MARK: - Internal Helpers

    private func submitCredentialsForm(
        mfaState: String,
        mfaRequired: Bool,
        trustAgent: Bool,
        silent: Bool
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
                    "captcha": "",
                    "currentMenu": "1",
                    "failN": String(failCount),
                    "mfaState": mfaState,
                    "geolocation": "",
                    "trustAgent": trustStr
                ],
                referer: postURL.absoluteString
            )
            return await processLoginResponse(resp, silent: silent)
        } catch {
            return .failure("提交统一身份认证失败：\(error.localizedDescription)", invalidCredentials: false)
        }
    }

    private func processLoginResponse(
        _ resp: (status: Int, url: URL, body: String),
        silent: Bool
    ) async -> CasAuthStepResult {
        if resp.status == 401 {
            failCount += 1
            return .failure("学号或密码错误，请检查后重试。", invalidCredentials: true)
        }

        if let alert = CasLoginPages.extractAlertMessage(resp.body) {
            failCount += 1
            let lowered = alert.lowercased()
            if alert.contains("验证码") {
                return .requireCaptcha
            }
            let badCreds = alert.contains("密码") || alert.contains("用户名") || alert.contains("账号") || lowered.contains("invalid")
            return .failure(alert, invalidCredentials: badCreds)
        }

        if CasLoginPages.isSafetyVerifyPage(resp.body) {
            if var ctx = captureSafetyVerify(url: resp.url, body: resp.body) {
                if !silent {
                    ctx.maskedPhone = try? await fetchMaskedPhone(context: &ctx)
                }
                return .requireMFA(ctx)
            }
            return .failure("需要二次安全验证，请使用网页登录。", invalidCredentials: false)
        }

        let choices = CasLoginPages.extractAccountChoices(resp.body)
        if !choices.isEmpty {
            chooseAccountHTML = resp.body
            if silent {
                let targetKeyword = preferredAccountType == "postgraduate" ? "研究" : "本科"
                if let picked = choices.first(where: { $0.name.contains(targetKeyword) }) ?? choices.first {
                    return await submitAccountChoice(label: picked.label, trustAgent: true)
                }
            }
            return .requireAccountChoice(choices)
        }

        // Still stuck on CAS login form without explicit alert -> credential error or captcha
        if resp.url.host?.lowercased() == "login.xjtu.edu.cn",
           !CasLoginPages.extractHiddenInput(resp.body, name: "execution").isEmpty {
            failCount += 1
            if resp.body.contains("captcha") && failCount >= 3 {
                return .requireCaptcha
            }
            return .failure("登录未通过，请确认学号与密码正确。", invalidCredentials: true)
        }

        if let postResult = await finishJwxtPostLogin(currentURL: resp.url, currentBody: resp.body, silent: silent) {
            return postResult
        }

        let cookies = await exportCookiesToSystem()
        return .success(cookies)
    }

    private func finishJwxtPostLogin(currentURL: URL, currentBody: String, silent: Bool) async -> CasAuthStepResult? {
        if currentURL.host?.lowercased() == "jwxt.xjtu.edu.cn" {
            return nil
        }
        // Mirror Android JwxtLogin.postLogin: CAS often stops on a 200 auto-submit page for callbackAuthorize
        // after issuing TGC. Re-requesting JWXT_URL with the freshly stored TGC completes the 302 chain.
        guard let retry = try? await performRequest(URLRequest(url: Self.jwxtEntryURL)) else {
            return .failure("教务系统跳转失败，请稍后重试。", invalidCredentials: false)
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
        return .failure("教务系统认证尚未完成，请尝试网页登录。", invalidCredentials: false)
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
        } else {
            let fetched = try await fetchRsaPublicKey()
            cachedRsaPublicKey = fetched
            pem = fetched
        }

        let secKey: SecKey
        do {
            secKey = try parseRsaPublicKey(pem)
        } catch {
            let fresh = try await fetchRsaPublicKey()
            cachedRsaPublicKey = fresh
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
        var req = URLRequest(url: Self.publicKeyURL)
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
        // Fallback: strip X.509 SubjectPublicKeyInfo wrapper to extract inner PKCS#1 RSAPublicKey bytes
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
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let url = req.url {
            let cookies = cookieStorage.cookies(for: url) ?? []
            if !cookies.isEmpty {
                for (k, v) in HTTPCookie.requestHeaderFields(with: cookies) {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }
        }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let finalURL = http?.url ?? req.url ?? Self.casLoginURL
        if let http, let respURL = http.url {
            var stringHeaders: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    stringHeaders[ks] = vs
                }
            }
            let received = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: respURL)
            for cookie in SessionCookieVault.promoteSessionCookies(received) {
                cookieStorage.setCookie(cookie)
            }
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
