import CommonCrypto
import CryptoKit
import Foundation
import SwiftUI
import WebKit

// MARK: - 1. PE Fitness Test Scores (`tyxylp.xjtu.edu.cn`)

struct FitnessYear: Identifiable, Equatable {
    var id: String { yearNum }
    let yearNum: String
    let name: String
    let checked: Bool
}

struct FitnessItem: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let value: String
    let grade: String
    let tone: String
}

struct FitnessScore: Equatable {
    let studentNumber: String
    let studentName: String
    let totalScore: String
    let totalGrade: String
    let reportType: String
    let reportStatus: String
    let sex: String
    let grade: String
    let items: [FitnessItem]
}

private final class FragmentCaptureRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var capturedFitnessURL: String?

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func reset() {
        lock.lock()
        capturedFitnessURL = nil
        lock.unlock()
    }

    var lastFitnessURL: String? {
        lock.lock()
        defer { lock.unlock() }
        return capturedFitnessURL
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = response.url {
            let fields = response.allHeaderFields as? [String: String] ?? [:]
            let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !incoming.isEmpty { cookieJar.setCookies(incoming) }
        }
        if let loc = response.allHeaderFields["Location"] as? String ?? response.allHeaderFields["location"] as? String,
           loc.contains("tyxylp.xjtu.edu.cn"),
           loc.contains("#") {
            lock.lock()
            capturedFitnessURL = loc
            lock.unlock()
        }
        var next = request
        if let nextURL = next.url {
            let abs = nextURL.absoluteString
            if nextURL.host?.lowercased() == "tyxylp.xjtu.edu.cn" && abs.contains("#") {
                lock.lock()
                capturedFitnessURL = abs
                lock.unlock()
            }
            if let header = cookieJar.cookieHeaderValue(for: nextURL) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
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
        if let http = response as? HTTPURLResponse, let url = http.url {
            let fields = http.allHeaderFields as? [String: String] ?? [:]
            let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !incoming.isEmpty { cookieJar.setCookies(incoming) }
        }
        completionHandler(.allow)
    }
}

private enum FitnessProtocol {
    static let targetHost = "tyxylp.xjtu.edu.cn"
    static let origin = "https://tyxylp.xjtu.edu.cn"
    static let loginURL = URL(string: "https://tyxylp.xjtu.edu.cn/bdlp_h5_fitness_test/public/index.php/index/login/xjtuLogin")!
    static let apiV3 = "https://tyxylp.xjtu.edu.cn/v3/api.php"
    static let userInfoURL = "\(apiV3)/WpLogin/UserInfo"
    static let h5HomeURL = "https://tyxylp.xjtu.edu.cn/bdlp_h5_fitness_test/view/h5xajt/#/pages/index/index"
    static let legacyRoot = "https://tyxylp.xjtu.edu.cn/bdlp_h5_fitness_test/public/index.php/index"

    private static let aesKey = Array("Wet2C8d34f62ndi3".utf8)
    private static let aesIV = Array("K6iv85jBD8jgf32D".utf8)
    private static let signSalt = "rDJiNB9j7vD2"
    private static let requiredLaunchFields = ["uid", "token", "school_id", "term_id", "student_num", "card_id", "user_type"]
    private static let sessionFields = ["uid", "token", "school_id", "term_id", "student_num", "card_id", "nonce"]
    private static let roleByUserType: [String: Int] = ["1": 2, "2": 1, "3": 3]

    struct Launch {
        let session: [String: Any]
        let referer: String
        let userType: String
        let loginType: String
    }

    static func extractLaunch(from urlString: String) -> Launch? {
        guard let hashIdx = urlString.firstIndex(of: "#") else { return nil }
        let fragment = String(urlString[urlString.index(after: hashIdx)...])
        guard let qIdx = fragment.firstIndex(of: "?") else { return nil }
        let fragmentPath = String(fragment[..<qIdx])
        let queryRaw = String(fragment[fragment.index(after: qIdx)...])
        let params = parseQuery(queryRaw)
        guard requiredLaunchFields.allSatisfy({ !(params[$0]?.isEmpty ?? true) }),
              let userType = params["user_type"],
              let role = roleByUserType[userType] else {
            return nil
        }

        var session: [String: Any] = [:]
        for k in sessionFields {
            if let v = params[k], !v.isEmpty {
                session[k] = v
            }
        }
        session["ostype"] = "5"
        session["role"] = role

        let baseBeforeHash = String(urlString[..<hashIdx]).components(separatedBy: "?").first ?? h5HomeURL
        let loginType = params["login_type"]?.nilIfBlank ?? "4"
        return Launch(
            session: session,
            referer: "\(baseBeforeHash)#\(fragmentPath)",
            userType: userType,
            loginType: loginType
        )
    }

    static func buildSignedPayload(session: [String: Any], extra: [String: Any] = [:]) -> [String: Any] {
        let timestamp = Int(Date().timeIntervalSince1970)
        let nonce = String(format: "%06d", Int.random(in: 0..<1_000_000))
        var payload: [String: Any] = [
            "uid": session["uid"] ?? "",
            "token": session["token"] ?? "",
            "school_id": session["school_id"] ?? "",
            "term_id": session["term_id"] ?? "",
            "class_id": 0,
            "student_num": session["student_num"] ?? "",
            "card_id": session["card_id"] ?? "",
            "timestamp": timestamp,
            "version": 1,
            "nonce": nonce,
            "ostype": 5
        ]
        for (k, v) in session { payload[k] = v }
        for (k, v) in extra { payload[k] = v }
        payload["timestamp"] = timestamp
        payload["nonce"] = nonce
        let sortedKeys = payload.keys.sorted()
        let signSource = sortedKeys.map { k in "\(k)\(scalarString(payload[k]))" }.joined() + signSalt
        payload["sign"] = md5Hex(signSource)
        return payload
    }

    static func buildLegacyCheckLoginFields(launch: Launch) -> [String: String] {
        let s = launch.session
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let nonce = String(format: "%06d", Int.random(in: 0..<1_000_000))
        var fields: [String: String] = [
            "timestamp": timestamp,
            "nonce": nonce,
            "course_id": "0",
            "uid": scalarString(s["uid"]),
            "card_id": scalarString(s["card_id"]),
            "login_type": launch.loginType,
            "type": "1",
            "school_id": scalarString(s["school_id"]),
            "student_num": scalarString(s["student_num"]),
            "user_type": launch.userType,
            "token": scalarString(s["token"])
        ]
        let signSrc = fields.keys.sorted().map { "\($0)\(fields[$0] ?? "")" }.joined() + signSalt
        fields["sign"] = md5Hex(signSrc)
        fields["term_id"] = ""
        fields["id"] = ""
        return fields
    }

    static func encryptPayload(_ payload: [String: Any]) throws -> String {
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        let inputBytes = [UInt8](jsonData)
        var outLength = inputBytes.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: outLength)
        var numBytesEncrypted = 0

        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            aesKey,
            aesKey.count,
            aesIV,
            inputBytes,
            inputBytes.count,
            &outBytes,
            outLength,
            &numBytesEncrypted
        )
        guard status == kCCSuccess else {
            throw CampusAPIError.service("体测参数加密失败（\(status)）。")
        }
        return Data(outBytes.prefix(numBytesEncrypted)).base64EncodedString()
    }

    static func decryptPayload(_ base64Text: String) -> Any? {
        let clean = base64Text.filter { !$0.isWhitespace }
        guard !clean.isEmpty, let cipherData = Data(base64Encoded: clean) else { return nil }
        let inputBytes = [UInt8](cipherData)
        var outLength = inputBytes.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: outLength)
        var numBytesDecrypted = 0

        let status = CCCrypt(
            CCOperation(kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            aesKey,
            aesKey.count,
            aesIV,
            inputBytes,
            inputBytes.count,
            &outBytes,
            outLength,
            &numBytesDecrypted
        )
        guard status == kCCSuccess else { return nil }
        let plainData = Data(outBytes.prefix(numBytesDecrypted))
        return try? JSONSerialization.jsonObject(with: plainData)
    }

    static func parseEnvelope(_ body: String) -> [String: Any]? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = decryptPayload(trimmed) as? [String: Any] {
            return direct
        }
        guard let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              intScalar(root["status"]) == 1,
              let dataVal = root["data"],
              !(dataVal is NSNull) else {
            return nil
        }
        if let dict = dataVal as? [String: Any] { return dict }
        if let encrypted = dataVal as? String, let inner = decryptPayload(encrypted) as? [String: Any] {
            return inner
        }
        return nil
    }

    static func formatScore(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let num = Double(trimmed) else { return trimmed }
        let negative = num < 0
        let scaled = Int64((abs(num) * 100.0).rounded())
        let formatted = "\(scaled / 100)." + String(format: "%02d", scaled % 100)
        return negative ? "-\(formatted)" : formatted
    }

    private static func md5Hex(_ source: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(source.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func parseQuery(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in raw.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard let k = pair.first.map(String.init), !k.isEmpty else { continue }
            let rawVal = pair.count > 1 ? String(pair[1]) : ""
            out[k] = rawVal.removingPercentEncoding ?? rawVal
        }
        return out
    }

    private static func scalarString(_ any: Any?) -> String {
        guard let any, !(any is NSNull) else { return "" }
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return "\(any)"
    }

    private static func intScalar(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

@MainActor
final class FitnessAPI {
    private let cookieJar = CampusCookieJar()
    private let delegate: FragmentCaptureRedirectDelegate
    private let session: URLSession
    private var activeLaunch: FitnessProtocol.Launch?

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = FragmentCaptureRedirectDelegate(cookieJar: cookieJar)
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
        activeLaunch = nil
        cookieJar.clear()
        delegate.reset()
    }

    private func ensureSession(force: Bool = false) async throws -> FitnessProtocol.Launch {
        if !force, let activeLaunch {
            return activeLaunch
        }
        await syncCookiesFromSystem()
        if let launch = try await loginOnce() {
            activeLaunch = launch
            persistCookies()
            return launch
        }
        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if let launch = try await loginOnce() {
                activeLaunch = launch
                persistCookies()
                return launch
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func loginOnce() async throws -> FitnessProtocol.Launch? {
        delegate.reset()
        var currentURL = FitnessProtocol.loginURL
        for _ in 0..<2 {
            var req = URLRequest(url: currentURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: currentURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            if status >= 500 {
                throw CampusAPIError.service("学校体测服务暂不可用（HTTP \(status)），请稍后再试。")
            }
            let finalURL = http?.url ?? currentURL
            let candidateURL = delegate.lastFitnessURL ?? finalURL.absoluteString
            if let launch = FitnessProtocol.extractLaunch(from: candidateURL) {
                try await initLaunchSession(launch)
                return launch
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            if finalURL.host?.lowercased() == "login.xjtu.edu.cn" && !CasLoginPages.extractHiddenInput(body, name: "execution").isEmpty {
                return nil
            }
            if let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: finalURL) {
                var post = URLRequest(url: auto.actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                post.httpMethod = "POST"
                post.httpBody = formEncoded(auto.fields).data(using: .utf8)
                post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                post.setValue(finalURL.absoluteString, forHTTPHeaderField: "Referer")
                post.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: auto.actionURL) {
                    post.setValue(header, forHTTPHeaderField: "Cookie")
                }
                let (_, postResp) = try await session.data(for: post)
                if let postStatus = (postResp as? HTTPURLResponse)?.statusCode, postStatus >= 500 {
                    throw CampusAPIError.service("学校体测服务暂不可用（HTTP \(postStatus)），请稍后再试。")
                }
                let postCandidate = delegate.lastFitnessURL ?? (postResp as? HTTPURLResponse)?.url?.absoluteString ?? ""
                if let launch = FitnessProtocol.extractLaunch(from: postCandidate) {
                    try await initLaunchSession(launch)
                    return launch
                }
            }
            currentURL = finalURL
        }
        return nil
    }

    private func initLaunchSession(_ launch: FitnessProtocol.Launch) async throws {
        _ = try await postEncrypted(urlString: FitnessProtocol.userInfoURL, launch: launch, extra: [:])
        // Best-effort legacy PHP checkLogin so fallback endpoints have a valid PHPSESSID.
        if let url = URL(string: "\(FitnessProtocol.legacyRoot)/Index/checkLogin") {
            let fields = FitnessProtocol.buildLegacyCheckLoginFields(launch: launch)
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.httpMethod = "POST"
            req.httpBody = formEncoded(fields).data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue(FitnessProtocol.origin, forHTTPHeaderField: "Origin")
            req.setValue("\(FitnessProtocol.origin)/bdlp_h5_fitness_test/view/fitness/homepage/year_fitness.html", forHTTPHeaderField: "Referer")
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: url) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            _ = try? await session.data(for: req)
        }
    }

    func fetchYears() async throws -> [FitnessYear] {
        let data = try await fetchData(
            v3Path: "fitness/fitnessYear",
            extra: ["from": 1],
            phpPath: "\(FitnessProtocol.legacyRoot)/fitness/fitnessYear",
            phpFields: ["from": "1"],
            accept: { $0["list"] is [[String: Any]] }
        )
        guard let list = data["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { row in
            guard let yearNum = Self.strScalar(row["year_num"])?.nilIfBlank else { return nil }
            let name = Self.strScalar(row["name"])?.nilIfBlank ?? yearNum
            let checked = (row["checked"] as? Bool) ?? (Self.strScalar(row["checked"]) == "1")
            return FitnessYear(yearNum: yearNum, name: name, checked: checked)
        }
    }

    func fetchScore(yearNum: String) async throws -> FitnessScore {
        let data = try await fetchData(
            v3Path: "Report/getStudentScore",
            extra: ["year_num": yearNum],
            phpPath: "\(FitnessProtocol.legacyRoot)/Report/getStudentScore",
            phpFields: ["year_num": yearNum],
            accept: { $0["student_num"] != nil || $0["total_score"] != nil || $0["bmi_score"] != nil || $0["bmi_grade"] != nil }
        )
        func val(_ key: String) -> String { Self.strScalar(data[key])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func buildItem(_ title: String, key: String, overrideRaw: String? = nil) -> FitnessItem {
            let raw = overrideRaw ?? val("\(key)_score")
            let formatted = FitnessProtocol.formatScore(raw)
            return FitnessItem(
                name: title,
                value: formatted.isEmpty ? "未测" : formatted,
                grade: val("\(key)_grade").nilIfBlank ?? "缺项",
                tone: val("\(key)_class")
            )
        }

        let sex = val("sex")
        let bmiRaw = val("bmi_score_new").nilIfBlank ?? val("bmi_score")
        let strengthTitle = sex == "女" ? "仰卧起坐" : "引体向上"
        let runTitle = sex == "女" ? "800 米" : "1000 米"

        return FitnessScore(
            studentNumber: val("student_num"),
            studentName: val("student_name"),
            totalScore: FitnessProtocol.formatScore(val("total_score")).nilIfBlank ?? "--",
            totalGrade: val("total_grade").nilIfBlank ?? "未测",
            reportType: val("report_type"),
            reportStatus: val("report_status"),
            sex: sex,
            grade: val("grade"),
            items: [
                buildItem("身高 / 体重", key: "bmi", overrideRaw: bmiRaw),
                buildItem("肺活量", key: "vc"),
                buildItem("立定跳远", key: "jump"),
                buildItem("坐位体前屈", key: "sit_and_reach"),
                buildItem(strengthTitle, key: "pull_and_sit"),
                buildItem("50 米", key: "50m"),
                buildItem(runTitle, key: "run")
            ]
        )
    }

    private func fetchData(
        v3Path: String,
        extra: [String: Any],
        phpPath: String,
        phpFields: [String: String],
        accept: ([String: Any]) -> Bool
    ) async throws -> [String: Any] {
        var launch = try await ensureSession(force: false)
        for attempt in 0..<2 {
            if let v3Text = try? await postEncrypted(urlString: "\(FitnessProtocol.apiV3)/\(v3Path)", launch: launch, extra: extra),
               let v3Data = FitnessProtocol.parseEnvelope(v3Text),
               accept(v3Data) {
                return v3Data
            }

            if let url = URL(string: phpPath) {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                req.httpMethod = "POST"
                req.httpBody = formEncoded(phpFields).data(using: .utf8)
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.setValue(FitnessProtocol.origin, forHTTPHeaderField: "Origin")
                req.setValue(launch.referer, forHTTPHeaderField: "Referer")
                req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
                req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: url) {
                    req.setValue(header, forHTTPHeaderField: "Cookie")
                }
                let (data, response) = try await session.data(for: req)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                if status >= 500 {
                    throw CampusAPIError.service("学校体测服务暂不可用（HTTP \(status)），请稍后再试。")
                }
                let body = String(data: data, encoding: .utf8) ?? ""
                let lost = body.contains("登录信息失效") || (response as? HTTPURLResponse)?.url?.host?.lowercased() == "login.xjtu.edu.cn"
                if lost && attempt == 0 {
                    launch = try await ensureSession(force: true)
                    continue
                }
                if lost { throw CampusAPIError.loginRequired }
                guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CampusAPIError.invalidResponse("体测数据格式异常。")
                }
                if Self.intVal(root["status"]) != 1 {
                    let info = (root["info"] as? String)?.nilIfBlank ?? "暂无体测成绩记录"
                    throw CampusAPIError.service(info)
                }
                guard let d = root["data"] as? [String: Any] else {
                    let info = (root["info"] as? String)?.nilIfBlank ?? "该学年暂无体测数据"
                    throw CampusAPIError.service(info)
                }
                return d
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func postEncrypted(urlString: String, launch: FitnessProtocol.Launch, extra: [String: Any]) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw CampusAPIError.invalidResponse("体测接口地址无效。")
        }
        let payload = FitnessProtocol.buildSignedPayload(session: launch.session, extra: extra)
        let encrypted = try FitnessProtocol.encryptPayload(payload)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "POST"
        req.httpBody = formEncoded(["ostype": "5", "data": encrypted]).data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(FitnessProtocol.origin, forHTTPHeaderField: "Origin")
        req.setValue(launch.referer, forHTTPHeaderField: "Referer")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 500 {
            throw CampusAPIError.service("学校体测服务暂不可用（HTTP \(status)），请稍后再试。")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCookies() {
        let all = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !all.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(all))
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?")
        return fields.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func strScalar(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intVal(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

@MainActor
final class FitnessStore: ObservableObject {
    @Published private(set) var years: [FitnessYear] = []
    @Published var selectedYearNum: String = ""
    @Published private(set) var score: FitnessScore?
    @Published private(set) var isLoading = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    let api = FitnessAPI()
    private var generation = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        generation += 1
        api.resetForLogout()
        years = []
        selectedYearNum = ""
        score = nil
        isLoading = false
        requiresLogin = false
        errorMessage = nil
    }

    func load(force: Bool = false) async {
        if !force && score != nil { return }
        generation += 1
        let gen = generation
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == generation { isLoading = false } }

        do {
            let fetchedYears = try await api.fetchYears()
            guard gen == generation else { return }
            years = fetchedYears
            if selectedYearNum.isEmpty || !fetchedYears.contains(where: { $0.yearNum == selectedYearNum }) {
                selectedYearNum = fetchedYears.first(where: { $0.checked })?.yearNum
                    ?? fetchedYears.first?.yearNum
                    ?? ""
            }
            guard !selectedYearNum.isEmpty else {
                score = nil
                return
            }
            let fetchedScore = try await api.fetchScore(yearNum: selectedYearNum)
            guard gen == generation else { return }
            score = fetchedScore
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == generation else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看体测成绩。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func selectYear(_ yearNum: String) async {
        selectedYearNum = yearNum
        generation += 1
        let gen = generation
        isLoading = true
        errorMessage = nil
        defer { if gen == generation { isLoading = false } }

        do {
            let fetched = try await api.fetchScore(yearNum: yearNum)
            guard gen == generation else { return }
            score = fetched
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == generation else { return }
            score = nil
            errorMessage = error.localizedDescription
        }
    }
}

struct FitnessScoreView: View {
    @ObservedObject var fitnessStore: FitnessStore
    @State private var showWebPortal = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if fitnessStore.requiresLogin {
                    LoginPrompt(title: "需要登录校园账号", detail: "请使用学校统一身份认证登录后查询体测成绩。", target: .jwxt)
                }

                if let score = fitnessStore.score {
                    totalScoreCard(score)
                } else {
                    placeholderHeroCard
                }

                if !fitnessStore.years.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(fitnessStore.years) { yr in
                                let active = fitnessStore.selectedYearNum == yr.yearNum
                                Button {
                                    Task { await fitnessStore.selectYear(yr.yearNum) }
                                } label: {
                                    Text(yr.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(active ? Color.white : Color.campusInk)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 8)
                                        .background(active ? Color.campusBlue : Color.campusSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let err = fitnessStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if fitnessStore.isLoading && fitnessStore.score == nil {
                    ProgressView("正在同步体质健康测试数据…").frame(maxWidth: .infinity).padding(28)
                } else if let score = fitnessStore.score {
                    SectionTitle(title: "分项测试指标", subtitle: "共 \(score.items.count) 项体质健康项目")
                    ForEach(score.items) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                Text(item.grade)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(gradeColor(item.grade))
                            }
                            Spacer()
                            Text(item.value)
                                .font(.title3.bold().monospacedDigit())
                                .foregroundStyle(Color.campusInk)
                        }
                        .padding(15)
                        .campusCard()
                    }
                } else if !fitnessStore.isLoading && fitnessStore.errorMessage == nil {
                    EmptyState(icon: "figure.run", title: "暂无体测成绩记录", detail: "切换学年或点击右上角网页端查看。")
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await fitnessStore.load(force: true)
        }
        .task {
            await fitnessStore.load(force: false)
        }
        .sheet(isPresented: $showWebPortal) {
            SharedSessionWebSheet(url: FitnessProtocol.loginURL, title: "体测成绩（网页）")
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("体测成绩")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showWebPortal = true
                } label: {
                    Label("网页", systemImage: "safari")
                }
            }
        }
    }

    private var placeholderHeroCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("大学生体质健康标准测试")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            Text("年度体测成绩单")
                .font(.title2.bold())
            Text("包含身高体重、肺活量、立定跳远、坐位体前屈与长短跑明细。")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.86))
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color.campusGreen, Color.campusTeal], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private func totalScoreCard(_ score: FitnessScore) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("体测综合评分")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                Spacer()
                Text(score.totalGrade)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.22), in: Capsule())
            }
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                Text(score.totalScore)
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("分")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                Spacer()
            }
            let meta = [score.studentName.isEmpty ? nil : score.studentName, score.grade.isEmpty ? nil : score.grade, score.reportType.isEmpty ? nil : score.reportType]
                .compactMap { $0 }.joined(separator: " · ")
            if !meta.isEmpty {
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.88))
            }
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color.campusGreen, Color.campusTeal], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private func gradeColor(_ label: String) -> Color {
        if label.contains("优秀") { return Color.campusGreen }
        if label.contains("良好") { return Color.campusBlue }
        if label.contains("及格") && !label.contains("不及格") { return Color.campusTeal }
        if label.contains("不及格") { return Color.campusOrange }
        return Color.campusMuted
    }
}

// MARK: - 2. Mobile JWAPP Multi-Component Score Detail (`jwapp.xjtu.edu.cn`)

struct JwappScoreComponent: Identifiable, Equatable {
    var id: String { "\(name)-\(percentText)-\(scoreText)" }
    let name: String
    let percent: Double
    let percentText: String
    let scoreText: String
}

enum JwappScoreBreakdownState: Equatable {
    case loading
    case loaded([JwappScoreComponent])
    case empty(String)
    case failed(String)
}

private struct JwappScoreRef {
    let id: String
    let termCode: String
    let courseName: String
    let courseCode: String
}

private final class JwappRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var capturedToken: String?

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func reset() {
        lock.lock()
        capturedToken = nil
        lock.unlock()
    }

    var lastCapturedToken: String? {
        lock.lock()
        defer { lock.unlock() }
        return capturedToken
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = response.url {
            let fields = response.allHeaderFields as? [String: String] ?? [:]
            let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !incoming.isEmpty { cookieJar.setCookies(incoming) }
        }
        var next = request
        if let nextURL = next.url {
            let abs = nextURL.absoluteString
            if abs.contains("token="),
               let comps = URLComponents(url: nextURL, resolvingAgainstBaseURL: false),
               let t = comps.queryItems?.first(where: { $0.name == "token" })?.value,
               !t.isEmpty {
                lock.lock()
                capturedToken = t
                lock.unlock()
            }
            // Upgrade http -> https on jwapp so Authorization header is never stripped.
            if nextURL.scheme?.lowercased() == "http" && nextURL.host?.lowercased() == "jwapp.xjtu.edu.cn" {
                var c = URLComponents(url: nextURL, resolvingAgainstBaseURL: false)
                c?.scheme = "https"
                if let httpsURL = c?.url {
                    next.url = httpsURL
                }
            }
            if let finalNext = next.url, let header = cookieJar.cookieHeaderValue(for: finalNext) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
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
        if let http = response as? HTTPURLResponse, let url = http.url {
            let fields = http.allHeaderFields as? [String: String] ?? [:]
            let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !incoming.isEmpty { cookieJar.setCookies(incoming) }
        }
        completionHandler(.allow)
    }
}

@MainActor
final class JwappScoreAPI {
    private static let authURL = URL(string: "https://org.xjtu.edu.cn/openplatform/oauth/authorize?appId=1370&redirectUri=http://jwapp.xjtu.edu.cn/app/index&responseType=code&scope=user_info&state=1234")!
    private static let baseURL = "https://jwapp.xjtu.edu.cn"

    private let cookieJar = CampusCookieJar()
    private let delegate: JwappRedirectDelegate
    private let session: URLSession
    private var authToken: String?

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = JwappRedirectDelegate(cookieJar: cookieJar)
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
        cookieJar.clear()
        delegate.reset()
    }

    func ensureToken(force: Bool = false) async throws -> String {
        if !force, let authToken, !authToken.isEmpty {
            return authToken
        }
        await syncCookiesFromSystem()
        if let tok = try await fetchTokenOnce() {
            authToken = tok
            persistCookies()
            return tok
        }
        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if let tok = try await fetchTokenOnce() {
                authToken = tok
                persistCookies()
                return tok
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func fetchTokenOnce() async throws -> String? {
        delegate.reset()
        var currentURL = Self.authURL
        for _ in 0..<2 {
            var req = URLRequest(url: currentURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: currentURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            let finalURL = (response as? HTTPURLResponse)?.url ?? currentURL
            let queryToken = URLComponents(url: finalURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value
            if let tok = queryToken?.nilIfBlank ?? delegate.lastCapturedToken?.nilIfBlank {
                return tok
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            if finalURL.host?.lowercased() == "login.xjtu.edu.cn" && !CasLoginPages.extractHiddenInput(body, name: "execution").isEmpty {
                return nil
            }
            if let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: finalURL) {
                var post = URLRequest(url: auto.actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                post.httpMethod = "POST"
                post.httpBody = formEncoded(auto.fields).data(using: .utf8)
                post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                post.setValue(finalURL.absoluteString, forHTTPHeaderField: "Referer")
                post.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: auto.actionURL) {
                    post.setValue(header, forHTTPHeaderField: "Cookie")
                }
                let (_, postResp) = try await session.data(for: post)
                let postURL = (postResp as? HTTPURLResponse)?.url
                let postToken = postURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value }
                if let tok = postToken?.nilIfBlank ?? delegate.lastCapturedToken?.nilIfBlank {
                    return tok
                }
            }
            currentURL = finalURL
        }
        return nil
    }

    private func postJSON(path: String, payload: [String: Any]) async throws -> [String: Any] {
        var tok = try await ensureToken(force: false)
        for attempt in 0..<2 {
            guard let url = URL(string: "\(Self.baseURL)\(path)") else {
                throw CampusAPIError.invalidResponse("移动教务接口地址无效。")
            }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.httpMethod = "POST"
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue(tok, forHTTPHeaderField: "Authorization")
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: url) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }

            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            let text = String(data: data, encoding: .utf8) ?? ""
            let lower = text.lowercased()
            let authBroken = status == 401
                || lower.contains("authentication error")
                || (lower.contains("token") && text.contains("过期"))
            if authBroken {
                if attempt == 0 {
                    tok = try await ensureToken(force: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            }
            guard (200..<300).contains(status) else {
                throw CampusAPIError.service("移动教务服务返回 HTTP \(status)。")
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CampusAPIError.invalidResponse("移动教务返回数据异常。")
            }
            return root
        }
        throw CampusAPIError.loginRequired
    }

    fileprivate func fetchAllScoreRefs() async throws -> [JwappScoreRef] {
        let root = try await postJSON(path: "/api/biz/v410/score/termScore", payload: ["termCode": "*"])
        guard Self.intVal(root["code"]) == 200,
              let data = root["data"] as? [String: Any],
              let termList = data["termScoreList"] as? [[String: Any]] else {
            let msg = (root["msg"] as? String)?.nilIfBlank ?? "移动教务成绩索引加载失败"
            throw CampusAPIError.service(msg)
        }
        let codeRegex = try? NSRegularExpression(pattern: #"\(([A-Za-z0-9]{6,})\)$"#)
        var refs: [JwappScoreRef] = []
        for termObj in termList {
            let tCode = (termObj["termCode"] as? String) ?? ""
            for s in (termObj["scoreList"] as? [[String: Any]] ?? []) {
                guard let id = Self.strScalar(s["id"])?.nilIfBlank else { continue }
                let rawName = ((s["courseName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let nameTerm = (s["termCode"] as? String)?.nilIfBlank ?? tCode
                var code = ""
                if let regex = codeRegex {
                    let range = NSRange(rawName.startIndex..<rawName.endIndex, in: rawName)
                    if let m = regex.firstMatch(in: rawName, range: range),
                       let r = Range(m.range(at: 1), in: rawName) {
                        code = String(rawName[r])
                    }
                }
                refs.append(JwappScoreRef(id: id, termCode: nameTerm, courseName: rawName, courseCode: code))
            }
        }
        return refs
    }

    func fetchScoreDetail(scoreId: String) async throws -> [JwappScoreComponent] {
        let root = try await postJSON(path: "/api/biz/v410/score/scoreDetail", payload: ["id": scoreId])
        let code = Self.intVal(root["code"]) ?? -1
        let msg = (root["msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard code == 200, let data = root["data"] as? [String: Any] else {
            // Note: JWAPP returns JSON code 401/404 when a course has no sub-score breakdown.
            return []
        }
        let list = data["itemList"] as? [[String: Any]] ?? []
        return list.compactMap { item in
            let itemName = (item["itemName"] as? String)?.nilIfBlank ?? ""
            let itemScore = Self.strScalar(item["itemScore"])?.nilIfBlank ?? ""
            guard !itemName.isEmpty else { return nil }
            let rawPct = (Self.strScalar(item["itemPercent"]) ?? "0").trimmingCharacters(in: .whitespacesAndNewlines)
            let pctNum = Double(rawPct.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) ?? 0
            let normalized = max(0, min(1, pctNum / 100.0))
            let pctDisplay = rawPct.contains("%") ? rawPct : "\(rawPct)%"
            return JwappScoreComponent(name: itemName, percent: normalized, percentText: pctDisplay, scoreText: itemScore)
        }
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCookies() {
        let all = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !all.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(all))
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?")
        return fields.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func strScalar(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intVal(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

@MainActor
final class JwappScoreStore: ObservableObject {
    @Published private(set) var detailsByGradeId: [String: JwappScoreBreakdownState] = [:]

    let api = JwappScoreAPI()
    private var cachedRefs: [JwappScoreRef] = []
    private var generation = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        generation += 1
        api.resetForLogout()
        cachedRefs = []
        detailsByGradeId = [:]
    }

    func loadBreakdown(for grade: Grade) async {
        if case .loaded = detailsByGradeId[grade.id] { return }
        if case .loading = detailsByGradeId[grade.id] { return }
        let gen = generation
        detailsByGradeId[grade.id] = .loading

        do {
            if cachedRefs.isEmpty {
                let fetchedRefs = try await api.fetchAllScoreRefs()
                guard gen == generation else { return }
                cachedRefs = fetchedRefs
            }
            guard let ref = matchRef(for: grade) else {
                detailsByGradeId[grade.id] = .empty("移动教务中暂未收录该课程的分项成绩。")
                return
            }
            let items = try await api.fetchScoreDetail(scoreId: ref.id)
            guard gen == generation else { return }
            if items.isEmpty {
                detailsByGradeId[grade.id] = .empty("该课程暂无多维分项明细。")
            } else {
                detailsByGradeId[grade.id] = .loaded(items)
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == generation else { return }
            detailsByGradeId[grade.id] = .failed("移动教务会话暂未就绪，请刷新后重试。")
        } catch where CampusAPI.isCancellationError(error) {
            if gen == generation {
                detailsByGradeId.removeValue(forKey: grade.id)
            }
            return
        } catch {
            guard gen == generation else { return }
            detailsByGradeId[grade.id] = .failed(error.localizedDescription)
        }
    }

    private func matchRef(for grade: Grade) -> JwappScoreRef? {
        let sameTerm = cachedRefs.filter { $0.termCode == grade.termCode }
        let pool = sameTerm.isEmpty ? cachedRefs : sameTerm
        let code = grade.courseCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !code.isEmpty, let byCode = pool.first(where: { $0.courseCode.lowercased() == code }) {
            return byCode
        }
        let targetName = normalizeName(grade.name)
        if !targetName.isEmpty {
            if let exact = pool.first(where: { normalizeName($0.courseName) == targetName }) {
                return exact
            }
            if let fuzzy = pool.first(where: {
                let cand = normalizeName($0.courseName)
                return cand.contains(targetName) || targetName.contains(cand)
            }) {
                return fuzzy
            }
        }
        return nil
    }

    private func normalizeName(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\([A-Za-z0-9]{6,}\)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"（[^）]*）"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
