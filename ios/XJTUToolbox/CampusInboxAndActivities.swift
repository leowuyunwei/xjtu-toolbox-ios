import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - 1. One-Stop Campus Inbox (`ywtb.xjtu.edu.cn`)

struct CampusInboxMessage: Identifiable, Equatable {
    let id: String
    let source: String
    let title: String
    let body: String
    let timeText: String
    let linkURL: String?
}

struct CampusInboxTodo: Identifiable, Equatable {
    let id: String
    let source: String
    let title: String
    let nodeName: String
    let isOverdue: Bool
    let timeText: String
    let linkURL: String?
}

struct CampusInboxSummary: Equatable {
    var todoCount: Int = 0
    var messageCount: Int = 0
    var venueBookingCount: Int = 0
    var busBookingCount: Int = 0
}

private final class YwtbRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let ticketLock = NSLock()
    private var capturedTicket: String?

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func resetCapturedTicket() {
        ticketLock.lock()
        capturedTicket = nil
        ticketLock.unlock()
    }

    var lastCapturedTicket: String? {
        ticketLock.lock()
        defer { ticketLock.unlock() }
        return capturedTicket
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
            if !incoming.isEmpty {
                cookieJar.setCookies(incoming)
            }
        }
        var next = request
        if let nextURL = next.url {
            if nextURL.host?.lowercased() == "ywtb.xjtu.edu.cn",
               let comps = URLComponents(url: nextURL, resolvingAgainstBaseURL: false),
               let t = comps.queryItems?.first(where: { $0.name == "ticket" })?.value,
               !t.isEmpty {
                ticketLock.lock()
                capturedTicket = t
                ticketLock.unlock()
            }
            if let header = cookieJar.cookieHeaderValue(for: nextURL) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
            }
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, let url = http.url {
            let fields = http.allHeaderFields as? [String: String] ?? [:]
            let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !incoming.isEmpty {
                cookieJar.setCookies(incoming)
            }
        }
        completionHandler(.allow)
    }
}

@MainActor
final class YwtbInboxAPI {
    private static let loginURL = URL(string: "https://login.xjtu.edu.cn/cas/login?service=https%3A%2F%2Fywtb.xjtu.edu.cn%2F%3Fpath%3Dhttps%253A%252F%252Fywtb.xjtu.edu.cn%252Fmain.html%2523%252FIndex")!
    private static let messagesURL = URL(string: "https://message-service.xjtu.edu.cn/center/api/v1/instantMessage/getAppMessageList/new?pageIndex=0&pageSize=30")!
    private static let todosURL = URL(string: "https://transaction.xjtu.edu.cn/ttc/api/ttc/center-list/getToDoList?pageIndex=1&pageSize=30")!
    private static let bookingsURL = URL(string: "https://reservation.xjtu.edu.cn/api/myreservation/my?state=1&useState=0&current=1&size=20")!
    private static let busBookingsURL = URL(string: "https://xjbus.xjtu.edu.cn/api/school/bus/user/pageReservationUsers?status=1&current=1&size=20")!
    private static let transactionAppId = "b125b6f0e46911ebc909e55a42ec966e"

    private let cookieJar = CampusCookieJar()
    private let delegate: YwtbRedirectDelegate
    private let session: URLSession
    private var idToken: String?

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = YwtbRedirectDelegate(cookieJar: cookieJar)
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
        idToken = nil
        cookieJar.clear()
        delegate.resetCapturedTicket()
    }

    func ensureIdToken(force: Bool = false) async throws -> String {
        if !force, let idToken, !idToken.isEmpty {
            return idToken
        }
        await syncCookiesFromSystem()
        if let tok = try await fetchIdTokenOnce() {
            idToken = tok
            persistCampusCookies()
            return tok
        }
        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if let tok = try await fetchIdTokenOnce() {
                idToken = tok
                persistCampusCookies()
                return tok
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func fetchIdTokenOnce() async throws -> String? {
        delegate.resetCapturedTicket()
        var currentURL = Self.loginURL
        for _ in 0..<2 {
            var req = URLRequest(url: currentURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: currentURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            let finalURL = (response as? HTTPURLResponse)?.url ?? currentURL
            let queryTicket = (finalURL.host?.lowercased() == "ywtb.xjtu.edu.cn")
                ? URLComponents(url: finalURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ticket" })?.value
                : nil
            if let jwt = queryTicket?.nilIfBlank ?? delegate.lastCapturedTicket?.nilIfBlank,
               let parsed = Self.extractIdToken(fromJWT: jwt) {
                return parsed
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
                let postTicket = (postURL?.host?.lowercased() == "ywtb.xjtu.edu.cn")
                    ? postURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ticket" })?.value }
                    : nil
                if let jwt = postTicket?.nilIfBlank ?? delegate.lastCapturedTicket?.nilIfBlank,
                   let parsed = Self.extractIdToken(fromJWT: jwt) {
                    return parsed
                }
            }
            currentURL = finalURL
        }
        return nil
    }

    private static func extractIdToken(fromJWT jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64 += String(repeating: "=", count: 4 - rem)
        }
        guard let decoded = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any],
              let idToken = (obj["idToken"] as? String)?.nilIfBlank else {
            return nil
        }
        return idToken
    }

    private func getJSON(url: URL) async throws -> [String: Any] {
        var token = try await ensureIdToken(force: false)
        for attempt in 0..<2 {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue(token, forHTTPHeaderField: "x-id-token")
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: url) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }

            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            let parsedObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let isAuthFail: Bool
            if status == 401 {
                isAuthFail = true
            } else if let obj = parsedObj {
                let code = Self.intVal(obj["code"])
                let msg = (obj["msg"] as? String) ?? (obj["message"] as? String) ?? ""
                isAuthFail = code == 401 || (obj["data"] == nil && (msg.contains("未登录") || msg.contains("登录过期")))
            } else {
                let text = String(data: data, encoding: .utf8) ?? ""
                isAuthFail = text.contains("未登录") || text.contains("登录过期")
            }

            if isAuthFail {
                if attempt == 0 {
                    token = try await ensureIdToken(force: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            }

            guard (200..<300).contains(status), let obj = parsedObj else {
                throw CampusAPIError.invalidResponse("一网通办接口返回 HTTP \(status)")
            }
            return obj
        }
        throw CampusAPIError.loginRequired
    }

    func fetchAll() async throws -> (todos: [CampusInboxTodo], messages: [CampusInboxMessage], venueCount: Int, busCount: Int) {
        _ = try await ensureIdToken(force: false)

        func fetchResult(_ url: URL) async -> Result<[String: Any], Error> {
            do { return .success(try await getJSON(url: url)) }
            catch { return .failure(error) }
        }

        async let todoRes = fetchResult(Self.todosURL)
        async let msgRes = fetchResult(Self.messagesURL)
        async let venueRes = fetchResult(Self.bookingsURL)
        async let busRes = fetchResult(Self.busBookingsURL)

        let results = await [todoRes, msgRes, venueRes, busRes]
        let todoRoot = try? results[0].get()
        let msgRoot = try? results[1].get()
        let venueRoot = try? results[2].get()
        let busRoot = try? results[3].get()

        if todoRoot == nil && msgRoot == nil && venueRoot == nil && busRoot == nil {
            let hasAuthFailure = results.contains { res in
                if case .failure(let err) = res {
                    if case CampusAPIError.loginRequired = err { return true }
                    if case CampusAPIError.authenticationFailure = err { return true }
                }
                return false
            }
            if hasAuthFailure {
                throw CampusAPIError.loginRequired
            }
            throw CampusAPIError.service("暂时无法获取一网通办消息与待办数据，请稍后重试。")
        }

        let todos = todoRoot.map(Self.parseTodos) ?? []
        let messages = msgRoot.map(Self.parseMessages) ?? []
        let venueCount = (venueRoot?["data"] as? [String: Any]).flatMap { Self.intVal($0["total"]) } ?? 0
        let busCount = (busRoot?["data"] as? [String: Any]).flatMap { Self.intVal($0["total"]) } ?? 0
        return (todos, messages, max(0, venueCount), max(0, busCount))
    }

    private static func parseTodos(_ root: [String: Any]) -> [CampusInboxTodo] {
        let items: [[String: Any]]
        if let arr = root["data"] as? [[String: Any]] {
            items = arr
        } else if let d = root["data"] as? [String: Any], let arr = d["items"] as? [[String: Any]] {
            items = arr
        } else {
            items = []
        }

        return items.compactMap { row in
            let title = (row["title"] as? String)?.nilIfBlank
                ?? (row["transactionName"] as? String)?.nilIfBlank
                ?? ""
            guard !title.isEmpty else { return nil }
            let source = (row["appName"] as? String)?.nilIfBlank
                ?? (row["custom1"] as? String)?.nilIfBlank
                ?? "事务中心"
            let node = (row["nodeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let overdue = strScalar(row["timeOut"]) == "true"
            let addTime = (row["addTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let link = ["mHandleUrl", "handleUrl", "mViewUrl", "viewUrl"]
                .compactMap { (row[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { $0.hasPrefix("http") }
            let id = strScalar(row["taskId"])?.nilIfBlank ?? "\(title)@\(addTime)"
            return CampusInboxTodo(
                id: id,
                source: source,
                title: title,
                nodeName: node,
                isOverdue: overdue,
                timeText: String(addTime.prefix(16)),
                linkURL: link
            )
        }
    }

    private static func parseMessages(_ root: [String: Any]) -> [CampusInboxMessage] {
        let rows: [[String: Any]]
        if let arr = root["data"] as? [[String: Any]] {
            rows = arr
        } else if let d = root["data"] as? [String: Any], let list = d["list"] as? [[String: Any]] {
            rows = list
        } else {
            rows = []
        }

        return rows.compactMap { row in
            if strScalar(row["appId"]) == transactionAppId { return nil }
            guard let id = strScalar(row["id"])?.nilIfBlank else { return nil }
            let bodyPlain = LmsTimeFormatter.htmlToPlainText(row["content"] as? String)
            let source = (row["appName"] as? String)?.nilIfBlank ?? "学校通知"
            let title = (row["title"] as? String)?.nilIfBlank ?? source
            let timeRaw = (row["editTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let link = ((row["mobileUrl"] as? String)?.nilIfBlank ?? (row["url"] as? String)?.nilIfBlank)
                .flatMap { $0.hasPrefix("http") ? $0 : nil }
            return CampusInboxMessage(
                id: id,
                source: source,
                title: title,
                body: bodyPlain,
                timeText: String(timeRaw.prefix(16)),
                linkURL: link
            )
        }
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
final class YwtbInboxStore: ObservableObject {
    @Published private(set) var todos: [CampusInboxTodo] = []
    @Published private(set) var messages: [CampusInboxMessage] = []
    @Published private(set) var venueBookingCount = 0
    @Published private(set) var busBookingCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    let api = YwtbInboxAPI()
    private var generation = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        generation += 1
        api.resetForLogout()
        todos = []
        messages = []
        venueBookingCount = 0
        busBookingCount = 0
        isLoading = false
        requiresLogin = false
        errorMessage = nil
    }

    func load(force: Bool = false) async {
        if !force && (!todos.isEmpty || !messages.isEmpty) { return }
        generation += 1
        let gen = generation
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == generation { isLoading = false } }

        do {
            let res = try await api.fetchAll()
            guard gen == generation else { return }
            todos = res.todos
            messages = res.messages
            venueBookingCount = res.venueCount
            busBookingCount = res.busCount
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == generation else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看校园消息与待办。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct CampusInboxView: View {
    @ObservedObject var inboxStore: YwtbInboxStore
    @State private var tabIndex = 0
    @State private var activeLink: InboxWebTarget?

    private struct InboxWebTarget: Identifiable {
        let id = UUID()
        let url: URL
        let title: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                if inboxStore.requiresLogin {
                    LoginPrompt(title: "需要登录校园账号", detail: "请使用学校统一身份认证登录后同步一网通办消息。", target: .jwxt)
                }

                if inboxStore.venueBookingCount > 0 || inboxStore.busBookingCount > 0 {
                    HStack(spacing: 10) {
                        if inboxStore.venueBookingCount > 0 {
                            Label("场馆预约 \(inboxStore.venueBookingCount) 项待使用", systemImage: "sportscourt.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusGreen)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.campusGreen.opacity(0.11), in: Capsule())
                        }
                        if inboxStore.busBookingCount > 0 {
                            Label("校车预约 \(inboxStore.busBookingCount) 项", systemImage: "bus.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusBlue)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.campusBlue.opacity(0.11), in: Capsule())
                        }
                    }
                }

                Picker("消息分类", selection: $tabIndex) {
                    Text("事务待办 (\(inboxStore.todos.count))").tag(0)
                    Text("校园消息 (\(inboxStore.messages.count))").tag(1)
                }
                .pickerStyle(.segmented)

                if let err = inboxStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if inboxStore.isLoading && inboxStore.todos.isEmpty && inboxStore.messages.isEmpty {
                    ProgressView("正在同步一网通办消息与待办…").frame(maxWidth: .infinity).padding(28)
                } else if tabIndex == 0 {
                    if inboxStore.todos.isEmpty {
                        EmptyState(icon: "checkmark.circle", title: "暂无事务中心待办", detail: "有新的审批、填报或确认事项时会出现在这里。")
                    } else {
                        ForEach(inboxStore.todos) { todo in
                            todoCard(todo)
                        }
                    }
                } else {
                    if inboxStore.messages.isEmpty {
                        EmptyState(icon: "tray", title: "暂无校园通知消息", detail: "近期没有新的站内消息通知。")
                    } else {
                        ForEach(inboxStore.messages) { msg in
                            messageCard(msg)
                        }
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await inboxStore.load(force: true)
        }
        .task {
            await inboxStore.load(force: false)
        }
        .sheet(item: $activeLink) { target in
            SharedSessionWebSheet(url: target.url, title: target.title)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校园消息")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await inboxStore.load(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(inboxStore.isLoading)
                .accessibilityLabel("刷新校园消息")
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("一网通办消息与事务中心")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            HStack(alignment: .lastTextBaseline, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(inboxStore.todos.count)")
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("事务待办")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.86))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(inboxStore.messages.count)")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("最近通知")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.86))
                }
                Spacer()
            }
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.campusTeal, Color.campusBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private func todoCard(_ todo: CampusInboxTodo) -> some View {
        Button {
            if let raw = todo.linkURL, let url = URL(string: raw) {
                activeLink = InboxWebTarget(url: url, title: todo.title)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(todo.source)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.campusBlue.opacity(0.11), in: Capsule())
                    if todo.isOverdue {
                        Text("已超时")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.campusOrange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.campusOrange.opacity(0.12), in: Capsule())
                    }
                    Spacer()
                    if todo.linkURL != nil {
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                }
                Text(todo.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                    .multilineTextAlignment(.leading)
                let sub = [todo.nodeName.isEmpty ? nil : todo.nodeName, todo.timeText.isEmpty ? nil : todo.timeText].compactMap { $0 }.joined(separator: " · ")
                if !sub.isEmpty {
                    Text(sub)
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
            }
            .padding(15)
            .campusCard()
        }
        .buttonStyle(.plain)
    }

    private func messageCard(_ msg: CampusInboxMessage) -> some View {
        Button {
            if let raw = msg.linkURL, let url = URL(string: raw) {
                activeLink = InboxWebTarget(url: url, title: msg.title)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(msg.source)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.campusTeal)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.campusTeal.opacity(0.11), in: Capsule())
                    Spacer()
                    if !msg.timeText.isEmpty {
                        Text(msg.timeText)
                            .font(.caption2)
                            .foregroundStyle(Color.campusMuted)
                    }
                }
                Text(msg.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                    .multilineTextAlignment(.leading)
                if !msg.body.isEmpty {
                    Text(msg.body)
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(15)
            .campusCard()
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 2. Smart Community Activities (`ss.xjtu.edu.cn`)

enum SsActivityStatus: String, Equatable {
    case upcoming = "未开始"
    case ongoing = "进行中"
    case ended = "已结束"

    var tint: Color {
        switch self {
        case .upcoming: Color.campusBlue
        case .ongoing: Color.campusGreen
        case .ended: Color.campusMuted
        }
    }
}

enum SsActivitySortOrder: String, CaseIterable, Identifiable {
    case time
    case hot
    case points

    var id: String { rawValue }

    var label: String {
        switch self {
        case .time: "最新时间"
        case .hot: "参与热度"
        case .points: "活动积分"
        }
    }

    var columns: String {
        switch self {
        case .time: "-XC_HDSFKS,+HDKSSJ,-CYRS"
        case .hot: "-CYRS"
        case .points: "-HDZF"
        }
    }
}

enum SsApplyMode: Equatable {
    case oneClick
    case attachment
    case group
}

struct SsActivity: Identifiable, Equatable {
    let id: String
    let title: String
    let type: String
    let org: String
    let start: String
    let end: String
    let status: SsActivityStatus
    let participants: Int
    let points: String
    let nature: String
    let ability: String
    let needApply: Bool?

    private static let groupProofWords = ["讲座", "报告", "分享", "宣讲", "论坛", "沙龙", "交流会", "座谈"]
    var likelyGroupProof: Bool {
        Self.groupProofWords.contains { title.contains($0) }
    }
}

struct SsActivityDetail: Equatable {
    let base: SsActivity
    let contentText: String
    let noticeText: String
    let place: String
    let needApply: Bool
    let applyMode: SsApplyMode
    let applyStart: String
    let applyEnd: String
    let quota: Int?
    let needReview: Bool
    let applied: Bool
    let canCancel: Bool
    let onsiteSignIn: Bool
    let locationRequired: Bool
    let scope: String
    let pointsBreakdown: String
    let explicitTags: [String]
}

struct SsMyApply: Identifiable, Equatable {
    var id: String { "\(activityId)-\(start)" }
    let activityId: String
    let title: String
    let review: String
    let activityStatus: String
    let start: String
}

@MainActor
final class SsActivityAPI {
    private static let host = "ss.xjtu.edu.cn"
    private static let appName = "swmsyxsfzapp"
    private static let appBase = "https://ss.xjtu.edu.cn/xsfw/sys/\(appName)"
    private static let appIndex = "\(appBase)/*default/index.do"
    private static let pubBase = "https://ss.xjtu.edu.cn/xsfw/sys/swpubapp"
    private static let defaultAppId = "6474976736708742"
    private static let appIdRegex = try? NSRegularExpression(pattern: #"APPID\s*:\s*"(\d+)""#)

    private let cookieJar = CampusCookieJar()
    private let redirectDelegate: CampusRedirectDelegate
    private let session: URLSession
    private var hasSession = false

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = CampusRedirectDelegate(cookieJar: cookieJar)
        self.redirectDelegate = del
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
        hasSession = false
        cookieJar.clear()
    }

    func ensureSession(force: Bool = false) async throws {
        if hasSession && !force { return }
        await syncCookiesFromSystem()

        if try await establishRoleSessionOnce() {
            hasSession = true
            persistCookies()
            return
        }

        if await onAttemptSilentCasRenewal?() == true {
            await syncCookiesFromSystem()
            if try await establishRoleSessionOnce() {
                hasSession = true
                persistCookies()
                return
            }
        }
        throw CampusAPIError.loginRequired
    }

    private func establishRoleSessionOnce() async throws -> Bool {
        guard let indexURL = URL(string: Self.appIndex) else { return false }
        var currentURL = indexURL
        var indexHTML: String?

        for _ in 0..<2 {
            var req = URLRequest(url: currentURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: currentURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            let finalURL = (response as? HTTPURLResponse)?.url ?? currentURL
            let host = finalURL.host?.lowercased() ?? ""
            let body = String(data: data, encoding: .utf8) ?? ""

            if host == "login.xjtu.edu.cn" {
                if !CasLoginPages.extractHiddenInput(body, name: "execution").isEmpty {
                    return false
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
                    let (postData, postResp) = try await session.data(for: post)
                    if ((postResp as? HTTPURLResponse)?.url?.host?.lowercased() ?? "") == Self.host {
                        indexHTML = String(data: postData, encoding: .utf8)
                        break
                    }
                }
                return false
            }

            if host == Self.host {
                indexHTML = body
                break
            }
            currentURL = finalURL
        }

        guard let html = indexHTML else { return false }
        let appId = extractAppId(from: html) ?? Self.defaultAppId
        let appJSON = "{\"APPID\":\"\(appId)\",\"APPNAME\":\"\(Self.appName)\"}"
        _ = try? await postRoleHelper(urlString: "\(Self.pubBase)/MobileCommon/getSelRoleConfig.do", dataParam: appJSON)
        let menuOK = try await postRoleHelper(urlString: "\(Self.pubBase)/MobileCommon/getMenuInfo.do", dataParam: appJSON)
        return menuOK
    }

    private func postRoleHelper(urlString: String, dataParam: String) async throws -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpBody = formEncoded(["data": dataParam]).data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue(Self.appIndex, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200,
              http?.url?.host?.lowercased() == Self.host,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Self.strScalar(root["code"]) == "0" else {
            return false
        }
        return true
    }

    private func call(path: String, params: [String: Any]) async throws -> Any? {
        try await ensureSession(force: false)
        let jsonData = try JSONSerialization.data(withJSONObject: params)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"

        for attempt in 0..<2 {
            guard let url = URL(string: "\(Self.appBase)/\(path)") else {
                throw CampusAPIError.invalidResponse("智慧社区接口地址无效。")
            }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.httpBody = formEncoded(["data": jsonStr]).data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            req.setValue(Self.appIndex, forHTTPHeaderField: "Referer")
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: url) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }

            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let host = http?.url?.host?.lowercased() ?? ""
            let ctype = http?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""

            let authFail = status == 401 || status == 403
                || host == "login.xjtu.edu.cn"
                || (path.contains("Controller") && ctype.contains("text/html"))
            if authFail {
                if attempt == 0 {
                    hasSession = false
                    try await ensureSession(force: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            }

            guard status < 400 else {
                throw CampusAPIError.service("智慧社区返回 HTTP \(status)")
            }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CampusAPIError.invalidResponse("智慧社区返回数据格式异常。")
            }
            if Self.strScalar(root["code"]) != "0" {
                let msg = (root["msg"] as? String)?.nilIfBlank ?? "智慧社区请求失败"
                throw CampusAPIError.service(msg)
            }
            persistCookies()
            return root["data"]
        }
        throw CampusAPIError.loginRequired
    }

    func fetchList(keyword: String, order: SsActivitySortOrder, page: Int, pageSize: Int = 20) async throws -> [SsActivity] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let querySetting: String
        if trimmed.isEmpty {
            querySetting = "[]"
        } else {
            let obj = [[["name": "HDMC", "value": trimmed, "builder": "include", "linkOpt": "AND"]]]
            let qd = try JSONSerialization.data(withJSONObject: obj)
            querySetting = String(data: qd, encoding: .utf8) ?? "[]"
        }
        let data = try await call(path: "ykHdController/getActivityList.do", params: [
            "querySetting": querySetting,
            "orderColumns": order.columns,
            "pageNumber": page,
            "pageSize": pageSize
        ])
        return Self.extractRows(from: data).compactMap(Self.parseActivity)
    }

    func fetchDetail(id: String) async throws -> SsActivityDetail {
        let data = try await call(path: "ykHdController/getActivityDetail.do", params: ["HDDM": id])
        guard let row = Self.extractSingle(from: data), let base = Self.parseActivity(row) else {
            throw CampusAPIError.service("未找到该活动详情。")
        }
        let contentHtml = (row["HDNR"] as? String) ?? ""
        let noticeHtml = (row["HDXZ"] as? String) ?? ""
        let contentText = LmsTimeFormatter.htmlToPlainText(contentHtml)
        let noticeText = LmsTimeFormatter.htmlToPlainText(noticeHtml)
        let compactSearch = (contentText + "|" + noticeText).components(separatedBy: .whitespacesAndNewlines).joined()
        let explicitTags = ["集体活动", "校级活动", "院级活动"].filter { compactSearch.contains($0) }

        let place = [(row["JBDD_DISPLAY"] as? String)?.nilIfBlank, (row["XXDD"] as? String)?.nilIfBlank]
            .compactMap { $0 }.joined(separator: " ")

        let applyMode: SsApplyMode = {
            switch Self.strScalar(row["BMFS"]) {
            case "2": return .attachment
            case "3": return .group
            default: return .oneClick
            }
        }()

        let pointsBreakdown = [("浏览", "LLF"), ("报名", "BMF"), ("签到", "QDF"), ("机动", "JDF")]
            .compactMap { label, key -> String? in
                guard let v = Self.strScalar(row[key])?.nilIfBlank, v != "0" else { return nil }
                return "\(label) \(v)"
            }.joined(separator: " · ")

        let hasApply = Self.flagVal(row["HASAPPLY"])
        let needApply = Self.flagVal(row["SFXYBM"])
        let canCancel = hasApply && needApply && Self.flagVal(row["SFZBMSJN"])
            && (!Self.flagVal(row["SFZQDSJN"]) || (Self.flagVal(row["SFXCQD"]) && Self.strScalar(row["YZMZT"]) == "1"))

        return SsActivityDetail(
            base: base,
            contentText: contentText,
            noticeText: noticeText,
            place: place,
            needApply: needApply,
            applyMode: applyMode,
            applyStart: Self.strScalar(row["BMKSSJ"]) ?? "",
            applyEnd: Self.strScalar(row["BMJSSJ"]) ?? "",
            quota: Self.intVal(row["BMXZRS"]).flatMap { $0 > 0 ? $0 : nil },
            needReview: Self.flagVal(row["BMSH"]),
            applied: hasApply,
            canCancel: canCancel,
            onsiteSignIn: Self.flagVal(row["SFXCQD"]),
            locationRequired: Self.flagVal(row["SFDW"]),
            scope: (row["FBFW_DISPLAY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            pointsBreakdown: pointsBreakdown,
            explicitTags: explicitTags
        )
    }

    func apply(id: String) async throws {
        let params: [String: Any] = ["HDDM": id]
        _ = try await call(path: "hdController/checkCurUserApply.do", params: params)
        _ = try await call(path: "hdController/saveActivityApply.do", params: params)
    }

    func cancelApply(id: String) async throws {
        _ = try await call(path: "ykHdController/cancelBm.do", params: ["HDDM": id])
    }

    func signIn(id: String, code: String) async throws {
        _ = try await call(path: "ykHdController/saveCcQdqt.do", params: [
            "HDDM": id,
            "YZM": code.trimmingCharacters(in: .whitespacesAndNewlines)
        ])
    }

    func fetchMyApplies() async throws -> [SsMyApply] {
        let data = try await call(path: "myInfoController/getWdbmInfo.do", params: [
            "PAGENUM": 1,
            "PAGESIZE": 40,
            "querySetting": "[]"
        ])
        return Self.extractRows(from: data).compactMap { row in
            guard let id = Self.strScalar(row["HDDM"])?.nilIfBlank else { return nil }
            let shztDisplay = (row["SHZT_DISPLAY"] as? String)?.nilIfBlank
            let shztRaw = Self.strScalar(row["SHZT"]) ?? ""
            let review = shztDisplay ?? (shztRaw.isEmpty ? "" : (shztRaw == "99" ? "已通过" : "审核中"))
            let z = Self.strScalar(row["HDZT"]) ?? ""
            let statusLabel: String
            switch z {
            case "1": statusLabel = SsActivityStatus.upcoming.rawValue
            case "2": statusLabel = SsActivityStatus.ongoing.rawValue
            default: statusLabel = Self.parseStatus(z).rawValue
            }
            return SsMyApply(
                activityId: id,
                title: (row["HDMC"] as? String)?.nilIfBlank ?? "校园活动",
                review: review,
                activityStatus: statusLabel,
                start: Self.strScalar(row["HDKSSJ"])?.nilIfBlank ?? Self.strScalar(row["HDRQ"]) ?? ""
            )
        }
    }

    // MARK: - Helpers

    private func extractAppId(from html: String) -> String? {
        guard let regex = Self.appIdRegex else { return nil }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let idRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[idRange])
    }

    private static func parseActivity(_ row: [String: Any]) -> SsActivity? {
        guard let id = strScalar(row["HDDM"])?.nilIfBlank,
              let title = (row["HDMC"] as? String)?.nilIfBlank else { return nil }
        let needApplyRaw = strScalar(row["SFXYBM"])?.nilIfBlank
        return SsActivity(
            id: id,
            title: title,
            type: (row["HDLX_DISPLAY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            org: (row["SSBM_DISPLAY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            start: strScalar(row["HDKSSJ"])?.nilIfBlank ?? strScalar(row["HDRQ"]) ?? "",
            end: strScalar(row["HDJSSJ"]) ?? "",
            status: parseStatus(strScalar(row["HDZT"]) ?? ""),
            participants: intVal(row["CYRS"]) ?? 0,
            points: strScalar(row["HDZF"]) ?? "",
            nature: (row["KCXZ_DISPLAY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            ability: (row["SYNLDM_DISPLAY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            needApply: needApplyRaw.map { $0 == "1" }
        )
    }

    private static func parseStatus(_ code: String) -> SsActivityStatus {
        switch code.uppercased() {
        case "JXZ": return .ongoing
        case "YJS": return .ended
        default:
            if !code.isEmpty && code.allSatisfy(\.isNumber) && code != "1" && code != "2" {
                return .ended
            }
            return .upcoming
        }
    }

    private static func extractRows(from data: Any?) -> [[String: Any]] {
        if let arr = data as? [[String: Any]] { return arr }
        if let dict = data as? [String: Any] {
            if let rows = dict["rows"] as? [[String: Any]] { return rows }
            for val in dict.values {
                if let arr = val as? [[String: Any]] { return arr }
            }
        }
        return []
    }

    private static func extractSingle(from data: Any?) -> [String: Any]? {
        if let dict = data as? [String: Any] {
            if dict["HDDM"] != nil || dict["HDMC"] != nil { return dict }
            if let first = extractRows(from: dict).first { return first }
            for val in dict.values {
                if let obj = val as? [String: Any] { return obj }
            }
        }
        if let arr = data as? [[String: Any]] { return arr.first }
        return nil
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCookies() {
        let ss = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !ss.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(ss))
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

    private static func flagVal(_ any: Any?) -> Bool {
        let s = (strScalar(any) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["1", "true", "是", "y", "yes"].contains(s)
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
final class SsActivityStore: ObservableObject {
    @Published private(set) var activities: [SsActivity] = []
    @Published private(set) var myApplies: [SsMyApply] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var hasMore = true
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    @Published var keyword = ""
    @Published var sortOrder: SsActivitySortOrder = .time
    @Published var onlyGroupProof = false

    let api = SsActivityAPI()
    private var currentPage = 1
    private var generation = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    var displayedActivities: [SsActivity] {
        if onlyGroupProof {
            return activities.filter { $0.likelyGroupProof && $0.status != .ended }
        }
        return activities
    }

    func resetForLogout() {
        generation += 1
        api.resetForLogout()
        activities = []
        myApplies = []
        currentPage = 1
        hasMore = true
        isLoading = false
        isLoadingMore = false
        requiresLogin = false
        errorMessage = nil
    }

    func loadActivities(reset: Bool = true) async {
        generation += 1
        let gen = generation
        if reset {
            currentPage = 1
            isLoading = true
        } else {
            isLoadingMore = true
        }
        errorMessage = nil
        requiresLogin = false
        defer {
            if gen == generation {
                isLoading = false
                isLoadingMore = false
            }
        }

        let targetPage = reset ? 1 : currentPage + 1
        do {
            let fetched = try await api.fetchList(keyword: keyword, order: sortOrder, page: targetPage, pageSize: 20)
            guard gen == generation else { return }
            hasMore = fetched.count >= 20
            currentPage = targetPage
            if reset {
                activities = fetched
            } else {
                var seen = Set(activities.map(\.id))
                for item in fetched where seen.insert(item.id).inserted {
                    activities.append(item)
                }
            }
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == generation else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后浏览智慧社区活动。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadMyApplies() async {
        generation += 1
        let gen = generation
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == generation { isLoading = false } }

        do {
            let list = try await api.fetchMyApplies()
            guard gen == generation else { return }
            myApplies = list
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == generation else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查看我的报名。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct CampusActivitiesView: View {
    @ObservedObject var activityStore: SsActivityStore
    @State private var tabIndex = 0
    @State private var selectedActivityId: String?
    @State private var showWebPortal = false

    private static let ssWebURL = URL(string: "https://ss.xjtu.edu.cn/xsfw/sys/swmsyxsfzapp/*default/index.do")!

    private struct SelectedId: Identifiable {
        let id: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("视图", selection: $tabIndex) {
                    Text("活动广场").tag(0)
                    Text("我的报名 (\(activityStore.myApplies.count))").tag(1)
                }
                .pickerStyle(.segmented)
                .onChange(of: tabIndex) { _, newTab in
                    if newTab == 1 && activityStore.myApplies.isEmpty {
                        Task { await activityStore.loadMyApplies() }
                    }
                }

                if activityStore.requiresLogin {
                    LoginPrompt(title: "需要登录校园账号", detail: "请使用学校统一身份认证登录后访问智慧社区活动。", target: .jwxt)
                }

                if let err = activityStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if tabIndex == 0 {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                TextField("搜索活动名称（如：讲座、志愿、沙龙）", text: $activityStore.keyword)
                                    .submitLabel(.search)
                                    .onSubmit {
                                        Task { await activityStore.loadActivities(reset: true) }
                                    }
                                if !activityStore.keyword.isEmpty {
                                    Button {
                                        activityStore.keyword = ""
                                        Task { await activityStore.loadActivities(reset: true) }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("清空搜索词")
                                }
                            }
                            .padding(10)
                            .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
                            Button {
                                Task { await activityStore.loadActivities(reset: true) }
                            } label: {
                                Text("搜索")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(Color.campusBlue, in: Capsule())
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(SsActivitySortOrder.allCases) { ord in
                                    let active = activityStore.sortOrder == ord
                                    Button {
                                        activityStore.sortOrder = ord
                                        Task { await activityStore.loadActivities(reset: true) }
                                    } label: {
                                        Text(ord.label)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(active ? Color.white : Color.campusInk)
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 6)
                                            .background(active ? Color.campusBlue : Color.campusCanvas, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    activityStore.onlyGroupProof.toggle()
                                } label: {
                                    Text("仅看讲座/报告类")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(activityStore.onlyGroupProof ? Color.white : Color.campusTeal)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(activityStore.onlyGroupProof ? Color.campusTeal : Color.campusTeal.opacity(0.11), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                    .campusCard()

                    if activityStore.isLoading && activityStore.activities.isEmpty {
                        ProgressView("正在同步校园活动…").frame(maxWidth: .infinity).padding(28)
                    } else if activityStore.displayedActivities.isEmpty {
                        EmptyState(icon: "sparkles", title: "暂无匹配活动", detail: "换个搜索词或取消筛选条件试试看。")
                    } else {
                        ForEach(activityStore.displayedActivities) { act in
                            Button {
                                selectedActivityId = act.id
                            } label: {
                                activityCard(act)
                            }
                            .buttonStyle(.plain)
                        }

                        if activityStore.hasMore && !activityStore.onlyGroupProof {
                            Button {
                                Task { await activityStore.loadActivities(reset: false) }
                            } label: {
                                HStack(spacing: 8) {
                                    if activityStore.isLoadingMore { ProgressView().controlSize(.small) }
                                    Text(activityStore.isLoadingMore ? "正在加载…" : "加载更多活动")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(Color.campusBlue)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.campusBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .disabled(activityStore.isLoadingMore)
                        }
                    }
                } else {
                    if activityStore.isLoading && activityStore.myApplies.isEmpty {
                        ProgressView("正在读取我的报名…").frame(maxWidth: .infinity).padding(28)
                    } else if activityStore.myApplies.isEmpty {
                        EmptyState(icon: "ticket", title: "暂无报名记录", detail: "在活动广场报名后将显示在这里。")
                    } else {
                        ForEach(activityStore.myApplies) { item in
                            Button {
                                selectedActivityId = item.activityId
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(item.activityStatus)
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(Color.campusBlue)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.campusBlue.opacity(0.11), in: Capsule())
                                        if !item.review.isEmpty {
                                            Text(item.review)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(item.review.contains("通过") ? Color.campusGreen : Color.campusOrange)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background((item.review.contains("通过") ? Color.campusGreen : Color.campusOrange).opacity(0.12), in: Capsule())
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                    Text(item.title)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.campusInk)
                                        .multilineTextAlignment(.leading)
                                    if !item.start.isEmpty {
                                        Text("开始时间：\(item.start)")
                                            .font(.caption2)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                }
                                .padding(15)
                                .campusCard()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            if tabIndex == 0 {
                await activityStore.loadActivities(reset: true)
            } else {
                await activityStore.loadMyApplies()
            }
        }
        .task {
            if activityStore.activities.isEmpty {
                await activityStore.loadActivities(reset: true)
            }
        }
        .sheet(item: Binding(
            get: { selectedActivityId.map { SelectedId(id: $0) } },
            set: { if $0 == nil { selectedActivityId = nil } }
        )) { sel in
            SsActivityDetailSheet(activityId: sel.id, activityStore: activityStore)
        }
        .sheet(isPresented: $showWebPortal) {
            SharedSessionWebSheet(url: Self.ssWebURL, title: "智慧社区（网页）")
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("校园活动")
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

    private func activityCard(_ act: SsActivity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(act.status.rawValue)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(act.status.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(act.status.tint.opacity(0.11), in: Capsule())
                if !act.type.isEmpty {
                    Text(act.type)
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
                if !act.points.isEmpty {
                    Text("\(act.points) 分")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.campusPurple)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.campusPurple.opacity(0.10), in: Capsule())
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Color.campusMuted)
            }

            Text(act.title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.campusInk)
                .multilineTextAlignment(.leading)

            let meta = [act.org.isEmpty ? nil : act.org, act.start.isEmpty ? nil : act.start, "\(act.participants) 人报名"]
                .compactMap { $0 }.joined(separator: " · ")
            Text(meta)
                .font(.caption2)
                .foregroundStyle(Color.campusMuted)
                .lineLimit(2)
        }
        .padding(15)
        .campusCard()
    }
}

private struct SsActivityDetailSheet: View {
    let activityId: String
    @ObservedObject var activityStore: SsActivityStore
    @Environment(\.dismiss) private var dismiss

    @State private var detail: SsActivityDetail?
    @State private var isLoading = true
    @State private var isActionRunning = false
    @State private var errorMessage: String?
    @State private var feedbackMessage: String?
    @State private var showSignInAlert = false
    @State private var showCancelConfirm = false
    @State private var signInCode = ""
    @State private var showWebPortal = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let feedbackMessage {
                        InlineMessage(text: feedbackMessage, icon: "checkmark.circle.fill")
                    }
                    if let errorMessage {
                        InlineMessage(text: errorMessage, icon: "exclamationmark.triangle.fill")
                    }

                    if isLoading && detail == nil {
                        ProgressView("正在加载活动详情…").frame(maxWidth: .infinity).padding(36)
                    } else if let d = detail {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(d.base.status.rawValue)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.22), in: Capsule())
                                if d.applied {
                                    Text("已报名")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.28), in: Capsule())
                                }
                                ForEach(d.explicitTags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.20), in: Capsule())
                                }
                            }
                            Text(d.base.title)
                                .font(.title3.bold())
                            if !d.base.org.isEmpty {
                                Text("主办：\(d.base.org)")
                                    .font(.caption)
                                    .foregroundStyle(Color.white.opacity(0.9))
                            }
                        }
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(
                            LinearGradient(
                                colors: [Color.campusBlue, Color.campusTeal],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: 20)
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            infoLine(label: "活动时间", val: [d.base.start, d.base.end].filter { !$0.isEmpty }.joined(separator: " 至 "))
                            if !d.place.isEmpty { infoLine(label: "活动地点", val: d.place) }
                            if !d.applyStart.isEmpty || !d.applyEnd.isEmpty {
                                infoLine(label: "报名时段", val: "\(d.applyStart) ~ \(d.applyEnd)")
                            }
                            if let quota = d.quota {
                                infoLine(label: "名额人数", val: "\(d.base.participants) / \(quota)")
                            }
                            if !d.pointsBreakdown.isEmpty {
                                infoLine(label: "积分构成", val: d.pointsBreakdown)
                            }
                        }
                        .padding(15)
                        .campusCard()

                        actionControls(d)

                        if !d.contentText.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("活动内容")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text(d.contentText)
                                    .font(.caption)
                                    .foregroundStyle(Color.campusInk.opacity(0.9))
                                    .lineSpacing(4)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(15)
                            .campusCard()
                        }

                        if !d.noticeText.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("报名须知")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.campusInk)
                                Text(d.noticeText)
                                    .font(.caption)
                                    .foregroundStyle(Color.campusMuted)
                                    .lineSpacing(4)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(15)
                            .campusCard()
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("活动详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await reloadDetail()
            }
            .alert("现场签到 / 签退", isPresented: $showSignInAlert) {
                TextField("输入 6 位签到验证码", text: $signInCode)
                Button("取消", role: .cancel) {}
                Button("提交签到") {
                    Task { await runSignIn() }
                }
            } message: {
                Text(detail?.locationRequired == true ? "提示：该活动可能需要现场定位验证，如验证码签到不通过可切换网页办理。" : "请输入活动现场公布的签到验证码。")
            }
            .alert("确认取消报名？", isPresented: $showCancelConfirm) {
                Button("保留报名", role: .cancel) {}
                Button("确认取消", role: .destructive) {
                    Task { await runCancel() }
                }
            } message: {
                Text("取消「\(detail?.base.title ?? "")」后，若名额已满可能无法重新报名。")
            }
            .sheet(isPresented: $showWebPortal) {
                if let url = URL(string: "https://ss.xjtu.edu.cn/xsfw/sys/swmsyxsfzapp/*default/index.do") {
                    SharedSessionWebSheet(url: url, title: "智慧社区（网页）")
                }
            }
        }
    }

    @ViewBuilder
    private func actionControls(_ d: SsActivityDetail) -> some View {
        HStack(spacing: 10) {
            if d.needApply && !d.applied && d.base.status != .ended {
                if d.applyMode == .oneClick {
                    Button {
                        Task { await runApply() }
                    } label: {
                        Label("一键报名", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.campusBlue, in: Capsule())
                    }
                    .disabled(isActionRunning)
                } else {
                    Button {
                        showWebPortal = true
                    } label: {
                        Label(d.applyMode == .group ? "团体报名（网页）" : "附件报名（网页）", systemImage: "safari")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.campusBlue, in: Capsule())
                    }
                }
            }

            if d.applied && d.onsiteSignIn && d.base.status == .ongoing {
                Button {
                    signInCode = ""
                    showSignInAlert = true
                } label: {
                    Label("验证码签到", systemImage: "qrcode.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.campusGreen, in: Capsule())
                }
                .disabled(isActionRunning)
            }

            if d.canCancel {
                Button {
                    showCancelConfirm = true
                } label: {
                    Text("取消报名")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusOrange)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color.campusOrange.opacity(0.12), in: Capsule())
                }
                .disabled(isActionRunning)
            }
        }
    }

    private func infoLine(label: String, val: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
                .frame(width: 60, alignment: .leading)
            Text(val)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.campusInk)
            Spacer(minLength: 0)
        }
    }

    private func reloadDetail() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await activityStore.api.fetchDetail(id: activityId)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runApply() async {
        guard !isActionRunning else { return }
        isActionRunning = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isActionRunning = false }
        do {
            try await activityStore.api.apply(id: activityId)
            guard !Task.isCancelled else { return }
            feedbackMessage = "报名成功"
            await reloadDetail()
            guard !Task.isCancelled else { return }
            await activityStore.loadMyApplies()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func runCancel() async {
        guard !isActionRunning else { return }
        isActionRunning = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isActionRunning = false }
        do {
            try await activityStore.api.cancelApply(id: activityId)
            guard !Task.isCancelled else { return }
            feedbackMessage = "已取消报名"
            await reloadDetail()
            guard !Task.isCancelled else { return }
            await activityStore.loadMyApplies()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func runSignIn() async {
        guard !isActionRunning else { return }
        let code = signInCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            errorMessage = "请输入现场签到验证码。"
            return
        }
        isActionRunning = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isActionRunning = false }
        do {
            try await activityStore.api.signIn(id: activityId, code: code)
            guard !Task.isCancelled else { return }
            feedbackMessage = "签到成功"
            await reloadDetail()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
