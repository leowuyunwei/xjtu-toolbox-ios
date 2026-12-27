import Foundation
import SwiftUI
import WebKit

// MARK: - Quick Face-Recognition Check-in Records (`iclassface.xjtu.edu.cn`, WebVPN-only)

struct IclassfaceRecord: Identifiable, Equatable {
    var id: String { "\(time)-\(location)-\(type)" }
    let name: String
    let studentNo: String
    let time: String
    let location: String
    let type: String
}

private final class IclassfaceRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var lastURL: URL?

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func reset() {
        lock.lock()
        lastURL = nil
        lock.unlock()
    }

    func lastLandingURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return lastURL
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
        if let url = next.url,
           url.host?.lowercased() == "iclassface.xjtu.edu.cn",
           let wrapped = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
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
        lock.lock()
        lastURL = next.url
        lock.unlock()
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
            lock.lock()
            lastURL = http.url
            lock.unlock()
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

@MainActor
final class CampusIclassfaceAPI {
    static let baseHost = "iclassface.xjtu.edu.cn"
    static let checkinURLString = "https://iclassface.xjtu.edu.cn/checkin/records"
    static let loginURLString =
        "https://login.xjtu.edu.cn/cas/oauth2.0/authorize?" +
        "response_type=code&client_id=1543&" +
        "redirect_uri=https%3A%2F%2Forg.xjtu.edu.cn%2Fopenplatform%2Foauth%2Fauthorizesw" +
        "%3Fredirect_uri%3Dhttps%3A%2F%2Ficlassface.xjtu.edu.cn%2Foauth%2Fcallback%2Fxjtu_new&" +
        "state=1234"

    private static let rowRegex = try? NSRegularExpression(
        pattern: #"<tr[^>]*>([\s\S]*?)</tr>"#,
        options: [.caseInsensitive]
    )
    private static let cellRegex = try? NSRegularExpression(
        pattern: #"<td[^>]*>([\s\S]*?)</td>"#,
        options: [.caseInsensitive]
    )

    private let cookieJar = CampusCookieJar()
    private let delegate: IclassfaceRedirectDelegate
    private let session: URLSession
    private var sessionReady = false
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    var webPortalURL: URL {
        URL(string: WebVPNCodec.toVpnURL(Self.checkinURLString)) ?? URL(string: Self.loginURLString)!
    }

    init() {
        let del = IclassfaceRedirectDelegate(cookieJar: cookieJar)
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
        sessionReady = false
        cookieJar.clear()
        delegate.reset()
    }

    private func ensureSession(force: Bool = false) async throws {
        if !force && sessionReady { return }
        _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
        await syncCookiesFromSystem()

        var didTryRenewal = false
        while true {
            delegate.reset()
            guard let loginURL = URL(string: Self.loginURLString) else {
                throw CampusAPIError.service("签到流水入口地址无效")
            }
            var req = URLRequest(url: loginURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
            req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
            if let header = cookieJar.cookieHeaderValue(for: loginURL) {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: req)
            var body = String(data: data, encoding: .utf8) ?? ""
            var landed = (response as? HTTPURLResponse)?.url ?? delegate.lastLandingURL()

            var hop = 0
            while hop < 3,
                  !(landed.map { WebVPNCodec.isAtTargetSite($0.absoluteString, targetHost: Self.baseHost) } ?? false),
                  let currentURL = landed,
                  let auto = CasLoginPages.extractAutoSubmitForm(body, baseURL: currentURL) {
                hop += 1
                let rawAction = auto.actionURL
                let actionURL: URL
                if rawAction.host?.lowercased() == Self.baseHost,
                   let wrapped = URL(string: WebVPNCodec.toVpnURL(rawAction.absoluteString)) {
                    actionURL = wrapped
                } else {
                    actionURL = rawAction
                }
                var post = URLRequest(url: actionURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                post.httpMethod = "POST"
                post.httpBody = Self.formEncoded(auto.fields).data(using: .utf8)
                post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                post.setValue(currentURL.absoluteString, forHTTPHeaderField: "Referer")
                let isVpnAction = actionURL.host?.lowercased() == WebVPNCodec.institution
                let postOrigin = isVpnAction
                    ? WebVPNCodec.gatewayOrigin
                    : actionURL.host.map { "\(actionURL.scheme ?? "https")://\($0)\(actionURL.port.map { ":\($0)" } ?? "")" } ?? "https://\(Self.baseHost)"
                post.setValue(postOrigin, forHTTPHeaderField: "Origin")
                post.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: actionURL) {
                    post.setValue(header, forHTTPHeaderField: "Cookie")
                }
                let (postData, postResp) = try await session.data(for: post)
                body = String(data: postData, encoding: .utf8) ?? ""
                landed = (postResp as? HTTPURLResponse)?.url ?? delegate.lastLandingURL() ?? actionURL
            }

            if let landed, WebVPNCodec.isAtTargetSite(landed.absoluteString, targetHost: Self.baseHost) {
                sessionReady = true
                await persistCookies()
                return
            }
            if !didTryRenewal {
                didTryRenewal = true
                _ = await onAttemptSilentCasRenewal?()
                _ = await CasAuthClient.ensureWebVpnGatewaySession(force: true, allowWebKit: true)
                if let entry = URL(string: Self.loginURLString) {
                    _ = await CasAuthClient.ensureWebVpnServiceSession(entryURL: entry, allowWebKit: true)
                }
                await syncCookiesFromSystem()
                continue
            }
            throw CampusAPIError.loginRequired
        }
    }

    func fetchRecords(dateString: String) async throws -> [IclassfaceRecord] {
        try await ensureSession()
        var didReauth = false

        while true {
            do {
                let targetString = WebVPNCodec.toVpnURL(Self.checkinURLString)
                guard let url = URL(string: targetString) else {
                    throw CampusAPIError.service("签到查询地址无效")
                }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
                req.httpMethod = "POST"
                req.httpBody = "date=\(dateString)".data(using: .utf8)
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.setValue(targetString, forHTTPHeaderField: "Referer")
                req.setValue(WebVPNCodec.gatewayOrigin, forHTTPHeaderField: "Origin")
                req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
                if let header = cookieJar.cookieHeaderValue(for: url) {
                    req.setValue(header, forHTTPHeaderField: "Cookie")
                }

                let (data, response) = try await session.data(for: req)
                let http = response as? HTTPURLResponse
                if let finalURL = http?.url, WebVPNCodec.isLoginLanding(finalURL) {
                    CasAuthClient.resetWebVpnCache()
                    throw CampusAPIError.loginRequired
                }
                if let status = http?.statusCode, status == 401 || status == 403 {
                    throw CampusAPIError.loginRequired
                }
                if let status = http?.statusCode, !(200..<300).contains(status) {
                    throw CampusAPIError.service("签到流水服务返回异常（HTTP \(status)）")
                }
                let html = String(data: data, encoding: .utf8) ?? ""
                let lowerHtml = html.lowercased()
                if lowerHtml.contains("id=\"fm1\"")
                    || lowerHtml.contains("login.xjtu.edu.cn")
                    || lowerHtml.contains("<title>登录</title>")
                    || html.contains("统一身份认证") {
                    throw CampusAPIError.loginRequired
                }
                return Self.parseHTML(html)
            } catch CampusAPIError.loginRequired {
                sessionReady = false
                if !didReauth {
                    didReauth = true
                    try await ensureSession(force: true)
                    continue
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    static func parseHTML(_ html: String) -> [IclassfaceRecord] {
        let lower = html.lowercased()
        let tbodySlice: String
        if let start = lower.range(of: "<tbody"), let end = lower.range(of: "</tbody>") {
            tbodySlice = String(html[start.lowerBound..<end.upperBound])
        } else {
            tbodySlice = html
        }
        guard let rowRegex, let cellRegex else { return [] }
        let ns = tbodySlice as NSString
        var out: [IclassfaceRecord] = []
        for match in rowRegex.matches(in: tbodySlice, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 2 else { continue }
            let rowInner = ns.substring(with: match.range(at: 1))
            let rowNS = rowInner as NSString
            let cells = cellRegex.matches(in: rowInner, range: NSRange(location: 0, length: rowNS.length)).compactMap { cm -> String? in
                guard cm.numberOfRanges >= 2 else { return nil }
                return stripHTML(rowNS.substring(with: cm.range(at: 1)))
            }
            if cells.count >= 6 {
                out.append(IclassfaceRecord(
                    name: cells[1],
                    studentNo: cells[2],
                    time: cells[3],
                    location: cells[4],
                    type: cells[5]
                ))
            }
        }
        return out
    }

    private static func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value).replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private static func stripHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }

    private func persistCookies() async {
        let all = cookieJar.allCookies().filter { SessionCookieVault.isCampusDomain($0.domain) }
        guard !all.isEmpty else { return }
        let promoted = SessionCookieVault.promoteSessionCookies(all)
        SessionCookieVault.save(promoted)
        let wkStore = WKWebsiteDataStore.default().httpCookieStore
        for cookie in promoted where cookie.domain.lowercased().contains("iclassface")
            || cookie.domain.lowercased().contains("webvpn.xjtu.edu.cn") {
            await withCheckedContinuation { continuation in
                wkStore.setCookie(cookie) { continuation.resume() }
            }
        }
    }
}

@MainActor
final class CampusIclassfaceStore: ObservableObject {
    @Published var selectedDate: Date = .now
    @Published private(set) var records: [IclassfaceRecord] = []
    @Published private(set) var isLoading = false
    @Published private(set) var requiresLogin = false
    @Published var errorMessage: String?

    let api = CampusIclassfaceAPI()
    private var loadGeneration = 0

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func resetForLogout() {
        loadGeneration += 1
        api.resetForLogout()
        records = []
        isLoading = false
        requiresLogin = false
        errorMessage = nil
    }

    func load(date: Date? = nil) async {
        let target = date ?? selectedDate
        selectedDate = target
        let dateString = CampusStore.campusDateString(from: target)

        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorMessage = nil
        requiresLogin = false
        defer { if gen == loadGeneration { isLoading = false } }

        do {
            let items = try await api.fetchRecords(dateString: dateString)
            guard gen == loadGeneration else { return }
            records = items
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == loadGeneration else { return }
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后查询人脸签到流水。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct CampusIclassfaceView: View {
    @EnvironmentObject private var store: CampusStore
    @ObservedObject var faceStore: CampusIclassfaceStore
    @State private var showPortalWeb = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        quickDayButton(label: "今天", offsetDays: 0)
                        quickDayButton(label: "昨天", offsetDays: -1)
                        quickDayButton(label: "前天", offsetDays: -2)
                    }
                    DatePicker(
                        "选择查询日期",
                        selection: $faceStore.selectedDate,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    .font(.subheadline)
                    .onChange(of: faceStore.selectedDate) { _, newDate in
                        Task { await faceStore.load(date: newDate) }
                    }
                }
                .padding(16)
                .campusCard()

                if faceStore.requiresLogin {
                    LoginPrompt(title: "连接统一身份认证", detail: "通过 WebVPN 查询当日教室人脸识别与刷卡签到流水。", target: .jwxt)
                }

                if let err = faceStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if faceStore.isLoading {
                    ProgressView("正在查询签到流水…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if faceStore.records.isEmpty {
                    EmptyState(
                        icon: "person.badge.clock",
                        title: "当日暂无签到记录",
                        detail: "可能是该日尚未刷卡/人脸签到，或系统仍在同步中。"
                    )
                } else {
                    SectionTitle(
                        title: "签到记录",
                        subtitle: "\(CampusStore.campusDateString(from: faceStore.selectedDate)) · 共 \(faceStore.records.count) 条"
                    )
                    ForEach(faceStore.records) { rec in
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.campusGreen)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rec.location.isEmpty ? "教室签到" : rec.location)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.campusInk)
                                Text("\(rec.time) · \(rec.type.isEmpty ? "签到" : rec.type)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.campusMuted)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .campusCard()
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            await faceStore.load()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("快速签到流水")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showPortalWeb = true
                } label: {
                    Image(systemName: "safari")
                }
                .accessibilityLabel("打开签到流水网页版")

                Button {
                    Task { await faceStore.load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(faceStore.isLoading)
                .accessibilityLabel("刷新签到流水")
            }
        }
        .sheet(isPresented: $showPortalWeb) {
            SharedSessionWebSheet(url: faceStore.api.webPortalURL, title: "人脸签到流水")
        }
        .task {
            if faceStore.records.isEmpty {
                await faceStore.load()
            }
        }
        .onChange(of: store.isAuthenticated) { _, authed in
            if authed {
                Task { await faceStore.load() }
            }
        }
    }

    private var heroCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("人脸签到快速流水")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                    Spacer()
                    Label("WebVPN", systemImage: "network.badge.shield.half.filled")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.22), in: Capsule())
                }
                Text("直查当天是否已成功刷脸或刷卡，比结算考勤更快一步")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.88))
            }
        }
        .padding(18)
        .background(
            LinearGradient(colors: [Color.campusTeal, Color.campusGreen], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private func quickDayButton(label: String, offsetDays: Int) -> some View {
        let cal = ExamCountdown.campusCalendar
        let targetDate = cal.date(byAdding: .day, value: offsetDays, to: .now) ?? .now
        let active = CampusStore.campusDateString(from: targetDate) == CampusStore.campusDateString(from: faceStore.selectedDate)
        return Button {
            Task { await faceStore.load(date: targetDate) }
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? .white : Color.campusInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(active ? Color.campusTeal : Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}
