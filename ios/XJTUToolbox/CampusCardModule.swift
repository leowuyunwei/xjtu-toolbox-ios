import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Native Campus Card Models (`ncard.xjtu.edu.cn`)

struct CampusCardInfo: Codable, Equatable {
    let account: String
    let name: String
    let studentNo: String
    let balance: Double
    let pendingAmount: Double
    let lostFlag: Bool
    let frozenFlag: Bool
    let expireDate: String
    let cardType: String
}

enum CampusCardCategory: String, Codable, CaseIterable {
    case food = "餐饮"
    case market = "商超"
    case utility = "水电网"
    case recharge = "充值/补助"
    case other = "其他"

    var icon: String {
        switch self {
        case .food: "fork.knife"
        case .market: "bag.fill"
        case .utility: "bolt.fill"
        case .recharge: "arrow.down.circle.fill"
        case .other: "creditcard.fill"
        }
    }

    var tint: Color {
        switch self {
        case .food: Color.campusOrange
        case .market: Color.campusTeal
        case .utility: Color.campusPurple
        case .recharge: Color.campusGreen
        case .other: Color.campusBlue
        }
    }
}

struct CampusCardTransaction: Identifiable, Codable, Equatable {
    var id: String { "\(time)-\(merchant)-\(String(format: "%.2f", amount))-\(String(format: "%.2f", balance))" }
    let time: String
    let merchant: String
    let amount: Double
    let balance: Double
    let type: String
    let description: String
    let category: CampusCardCategory

    var formattedAmount: String {
        amount >= 0 ? String(format: "+%.2f", amount) : String(format: "%.2f", amount)
    }
}

struct CampusPaymentVoucher: Identifiable, Codable, Equatable {
    var id: String { showCardId }
    let showCardId: String
    let voucherName: String
    let typeName: String
    let amountFen: Int64
    let endDate: String
    let serverFlag: String

    var isSelected: Bool { serverFlag == "1" || serverFlag.lowercased() == "true" }
    var amountYuanText: String {
        String(format: "¥%.2f", Double(amountFen) / 100.0)
    }
}

enum CampusCardRange: Int, CaseIterable, Identifiable {
    case days7 = 7
    case days30 = 30
    case days90 = 90

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .days7: "近 7 天"
        case .days30: "近 30 天"
        case .days90: "近 3 个月"
        }
    }
}

// MARK: - Native Campus Card API (`ncard.xjtu.edu.cn`)

@MainActor
final class CampusCardAPI {
    private static let baseURL = "https://ncard.xjtu.edu.cn"
    private static let loginEntryURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-base/redirect?type=login&loginFrom=h5&synAccessSource=h5")!
    private static let tokenURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-auth/oauth/token")!
    private static let userURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-base/user?synAccessSource=h5")!
    private static let queryCardURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-app/ykt/tsm/queryCard?synAccessSource=h5")!
    private static let barCodeURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-app/authCode/batchGetBarCodeGet?payacc=000&voucherType=1&synAccessSource=h5")!
    private static let vouchersURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-app/vouchers/list?synAccessSource=h5")!
    private static let updateVouchersURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-app/vouchers/updateVoucherStatus")!
    private static let payReferer = "https://ncard.xjtu.edu.cn/plat/pay?lite=1&payacc=000&payid=0"
    private static let tokenBasicAuth = "Basic bW9iaWxlX3NlcnZpY2VfcGxhdGZvcm06bW9iaWxlX3NlcnZpY2VfcGxhdGZvcm1fc2VjcmV0"

    private let cookieJar = CampusCookieJar()
    private let redirectDelegate: CampusRedirectDelegate
    private let session: URLSession

    private(set) var accessToken: String?
    private(set) var cardAccount: String = ""
    private(set) var userName: String = ""
    private(set) var studentNo: String = ""
    private var authTask: Task<Void, Error>?

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    private static let incomeMarkers = ["充值", "圈存", "退款", "补助", "补贴", "领款", "转入", "退费", "recharge", "transfer-in", "refund", "subsidy"]
    private static let expenseMarkers = ["消费", "支出", "扣款", "consume", "expense", "transfer-out", "二维码支付", "qrcode-payment"]
    private static let foodKeywords = ["食", "餐", "食堂", "面", "饭", "粥", "菜", "吧台", "咖啡", "饮", "米线", "凉皮", "包子", "饺", "自选", "烧烤", "奶茶", "汉堡", "砂锅"]
    private static let marketKeywords = ["超市", "便利", "商店", "教育超市", "小卖部", "百货", "罗森", "711", "每一天"]
    private static let utilityKeywords = ["电费", "水费", "网费", "校园网", "电控", "浴室", "热水", "洗衣"]

    init() {
        let delegate = CampusRedirectDelegate(cookieJar: cookieJar)
        self.redirectDelegate = delegate
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        cfg.timeoutIntervalForRequest = 18
        cfg.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func resetForLogout() {
        accessToken = nil
        cardAccount = ""
        userName = ""
        studentNo = ""
        authTask?.cancel()
        authTask = nil
        cookieJar.clear()
    }

    // MARK: - SSO & OAuth2 Token Exchange

    func ensureAuthenticated(force: Bool = false) async throws {
        if !force, let token = accessToken, !token.isEmpty {
            return
        }
        if let existing = authTask {
            try await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { throw CampusAPIError.loginRequired }
            defer { self.authTask = nil }
            try await self.performSsoTokenLogin()
        }
        authTask = task
        try await task.value
    }

    private func performSsoTokenLogin() async throws {
        await syncCookiesFromSystem()

        if let ticket = try await requestNcardTicket() {
            try await exchangeTicketForToken(ticket: ticket)
            await fetchUserProfile()
            return
        }

        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if let ticket = try await requestNcardTicket() {
                try await exchangeTicketForToken(ticket: ticket)
                await fetchUserProfile()
                return
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func requestNcardTicket() async throws -> String? {
        for attempt in 0..<2 {
            var req = URLRequest(url: Self.loginEntryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: Self.loginEntryURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let finalURL = http?.url ?? Self.loginEntryURL
            if let ticket = extractNcardTicket(from: finalURL) {
                return ticket
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            if finalURL.host?.lowercased() == "login.xjtu.edu.cn" &&
                !CasLoginPages.extractHiddenInput(body, name: "execution").isEmpty {
                return nil
            }
            if attempt == 0, let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: finalURL) {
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
                if let postURL = (postResp as? HTTPURLResponse)?.url,
                   let ticket = extractNcardTicket(from: postURL) {
                    return ticket
                }
            }
        }
        return nil
    }

    private func extractNcardTicket(from url: URL) -> String? {
        let abs = url.absoluteString
        let isNcard = url.host?.lowercased() == "ncard.xjtu.edu.cn"
            || (WebVPNCodec.fromVpnURL(abs)?.contains("ncard.xjtu.edu.cn") == true)
        guard isNcard,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let ticket = comps.queryItems?.first(where: { $0.name == "ticket" })?.value,
              !ticket.isEmpty else {
            return nil
        }
        return ticket
    }

    private func exchangeTicketForToken(ticket: String) async throws {
        var req = URLRequest(url: Self.tokenURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "POST"
        req.setValue(Self.tokenBasicAuth, forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = formEncoded([
            "username": ticket,
            "password": ticket,
            "grant_type": "password",
            "scope": "all",
            "loginFrom": "h5",
            "logintype": "sso",
            "device_token": "h5",
            "synAccessSource": "h5"
        ]).data(using: .utf8)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            throw CampusAPIError.service("校园卡认证服务暂不可用（HTTP \(status)）。")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = root["access_token"] as? String, !token.isEmpty else {
            throw CampusAPIError.authenticationFailure("校园卡令牌获取失败，请重新登录。")
        }
        accessToken = token
    }

    private func fetchUserProfile() async {
        guard let data = try? await performAuthorizedRequest(url: Self.userURL, allowReauth: false),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userData = root["data"] as? [String: Any] else {
            return
        }
        cardAccount = strScalar(userData["cardAccount"]) ?? cardAccount
        userName = strScalar(userData["name"]) ?? userName
        studentNo = strScalar(userData["sno"]) ?? studentNo
    }

    // MARK: - Card Endpoints

    func fetchCardInfo() async throws -> CampusCardInfo {
        let data = try await performAuthorizedRequest(url: Self.queryCardURL)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = root["data"] as? [String: Any],
              let cards = inner["card"] as? [[String: Any]],
              let card = cards.first else {
            throw CampusAPIError.invalidResponse("校园卡信息返回格式异常。")
        }
        let balanceCents = dblScalar(card["elec_accamt"]) ?? 0
        let unsettledCents = dblScalar(card["unsettle_amount"]) ?? 0
        let rawExp = strScalar(card["expdate"]) ?? ""
        let formattedExp: String = {
            guard rawExp.count == 8 else { return rawExp }
            let i4 = rawExp.index(rawExp.startIndex, offsetBy: 4)
            let i6 = rawExp.index(rawExp.startIndex, offsetBy: 6)
            return "\(rawExp[..<i4])-\(rawExp[i4..<i6])-\(rawExp[i6...])"
        }()

        return CampusCardInfo(
            account: cardAccount,
            name: userName,
            studentNo: studentNo,
            balance: balanceCents / 100.0,
            pendingAmount: unsettledCents / 100.0,
            lostFlag: intScalar(card["barflag"]) == 1,
            frozenFlag: intScalar(card["freezeflag"]) == 1,
            expireDate: formattedExp,
            cardType: (strScalar(card["cardname"]) ?? "校园卡").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func fetchTransactions(startDate: String, endDate: String, page: Int, pageSize: Int = 50) async throws -> (total: Int, items: [CampusCardTransaction]) {
        var comps = URLComponents(string: "\(Self.baseURL)/berserker-search/search/personal/turnover")!
        comps.queryItems = [
            URLQueryItem(name: "size", value: String(pageSize)),
            URLQueryItem(name: "current", value: String(page)),
            URLQueryItem(name: "timeFrom", value: startDate),
            URLQueryItem(name: "timeTo", value: endDate),
            URLQueryItem(name: "synAccessSource", value: "h5")
        ]
        guard let url = comps.url else { throw CampusAPIError.invalidResponse("流水查询地址无效。") }
        let data = try await performAuthorizedRequest(url: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = root["data"] as? [String: Any],
              let records = inner["records"] as? [[String: Any]] else {
            throw CampusAPIError.invalidResponse("校园卡交易流水返回格式异常。")
        }
        let total = intScalar(inner["total"]) ?? records.count

        let items: [CampusCardTransaction] = records.map { rec in
            let rawCents = dblScalar(rec["tranamt"]) ?? 0
            let balanceCents = dblScalar(rec["cardBalance"]) ?? 0
            let icon = strScalar(rec["icon"]) ?? ""
            let turnoverType = (strScalar(rec["turnoverType"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resume = (strScalar(rec["resume"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let toMerchant = (strScalar(rec["toMerchant"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resumeMerchant = Self.merchantFromResume(resume)
            let merchant = toMerchant.isEmpty ? (resumeMerchant.isEmpty ? turnoverType : resumeMerchant) : toMerchant

            let typeFrom = typeFromScalar(rec["typeFrom"])
            let toAccount = int64Scalar(rec["toAccount"])
            let fromAccount = int64Scalar(rec["fromAccount"])
            let signedCents = Self.signedAmountCents(
                rawCents: rawCents,
                typeName: turnoverType,
                icon: icon,
                resume: resume,
                typeFrom: typeFrom,
                toAccount: toAccount,
                fromAccount: fromAccount
            )
            let category = Self.classifyCategory(merchant: merchant, typeName: turnoverType, signedAmount: signedCents)
            return CampusCardTransaction(
                time: strScalar(rec["jndatetimeStr"]) ?? "",
                merchant: merchant.isEmpty ? "校园卡交易" : merchant,
                amount: signedCents / 100.0,
                balance: balanceCents / 100.0,
                type: turnoverType,
                description: resume,
                category: category
            )
        }
        return (total, items)
    }

    func fetchPaymentBarcode() async throws -> String {
        let data = try await performAuthorizedRequest(url: Self.barCodeURL, referer: Self.payReferer)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["success"] as? Bool) == true,
              let inner = root["data"] as? [String: Any],
              let vo = inner["barCodeVo"] as? [String: Any],
              let arr = vo["barcode"] as? [String],
              let code = arr.first, !code.isEmpty else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["msg"] as? String
            throw CampusAPIError.service(msg ?? "获取校园卡付款码失败。")
        }
        return code
    }

    func fetchVouchers() async throws -> [CampusPaymentVoucher] {
        let data = try await performAuthorizedRequest(url: Self.vouchersURL, referer: Self.payReferer)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["success"] as? Bool) == true else {
            return []
        }
        let rows = root["data"] as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard let id = strScalar(row["showCardId"])?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
            let fen = int64Scalar(row["tranamt"]) ?? Int64(dblScalar(row["tranamt"]) ?? 0)
            return CampusPaymentVoucher(
                showCardId: id,
                voucherName: strScalar(row["voucherName"]) ?? "加餐券",
                typeName: strScalar(row["typeName"]) ?? "加餐券",
                amountFen: fen,
                endDate: strScalar(row["endDate"]) ?? "",
                serverFlag: strScalar(row["flag"]) ?? ""
            )
        }
    }

    func updateVoucherStatus(selectedIds: [String]) async throws {
        let bodyData = try JSONSerialization.data(withJSONObject: Array(Set(selectedIds)))
        let data = try await performAuthorizedRequest(
            url: Self.updateVouchersURL,
            method: "POST",
            jsonBody: bodyData,
            referer: Self.payReferer
        )
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (root["success"] as? Bool) == false {
            let msg = root["msg"] as? String ?? "更新加餐券选择失败。"
            throw CampusAPIError.service(msg)
        }
    }

    // MARK: - Helpers

    private func performAuthorizedRequest(
        url: URL,
        method: String = "GET",
        jsonBody: Data? = nil,
        referer: String? = nil,
        allowReauth: Bool = true
    ) async throws -> Data {
        try await ensureAuthenticated()
        let data: Data
        do {
            data = try await sendRawAuthorized(url: url, method: method, jsonBody: jsonBody, referer: referer)
        } catch CampusAPIError.authenticationFailure {
            guard allowReauth else { throw CampusAPIError.loginRequired }
            accessToken = nil
            try await ensureAuthenticated(force: true)
            do {
                let retryData = try await sendRawAuthorized(url: url, method: method, jsonBody: jsonBody, referer: referer)
                let retryText = String(data: retryData, encoding: .utf8) ?? ""
                if isAuthFailureResponse(data: retryData, text: retryText) {
                    throw CampusAPIError.loginRequired
                }
                return retryData
            } catch CampusAPIError.authenticationFailure {
                throw CampusAPIError.loginRequired
            }
        }

        let text = String(data: data, encoding: .utf8) ?? ""
        if isAuthFailureResponse(data: data, text: text) {
            guard allowReauth else { throw CampusAPIError.loginRequired }
            accessToken = nil
            try await ensureAuthenticated(force: true)
            do {
                let retryData = try await sendRawAuthorized(url: url, method: method, jsonBody: jsonBody, referer: referer)
                let retryText = String(data: retryData, encoding: .utf8) ?? ""
                if isAuthFailureResponse(data: retryData, text: retryText) {
                    throw CampusAPIError.loginRequired
                }
                return retryData
            } catch CampusAPIError.authenticationFailure {
                throw CampusAPIError.loginRequired
            }
        }
        return data
    }

    private func sendRawAuthorized(url: URL, method: String, jsonBody: Data?, referer: String?) async throws -> Data {
        guard let token = accessToken, !token.isEmpty else { throw CampusAPIError.loginRequired }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = method
        req.setValue("bearer \(token)", forHTTPHeaderField: "synjones-auth")
        req.setValue("h5", forHTTPHeaderField: "synAccessSource")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let jsonBody {
            req.httpBody = jsonBody
            req.setValue("application/json;charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status == 401 {
            throw CampusAPIError.authenticationFailure("校园卡认证已过期。")
        }
        guard (200..<300).contains(status) else {
            throw CampusAPIError.service("校园卡服务暂不可用（HTTP \(status)）。")
        }
        return data
    }

    private func isAuthFailureResponse(data: Data, text: String) -> Bool {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if strScalar(obj["code"]) == "401" {
                return true
            }
            if (obj["success"] as? Bool) == true {
                return false
            }
            let msg = strScalar(obj["msg"]) ?? strScalar(obj["message"]) ?? ""
            return msg.contains("其他设备") || msg.contains("未登录")
        }
        return text.contains("其他设备") || text.contains("未登录")
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private static func merchantFromResume(_ resume: String) -> String {
        let trimmed = resume.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let dash = trimmed.firstIndex(of: "-") {
            let prefix = String(trimmed[..<dash]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return prefix }
        }
        return trimmed
    }

    private static func signedAmountCents(
        rawCents: Double,
        typeName: String,
        icon: String,
        resume: String,
        typeFrom: String?,
        toAccount: Int64?,
        fromAccount: Int64?
    ) -> Double {
        if rawCents < 0 { return rawCents }
        if let tf = typeFrom, !tf.isEmpty {
            return tf == "1" ? abs(rawCents) : -abs(rawCents)
        }
        let norm = "\(typeName) \(icon) \(resume)".lowercased()
        if incomeMarkers.contains(where: { norm.contains($0.lowercased()) }) { return abs(rawCents) }
        if expenseMarkers.contains(where: { norm.contains($0.lowercased()) }) { return -abs(rawCents) }
        if let toAccount {
            let stays = toAccount == 0 || (fromAccount != nil && toAccount == fromAccount)
            return stays ? abs(rawCents) : -abs(rawCents)
        }
        return rawCents
    }

    private static func classifyCategory(merchant: String, typeName: String, signedAmount: Double) -> CampusCardCategory {
        if signedAmount > 0 { return .recharge }
        let combined = "\(merchant) \(typeName)"
        if marketKeywords.contains(where: { combined.contains($0) }) { return .market }
        if utilityKeywords.contains(where: { combined.contains($0) }) { return .utility }
        if foodKeywords.contains(where: { combined.contains($0) }) { return .food }
        return .other
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func typeFromScalar(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let dbl = n.doubleValue
            let intVal = n.int64Value
            if Double(intVal) != dbl { return nil }
            return String(intVal)
        }
        return nil
    }

    private func strScalar(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    private func intScalar(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private func int64Scalar(_ any: Any?) -> Int64? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.int64Value
        }
        if let s = any as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private func dblScalar(_ any: Any?) -> Double? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

// MARK: - Campus Card Store

@MainActor
final class CampusCardStore: ObservableObject {
    @Published private(set) var cardInfo: CampusCardInfo?
    @Published private(set) var transactions: [CampusCardTransaction] = []
    @Published private(set) var totalCount: Int = 0
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var isLoadingAllPages = false
    @Published private(set) var loadedAllPagesProgress: Int = 0
    @Published private(set) var lastUpdatedAt: Date?
    @Published var errorMessage: String?
    @Published var selectedRange: CampusCardRange = .days30

    let api = CampusCardAPI()
    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    private var currentPage = 1
    private let pageSize = 50
    private var refreshGeneration = 0
    private static let infoCacheKey = "campus.card.info.v1"
    private static let txCacheKey = "campus.card.tx.v1"
    private static let updatedAtKey = "campus.card.lastUpdatedAt.v1"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.infoCacheKey),
           let info = try? JSONDecoder().decode(CampusCardInfo.self, from: d) {
            cardInfo = info
        }
        if let td = UserDefaults.standard.data(forKey: Self.txCacheKey),
           let txs = try? JSONDecoder().decode([CampusCardTransaction].self, from: td) {
            transactions = txs
        }
        let ts = UserDefaults.standard.double(forKey: Self.updatedAtKey)
        if ts > 0 {
            lastUpdatedAt = Date(timeIntervalSince1970: ts)
        }
    }

    var canLoadMore: Bool {
        transactions.count < totalCount
    }

    var totalExpense: Double {
        transactions.filter { $0.amount < 0 }.reduce(0.0) { $0 + abs($1.amount) }
    }

    var totalIncome: Double {
        transactions.filter { $0.amount > 0 }.reduce(0.0) { $0 + $1.amount }
    }

    func resetForLogout() {
        refreshGeneration += 1
        cardInfo = nil
        transactions = []
        totalCount = 0
        currentPage = 1
        isLoading = false
        isLoadingMore = false
        isLoadingAllPages = false
        loadedAllPagesProgress = 0
        lastUpdatedAt = nil
        errorMessage = nil
        UserDefaults.standard.removeObject(forKey: Self.infoCacheKey)
        UserDefaults.standard.removeObject(forKey: Self.txCacheKey)
        UserDefaults.standard.removeObject(forKey: Self.updatedAtKey)
        api.resetForLogout()
    }

    func refreshIfStale(minInterval: TimeInterval = 120, silent: Bool = false) async {
        guard !isLoading, !isLoadingAllPages else { return }
        if minInterval > 0, cardInfo != nil, let last = lastUpdatedAt,
           Date().timeIntervalSince(last) < minInterval {
            return
        }
        await refresh(silent: silent)
    }

    func refresh(silent: Bool = false) async {
        refreshGeneration += 1
        let gen = refreshGeneration
        let targetRange = selectedRange
        isLoading = true
        isLoadingMore = false
        isLoadingAllPages = false
        loadedAllPagesProgress = 0
        if !silent {
            errorMessage = nil
        }
        defer {
            if gen == refreshGeneration {
                isLoading = false
                isLoadingAllPages = false
            }
        }

        do {
            let info = try await api.fetchCardInfo()
            guard gen == refreshGeneration else { return }
            cardInfo = info
            if let d = try? JSONEncoder().encode(info) {
                UserDefaults.standard.set(d, forKey: Self.infoCacheKey)
            }

            let (start, end) = dateBounds(for: targetRange)
            let res = try await api.fetchTransactions(startDate: start, endDate: end, page: 1, pageSize: pageSize)
            guard gen == refreshGeneration else { return }
            currentPage = 1
            totalCount = res.total
            transactions = res.items
            errorMessage = nil
            let now = Date()
            lastUpdatedAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.updatedAtKey)
            if let td = try? JSONEncoder().encode(res.items) {
                UserDefaults.standard.set(td, forKey: Self.txCacheKey)
            }
            isLoading = false

            // Auto-fetch remaining pages for the selected range so earlier recharges are not truncated.
            let maxAutoPages = 12
            if transactions.count < totalCount {
                isLoadingAllPages = true
                loadedAllPagesProgress = transactions.count
                var existingIds = Set(transactions.map(\.id))
                var pagesLoaded = 1
                while pagesLoaded < maxAutoPages && transactions.count < totalCount {
                    let nextPage = currentPage + 1
                    let pageRes = try await api.fetchTransactions(startDate: start, endDate: end, page: nextPage, pageSize: pageSize)
                    guard gen == refreshGeneration, !Task.isCancelled else { return }
                    currentPage = nextPage
                    totalCount = pageRes.total
                    pagesLoaded += 1
                    if pageRes.items.isEmpty { break }
                    var added = 0
                    for item in pageRes.items where !existingIds.contains(item.id) {
                        existingIds.insert(item.id)
                        transactions.append(item)
                        added += 1
                    }
                    loadedAllPagesProgress = transactions.count
                    if added == 0 && pageRes.items.count < pageSize { break }
                }
                if gen == refreshGeneration, let td = try? JSONEncoder().encode(transactions) {
                    UserDefaults.standard.set(td, forKey: Self.txCacheKey)
                }
                if gen == refreshGeneration {
                    isLoadingAllPages = false
                }
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == refreshGeneration else { return }
            isLoadingAllPages = false
            if !silent || cardInfo == nil {
                errorMessage = "请先登录统一身份认证以同步校园卡实时数据。"
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == refreshGeneration else { return }
            isLoadingAllPages = false
            if !silent || cardInfo == nil {
                errorMessage = error.localizedDescription
            }
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, canLoadMore else { return }
        let gen = refreshGeneration
        isLoadingMore = true
        defer {
            if gen == refreshGeneration {
                isLoadingMore = false
            }
        }

        let nextPage = currentPage + 1
        let (start, end) = dateBounds(for: selectedRange)
        do {
            let res = try await api.fetchTransactions(startDate: start, endDate: end, page: nextPage, pageSize: pageSize)
            guard gen == refreshGeneration else { return }
            currentPage = nextPage
            totalCount = res.total
            let existingIds = Set(transactions.map(\.id))
            transactions.append(contentsOf: res.items.filter { !existingIds.contains($0.id) })
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == refreshGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadAllPagesForCurrentRange(maxPages: Int = 20) async {
        guard !isLoading, !isLoadingMore, !isLoadingAllPages, canLoadMore else { return }
        let gen = refreshGeneration
        let targetRange = selectedRange
        isLoadingAllPages = true
        loadedAllPagesProgress = transactions.count
        errorMessage = nil
        defer {
            if gen == refreshGeneration {
                isLoadingAllPages = false
            }
        }

        let (start, end) = dateBounds(for: targetRange)
        var existingIds = Set(transactions.map(\.id))
        var pagesLoaded = 0

        while pagesLoaded < maxPages && canLoadMore {
            let nextPage = currentPage + 1
            do {
                let res = try await api.fetchTransactions(startDate: start, endDate: end, page: nextPage, pageSize: pageSize)
                guard gen == refreshGeneration, !Task.isCancelled else { return }
                currentPage = nextPage
                totalCount = res.total
                pagesLoaded += 1
                if res.items.isEmpty { break }
                var addedCount = 0
                for item in res.items where !existingIds.contains(item.id) {
                    existingIds.insert(item.id)
                    transactions.append(item)
                    addedCount += 1
                }
                loadedAllPagesProgress = transactions.count
                if addedCount == 0 && res.items.count < pageSize { break }
            } catch where CampusAPI.isCancellationError(error) {
                return
            } catch {
                guard gen == refreshGeneration else { return }
                errorMessage = error.localizedDescription
                break
            }
        }

        guard gen == refreshGeneration else { return }
        if let td = try? JSONEncoder().encode(transactions) {
            UserDefaults.standard.set(td, forKey: Self.txCacheKey)
        }
    }

    private func dateBounds(for range: CampusCardRange) -> (start: String, end: String) {
        let cal = ExamCountdown.campusCalendar
        let today = cal.startOfDay(for: .now)
        let start = cal.date(byAdding: .day, value: -(range.rawValue - 1), to: today) ?? today
        return (CampusStore.campusDateString(from: start), CampusStore.campusDateString(from: today))
    }
}

// MARK: - Dynamic Payment Barcode & Voucher Sheet

struct PaymentBarcodeSheet: View {
    @ObservedObject var card: CampusCardStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var barcodeText: String?
    @State private var barcodeImage: UIImage?
    @State private var lastRefreshedAt: Date?
    @State private var nextRefreshAt: Date?
    @State private var vouchers: [CampusPaymentVoucher] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showDigits = false
    @State private var previousBrightness: CGFloat?
    @State private var refreshLoopTask: Task<Void, Never>?
    @State private var loadGeneration = 0

    private static let sharedCIContext = CIContext()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 16) {
                        HStack {
                            Label("校园卡付款码", systemImage: "barcode.viewfinder")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Spacer()
                            if let info = card.cardInfo {
                                Text(String(format: "余额 ¥%.2f", info.balance))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.campusOrange)
                            }
                        }

                        if isLoading && barcodeImage == nil {
                            ProgressView("正在生成付款码…")
                                .frame(height: 120)
                        } else if let barcodeText, let img = barcodeImage {
                            Image(uiImage: img)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .frame(height: 112)
                                .padding(.vertical, 12)
                                .padding(.horizontal, 14)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 14))

                            Button {
                                showDigits.toggle()
                            } label: {
                                Text(showDigits ? Self.formattedDigits(barcodeText) : "点击查看付款码数字")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.campusMuted)
                            }
                            .buttonStyle(.plain)

                            if let lastRefreshedAt {
                                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                    let remainText: String = {
                                        guard let next = nextRefreshAt else { return "每 55 秒自动刷新" }
                                        let remain = max(0, Int(ceil(next.timeIntervalSince(context.date))))
                                        return "\(remain) 秒后自动刷新"
                                    }()
                                    Text("更新于 \(lastRefreshedAt.formatted(date: .omitted, time: .standard)) · \(remainText)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                        }

                        if let errorMessage {
                            InlineMessage(text: errorMessage, icon: "exclamationmark.triangle.fill")
                        }

                        Button {
                            Task { await loadCode(refreshVouchers: true, resetTimer: true) }
                        } label: {
                            Label(isLoading ? "正在刷新…" : "立即刷新付款码", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusBlue)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.campusBlue.opacity(0.10), in: Capsule())
                        }
                        .disabled(isLoading)
                    }
                    .padding(18)
                    .campusCard()

                    if !vouchers.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("可用加餐券 / 餐补券")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(vouchers) { v in
                                Button {
                                    Task { await toggleVoucher(v) }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(v.voucherName)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(Color.campusInk)
                                            Text("\(v.typeName) · 有效期至 \(v.endDate)")
                                                .font(.caption2)
                                                .foregroundStyle(Color.campusMuted)
                                        }
                                        Spacer()
                                        Text(v.amountYuanText)
                                            .font(.subheadline.bold().monospacedDigit())
                                            .foregroundStyle(Color.campusOrange)
                                        Image(systemName: v.isSelected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(v.isSelected ? Color.campusGreen : Color.campusMuted.opacity(0.5))
                                    }
                                    .padding(12)
                                    .background(v.isSelected ? Color.campusGreen.opacity(0.08) : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("校园卡付款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                if previousBrightness == nil {
                    previousBrightness = UIScreen.main.brightness
                }
                if UIScreen.main.brightness < 0.85 {
                    UIScreen.main.brightness = 0.85
                }
                startAutoRefresh()
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    let base = previousBrightness ?? UIScreen.main.brightness
                    if UIScreen.main.brightness < max(base, 0.85) {
                        UIScreen.main.brightness = max(base, 0.85)
                    }
                    startAutoRefresh()
                case .inactive, .background:
                    refreshLoopTask?.cancel()
                    refreshLoopTask = nil
                    if let prev = previousBrightness {
                        UIScreen.main.brightness = prev
                    }
                @unknown default:
                    break
                }
            }
            .onDisappear {
                refreshLoopTask?.cancel()
                refreshLoopTask = nil
                if let prev = previousBrightness {
                    UIScreen.main.brightness = prev
                    previousBrightness = nil
                }
            }
            .task {
                await loadCode(refreshVouchers: true, resetTimer: true)
            }
        }
    }

    private func startAutoRefresh() {
        refreshLoopTask?.cancel()
        nextRefreshAt = Date().addingTimeInterval(55)
        refreshLoopTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 55 * 1_000_000_000)
                if Task.isCancelled { break }
                await loadCode(refreshVouchers: false, resetTimer: false)
                if !Task.isCancelled {
                    nextRefreshAt = Date().addingTimeInterval(55)
                }
            }
        }
    }

    private func loadCode(refreshVouchers: Bool, resetTimer: Bool = false) async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        defer { if gen == loadGeneration { isLoading = false } }
        do {
            let code = try await card.api.fetchPaymentBarcode()
            guard gen == loadGeneration, !Task.isCancelled else { return }
            barcodeText = code
            barcodeImage = Self.renderCode128(text: code)
            lastRefreshedAt = Date()
            if resetTimer {
                startAutoRefresh()
            }
            if refreshVouchers {
                let fetched = try? await card.api.fetchVouchers()
                guard gen == loadGeneration, !Task.isCancelled else { return }
                if let fetched { vouchers = fetched }
            }
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func toggleVoucher(_ voucher: CampusPaymentVoucher) async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        defer { if gen == loadGeneration { isLoading = false } }
        var selected = Set(vouchers.filter(\.isSelected).map(\.showCardId))
        if selected.contains(voucher.showCardId) {
            selected.remove(voucher.showCardId)
        } else {
            selected.insert(voucher.showCardId)
        }
        do {
            try await card.api.updateVoucherStatus(selectedIds: Array(selected))
            guard gen == loadGeneration, !Task.isCancelled else { return }
            if let fetched = try? await card.api.fetchVouchers() {
                guard gen == loadGeneration, !Task.isCancelled else { return }
                vouchers = fetched
            }
            let code = try await card.api.fetchPaymentBarcode()
            guard gen == loadGeneration, !Task.isCancelled else { return }
            barcodeText = code
            barcodeImage = Self.renderCode128(text: code)
            lastRefreshedAt = Date()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private static func formattedDigits(_ raw: String) -> String {
        stride(from: 0, to: raw.count, by: 4).map { idx in
            let start = raw.index(raw.startIndex, offsetBy: idx)
            let end = raw.index(start, offsetBy: 4, limitedBy: raw.endIndex) ?? raw.endIndex
            return String(raw[start..<end])
        }.joined(separator: " ")
    }

    private static func renderCode128(text: String) -> UIImage? {
        let filter = CIFilter.code128BarcodeGenerator()
        filter.message = Data(text.utf8)
        filter.quietSpace = 8
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 4, y: 4))
        guard let cg = sharedCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
