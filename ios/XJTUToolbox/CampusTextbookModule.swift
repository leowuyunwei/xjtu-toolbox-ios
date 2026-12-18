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

// MARK: - Textbook Center Models (`jiaocai.lib.xjtu.edu.cn`)

struct TextbookField: Identifiable, Equatable {
    var id: String { "\(key)=\(value)" }
    let key: String
    let value: String
}

struct TextbookItem: Identifiable, Equatable {
    let id: String
    let appId: Int
    let engineInstanceId: Int
    let title: String
    let author: String
    let summary: String
    var ssno: String?
    let fields: [TextbookField]
}

// MARK: - Redirect & Cookie Delegate

private final class TextbookRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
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
        if let nextURL = next.url,
           let header = cookieJar.cookieHeaderValue(for: nextURL) {
            next.setValue(header, forHTTPHeaderField: "Cookie")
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
        let fields = http.allHeaderFields as? [String: String] ?? [:]
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        if !incoming.isEmpty {
            cookieJar.setCookies(incoming)
        }
    }
}

// MARK: - Textbook API (`jiaocai.lib.xjtu.edu.cn`)

@MainActor
final class CampusTextbookAPI {
    static let portalURL = URL(string: "https://jiaocai.lib.xjtu.edu.cn/")!
    private static let baseURL = "https://jiaocai.lib.xjtu.edu.cn"
    private static let readerBaseURL = "https://jiaocai1.lib.xjtu.edu.cn"
    private static let fid = "17071"
    private static let pageId = "13858"
    private static let searchId = "10700"
    private static let allowedPortalHosts: Set<String> = [
        "jiaocai.lib.xjtu.edu.cn",
        "jiaocai1.lib.xjtu.edu.cn",
        "login.xjtu.edu.cn"
    ]

    private static let logoutRegex = try? NSRegularExpression(pattern: #"var\s+logoutUrl\s*=\s*"([^"]+)""#)
    private static let unicodeRegex = try? NSRegularExpression(pattern: #"\\u([0-9a-fA-F]{4})"#)
    private static let ssnoRegex = try? NSRegularExpression(pattern: #"jiaocai1\.lib\.xjtu\.edu\.cn[^"'<>\s]*?[?&]ssno=(\d+)"#)

    private let cookieJar = CampusCookieJar()
    private let delegate: TextbookRedirectDelegate
    private let session: URLSession
    private var usingWebVPN = false

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = TextbookRedirectDelegate(cookieJar: cookieJar)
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
        cookieJar.clear()
    }

    // MARK: - Search & Reader Resolution

    func search(keyword: String, page: Int = 1, pageSize: Int = 20) async throws -> [TextbookItem] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        let urlString = "\(Self.baseURL)/engine2/search/search-list"
            + "?wfwfid=\(Self.fid)"
            + "&keyWord=\(encoded)"
            + "&pageIndex=\(max(1, page))"
            + "&pageSize=\(pageSize)"
            + "&pageId=\(Self.pageId)"
            + "&searchStrategy=0"
            + "&searchId=\(Self.searchId)"

        let body = try await getWithPortalRedirect(urlString: urlString)
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("教材系统响应格式异常，请稍后再试。")
        }

        let dataObj = json["data"] as? [String: Any]
        let list = (dataObj?["dataList"] as? [[String: Any]]) ?? []

        return list.compactMap { row in
            guard let id = Self.scalarString(row["id"])?.nilIfBlank else { return nil }
            let appId = Self.intScalar(row["appId"]) ?? 0
            let engineId = Self.intScalar(row["engineInstanceId"]) ?? 0
            let rawTitle = Self.scalarString(row["title"]) ?? ""
            let title = Self.stripHTML(rawTitle).nilIfBlank ?? "未命名教材"
            let author = Self.scalarString(row["author"]) ?? ""
            let rawContent = Self.scalarString(row["content"]) ?? ""
            let summary = Self.plainText(rawContent)
            let ssno = Self.extractSsno(from: rawContent)
            let fields = Self.parseFields(from: rawContent)
            return TextbookItem(
                id: id,
                appId: appId,
                engineInstanceId: engineId,
                title: title,
                author: author,
                summary: summary,
                ssno: ssno,
                fields: fields
            )
        }
    }

    func fetchSsno(for book: TextbookItem) async throws -> String? {
        guard let numericId = book.id.split(separator: "_").last.map(String.init)?.nilIfBlank else {
            return book.ssno
        }
        let detailURL = "\(Self.baseURL)/engine2/d/\(numericId)/\(book.engineInstanceId)/0/\(book.appId)"
            + "?pageId=\(Self.pageId)&engineInstanceId=\(book.engineInstanceId)"
        let html = try await getWithPortalRedirect(urlString: detailURL)
        return Self.extractSsno(from: html) ?? book.ssno
    }

    func readerURL(for book: TextbookItem, resolvedSsno: String?) -> URL {
        if let ssno = resolvedSsno?.nilIfBlank ?? book.ssno?.nilIfBlank {
            let plain = "\(Self.readerBaseURL)/front/reader/goRead?ssno=\(ssno)"
            let target = usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
            if let url = URL(string: target) { return url }
        }
        let numericId = book.id.split(separator: "_").last.map(String.init) ?? book.id
        let fallbackPlain = "\(Self.baseURL)/engine2/d/\(numericId)/\(book.engineInstanceId)/0/\(book.appId)?pageId=\(Self.pageId)&engineInstanceId=\(book.engineInstanceId)"
        let fallbackTarget = usingWebVPN ? WebVPNCodec.toVpnURL(fallbackPlain) : fallbackPlain
        return URL(string: fallbackTarget) ?? Self.portalURL
    }

    // MARK: - Portal Redirect Chain (`PortalRedirect.kt`)

    private func getWithPortalRedirect(urlString: String) async throws -> String {
        await syncCookiesFromSystem()
        var didTryRenewal = false

        while true {
            do {
                var body = try await rawGET(urlString: urlString)
                var round = 0
                while Self.needsPortalLogin(body) && round < 3 {
                    round += 1
                    let ok = await followPortalChain(startPage: body)
                    if !ok { break }
                    body = try await rawGET(urlString: urlString)
                }

                if Self.needsPortalLogin(body) || Self.looksLikeCasForm(body) {
                    if !didTryRenewal, await onAttemptSilentCasRenewal?() == true {
                        didTryRenewal = true
                        await syncCookiesFromSystem()
                        continue
                    }
                    throw CampusAPIError.loginRequired
                }

                persistCampusCookies()
                return body
            } catch CampusAPIError.loginRequired {
                if !didTryRenewal, await onAttemptSilentCasRenewal?() == true {
                    didTryRenewal = true
                    await syncCookiesFromSystem()
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    private func followPortalChain(startPage: String) async -> Bool {
        var page = startPage
        var seen = Set<String>()
        for _ in 0..<5 {
            guard let next = Self.nextPortalHop(from: page) else {
                return true
            }
            guard seen.insert(next).inserted else {
                return false
            }
            guard let fetched = try? await rawGET(urlString: next) else {
                return false
            }
            page = fetched
        }
        return false
    }

    private func rawGET(urlString: String) async throws -> String {
        let targetString = usingWebVPN ? WebVPNCodec.toVpnURL(urlString) : urlString
        guard let url = URL(string: targetString) else {
            throw CampusAPIError.service("教材系统请求地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "GET"
        req.setValue(usingWebVPN ? WebVPNCodec.toVpnURL("\(Self.baseURL)/") : "\(Self.baseURL)/", forHTTPHeaderField: "Referer")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            if status == 401 || status == 403 {
                throw CampusAPIError.loginRequired
            }
            if status >= 500 {
                throw CampusAPIError.service("教材系统暂不可用（HTTP \(status)）")
            }
            return String(data: data, encoding: .utf8) ?? ""
        } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
            usingWebVPN = true
            return try await rawGET(urlString: urlString)
        }
    }

    // MARK: - Parsing Helpers

    private static func needsPortalLogin(_ body: String) -> Bool {
        guard let regex = logoutRegex else { return false }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        return regex.firstMatch(in: body, range: range) != nil
    }

    private static func looksLikeCasForm(_ body: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<") else { return false }
        return trimmed.contains("id=\"fm1\"") || trimmed.contains("统一身份认证")
    }

    private static func nextPortalHop(from body: String) -> String? {
        guard let regex = logoutRegex else { return nil }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        guard let match = regex.firstMatch(in: body, range: range),
              let urlRange = Range(match.range(at: 1), in: body) else {
            return nil
        }
        let escaped = String(body[urlRange])
        let candidate = unescapeJS(escaped)
        let plain = WebVPNCodec.fromVpnURL(candidate) ?? candidate
        guard let host = URLComponents(string: plain)?.host?.lowercased(),
              allowedPortalHosts.contains(host) else {
            return nil
        }
        return plain
    }

    private static func unescapeJS(_ input: String) -> String {
        var result = input
        if let regex = unicodeRegex {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                guard m.numberOfRanges > 1 else { continue }
                let hex = ns.substring(with: m.range(at: 1))
                if let val = UInt32(hex, radix: 16), let scalar = UnicodeScalar(val) {
                    let rep = String(Character(scalar))
                    if let r = Range(m.range, in: result) {
                        result.replaceSubrange(r, with: rep)
                    }
                }
            }
        }
        return result
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\\"", with: "\"")
    }

    private static func extractSsno(from raw: String) -> String? {
        guard let regex = ssnoRegex else { return nil }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        guard let match = regex.firstMatch(in: raw, range: range),
              let ssnoRange = Range(match.range(at: 1), in: raw) else {
            return nil
        }
        return String(raw[ssnoRange]).nilIfBlank
    }

    private static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func plainText(_ html: String) -> String {
        html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func parseFields(from html: String) -> [TextbookField] {
        let plain = plainText(html)
        let separators = CharacterSet(charactersIn: "\n；;")
        let segments = plain.components(separatedBy: separators)
        var fields: [TextbookField] = []
        var seenKeys = Set<String>()
        for seg in segments {
            let trimmed = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = trimmed.firstIndex(of: "："), colon > trimmed.startIndex else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }
            if seenKeys.insert(key).inserted {
                fields.append(TextbookField(key: key, value: value))
            }
        }
        return fields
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

    private func persistCampusCookies() {
        let all = cookieJar.allCookies().filter { $0.domain.lowercased().contains("xjtu.edu.cn") }
        guard !all.isEmpty else { return }
        SessionCookieVault.save(SessionCookieVault.promoteSessionCookies(all))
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
}

// MARK: - Store

@MainActor
final class CampusTextbookStore: ObservableObject {
    @Published var query: String = ""
    @Published private(set) var results: [TextbookItem] = []
    @Published private(set) var currentPage = 1
    @Published private(set) var hasMore = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var isResolvingReader = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    let api = CampusTextbookAPI()
    private var searchGeneration = 0
    private let pageSize = 20

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        searchGeneration += 1
        api.resetForLogout()
        query = ""
        results = []
        currentPage = 1
        hasMore = false
        isLoading = false
        isLoadingMore = false
        isResolvingReader = false
        requiresLogin = false
        errorMessage = nil
    }

    func search(keyword: String? = nil) async {
        let target = (keyword ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        query = target
        guard !target.isEmpty else {
            results = []
            hasMore = false
            return
        }

        searchGeneration += 1
        let gen = searchGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        currentPage = 1
        defer { if gen == searchGeneration { isLoading = false } }

        do {
            let items = try await api.search(keyword: target, page: 1, pageSize: pageSize)
            guard gen == searchGeneration else { return }
            results = items
            hasMore = items.count >= pageSize
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == searchGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后检索交大电子教材。"
        } catch {
            guard gen == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadNextPage() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        let target = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }

        let gen = searchGeneration
        let nextPage = currentPage + 1
        isLoadingMore = true
        defer { if gen == searchGeneration { isLoadingMore = false } }

        do {
            let more = try await api.search(keyword: target, page: nextPage, pageSize: pageSize)
            guard gen == searchGeneration else { return }
            let existingIDs = Set(results.map(\.id))
            let uniqueMore = more.filter { !existingIDs.contains($0.id) }
            results.append(contentsOf: uniqueMore)
            currentPage = nextPage
            hasMore = more.count >= pageSize
        } catch {
            guard gen == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func resolveReaderURL(for book: TextbookItem) async -> URL {
        if let ssno = book.ssno?.nilIfBlank {
            return api.readerURL(for: book, resolvedSsno: ssno)
        }
        isResolvingReader = true
        defer { isResolvingReader = false }
        let fetched = try? await api.fetchSsno(for: book)
        if let fetched, let idx = results.firstIndex(where: { $0.id == book.id }) {
            results[idx].ssno = fetched
        }
        return api.readerURL(for: book, resolvedSsno: fetched)
    }
}

// MARK: - Views

struct CampusTextbookView: View {
    @ObservedObject var textbookStore: CampusTextbookStore
    var initialQuery: String? = nil
    @EnvironmentObject private var store: CampusStore
    @State private var selectedBook: TextbookItem?
    @State private var showPortalWeb = false
    @State private var didApplyInitialQuery = false

    private var courseSuggestions: [String] {
        var seen = Set<String>()
        var names: [String] = []
        for c in store.courses {
            let cleaned = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            names.append(cleaned)
        }
        return Array(names.prefix(12))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                searchBarCard

                if !courseSuggestions.isEmpty {
                    courseQuickStrip
                }

                if textbookStore.requiresLogin {
                    LoginPrompt(
                        title: "连接统一身份认证",
                        detail: "登录后即可检索西安交大教材教参并直达电子书全文阅读。",
                        target: .jwxt
                    )
                }

                if let err = textbookStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if textbookStore.isLoading && textbookStore.results.isEmpty {
                    ProgressView("正在检索交大教材库…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if textbookStore.results.isEmpty {
                    EmptyState(
                        icon: "books.vertical",
                        title: textbookStore.query.isEmpty ? "搜索课程教材" : "未找到匹配教材",
                        detail: textbookStore.query.isEmpty
                            ? "输入教材名、课程名、ISBN 或直接点击上方「本学期课程速查」。"
                            : "可以尝试缩短关键词或仅输入核心课程名。"
                    )
                } else {
                    SectionTitle(title: "检索结果", subtitle: "已加载 \(textbookStore.results.count) 本")
                    VStack(spacing: 10) {
                        ForEach(textbookStore.results) { book in
                            Button {
                                selectedBook = book
                            } label: {
                                TextbookRowCard(book: book)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if textbookStore.hasMore {
                        Button {
                            Task { await textbookStore.loadNextPage() }
                        } label: {
                            HStack {
                                Spacer()
                                if textbookStore.isLoadingMore {
                                    ProgressView()
                                } else {
                                    Text("加载更多教材")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.campusBlue)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .campusCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(textbookStore.isLoadingMore)
                    }
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("教材教参")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showPortalWeb = true
                } label: {
                    Image(systemName: "safari")
                }
                .accessibilityLabel("打开教材中心网页")
            }
        }
        .sheet(item: $selectedBook) { book in
            TextbookDetailSheet(book: book, textbookStore: textbookStore)
        }
        .sheet(isPresented: $showPortalWeb) {
            SharedSessionWebSheet(url: CampusTextbookAPI.portalURL, title: "交大教材中心")
        }
        .task {
            if !didApplyInitialQuery, let preset = initialQuery?.nilIfBlank {
                didApplyInitialQuery = true
                await textbookStore.search(keyword: preset)
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("交大教材教参")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("按课表或关键词一键查找馆藏电子教材并在线阅读")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.88))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusOrange, Color.campusWarm],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private var searchBarCard: some View {
        HStack(spacing: 10) {
            TextField("书名 / 课程名 / 编者 / ISBN", text: $textbookStore.query)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .onSubmit {
                    Task { await textbookStore.search() }
                }

            if !textbookStore.query.isEmpty {
                Button {
                    textbookStore.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.campusMuted)
                }
                .buttonStyle(.plain)
            }

            Button {
                Task { await textbookStore.search() }
            } label: {
                Text("搜索")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.campusBlue, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(textbookStore.isLoading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .campusCard()
    }

    private var courseQuickStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本学期课程速查")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.campusMuted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(courseSuggestions, id: \.self) { courseName in
                        Button {
                            Task { await textbookStore.search(keyword: courseName) }
                        } label: {
                            Text(courseName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.campusInk)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.campusSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct TextbookRowCard: View {
    let book: TextbookItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.campusOrange)
                .frame(width: 40, height: 46)
                .background(Color.campusOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                    .multilineTextAlignment(.leading)

                let subtitleParts = [
                    book.author.nilIfBlank,
                    book.fields.first(where: { $0.key.contains("出版社") })?.value,
                    book.fields.first(where: { $0.key.contains("出版年") || $0.key.contains("版次") })?.value
                ]
                .compactMap { $0 }
                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }

                if book.ssno != nil {
                    Text("支持全文在线阅读")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.campusGreen)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.campusMuted)
        }
        .padding(14)
        .campusCard()
    }
}

private struct TextbookDetailSheet: View {
    let book: TextbookItem
    @ObservedObject var textbookStore: CampusTextbookStore
    @Environment(\.dismiss) private var dismiss
    @State private var readerTarget: ReaderTarget?

    private struct ReaderTarget: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title)
                            .font(.title3.bold())
                            .foregroundStyle(Color.campusInk)
                        if let author = book.author.nilIfBlank {
                            Text("编著 / 作者：\(author)")
                                .font(.subheadline)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .campusCard()

                    Button {
                        Task {
                            let url = await textbookStore.resolveReaderURL(for: book)
                            readerTarget = ReaderTarget(url: url)
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if textbookStore.isResolvingReader {
                                ProgressView().tint(.white)
                                Text("正在准备电子教材…")
                                    .font(.subheadline.weight(.semibold))
                            } else {
                                Image(systemName: "book.pages.fill")
                                Text("在线阅读电子教材")
                                    .font(.subheadline.weight(.semibold))
                            }
                            Spacer()
                        }
                        .foregroundStyle(.white)
                        .padding(.vertical, 12)
                        .background(Color.campusOrange, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .disabled(textbookStore.isResolvingReader)

                    if !book.fields.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("书目详情")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            ForEach(book.fields) { field in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(field.key)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusMuted)
                                        .frame(width: 82, alignment: .leading)
                                    Text(field.value)
                                        .font(.caption)
                                        .foregroundStyle(Color.campusInk)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(16)
                        .campusCard()
                    } else if let summary = book.summary.nilIfBlank {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("书目简介")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.campusInk)
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(Color.campusMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .campusCard()
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("教材详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $readerTarget) { target in
                SharedSessionWebSheet(url: target.url, title: book.title)
            }
        }
    }
}
