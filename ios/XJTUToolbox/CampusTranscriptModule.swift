import Foundation
import PDFKit
import SwiftUI
import UIKit
import WebKit

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Electronic Transcript Models (`dzpz.xjtu.edu.cn`)

struct TranscriptTypeOption: Identifiable, Equatable {
    let id: Int
    let name: String
}

struct TranscriptFormContext {
    let workflowId: Int
    let params: [String: Any]
    let submitParams: [String: Any]
    let maindata: [String: Any]
    let typeOptions: [TranscriptTypeOption]
    let linkageUUID: String
    let signatureAttributesStr: String
    let signatureSecretKey: String
    let defaultDate: String
    let defaultRequestName: String
}

struct TranscriptLinkageResult {
    let studentId: String
    let enrollYear: String
    let templatePath: String
    let categoryName: String
    let workflowIdField: String
}

struct TranscriptSubmitResult {
    let requestId: Int
    let sessionKey: String
    let submitToken: Int64
}

struct TranscriptDownloadInfo {
    let filename: String
    let downloadUrl: String
    let filesize: String
}

struct SavedTranscriptFile: Identifiable, Equatable {
    let id: String
    let title: String
    let filename: String
    let fileURL: URL
    let createdAt: Date
    let byteCount: Int

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }
}

// MARK: - Redirect & Cookie Capture Delegate

private final class DzpzRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var capturedLoginIdWeaver: String?

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func resetCapturedUserId() {
        lock.lock()
        capturedLoginIdWeaver = nil
        lock.unlock()
    }

    var lastLoginIdWeaver: String? {
        lock.lock()
        defer { lock.unlock() }
        return capturedLoginIdWeaver
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        captureCookies(from: response)
        var next = request
        if let nextURL = next.url {
            if let header = cookieJar.cookieHeaderValue(for: nextURL) {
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
            captureCookies(from: http)
        }
        completionHandler(.allow)
    }

    private func captureCookies(from http: HTTPURLResponse) {
        guard let url = http.url else { return }
        cookieJar.store(from: http, for: url)
        let fields = http.allHeaderFields as? [String: String] ?? [:]
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        if let weaver = incoming.first(where: { $0.name == "loginidweaver" })?.value.nilIfBlank {
            lock.lock()
            capturedLoginIdWeaver = weaver
            lock.unlock()
        }
        for (k, v) in fields where k.lowercased() == "set-cookie" {
            if let weaver = Self.extractLoginIdWeaver(from: v) {
                lock.lock()
                capturedLoginIdWeaver = weaver
                lock.unlock()
            }
        }
    }

    private static func extractLoginIdWeaver(from header: String) -> String? {
        guard let range = header.range(of: #"(?:^|;\s*|,\s*)loginidweaver=([^;,\s]+)"#, options: .regularExpression) else {
            return nil
        }
        let slice = String(header[range])
        guard let eq = slice.firstIndex(of: "=") else { return nil }
        let value = String(slice[slice.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.nilIfBlank
    }
}

// MARK: - Electronic Transcript API (`dzpz.xjtu.edu.cn`)

@MainActor
final class DzpzTranscriptAPI {
    static let baseURL = "https://dzpz.xjtu.edu.cn"
    static let portalURL = URL(string: "\(baseURL)/wui/index.html")!
    private static let loginEntryURL = URL(string: "\(baseURL)/login/Login.jsp")!
    private static let osInfoURLString = "\(baseURL)/api/system/info/getOSinfo"
    static let undergradWorkflowId = 29

    private let cookieJar = CampusCookieJar()
    private let delegate: DzpzRedirectDelegate
    private let session: URLSession
    private var cachedUserId: String?

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = DzpzRedirectDelegate(cookieJar: cookieJar)
        self.delegate = del
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func resetForLogout() {
        cachedUserId = nil
        cookieJar.clear()
        delegate.resetCapturedUserId()
    }

    // MARK: - Authentication

    private func ensureAuthenticated(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let cachedUserId {
            return cachedUserId
        }
        await syncCookiesFromSystem()

        if !forceRefresh, let existingId = await fetchUserIdFromOSInfo() {
            cachedUserId = existingId
            persistCampusCookies()
            return existingId
        }

        if let id = try await performOAuthRound() {
            cachedUserId = id
            persistCampusCookies()
            return id
        }

        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if let id = try await performOAuthRound() {
                cachedUserId = id
                persistCampusCookies()
                return id
            }
        }

        throw CampusAPIError.loginRequired
    }

    private func performOAuthRound() async throws -> String? {
        delegate.resetCapturedUserId()
        var req = URLRequest(url: Self.loginEntryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: Self.loginEntryURL) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 500 {
            throw CampusAPIError.service("电子凭证系统暂不可用（HTTP \(http.statusCode)），请稍后再试。")
        }

        if let captured = delegate.lastLoginIdWeaver {
            return captured
        }
        if let jarCookie = cookieJar.allCookies().first(where: { $0.name == "loginidweaver" })?.value.nilIfBlank {
            return jarCookie
        }
        if let osId = await fetchUserIdFromOSInfo() {
            return osId
        }

        // Second pass using oauth2_redirect_uri + CAS TGC if Login.jsp needed a warmup cookie round.
        delegate.resetCapturedUserId()
        var retryReq = URLRequest(url: Self.loginEntryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        retryReq.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: Self.loginEntryURL) {
            retryReq.setValue(header, forHTTPHeaderField: "Cookie")
        }
        _ = try? await session.data(for: retryReq)

        if let found = delegate.lastLoginIdWeaver
            ?? cookieJar.allCookies().first(where: { $0.name == "loginidweaver" })?.value.nilIfBlank {
            return found
        }
        return await fetchUserIdFromOSInfo()
    }

    private func fetchUserIdFromOSInfo() async -> String? {
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "\(Self.osInfoURLString)?__random__=\(millis)") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("\(Self.baseURL)/wui/index.html", forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = Self.scalarString(json["resourceid"])?.nilIfBlank,
              id != "0" else {
            return nil
        }
        return id
    }

    // MARK: - 7-Step Official Transcript Workflow

    /// Step 1: Load creation form & selectable transcript types (`field7243`).
    func loadCreateForm(workflowId: Int = DzpzTranscriptAPI.undergradWorkflowId) async throws -> TranscriptFormContext {
        let _ = try await ensureAuthenticated()
        let json = try await postFormJSON(
            path: "/api/workflow/reqform/loadForm",
            fields: [
                ("beagenter", "0"),
                ("isagent", "0"),
                ("iscreate", "1"),
                ("workflowid", String(workflowId))
            ]
        )

        guard let params = json["params"] as? [String: Any],
              let submitParams = json["submitParams"] as? [String: Any],
              let maindata = json["maindata"] as? [String: Any],
              let tableInfo = json["tableInfo"] as? [String: Any] else {
            throw CampusAPIError.service("暂时无法加载成绩单申请表，请确认当前账号拥有电子凭证使用权限。")
        }

        let options = Self.parseTypeOptions(tableInfo: tableInfo)
        let linkageUUID = Self.scalarString(params["linkageUUID"]) ?? ""
        let sigAttrStr = Self.scalarString(params["signatureAttributesStr"]) ?? ""
        let sigSecret = Self.scalarString(params["signatureSecretKey"]) ?? ""
        let defaultDate = Self.scalarString((maindata["field7249"] as? [String: Any])?["value"])?.nilIfBlank
            ?? Self.todayCampusString()
        let reqName = Self.scalarString((maindata["field-1"] as? [String: Any])?["value"]) ?? ""

        return TranscriptFormContext(
            workflowId: workflowId,
            params: params,
            submitParams: submitParams,
            maindata: maindata,
            typeOptions: options,
            linkageUUID: linkageUUID,
            signatureAttributesStr: sigAttrStr,
            signatureSecretKey: sigSecret,
            defaultDate: defaultDate,
            defaultRequestName: reqName
        )
    }

    /// Step 2: Fetch student ID, enrollment year, and template path for selected transcript type.
    func getLinkageData(ctx: TranscriptFormContext, typeValue: Int) async throws -> TranscriptLinkageResult {
        let userId = try await ensureAuthenticated()

        let json1 = try await postFormJSON(
            path: "/api/workflow/linkage/reqDataInputResult",
            fields: [
                ("requestid", "-1"),
                ("workflowid", String(ctx.workflowId)),
                ("nodeid", "49"),
                ("formid", "-14"),
                ("isbill", "1"),
                ("triSource", "2"),
                ("showAI", "0"),
                ("triFieldid_43", "7243"),
                ("rowIndexStr_43", "-1"),
                ("triTableMark_43", "main"),
                ("field7243", ""),
                ("triFieldid_64", "7250"),
                ("rowIndexStr_64", "-1"),
                ("triTableMark_64", "main"),
                ("field7250", userId),
                ("linkageid", "43,64"),
                ("linkageUUID", ctx.linkageUUID),
                ("wfTestStr", ""),
                ("f_weaver_belongto_userid", userId),
                ("f_weaver_belongto_usertype", "0")
            ]
        )

        let assign64 = (json1["assignInfo_64"] as? [String: Any])?["changeValue"] as? [String: Any]
        let studentId = Self.scalarString((assign64?["field7237"] as? [String: Any])?["value"]) ?? ""
        let enrollYear = Self.scalarString((assign64?["field7536"] as? [String: Any])?["value"]) ?? ""

        let json2 = try await postFormJSON(
            path: "/api/workflow/linkage/reqDataInputResult",
            fields: [
                ("requestid", "-1"),
                ("workflowid", String(ctx.workflowId)),
                ("nodeid", "49"),
                ("formid", "-14"),
                ("isbill", "1"),
                ("triSource", "1"),
                ("showAI", "0"),
                ("triFieldid_43", "7243"),
                ("rowIndexStr_43", "-1"),
                ("triTableMark_43", "main"),
                ("field7243", String(typeValue)),
                ("linkageid", "43"),
                ("linkageUUID", ctx.linkageUUID),
                ("wfTestStr", ""),
                ("f_weaver_belongto_userid", userId),
                ("f_weaver_belongto_usertype", "0")
            ]
        )

        let assign43 = (json2["assignInfo_43"] as? [String: Any])?["changeValue"] as? [String: Any]
        let templatePath = Self.scalarString((assign43?["field7247"] as? [String: Any])?["value"]) ?? ""
        let categoryName = Self.scalarString((assign43?["field7241"] as? [String: Any])?["value"]) ?? ""

        return TranscriptLinkageResult(
            studentId: studentId,
            enrollYear: enrollYear,
            templatePath: templatePath,
            categoryName: categoryName,
            workflowIdField: String(ctx.workflowId)
        )
    }

    /// Step 3: Save draft request to obtain `requestId`.
    func submitCreate(
        ctx: TranscriptFormContext,
        linkage: TranscriptLinkageResult,
        typeValue: Int
    ) async throws -> TranscriptSubmitResult {
        let userId = try await ensureAuthenticated()
        let tokenKey = "\(userId)_\(ctx.workflowId)_addrequest_submit_token"
        let token = Self.int64Scalar(ctx.submitParams[tokenKey]) ?? Int64(Date().timeIntervalSince1970 * 1000)

        let json = try await postFormJSON(
            path: "/api/workflow/reqform/requestOperation",
            fields: [
                ("formid", "-14"),
                ("f_weaver_belongto_userid", userId),
                ("isWorkflowDoc", "false"),
                ("f_weaver_belongto_usertype", "0"),
                ("nodetype", "0"),
                ("method", ""),
                ("needoutprint", ""),
                ("src", "save"),
                ("isMultiDoc", ""),
                ("topage", ""),
                (tokenKey, String(token)),
                ("workflowtype", "26"),
                ("iscreate", "1"),
                ("comemessage", ""),
                ("remindTypes", ""),
                ("rand", ""),
                ("requestid", "-1"),
                ("linkageUUID", ctx.linkageUUID),
                ("htmlfieldids", ""),
                ("needwfback", ""),
                ("lastloginuserid", userId),
                ("nodeid", "49"),
                ("workflowid", String(ctx.workflowId)),
                ("isbill", "1"),
                ("isOdocRequest", "0"),
                ("enableIntervenor", ""),
                ("linkageUnFinishedKey", ""),
                ("remark", ""),
                ("remarkquote", ""),
                ("actiontype", "requestOperation"),
                ("closePage", "false"),
                ("type", "save"),
                ("isFirstSubmit", ""),
                ("existChangeRange", "field7536,field7237,field7245,field7243,field7247,field7241,field7244,field7501"),
                ("field7249", ctx.defaultDate),
                ("field7501", "1"),
                ("requestname", ctx.defaultRequestName),
                ("requestlevel", "0"),
                ("field7240", "西安交通大学"),
                ("field7250", userId),
                ("field7246", userId),
                ("field7243", String(typeValue)),
                ("field-10", ""),
                ("field7237", linkage.studentId),
                ("field7239", ""),
                ("field7238", ""),
                ("field7502", ""),
                ("field7536", linkage.enrollYear),
                ("field7244", ""),
                ("field7241", linkage.categoryName),
                ("field7504", ""),
                ("field7247", linkage.templatePath),
                ("field7245", linkage.workflowIdField),
                ("mainFieldUnEmptyCount", "11"),
                ("detailFieldUnEmptyCount", "0"),
                ("signatureAttributesStr", ctx.signatureAttributesStr),
                ("signatureSecretKey", ctx.signatureSecretKey),
                ("selectNextFlow", "0"),
                ("openDataVerify", "0"),
                ("wfTestStr", "")
            ]
        )

        guard let data = json["data"] as? [String: Any] else {
            let msg = Self.scalarString(json["errorMsg"])?.nilIfBlank
                ?? Self.scalarString(json["message"])?.nilIfBlank
                ?? "未知错误"
            throw CampusAPIError.service("创建成绩单申请失败：\(msg)")
        }
        let typeStr = Self.scalarString(data["type"]) ?? ""
        guard typeStr == "SUCCESS" else {
            throw CampusAPIError.service("创建成绩单申请失败：\(typeStr)")
        }
        guard let resultInfo = data["resultInfo"] as? [String: Any],
              let requestId = Self.intScalar(resultInfo["requestid"]) else {
            throw CampusAPIError.service("创建申请单成功但未返回申请编号")
        }
        let sessionKey = Self.scalarString(resultInfo["sessionkey"]) ?? ""
        let submitData = data["submitParams"] as? [String: Any]
        let newToken = Self.int64Scalar(submitData?["\(userId)_\(ctx.workflowId)_addrequest_submit_token"])
            ?? Self.int64Scalar(submitData?["\(userId)_\(requestId)_request_submit_token"])
            ?? Int64(Date().timeIntervalSince1970 * 1000)

        return TranscriptSubmitResult(requestId: requestId, sessionKey: sessionKey, submitToken: newToken)
    }

    /// Step 4: Trigger school backend to generate the signed transcript file (`field7244`).
    func generatePreviewPdf(workflowId: Int, typeValue: Int, requestId: Int) async throws {
        let userId = try await ensureAuthenticated()
        let reply = try await postFormText(
            path: "/api/xjtuapi/procfiles",
            fields: [
                ("reqid", String(requestId)),
                ("wfid", String(workflowId)),
                ("uid", userId),
                ("fjmc", "dzcjdyl"),
                ("cjdwj", ""),
                ("sfybc", "1"),
                ("cjdlx", String(typeValue))
            ]
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if reply.isEmpty {
            throw CampusAPIError.service("生成成绩单失败：服务器无响应")
        }
    }

    /// Step 5: Reload form to read `field7244`, validate, and submit to the download node.
    func reloadAndForward(
        ctx: TranscriptFormContext,
        firstResult: TranscriptSubmitResult,
        typeValue: Int
    ) async throws -> TranscriptSubmitResult {
        let userId = try await ensureAuthenticated()

        let loadJson = try await postFormJSON(
            path: "/api/workflow/reqform/loadForm",
            fields: [
                ("belongTest", "false"),
                ("f_weaver_belongto_userid", userId),
                ("f_weaver_belongto_usertype", "0"),
                ("isOpenContinuationProcess", "undefined"),
                ("isaffirmance", "0"),
                ("needRemind", "false"),
                ("requestid", String(firstResult.requestId)),
                ("saveType", "undefined"),
                ("selectNextFlow", "0"),
                ("sessionkey", firstResult.sessionKey)
            ]
        )

        let newParams = loadJson["params"] as? [String: Any]
        let newSubmitParams = loadJson["submitParams"] as? [String: Any]
        let newMaindata = loadJson["maindata"] as? [String: Any]

        func fieldVal(_ fieldName: String) -> String {
            Self.scalarString((newMaindata?[fieldName] as? [String: Any])?["value"]) ?? ""
        }

        if fieldVal("field7244").nilIfBlank == nil {
            throw CampusAPIError.service("生成成绩单失败：学校系统尚未写入成绩单文件。")
        }

        // Pre-submit validation endpoint
        _ = try await postFormText(
            path: "/api/xjtuapi/checksubmit",
            fields: [
                ("reqid", String(firstResult.requestId)),
                ("wfid", String(ctx.workflowId)),
                ("uid", userId),
                ("sqrq", ctx.defaultDate),
                ("cjdlx", String(typeValue))
            ]
        )

        let authStr = Self.scalarString(newParams?["authStr"]) ?? ""
        let authSigStr = Self.scalarString(newParams?["authSignatureStr"]) ?? ""
        let newSigAttr = Self.scalarString(newParams?["signatureAttributesStr"]) ?? ""
        let newSigSecret = Self.scalarString(newParams?["signatureSecretKey"]) ?? ""
        let newLinkageUUID = Self.scalarString(newParams?["linkageUUID"]) ?? ""
        let currentDate = Self.scalarString(newParams?["lastOperateDate"])?.nilIfBlank ?? ctx.defaultDate
        let currentTime = Self.scalarString(newParams?["lastOperateTime"]) ?? ""

        let submitToken = Self.int64Scalar(newSubmitParams?["\(userId)_\(firstResult.requestId)_request_submit_token"])
            ?? firstResult.submitToken
        let addToken = Self.int64Scalar(newSubmitParams?["\(userId)_\(ctx.workflowId)_addrequest_submit_token"])
            ?? firstResult.submitToken

        let submitJson = try await postFormJSON(
            path: "/api/workflow/reqform/requestOperation",
            fields: [
                ("formid", "-14"),
                ("isSubmitDirectNode", ""),
                ("openByDefaultBrowser", ""),
                ("iscreate", "0"),
                ("creatertype", "0"),
                ("isdialog", "1"),
                ("\(userId)_\(firstResult.requestId)_request_submit_token", String(submitToken)),
                ("lastOperateDate", currentDate),
                ("createdoc", ""),
                ("nodeid", "49"),
                ("workflowid", String(ctx.workflowId)),
                ("isbill", "1"),
                ("authStr", authStr),
                ("f_weaver_belongto_userid", userId),
                ("currenttime", currentTime),
                ("f_weaver_belongto_usertype", "0"),
                ("agentorByAgentId", "-1"),
                ("isMultiDoc", ""),
                ("inputcheck", ""),
                ("comemessage", ""),
                ("lastOperateTime", currentTime),
                ("temphasUseTempletSucceed", ""),
                ("workflowRequestLogId", ""),
                ("edesign_layout", ""),
                ("requestid", String(firstResult.requestId)),
                ("isremark", "0"),
                ("creater", userId),
                ("htmlfieldids", ""),
                ("SubmitToNodeid", ""),
                ("isCptwf", "false"),
                ("isovertime", ""),
                ("agentType", "0"),
                ("authSignatureStr", authSigStr),
                ("nodetype", "0"),
                ("needoutprint", ""),
                ("lastOperator", userId),
                ("topage", ""),
                ("\(userId)_\(ctx.workflowId)_addrequest_submit_token", String(addToken)),
                ("isFormSignature", "0"),
                ("remindTypes", ""),
                ("fromFlowDoc", ""),
                ("RejectNodes", ""),
                ("linkageUUID", newLinkageUUID),
                ("billid", Self.scalarString(newParams?["billid"]) ?? ""),
                ("lastnodeid", ""),
                ("uploadType", ""),
                ("isSignMustInput", ""),
                ("RejectToNodeid", ""),
                ("isWorkflowDoc", "false"),
                ("src", "submit"),
                ("annexmaxUploadImageSize", ""),
                ("takisremark", "0"),
                ("workflowtype", "26"),
                ("remarkLocation", ""),
                ("needcheck", ""),
                ("needcheckLock", "false"),
                ("selectfieldvalue", ""),
                ("RejectToType", ""),
                ("currentdate", currentDate),
                ("needwfback", "0"),
                ("isOdocRequest", "0"),
                ("enableIntervenor", ""),
                ("verifyRequiredRange", "field-9999,field7243,"),
                ("linkageUnFinishedKey", ""),
                ("remark", ""),
                ("remarkquote", ""),
                ("actiontype", "requestOperation"),
                ("isFirstSubmit", "0"),
                ("existChangeRange", ""),
                ("field7249", fieldVal("field7249")),
                ("field7502", fieldVal("field7502")),
                ("field7248", fieldVal("field7248")),
                ("field7501", fieldVal("field7501")),
                ("field7247", fieldVal("field7247")),
                ("field7505", fieldVal("field7505")),
                ("field7504", fieldVal("field7504")),
                ("field7242", fieldVal("field7242")),
                ("field7241", fieldVal("field7241")),
                ("field7240", fieldVal("field7240")),
                ("field-9", fieldVal("field-9")),
                ("field7246", fieldVal("field7246")),
                ("field7245", fieldVal("field7245")),
                ("field7564", fieldVal("field7564")),
                ("field7244", fieldVal("field7244")),
                ("field7243", fieldVal("field7243")),
                ("field7239", fieldVal("field7239")),
                ("field7536", fieldVal("field7536")),
                ("field7238", fieldVal("field7238")),
                ("field7237", fieldVal("field7237")),
                ("field7250", fieldVal("field7250")),
                ("requestname", fieldVal("field-1")),
                ("requestlevel", "0"),
                ("field-10", ""),
                ("chatsType", "-1"),
                ("messageType", "-1"),
                ("mainFieldUnEmptyCount", "12"),
                ("detailFieldUnEmptyCount", "0"),
                ("signatureAttributesStr", newSigAttr),
                ("signatureSecretKey", newSigSecret),
                ("selectNextFlow", "0"),
                ("openDataVerify", "0"),
                ("wfTestStr", "")
            ]
        )

        guard let data = submitJson["data"] as? [String: Any] else {
            let detail = Self.scalarString(submitJson["errorMsg"])?.nilIfBlank
                ?? Self.scalarString(submitJson["message"])?.nilIfBlank
                ?? Self.scalarString(submitJson["tips"])?.nilIfBlank
                ?? "未知错误"
            throw CampusAPIError.service("提交签章流程失败：\(detail)")
        }

        let resultType = Self.scalarString(data["type"]) ?? ""
        guard resultType == "SUCCESS" else {
            let msgInfo = data["messageInfo"] as? [String: Any]
            let detail = Self.scalarString(msgInfo?["message"])?.nilIfBlank
                ?? Self.scalarString(data["message"])?.nilIfBlank
                ?? Self.scalarString(data["errorMsg"])?.nilIfBlank
                ?? (resultType.isEmpty ? "提交被拒绝" : resultType)
            throw CampusAPIError.service("提交签章流程失败：\(detail)")
        }

        let msgInfo = data["messageInfo"] as? [String: Any]
        let resultInfo = data["resultInfo"] as? [String: Any]
        let newSessionKey = Self.scalarString(resultInfo?["sessionkey"])?.nilIfBlank
            ?? Self.scalarString(msgInfo?["sessionkey"])
            ?? ""
        let forwardSubmitParams = data["submitParams"] as? [String: Any]
        let newSubmitToken = Self.int64Scalar(forwardSubmitParams?["\(userId)_\(firstResult.requestId)_request_submit_token"])
            ?? Int64(Date().timeIntervalSince1970 * 1000)

        return TranscriptSubmitResult(
            requestId: firstResult.requestId,
            sessionKey: newSessionKey,
            submitToken: newSubmitToken
        )
    }

    /// Step 6: Resolve final signed PDF download URL (`field7564` / fallback `field7244`).
    func getDownloadInfo(secondResult: TranscriptSubmitResult) async throws -> TranscriptDownloadInfo {
        let userId = try await ensureAuthenticated()

        let json = try await postFormJSON(
            path: "/api/workflow/reqform/loadForm",
            fields: [
                ("belongTest", "false"),
                ("f_weaver_belongto_userid", userId),
                ("f_weaver_belongto_usertype", "0"),
                ("isOpenContinuationProcess", "undefined"),
                ("isRefresh", "1"),
                ("isShowChart", "3"),
                ("isaffirmance", "0"),
                ("needRemind", "false"),
                ("requestid", String(secondResult.requestId)),
                ("saveType", "undefined"),
                ("sessionkey", secondResult.sessionKey)
            ]
        )

        let maindata = json["maindata"] as? [String: Any]
        if let field7564 = maindata?["field7564"] as? [String: Any],
           let specialobj = field7564["specialobj"] as? [String: Any],
           let filedatas = specialobj["filedatas"] as? [[String: Any]],
           let firstFile = filedatas.first,
           let loadlink = Self.scalarString(firstFile["loadlink"])?.nilIfBlank {
            let filename = Self.scalarString(firstFile["filename"])?.nilIfBlank ?? "成绩单.pdf"
            let filesize = Self.scalarString(firstFile["filesize"]) ?? ""
            let fullURL = loadlink.hasPrefix("http") ? loadlink : "\(Self.baseURL)\(loadlink)"
            return TranscriptDownloadInfo(filename: filename, downloadUrl: fullURL, filesize: filesize)
        }

        if let field7244 = maindata?["field7244"] as? [String: Any],
           let docId = Self.scalarString(field7244["value"])?.nilIfBlank {
            let params2 = json["params"] as? [String: Any]
            let authStr2 = Self.scalarString(params2?["authStr"]) ?? ""
            let authSig2 = Self.scalarString(params2?["authSignatureStr"]) ?? ""
            let docName = Self.scalarString((field7244["specialobj"] as? [String: Any])?["name"])?.nilIfBlank ?? "成绩单.pdf"
            let dlUrl = "\(Self.baseURL)/weaver/weaver.file.FileDownload?fileid=\(docId)&download=1"
                + "&requestid=\(secondResult.requestId)&desrequestid=0"
                + "&authStr=\(authStr2)&authSignatureStr=\(authSig2)"
                + "&f_weaver_belongto_userid=\(userId)&f_weaver_belongto_usertype=0&fromrequest=1"
            return TranscriptDownloadInfo(filename: docName, downloadUrl: dlUrl, filesize: "")
        }

        throw CampusAPIError.service("无法获取下载链接：电子成绩单文件尚未生成。")
    }

    /// Step 7: Download PDF bytes.
    func downloadPdf(url urlString: String) async throws -> Data {
        let _ = try await ensureAuthenticated()
        guard let url = URL(string: urlString) else {
            throw CampusAPIError.service("成绩单下载地址无效。")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("\(Self.baseURL)/spa/workflow/static4form/index.html", forHTTPHeaderField: "Referer")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        if status == 401 || status == 403 {
            cachedUserId = nil
            throw CampusAPIError.loginRequired
        }
        guard (200...299).contains(status) else {
            throw CampusAPIError.service("下载失败（HTTP \(status)）")
        }
        guard !data.isEmpty else {
            throw CampusAPIError.service("下载失败：文件内容为空。")
        }
        if let mime = http?.mimeType?.lowercased(), mime.contains("html") {
            cachedUserId = nil
            throw CampusAPIError.loginRequired
        }
        return data
    }

    // MARK: - HTTP & Parsing Helpers

    private func postFormJSON(path: String, fields: [(String, String)]) async throws -> [String: Any] {
        let text = try await postFormText(path: path, fields: fields)
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("电子凭证接口响应格式异常，请稍后再试。")
        }
        return json
    }

    private func postFormText(path: String, fields: [(String, String)], allowRetry: Bool = true) async throws -> String {
        guard let url = URL(string: "\(Self.baseURL)\(path)") else {
            throw CampusAPIError.service("无效请求地址")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("\(Self.baseURL)/spa/workflow/static4form/index.html", forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        req.httpBody = formEncoded(fields).data(using: .utf8)

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let body = String(data: data, encoding: .utf8) ?? ""
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)

        let looksLikeCasLogin = status == 401
            || status == 403
            || (http?.url?.host?.lowercased().contains("login.xjtu.edu.cn") == true)
            || (trimmed.hasPrefix("<") && (trimmed.contains("login.xjtu.edu.cn") || trimmed.contains("id=\"fm1\"") || trimmed.contains("统一身份认证")))

        if looksLikeCasLogin {
            cachedUserId = nil
            if allowRetry {
                _ = try await ensureAuthenticated(forceRefresh: true)
                return try await postFormText(path: path, fields: fields, allowRetry: false)
            }
            throw CampusAPIError.loginRequired
        }

        if status >= 500 {
            throw CampusAPIError.service("电子凭证系统暂不可用（HTTP \(status)）。")
        }
        guard (200...299).contains(status) else {
            throw CampusAPIError.service("请求失败（HTTP \(status)）")
        }
        return body
    }

    private static func parseTypeOptions(tableInfo: [String: Any]) -> [TranscriptTypeOption] {
        guard let main = tableInfo["main"] as? [String: Any],
              let fieldMap = main["fieldinfomap"] as? [String: Any],
              let field7243 = fieldMap["7243"] as? [String: Any],
              let selectAttr = field7243["selectattr"] as? [String: Any],
              let items = selectAttr["selectitemlist"] as? [[String: Any]] else {
            return []
        }

        return items.compactMap { row in
            guard let name = scalarString(row["selectname"])?.nilIfBlank,
                  let value = intScalar(row["selectvalue"]) else {
                return nil
            }
            let cancel = intScalar(row["cancel"]) ?? 0
            guard cancel != 1 else { return nil }
            return TranscriptTypeOption(id: value, name: name)
        }
    }

    private func formEncoded(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/?:")
        return pairs.map { key, value in
            let ek = (key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)
                .replacingOccurrences(of: "%20", with: "+")
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
                .replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCampusCookies() {
        let all = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !all.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(all))
    }

    private static let todayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func todayCampusString() -> String {
        todayFormatter.string(from: .now)
    }

    private static func scalarString(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intScalar(_ any: Any?) -> Int? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func int64Scalar(_ any: Any?) -> Int64? {
        guard let any, !(any is NSNull) else { return nil }
        if let n = any as? NSNumber { return n.int64Value }
        if let s = any as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

// MARK: - Store

@MainActor
final class DzTranscriptStore: ObservableObject {
    @Published private(set) var typeOptions: [TranscriptTypeOption] = []
    @Published private(set) var formContext: TranscriptFormContext?
    @Published private(set) var isLoading = false
    @Published private(set) var isGenerating = false
    @Published private(set) var progressText: String?
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?
    @Published private(set) var savedFiles: [SavedTranscriptFile] = []
    @Published var previewFile: SavedTranscriptFile?

    let api = DzpzTranscriptAPI()
    private var loadGeneration = 0
    private var sessionGeneration = 0

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    init() {
        reloadSavedFiles()
    }

    func resetForLogout() {
        loadGeneration += 1
        sessionGeneration += 1
        api.resetForLogout()
        typeOptions = []
        formContext = nil
        isLoading = false
        isGenerating = false
        progressText = nil
        requiresLogin = false
        errorMessage = nil
        previewFile = nil
    }

    func loadOptions(force: Bool = false) async {
        if !force && !typeOptions.isEmpty && formContext != nil { return }
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let ctx = try await api.loadCreateForm(workflowId: DzpzTranscriptAPI.undergradWorkflowId)
            guard gen == loadGeneration else { return }
            formContext = ctx
            typeOptions = ctx.typeOptions
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后获取成绩单类型。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func generate(option: TranscriptTypeOption) async {
        guard !isGenerating else { return }
        let sessionGen = sessionGeneration
        isGenerating = true
        errorMessage = nil
        requiresLogin = false
        defer {
            if sessionGen == sessionGeneration {
                isGenerating = false
                progressText = nil
            }
        }

        do {
            progressText = "1/6 读取申请表参数…"
            let ctx: TranscriptFormContext
            if let cached = formContext {
                ctx = cached
            } else {
                let loaded = try await api.loadCreateForm(workflowId: DzpzTranscriptAPI.undergradWorkflowId)
                guard sessionGen == sessionGeneration else { return }
                formContext = loaded
                typeOptions = loaded.typeOptions
                ctx = loaded
            }

            progressText = "2/6 查询学籍与模板信息…"
            let linkage = try await api.getLinkageData(ctx: ctx, typeValue: option.id)
            guard sessionGen == sessionGeneration else { return }

            progressText = "3/6 创建电子凭证申请单…"
            // Clear cached form context immediately before consuming it so mid-workflow failures never reuse a stale token.
            formContext = nil
            let draft = try await api.submitCreate(ctx: ctx, linkage: linkage, typeValue: option.id)
            guard sessionGen == sessionGeneration else { return }

            progressText = "4/6 正在生成官方签章成绩单…"
            try await api.generatePreviewPdf(
                workflowId: ctx.workflowId,
                typeValue: option.id,
                requestId: draft.requestId
            )
            guard sessionGen == sessionGeneration else { return }

            progressText = "5/6 确认签章并获取下载地址…"
            let forwarded = try await api.reloadAndForward(ctx: ctx, firstResult: draft, typeValue: option.id)
            guard sessionGen == sessionGeneration else { return }
            let dl = try await api.getDownloadInfo(secondResult: forwarded)
            guard sessionGen == sessionGeneration else { return }

            progressText = "6/6 下载官方 PDF 文件…"
            let pdfData = try await api.downloadPdf(url: dl.downloadUrl)
            guard sessionGen == sessionGeneration else { return }

            let saved = try savePDF(data: pdfData, optionName: option.name)
            reloadSavedFiles()
            previewFile = saved
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard sessionGen == sessionGeneration else { return }
            requiresLogin = true
            errorMessage = "电子凭证会话已过期，请先完成统一身份认证。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard sessionGen == sessionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func deleteSavedFile(_ file: SavedTranscriptFile) {
        try? FileManager.default.removeItem(at: file.fileURL)
        if previewFile?.id == file.id {
            previewFile = nil
        }
        reloadSavedFiles()
    }

    private func transcriptsDirectory() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Transcripts", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func savePDF(data: Data, optionName: String) throws -> SavedTranscriptFile {
        let invalidChars = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleanedTitle = optionName
            .components(separatedBy: invalidChars)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank ?? "电子成绩单"
        let stamp = Self.stampFormatter.string(from: .now)
        let filename = "\(cleanedTitle)_\(stamp).pdf"
        let destination = transcriptsDirectory().appendingPathComponent(filename)
        try data.write(to: destination, options: .atomic)
        return SavedTranscriptFile(
            id: destination.path,
            title: optionName,
            filename: filename,
            fileURL: destination,
            createdAt: .now,
            byteCount: data.count
        )
    }

    func reloadSavedFiles() {
        let dir = transcriptsDirectory()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            savedFiles = []
            return
        }

        let parsed: [SavedTranscriptFile] = urls.compactMap { url in
            guard url.pathExtension.lowercased() == "pdf" else { return nil }
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
            let created = values?.creationDate ?? values?.contentModificationDate ?? .now
            let size = values?.fileSize ?? 0
            let baseName = url.deletingPathExtension().lastPathComponent
            let title = baseName.components(separatedBy: "_").first?.nilIfBlank ?? baseName
            return SavedTranscriptFile(
                id: url.path,
                title: title,
                filename: url.lastPathComponent,
                fileURL: url,
                createdAt: created,
                byteCount: size
            )
        }
        savedFiles = parsed.sorted { $0.createdAt > $1.createdAt }
    }
}

// MARK: - Views

struct TranscriptGeneratorView: View {
    @ObservedObject var transcriptStore: DzTranscriptStore
    @State private var showPortalWeb = false
    @State private var shareTarget: SavedTranscriptFile?
    @State private var deleteTarget: SavedTranscriptFile?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                if let progress = transcriptStore.progressText, transcriptStore.isGenerating {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在生成官方成绩单")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                        }
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(Color.campusMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .campusCard()
                }

                if transcriptStore.requiresLogin {
                    LoginPrompt(
                        title: "连接统一身份认证",
                        detail: "登录后可直接从电子凭证系统生成带官方电子签章的本科成绩单 PDF。",
                        target: .jwxt
                    )
                }

                if let err = transcriptStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                SectionTitle(title: "可申请成绩单类型", subtitle: "本科生官方电子凭证（workflow 29）")

                if transcriptStore.isLoading && transcriptStore.typeOptions.isEmpty {
                    ProgressView("正在读取成绩单类型…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if transcriptStore.typeOptions.isEmpty {
                    EmptyState(
                        icon: "doc.text.magnifyingglass",
                        title: "暂无可选成绩单类型",
                        detail: "请下拉刷新或先登录统一身份认证；研究生或在读证明请使用下方电子凭证网页。"
                    )
                } else {
                    VStack(spacing: 10) {
                        ForEach(transcriptStore.typeOptions) { option in
                            HStack(spacing: 12) {
                                Image(systemName: "doc.richtext.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.campusPurple)
                                    .frame(width: 40, height: 40)
                                    .background(Color.campusPurple.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(option.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.campusInk)
                                    Text("含校级电子签章 · PDF 格式")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
                                }

                                Spacer()

                                Button {
                                    Task { await transcriptStore.generate(option: option) }
                                } label: {
                                    Text("生成 PDF")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color.campusBlue, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(transcriptStore.isGenerating)
                            }
                            .padding(14)
                            .campusCard()
                        }
                    }
                }

                if !transcriptStore.savedFiles.isEmpty {
                    SectionTitle(title: "已保存的成绩单", subtitle: "本地离线缓存 · 点击预览或导出")
                    VStack(spacing: 10) {
                        ForEach(transcriptStore.savedFiles) { file in
                            HStack(spacing: 12) {
                                Button {
                                    transcriptStore.previewFile = file
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(Color.campusGreen)
                                            .frame(width: 38, height: 38)
                                            .background(Color.campusGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(file.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(Color.campusInk)
                                                .lineLimit(1)
                                            Text("\(file.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(file.formattedSize)")
                                                .font(.caption)
                                                .foregroundStyle(Color.campusMuted)
                                        }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)

                                Button {
                                    shareTarget = file
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Color.campusBlue)
                                        .padding(8)
                                        .background(Color.campusBlue.opacity(0.10), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("分享成绩单")

                                Button {
                                    deleteTarget = file
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.campusOrange)
                                        .padding(8)
                                        .background(Color.campusOrange.opacity(0.10), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("删除已保存成绩单")
                            }
                            .padding(14)
                            .campusCard()
                        }
                    }
                }

                Button {
                    showPortalWeb = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "safari.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.campusBlue)
                            .frame(width: 36, height: 36)
                            .background(Color.campusBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("打开电子凭证网页")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.campusInk)
                            Text("适用于研究生成绩单、在读证明等其他电子凭证")
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusMuted)
                    }
                    .padding(15)
                    .campusCard()
                }
                .buttonStyle(.plain)
            }
            .padding(20)
        }
        .safeRefreshable { await transcriptStore.loadOptions(force: true) }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("电子成绩单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await transcriptStore.loadOptions(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(transcriptStore.isLoading || transcriptStore.isGenerating)
                .accessibilityLabel("刷新成绩单类型")
            }
        }
        .task {
            transcriptStore.reloadSavedFiles()
            await transcriptStore.loadOptions(force: false)
        }
        .sheet(item: $transcriptStore.previewFile) { file in
            TranscriptPdfPreviewSheet(file: file)
        }
        .sheet(item: $shareTarget) { file in
            ActivityShareSheet(activityItems: [file.fileURL])
        }
        .sheet(isPresented: $showPortalWeb) {
            SharedSessionWebSheet(url: DzpzTranscriptAPI.portalURL, title: "电子凭证系统")
        }
        .alert("删除已保存的成绩单？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("取消", role: .cancel) {
                deleteTarget = nil
            }
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    transcriptStore.deleteSavedFile(target)
                }
                deleteTarget = nil
            }
        } message: {
            Text("「\(deleteTarget?.title ?? "")」将从本地移除，需要时可重新生成。")
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("电子成绩单")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("官方电子签章 PDF · 支持在线预览与分享")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.86))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(
                colors: [Color.campusPurple, Color.campusBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }
}

private struct TranscriptPdfPreviewSheet: View {
    let file: SavedTranscriptFile
    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            TranscriptPdfKitView(url: file.fileURL)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(file.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") {
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showShare = true
                        } label: {
                            Label("分享 / 保存", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .sheet(isPresented: $showShare) {
                    ActivityShareSheet(activityItems: [file.fileURL])
                }
        }
    }
}

private struct TranscriptPdfKitView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            uiView.document = PDFDocument(url: url)
        }
    }
}
