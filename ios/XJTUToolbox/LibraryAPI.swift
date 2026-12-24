import Foundation
import ImageIO
import SwiftUI
import UIKit
import WebKit

enum LibraryAccessPreference: String, CaseIterable, Identifiable {
    case auto = "auto"
    case direct = "direct"
    case webvpn = "webvpn"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "自动（优先直连，校外走 WebVPN）"
        case .direct: "仅校园网直连"
        case .webvpn: "强制 WebVPN（校外）"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: "自动网络"
        case .direct: "校园网直连"
        case .webvpn: "WebVPN"
        }
    }
}

enum LibraryTransport: String {
    case direct
    case webvpn

    var label: String {
        switch self {
        case .direct: "校园网直连"
        case .webvpn: "WebVPN"
        }
    }
}

struct LibraryPlanImages {
    let base: CGImage
    let origWidth: Int
    let origHeight: Int
    var tiles: [Int: CGImage]

    func croppedTile(status: Int, seat: LibraryPlanSeat) -> CGImage? {
        guard let tile = tiles[status], origWidth > 0, origHeight > 0 else { return nil }
        let kx = CGFloat(tile.width) / CGFloat(origWidth)
        let ky = CGFloat(tile.height) / CGFloat(origHeight)
        let sx = max(0, min(tile.width - 1, Int((seat.left * kx).rounded(.down))))
        let sy = max(0, min(tile.height - 1, Int((seat.top * ky).rounded(.down))))
        let sw = max(1, min(tile.width - sx, Int((seat.width * kx).rounded())))
        let sh = max(1, min(tile.height - sy, Int((seat.height * ky).rounded())))
        return tile.cropping(to: CGRect(x: sx, y: sy, width: sw, height: sh))
    }

    static func decode(baseData: Data, tileData: [Int: Data] = [:]) -> LibraryPlanImages? {
        guard let origSize = pixelSize(of: baseData),
              let baseCG = downsampledCGImage(from: baseData, maxDimension: 2048) else {
            return nil
        }
        let decodedTiles = decodeTiles(tileData, origWidth: origSize.width, origHeight: origSize.height)
        return LibraryPlanImages(base: baseCG, origWidth: origSize.width, origHeight: origSize.height, tiles: decodedTiles)
    }

    func addingTiles(_ tileData: [Int: Data]) -> LibraryPlanImages {
        let extra = Self.decodeTiles(tileData, origWidth: origWidth, origHeight: origHeight)
        var merged = tiles
        for (k, v) in extra { merged[k] = v }
        return LibraryPlanImages(base: base, origWidth: origWidth, origHeight: origHeight, tiles: merged)
    }

    private static func decodeTiles(_ tileData: [Int: Data], origWidth: Int, origHeight: Int) -> [Int: CGImage] {
        guard origWidth > 0, origHeight > 0 else { return [:] }
        let targetAspect = CGFloat(origWidth) / CGFloat(origHeight)
        var out: [Int: CGImage] = [:]
        for (status, data) in tileData {
            guard let size = pixelSize(of: data), size.height > 0 else { continue }
            let aspect = CGFloat(size.width) / CGFloat(size.height)
            guard abs(aspect - targetAspect) < 0.02,
                  let cg = downsampledCGImage(from: data, maxDimension: 1024) else { continue }
            out[status] = cg
        }
        return out
    }

    private static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { return nil }
        return (w, h)
    }

    private static func downsampledCGImage(from data: Data, maxDimension: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

private enum LibraryPlanDiskCache {
    private static var cacheDirectory: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("library-plan-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func read(_ fileName: String) -> Data? {
        let safeName = fileName.replacingOccurrences(of: "/", with: "_")
        guard let dir = cacheDirectory else { return nil }
        let fileURL = dir.appendingPathComponent(safeName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let modified = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 7 * 86_400,
              let cached = try? Data(contentsOf: fileURL),
              isValidImage(cached) else {
            return nil
        }
        return cached
    }

    static func write(_ data: Data, fileName: String) {
        guard isValidImage(data), let dir = cacheDirectory else { return }
        let safeName = fileName.replacingOccurrences(of: "/", with: "_")
        try? data.write(to: dir.appendingPathComponent(safeName), options: .atomic)
    }

    static func isValidImage(_ data: Data) -> Bool {
        guard data.count > 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.index(after: data.startIndex)]
        let isJPEG = (b0 == 0xFF && b1 == 0xD8)
        let isPNG = (b0 == 0x89 && b1 == 0x50)
        return isJPEG || isPNG
    }
}

// MARK: - LibraryAPI (Shared WebKit Session + Direct/WebVPN Transport)

@MainActor
final class LibraryAPI: NSObject, WKNavigationDelegate {
    let webView: WKWebView

    private static let baseURL = LibraryPages.baseURL
    private static let seatHome = "\(LibraryPages.baseURL)/seat/"

    private(set) var activeTransport: LibraryTransport = .direct
    var accessPreference: LibraryAccessPreference = .auto {
        didSet {
            guard oldValue != accessPreference else { return }
            resetNavigationState()
            switch accessPreference {
            case .direct:
                autoFallbackToWebVPN = false
                activeTransport = .direct
            case .webvpn:
                activeTransport = .webvpn
            case .auto:
                autoFallbackToWebVPN = false
                activeTransport = .direct
            }
        }
    }
    private var autoFallbackToWebVPN = false

    private var pageWaiters: [CheckedContinuation<Void, Error>] = []
    private var isNavigating = false
    private var hasLoadedLibraryPage = false
    private var didRedirectWebVPNLogin = false
    private var didLoadSeatAfterWebVPN = false
    private var didBridgeWebVPNCas = false
    private var didRetryEntry = false
    private var navigationGeneration = 0
    private var directProbeTimeoutTask: Task<Void, Never>?
    private var overallTimeoutTask: Task<Void, Never>?

    private(set) var cachedAreaStats: [String: LibraryAreaStats] = [:]
    private var learnedAreaNames: [String: String] = [:]
    private var learnedAreaFloors: [String: String] = [:]
    private var warmedCampus: LibraryCampus?

    private static let xingqingStaticNameByCode: [String: String] = Dictionary(
        uniqueKeysWithValues: LibraryQrArea.xingqingAreaMap.map { ($0.code, $0.name) }
    )
    private static let xingqingStaticFloorByCode: [String: String] = Dictionary(
        uniqueKeysWithValues: LibraryQrArea.all.filter { $0.campus == .xingqing }.map { ($0.code, $0.floorCode) }
    )
    private static let xingqingAreaCodes: Set<String> = Set(LibraryQrArea.xingqingAreaMap.map(\.code))

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: configuration)
        wv.customUserAgent = CampusHTTPConstants.userAgent
        webView = wv
        super.init()
        webView.navigationDelegate = self
    }

    func invalidateSession(resetNetworkProbe: Bool = false) {
        if resetNetworkProbe, accessPreference == .auto {
            autoFallbackToWebVPN = false
            activeTransport = .direct
        }
        resetNavigationState()
    }

    private func resetNavigationState() {
        navigationGeneration += 1
        hasLoadedLibraryPage = false
        directProbeTimeoutTask?.cancel()
        directProbeTimeoutTask = nil
        overallTimeoutTask?.cancel()
        overallTimeoutTask = nil
        if isNavigating {
            webView.stopLoading()
            finishNavigation(.failure(CampusAPIError.loginRequired))
        }
    }

    var prefersWebVPN: Bool {
        accessPreference == .webvpn || (accessPreference == .auto && autoFallbackToWebVPN)
    }

    private func targetURLString(_ rawURL: String, for transport: LibraryTransport? = nil) -> String {
        let mode = transport ?? activeTransport
        switch mode {
        case .direct:
            return WebVPNCodec.fromVpnURL(rawURL) ?? rawURL
        case .webvpn:
            return WebVPNCodec.toVpnURL(rawURL)
        }
    }

    private func entryURL(for transport: LibraryTransport) -> URL {
        URL(string: targetURLString(Self.seatHome, for: transport))!
    }

    private func isWebViewReadyForCurrentTransport() -> Bool {
        guard hasLoadedLibraryPage, let current = webView.url else { return false }
        switch activeTransport {
        case .direct:
            return current.host?.lowercased() == "rg.lib.xjtu.edu.cn"
        case .webvpn:
            return current.host?.lowercased() == WebVPNCodec.institution
                && WebVPNCodec.isAtTargetSite(current.absoluteString, targetHost: "rg.lib.xjtu.edu.cn")
        }
    }

    private func restoreVaultCookiesToWebKit() async {
        let saved = SessionCookieVault.load()
        guard !saved.isEmpty else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in saved {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    func ensureLibraryPage(forceReload: Bool = false) async throws {
        if accessPreference == .direct {
            activeTransport = .direct
        } else if accessPreference == .webvpn {
            activeTransport = .webvpn
        } else {
            activeTransport = autoFallbackToWebVPN ? .webvpn : .direct
        }

        if !forceReload, isWebViewReadyForCurrentTransport() {
            return
        }

        await restoreVaultCookiesToWebKit()
        if activeTransport == .webvpn {
            let vpnReady = await CasAuthClient.ensureWebVpnServiceSession(
                entryURL: URL(string: Self.seatHome)!,
                allowWebKit: true
            )
            if vpnReady {
                await restoreVaultCookiesToWebKit()
            }
        }

        try await withCheckedThrowingContinuation { continuation in
            pageWaiters.append(continuation)
            guard !isNavigating else { return }
            startEntryNavigation()
        }
    }

    private func startEntryNavigation() {
        navigationGeneration += 1
        isNavigating = true
        hasLoadedLibraryPage = false
        didRedirectWebVPNLogin = false
        didLoadSeatAfterWebVPN = false
        didBridgeWebVPNCas = false
        didRetryEntry = false
        armOverallTimeout()
        loadCurrentTransportEntry()
    }

    private func armOverallTimeout() {
        overallTimeoutTask?.cancel()
        let timeoutNanos: UInt64 = (activeTransport == .webvpn) ? 35_000_000_000 : 28_000_000_000
        overallTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanos)
            guard let self, !Task.isCancelled, self.isNavigating else { return }
            self.webView.stopLoading()
            self.finishNavigation(.failure(CampusAPIError.service("连接图书馆系统超时，请检查网络或切换接入模式后重试。")))
        }
    }

    private func loadCurrentTransportEntry() {
        directProbeTimeoutTask?.cancel()
        let isAutoDirectProbe = (accessPreference == .auto && activeTransport == .direct)
        let timeout: TimeInterval = isAutoDirectProbe ? 4.5 : 18.0
        let request = URLRequest(url: entryURL(for: activeTransport), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        webView.load(request)

        if isAutoDirectProbe {
            directProbeTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled, self.isNavigating, self.activeTransport == .direct, self.accessPreference == .auto else { return }
                // Only fall over if still trying to reach rg.lib.xjtu.edu.cn (not already on login.xjtu.edu.cn).
                if self.webView.url == nil || self.webView.url?.host?.lowercased() == "rg.lib.xjtu.edu.cn" {
                    self.webView.stopLoading()
                    self.switchToWebVPNFallbackAndLoad()
                }
            }
        }
    }

    private func switchToWebVPNFallbackAndLoad() {
        navigationGeneration += 1
        let navGen = navigationGeneration
        directProbeTimeoutTask?.cancel()
        directProbeTimeoutTask = nil
        autoFallbackToWebVPN = true
        activeTransport = .webvpn
        didRedirectWebVPNLogin = false
        didLoadSeatAfterWebVPN = false
        didBridgeWebVPNCas = false
        didRetryEntry = false
        armOverallTimeout()
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await CasAuthClient.ensureWebVpnServiceSession(
                entryURL: URL(string: Self.seatHome)!,
                allowWebKit: true
            )
            await self.restoreVaultCookiesToWebKit()
            guard self.isNavigating, self.activeTransport == .webvpn, self.navigationGeneration == navGen else { return }
            let request = URLRequest(url: self.entryURL(for: .webvpn), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18.0)
            self.webView.load(request)
        }
    }

    /// Intercepts direct CAS ticket callbacks to `rg.lib.xjtu.edu.cn` while in WebVPN mode and rewrites them
    /// through WebVPN so the existing `login.xjtu.edu.cn` `TGC` cookie authenticates the library silently off-campus.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if isNavigating,
           activeTransport == .webvpn,
           let url = navigationAction.request.url,
           url.host?.lowercased() == "rg.lib.xjtu.edu.cn" {
            let proxied = WebVPNCodec.toVpnURL(url.absoluteString)
            if let vpnURL = URL(string: proxied) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: vpnURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18.0))
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isNavigating else { return }
        let navGen = navigationGeneration
        directProbeTimeoutTask?.cancel()
        directProbeTimeoutTask = nil

        guard let url = webView.url else {
            finishNavigation(.failure(CampusAPIError.service("图书馆页面加载失败。")))
            return
        }
        let abs = url.absoluteString

        // 1. WRDVPN bare /login landing -> jump to /login?cas_login=true so CAS SSO can auto-complete via TGC.
        if activeTransport == .webvpn, WebVPNCodec.isLoginLanding(url) {
            if !didRedirectWebVPNLogin {
                didRedirectWebVPNLogin = true
                webView.load(URLRequest(url: WebVPNCodec.loginURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18.0))
                return
            }
            finishNavigation(.failure(CampusAPIError.loginRequired))
            return
        }

        // 2. WebVPN-proxied CAS login page: WebKit will not send `login.xjtu.edu.cn` TGC cookie to `webvpn.xjtu.edu.cn`.
        // Bridge once to direct `login.xjtu.edu.cn` so existing TGC issues a ticket, then `decidePolicyFor` rewrites
        // the `rg.lib.xjtu.edu.cn?ticket=...` callback back through WebVPN seamlessly!
        if activeTransport == .webvpn,
           let decoded = WebVPNCodec.fromVpnURL(abs),
           let decodedURL = URL(string: decoded),
           decodedURL.host?.lowercased() == "login.xjtu.edu.cn" {
            if !didBridgeWebVPNCas {
                didBridgeWebVPNCas = true
                webView.load(URLRequest(url: decodedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18.0))
                return
            }
            finishNavigation(.failure(CampusAPIError.loginRequired))
            return
        }

        // 3. Direct CAS login page -> check whether it's actually showing the CAS form (TGC expired) vs mid-redirect.
        if abs.localizedCaseInsensitiveContains("login.xjtu.edu.cn/cas/login")
            || url.host?.lowercased() == "login.xjtu.edu.cn" {
            Task { @MainActor in
                let hasLoginForm = (try? await webView.evaluateJavaScript(
                    "Boolean(document.getElementById('loginForm') || document.getElementById('fm1') || document.querySelector('input[name=\"execution\"]') || document.querySelector('input[name=\"secState\"]'))"
                ) as? Bool) ?? true
                guard self.isNavigating, self.navigationGeneration == navGen else { return }
                if hasLoginForm {
                    self.finishNavigation(.failure(CampusAPIError.loginRequired))
                }
            }
            return
        }

        // 4. WebVPN gateway finished SSO and landed on gateway portal -> now open the library seat page.
        if activeTransport == .webvpn,
           url.host?.lowercased() == WebVPNCodec.institution,
           !WebVPNCodec.isAtTargetSite(abs, targetHost: "rg.lib.xjtu.edu.cn") {
            if !didLoadSeatAfterWebVPN {
                didLoadSeatAfterWebVPN = true
                webView.load(URLRequest(url: entryURL(for: .webvpn), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18.0))
                return
            }
            finishNavigation(.failure(CampusAPIError.loginRequired))
            return
        }

        // 5. Reached target site! Verify page isn't an inline CAS login form or WebVPN access denied page.
        if WebVPNCodec.isAtTargetSite(abs, targetHost: "rg.lib.xjtu.edu.cn") {
            Task { @MainActor in
                let snippet = (try? await webView.evaluateJavaScript(
                    "document.title + ' ' + (document.body ? document.body.innerText.slice(0, 200) : '') + ((document.getElementById('loginForm') || document.getElementById('fm1') || document.querySelector('input[name=\"execution\"]')) ? ' __CAS_FORM__' : '')"
                ) as? String) ?? ""
                guard self.isNavigating, self.navigationGeneration == navGen else { return }
                if snippet.contains("__CAS_FORM__") || snippet.contains("统一身份认证") {
                    self.finishNavigation(.failure(CampusAPIError.loginRequired))
                    return
                }
                if self.activeTransport == .webvpn && snippet.contains("访问被拒绝") {
                    self.finishNavigation(.failure(CampusAPIError.service("学校 WebVPN 当前拒绝访问图书馆座位系统，请连接校园网或校园 VPN 后再试。")))
                    return
                }
                self.hasLoadedLibraryPage = true
                self.finishNavigation(.success(()))
            }
            return
        }

        if !didRetryEntry {
            didRetryEntry = true
            loadCurrentTransportEntry()
        } else {
            finishNavigation(.failure(CampusAPIError.loginRequired))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
    }

    private func handleNavigationFailure(_ error: Error) {
        guard isNavigating else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        directProbeTimeoutTask?.cancel()
        directProbeTimeoutTask = nil

        if activeTransport == .direct, accessPreference == .auto {
            switchToWebVPNFallbackAndLoad()
            return
        }
        if activeTransport == .direct, accessPreference == .direct {
            finishNavigation(.failure(CampusAPIError.service("无法直连图书馆系统（仅校园网可达），请连接校园网或切换为自动/WebVPN 模式。")))
            return
        }
        finishNavigation(.failure(CampusAPIError.service("连接图书馆系统失败：\(error.localizedDescription)")))
    }

    private func finishNavigation(_ result: Result<Void, Error>) {
        isNavigating = false
        directProbeTimeoutTask?.cancel()
        directProbeTimeoutTask = nil
        overallTimeoutTask?.cancel()
        overallTimeoutTask = nil
        let waiters = pageWaiters
        pageWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(with: result)
        }
    }

    // MARK: - Area Knowledge & Metadata

    func knownAreaCodes() -> Set<String> {
        Set(learnedAreaNames.keys).union(Self.xingqingAreaCodes)
    }

    func knownAreaNames() -> Set<String> {
        Set(learnedAreaNames.values).union(Self.xingqingStaticNameByCode.values)
    }

    func areaName(of areaCode: String) -> String {
        learnedAreaNames[areaCode]
            ?? Self.xingqingStaticNameByCode[areaCode]
            ?? LibraryQrArea.byCode(areaCode)?.displayName
            ?? areaCode
    }

    func floorCode(of areaCode: String) -> String? {
        learnedAreaFloors[areaCode]
            ?? Self.xingqingStaticFloorByCode[areaCode]
            ?? LibraryQrArea.byCode(areaCode)?.floorCode
    }

    func isForeignArea(_ areaName: String?) -> Bool {
        guard let areaName = areaName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !areaName.isEmpty,
              warmedCampus != nil else { return false }
        return !knownAreaNames().contains(areaName)
    }

    func warmCampusAreas(_ campus: LibraryCampus) async {
        guard warmedCampus != campus else { return }
        for floor in campus.floorCodes {
            _ = try? await getFloorAreas(floorCode: floor)
        }
        warmedCampus = campus
    }

    // MARK: - Low-level Authenticated Fetch

    private struct RawResponse {
        let status: Int
        let finalURL: String
        let contentType: String
        let body: String
    }

    private func isRedirectedToLogin(body: String, finalURL: String) -> Bool {
        body.contains("id=\"loginForm\"")
            || body.contains("name=\"execution\"")
            || body.contains("cas/login")
            || finalURL.localizedCaseInsensitiveContains("login.xjtu.edu.cn")
            || (WebVPNCodec.fromVpnURL(finalURL)?.localizedCaseInsensitiveContains("login.xjtu.edu.cn") == true)
    }

    private func looksLikeJSON(_ body: String) -> Bool {
        guard let first = body.trimmingCharacters(in: .whitespacesAndNewlines).first else { return false }
        return first == "{" || first == "["
    }

    private func unexpectedPageMessage(what: String, response: RawResponse) -> String {
        let via = WebVPNCodec.isWebVpnURL(response.finalURL) ? "WebVPN" : "直连"
        let page = LibraryPages.pageTitleOrSummary(response.body)
        let clue = "\(via) · 状态码 \(response.status) · \(page)"
        if via == "WebVPN" && page.contains("访问被拒绝") {
            return "学校 WebVPN 拒绝访问图书馆座位系统，请连接校园网后再试（\(clue)）"
        }
        return "\(what)返回了异常数据（\(clue)），请稍后重试"
    }

    private func fetchWithReAuth(
        url rawURL: String,
        method: String = "GET",
        ajax: Bool = false,
        referer rawReferer: String = "\(LibraryPages.baseURL)/seat/",
        formFields: [String: String]? = nil
    ) async throws -> RawResponse {
        try await ensureLibraryPage()
        let first = try await performJSFetch(
            rawURL: rawURL,
            method: method,
            ajax: ajax,
            rawReferer: rawReferer,
            formFields: formFields
        )
        if first.status == 0 || first.status == 401 || first.status == 403 || isRedirectedToLogin(body: first.body, finalURL: first.finalURL) {
            // Attempt silent CAS SSO re-authentication via top-level WebView navigation once.
            hasLoadedLibraryPage = false
            try await ensureLibraryPage(forceReload: true)
            let retried = try await performJSFetch(
                rawURL: rawURL,
                method: method,
                ajax: ajax,
                rawReferer: rawReferer,
                formFields: formFields
            )
            if retried.status == 0 {
                throw CampusAPIError.loginRequired
            }
            if isRedirectedToLogin(body: retried.body, finalURL: retried.finalURL) || retried.status == 401 || retried.status == 403 {
                throw CampusAPIError.loginRequired
            }
            return retried
        }
        return first
    }

    private func performJSFetch(
        rawURL: String,
        method: String,
        ajax: Bool,
        rawReferer: String,
        formFields: [String: String]?
    ) async throws -> RawResponse {
        let url = targetURLString(rawURL)
        let referrer = targetURLString(rawReferer)
        var headers: [String: String] = [:]
        if ajax {
            headers["X-Requested-With"] = "XMLHttpRequest"
            headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
        }
        var body = ""
        if let formFields {
            headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
            body = formEncoded(formFields)
        }

        let jsResult = try await webView.callAsyncJavaScript(
            """
            let options = {
                method,
                headers,
                credentials: 'include',
                cache: 'no-store',
                redirect: 'follow'
            };
            if (referrer) options.referrer = referrer;
            if (method !== 'GET' && method !== 'HEAD') options.body = body;
            try {
                const response = await fetch(url, options);
                return {
                    status: response.status,
                    url: response.url || url,
                    contentType: response.headers.get('content-type') || '',
                    body: await response.text(),
                    error: ''
                };
            } catch (error) {
                return { status: 0, url: location.href, contentType: '', body: '', error: String(error) };
            }
            """,
            arguments: [
                "url": url,
                "method": method,
                "headers": headers,
                "referrer": referrer,
                "body": body
            ],
            in: nil,
            contentWorld: .page
        )

        guard let dict = jsResult as? [String: Any],
              let status = (dict["status"] as? NSNumber)?.intValue else {
            throw CampusAPIError.invalidResponse("图书馆页面未能返回有效数据。")
        }
        return RawResponse(
            status: status,
            finalURL: (dict["url"] as? String) ?? url,
            contentType: (dict["contentType"] as? String) ?? "",
            body: (dict["body"] as? String) ?? ""
        )
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._*")
        return fields.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
                .replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    // MARK: - Library Endpoints

    func getCurrentCampus() async throws -> LibraryCampus? {
        let resp = try await fetchWithReAuth(url: "\(Self.baseURL)/modify")
        guard (200..<300).contains(resp.status) else { return nil }
        let form = LibraryPages.parseModifyForm(resp.body)
        return LibraryCampus.byId(form.selectedCampusId)
    }

    func switchCampus(_ campus: LibraryCampus) async throws -> Bool {
        let formResp = try await fetchWithReAuth(url: "\(Self.baseURL)/modify")
        guard (200..<300).contains(formResp.status) else { return false }
        let parsed = LibraryPages.parseModifyForm(formResp.body)
        guard !parsed.csrfToken.isEmpty else { return false }

        if activeTransport == .webvpn {
            await loadPageWithVpnCookie("/modify")
        }

        let postResp = try await fetchWithReAuth(
            url: "\(Self.baseURL)/modify",
            method: "POST",
            referer: "\(Self.baseURL)/modify",
            formFields: [
                "csrf_token": parsed.csrfToken,
                "email": parsed.email,
                "tel": parsed.tel,
                "rplace": campus.id,
                "subit": "确认"
            ]
        )
        let ok = (200..<400).contains(postResp.status)
        if ok {
            learnedAreaNames.removeAll()
            learnedAreaFloors.removeAll()
            cachedAreaStats.removeAll()
            warmedCampus = nil
        }
        return ok
    }

    func getFloorAreas(floorCode: String) async throws -> [(code: String, name: String)] {
        let resp = try await fetchWithReAuth(
            url: "\(Self.baseURL)/qspace?lang=zh&floor=\(floorCode)",
            ajax: true,
            referer: Self.seatHome
        )
        guard (200..<300).contains(resp.status) else {
            throw CampusAPIError.service("楼层信息加载失败（HTTP \(resp.status)）")
        }
        guard looksLikeJSON(resp.body),
              let data = resp.body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse(unexpectedPageMessage(what: "图书馆楼层信息", response: resp))
        }

        // Preserve key order from JSON payload when possible.
        var orderedCodes = extractOrderedKeys(inJSONObjectNamed: "sp", rawJSON: resp.body)
        let spDict = json["sp"] as? [String: Any] ?? [:]
        if orderedCodes.isEmpty {
            orderedCodes = spDict.keys.sorted()
        }

        var result: [(code: String, name: String)] = []
        for code in orderedCodes {
            let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanCode.isEmpty,
                  let rawName = spDict[cleanCode],
                  let name = (rawName as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            result.append((cleanCode, name))
            learnedAreaNames[cleanCode] = name
            learnedAreaFloors[cleanCode] = floorCode
        }

        let stats = parseAreaStats(json["scount"] as? [String: Any])
        let filtered = filterScount(stats, known: knownAreaCodes())
        if !filtered.isEmpty {
            cachedAreaStats = filtered
        }
        return result
    }

    private func loadFloorContext(areaCode: String) async throws {
        guard let floor = floorCode(of: areaCode) else { return }
        let resp = try await fetchWithReAuth(
            url: "\(Self.baseURL)/qspace?lang=zh&floor=\(floor)",
            ajax: true,
            referer: Self.seatHome
        )
        guard (200..<300).contains(resp.status) else {
            throw CampusAPIError.service("楼层上下文加载失败（HTTP \(resp.status)）")
        }
        guard looksLikeJSON(resp.body),
              let data = resp.body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse(unexpectedPageMessage(what: "图书馆楼层信息", response: resp))
        }
        let stats = parseAreaStats(json["scount"] as? [String: Any])
        let filtered = filterScount(stats, known: knownAreaCodes())
        if !filtered.isEmpty {
            cachedAreaStats = filtered
        }
    }

    func getSeats(areaCode: String) async throws -> (seats: [LibrarySeatInfo], stats: [String: LibraryAreaStats]) {
        try await loadFloorContext(areaCode: areaCode)
        let floor = floorCode(of: areaCode)
        let referer = floor.map { "\(Self.baseURL)/qspace?lang=zh&floor=\($0)" } ?? Self.seatHome
        let resp = try await fetchWithReAuth(
            url: "\(Self.baseURL)/qseat?sp=\(areaCode)",
            ajax: true,
            referer: referer
        )
        guard (200..<300).contains(resp.status) else {
            throw CampusAPIError.service("座位列表加载失败（HTTP \(resp.status)）")
        }
        guard resp.body.count >= 10,
              looksLikeJSON(resp.body),
              let data = resp.body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.invalidResponse(unexpectedPageMessage(what: "图书馆座位列表", response: resp))
        }

        let stats = filterScount(parseAreaStats(json["scount"] as? [String: Any]), known: knownAreaCodes())
        if !stats.isEmpty {
            cachedAreaStats = stats
        }

        guard let seatObj = json["seat"] as? [String: Any], !seatObj.isEmpty else {
            return ([], cachedAreaStats)
        }
        var seats: [LibrarySeatInfo] = seatObj.map { seatId, val in
            let status: Int
            if let num = val as? NSNumber { status = num.intValue }
            else if let str = val as? String, let parsed = Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) { status = parsed }
            else { status = -1 }
            return LibrarySeatInfo(seatId: seatId, available: status == 0)
        }
        seats.sort { LibraryPages.compareSeatIds($0.seatId, $1.seatId) }
        return (seats, cachedAreaStats)
    }

    func getSeatLayout(areaCode: String) async throws -> LibrarySeatLayout {
        try await loadFloorContext(areaCode: areaCode)
        let floor = floorCode(of: areaCode)
        let referer = floor.map { "\(Self.baseURL)/qspace?lang=zh&floor=\($0)" } ?? Self.seatHome
        let resp = try await fetchWithReAuth(
            url: "\(Self.baseURL)/qseatuist?sp=\(areaCode)",
            ajax: true,
            referer: referer
        )
        guard (200..<300).contains(resp.status) else {
            throw CampusAPIError.service("平面图数据加载失败（HTTP \(resp.status)）")
        }
        guard looksLikeJSON(resp.body) else {
            throw CampusAPIError.invalidResponse(unexpectedPageMessage(what: "图书馆平面图", response: resp))
        }
        return try LibraryPages.parseSeatLayout(resp.body)
    }

    func getPlanImageData(fileName: String) async throws -> Data? {
        if let cached = LibraryPlanDiskCache.read(fileName) {
            return cached
        }
        try await ensureLibraryPage()
        let url = targetURLString("\(Self.baseURL)/static/images/ui10/\(fileName)")
        let referrer = targetURLString("\(Self.baseURL)/seatui/")
        let jsResult = try await webView.callAsyncJavaScript(
            """
            try {
                const response = await fetch(url, { credentials: 'include', referrer });
                if (!response.ok) return { status: response.status, base64: '' };
                const buffer = await response.arrayBuffer();
                const bytes = new Uint8Array(buffer);
                if (bytes.length < 4) return { status: response.status, base64: '' };
                let binary = '';
                const chunk = 0x8000;
                for (let i = 0; i < bytes.length; i += chunk) {
                    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
                }
                return { status: response.status, base64: btoa(binary) };
            } catch (e) {
                return { status: 0, base64: '' };
            }
            """,
            arguments: ["url": url, "referrer": referrer],
            in: nil,
            contentWorld: .page
        )
        guard let dict = jsResult as? [String: Any],
              let base64 = dict["base64"] as? String,
              !base64.isEmpty,
              let data = Data(base64Encoded: base64),
              LibraryPlanDiskCache.isValidImage(data) else {
            return nil
        }
        LibraryPlanDiskCache.write(data, fileName: fileName)
        return data
    }

    func fetchMyBooking() async throws -> LibraryMyBooking? {
        let candidates = [
            "\(Self.baseURL)/my/",
            "\(Self.baseURL)/seat/my/",
            "\(Self.baseURL)/seat/my"
        ]
        var lastError: Error?
        for candidate in candidates {
            do {
                let resp = try await fetchWithReAuth(url: candidate, referer: Self.seatHome)
                if isRedirectedToLogin(body: resp.body, finalURL: resp.finalURL) { continue }
                let canonicalURL = WebVPNCodec.fromVpnURL(resp.finalURL) ?? resp.finalURL
                switch LibraryPages.parseMyPage(html: resp.body, finalURL: canonicalURL, knownAreaNames: knownAreaNames()) {
                case .booked(let info):
                    return info
                case .noBooking:
                    return nil
                case .unrecognized:
                    continue
                }
            } catch CampusAPIError.loginRequired {
                throw CampusAPIError.loginRequired
            } catch {
                lastError = error
            }
        }
        throw lastError ?? CampusAPIError.invalidResponse("未能识别预约状态页面。")
    }

    func bookSeat(seatId: String, areaCode: String, autoSwap: Bool = true) async -> LibraryBookResult {
        let url = "\(Self.baseURL)/seat/?kid=\(seatId)&sp=\(areaCode)"
        do {
            let resp = try await fetchWithReAuth(url: url, referer: Self.seatHome)
            let canonicalURL = WebVPNCodec.fromVpnURL(resp.finalURL) ?? resp.finalURL
            if canonicalURL.contains("/my/") || canonicalURL.contains("/seat/my/") {
                return LibraryBookResult(success: true, message: "座位 \(seatId) 预约成功", finalURL: canonicalURL)
            }
            if autoSwap {
                let bodyText = LibraryPages.plainText(fromHTML: resp.body)
                if ["已有预约", "已预约", "换座", "已经预约", "存在预约"].contains(where: { bodyText.contains($0) }) {
                    return await swapSeat(seatId: seatId, areaCode: areaCode)
                }
            }
            let reason = parseBookingFailure(html: resp.body, response: resp)
            return LibraryBookResult(success: false, message: reason, finalURL: canonicalURL)
        } catch CampusAPIError.loginRequired {
            return LibraryBookResult(success: false, message: "图书馆登录状态已失效，请重新认证。")
        } catch {
            return LibraryBookResult(success: false, message: error.localizedDescription)
        }
    }

    func swapSeat(seatId: String, areaCode: String) async -> LibraryBookResult {
        await preflight(pagePath: "/updateseat/")
        do {
            _ = try? await fetchWithReAuth(
                url: "\(Self.baseURL)/qseat?sp=\(areaCode)",
                ajax: true,
                referer: "\(Self.baseURL)/updateseat/"
            )
            let resp = try await fetchWithReAuth(
                url: "\(Self.baseURL)/updateseat/?kid=\(seatId)&sp=\(areaCode)",
                referer: "\(Self.baseURL)/updateseat/"
            )
            let canonicalURL = WebVPNCodec.fromVpnURL(resp.finalURL) ?? resp.finalURL
            let after = try? await fetchMyBooking()
            if let booked = after?.seatId, LibraryPages.sameSeat(booked, seatId) {
                return LibraryBookResult(success: true, message: "已换座到 \(booked)", finalURL: canonicalURL)
            }
            let currentNote = after?.seatId.map { "（当前仍为 \($0)）" } ?? ""
            let reason = LibraryPages.bookingFailureReason(resp.body) ?? "服务器未完成换座"
            return LibraryBookResult(success: false, message: "换座未生效\(currentNote)：\(reason)", finalURL: canonicalURL)
        } catch CampusAPIError.loginRequired {
            return LibraryBookResult(success: false, message: "图书馆登录状态已失效，请重新认证。")
        } catch {
            return LibraryBookResult(success: false, message: error.localizedDescription)
        }
    }

    func executeAction(_ actionURL: String) async -> LibraryBookResult {
        let normalized = actionURL.hasPrefix("/") ? "\(Self.baseURL)\(actionURL)" : actionURL
        let pathPart: String = {
            guard let afterBase = normalized.components(separatedBy: Self.baseURL).last else { return "/my/" }
            let beforeQuery = afterBase.components(separatedBy: "?").first ?? "/my/"
            return beforeQuery.isEmpty ? "/my/" : beforeQuery
        }()

        await preflight(pagePath: pathPart)
        do {
            let resp = try await fetchWithReAuth(
                url: normalized,
                referer: "\(Self.baseURL)\(pathPart)"
            )
            let canonicalURL = WebVPNCodec.fromVpnURL(resp.finalURL) ?? resp.finalURL
            let alertMsg = LibraryPages.extractAlertText(resp.body)

            let afterResult: Result<LibraryMyBooking?, Error>
            do {
                afterResult = .success(try await fetchMyBooking())
            } catch {
                afterResult = .failure(error)
            }
            let afterBooking = try? afterResult.get()
            let fetched: Bool = {
                if case .success = afterResult { return true }
                return false
            }()

            if normalized.lowercased().contains("cancel") {
                switch LibraryPages.actionVerdict(label: "取消预约", after: afterBooking, fetched: fetched) {
                case .done:
                    return LibraryBookResult(success: true, message: alertMsg.isEmpty ? "已取消预约" : alertMsg, finalURL: canonicalURL)
                case .notDone:
                    let remain = afterBooking?.seatId ?? "原座位"
                    return LibraryBookResult(success: false, message: "取消未生效，当前仍为 \(remain)。\(alertMsg)", finalURL: canonicalURL)
                case .unknown:
                    return LibraryBookResult(success: true, message: "已提交取消，状态以下方刷新结果为准", finalURL: canonicalURL)
                }
            }

            let label = LibraryPages.labelOfActionURL(normalized)
            switch LibraryPages.actionVerdict(label: label, after: afterBooking, fetched: fetched) {
            case .done:
                return LibraryBookResult(success: true, message: alertMsg.isEmpty ? "操作已完成" : alertMsg, finalURL: canonicalURL)
            case .notDone:
                let currentStatus = afterBooking?.statusText ?? "无预约"
                let suffix = alertMsg.isEmpty ? "" : "（\(alertMsg)）"
                return LibraryBookResult(success: false, message: "未生效，当前状态：\(currentStatus)\(suffix)", finalURL: canonicalURL)
            case .unknown:
                return LibraryBookResult(success: true, message: "已提交操作，状态以下方刷新结果为准", finalURL: canonicalURL)
            }
        } catch CampusAPIError.loginRequired {
            return LibraryBookResult(success: false, message: "图书馆登录状态已失效，请重新认证。")
        } catch {
            return LibraryBookResult(success: false, message: error.localizedDescription)
        }
    }

    func checkSeatAvailability(qr: LibrarySeatQr) async throws -> LibrarySeatStatus {
        let resp = try await fetchWithReAuth(
            url: "\(Self.baseURL)/qavail/?seat=\(qr.seat)&sp=\(qr.areaCode)",
            referer: Self.seatHome
        )
        guard (200..<300).contains(resp.status) else {
            throw CampusAPIError.service("座位状态查询失败（HTTP \(resp.status)）")
        }
        guard let parsed = LibraryPages.parseSeatAvailability(resp.body) else {
            throw CampusAPIError.invalidResponse("未能识别图书馆座位状态页面。")
        }
        return parsed
    }

    private func preflight(pagePath: String) async {
        await loadPageWithVpnCookie("/my/")
        if pagePath != "/my/" {
            await loadPageWithVpnCookie(pagePath)
        }
    }

    private func loadPageWithVpnCookie(_ path: String) async {
        guard let resp = try? await fetchWithReAuth(url: "\(Self.baseURL)\(path)", referer: Self.seatHome) else { return }
        if WebVPNCodec.isWebVpnURL(resp.finalURL) {
            let ts = Int(Date().timeIntervalSince1970 * 1000)
            let cookieURL = "https://\(WebVPNCodec.institution)/wengine-vpn/cookie?method=get&host=rg.lib.xjtu.edu.cn&scheme=http&path=\(path)&vpn_timestamp=\(ts)"
            _ = try? await performJSFetch(
                rawURL: cookieURL,
                method: "GET",
                ajax: false,
                rawReferer: resp.finalURL,
                formFields: nil
            )
        }
    }

    private func parseBookingFailure(html: String, response: RawResponse) -> String {
        if let known = LibraryPages.bookingFailureReason(html) {
            return known
        }
        if isRedirectedToLogin(body: html, finalURL: response.finalURL) {
            return "图书馆登录状态已失效，请重新认证。"
        }
        return "预约失败（\(LibraryPages.pageTitleOrSummary(html))）"
    }

    private func parseAreaStats(_ scount: [String: Any]?) -> [String: LibraryAreaStats] {
        guard let scount else { return [:] }
        var out: [String: LibraryAreaStats] = [:]
        for (key, value) in scount where !key.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let arr = value as? [Any], arr.count >= 2 else { continue }
            let total = intFromAny(arr[0])
            let avail = intFromAny(arr[1])
            out[key] = LibraryAreaStats(available: avail, total: total)
        }
        return out
    }

    private func filterScount(_ raw: [String: LibraryAreaStats], known: Set<String>) -> [String: LibraryAreaStats] {
        let allow = known.isEmpty ? Self.xingqingAreaCodes : known.union(Self.xingqingAreaCodes)
        return raw.filter { allow.contains($0.key) }
    }

    private func intFromAny(_ any: Any) -> Int {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }

    private func extractOrderedKeys(inJSONObjectNamed field: String, rawJSON: String) -> [String] {
        guard let fieldRange = rawJSON.range(of: "\"\(field)\"") else { return [] }
        let rest = rawJSON[fieldRange.upperBound...]
        guard let openBrace = rest.firstIndex(of: "{") else { return [] }
        var depth = 0
        var inString = false
        var escaped = false
        var objectEnd = rest.endIndex
        for idx in rest[openBrace...].indices {
            let ch = rest[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true }
            else if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    objectEnd = idx
                    break
                }
            }
        }
        let sub = String(rest[openBrace...objectEnd])
        guard let regex = try? NSRegularExpression(pattern: #""([^"\\]+)"\s*:"#) else { return [] }
        let nsRange = NSRange(sub.startIndex..<sub.endIndex, in: sub)
        return regex.matches(in: sub, range: nsRange).compactMap { match in
            Range(match.range(at: 1), in: sub).map { String(sub[$0]) }
        }
    }
}

// MARK: - LibraryStore (SwiftUI Observable State)

struct LibraryFloorPlan {
    let layout: LibrarySeatLayout
    let images: LibraryPlanImages
}

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case plan = "平面图"
    case list = "列表"
    var id: String { rawValue }
}

@MainActor
final class LibraryStore: ObservableObject {
    let api = LibraryAPI()
    var onRequestLogin: (() -> Void)?
    var onPersistCookies: (() async -> Void)?
    var onAttemptSilentCasRenewal: (() async -> Bool)?

    @Published private(set) var campus: LibraryCampus
    @Published private(set) var homeCampus: LibraryCampus?
    @Published private(set) var isSwitchingCampus = false

    @Published private(set) var selectedFloorCode: String
    @Published private(set) var floorAreas: [(code: String, name: String)] = []
    @Published private(set) var selectedAreaCode: String = ""
    @Published private(set) var areaStatsMap: [String: LibraryAreaStats] = [:]

    @Published private(set) var viewMode: LibraryViewMode
    @Published private(set) var accessPreference: LibraryAccessPreference

    @Published private(set) var seats: [LibrarySeatInfo] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var requiresLogin = false

    @Published private(set) var planLayout: LibrarySeatLayout?
    @Published private(set) var planImages: LibraryPlanImages?
    @Published private(set) var isPlanLoading = false
    @Published private(set) var planError: String?
    @Published private(set) var floorPlan: LibraryFloorPlan?

    @Published private(set) var myBooking: LibraryMyBooking?
    @Published private(set) var myBookingKnown = false
    @Published private(set) var myBookingFailed = false
    @Published private(set) var isLoadingBooking = false

    @Published private(set) var isBookingActionRunning = false
    @Published var bannerResult: LibraryBookResult?
    @Published var scanPrompt: LibraryScanPrompt?
    @Published var showFirstUseHint: Bool

    @Published private(set) var favorites: Set<String>
    @Published private(set) var lastSeatSuggestion: LibrarySeatSuggestion?
    @Published var highlightedSeatId: String?

    private var hasBootstrapped = false
    private var floorGeneration = 0
    private var seatGeneration = 0
    private var planGeneration = 0
    private var planAreaCode: String?
    private var planImageMemoryCache: [(code: String, images: LibraryPlanImages)] = []
    private var floorPlanForCode: String?
    private var bannerDismissTask: Task<Void, Never>?

    private let defaults = UserDefaults.standard
    private static let keyCampus = "library.preferred_campus"
    private static let keyPendingHome = "library.pending_home_campus"
    private static let keyViewMode = "library.view_mode"
    private static let keyAccessPref = "library.access_preference"
    private static let keyLastCampus = "library.last_campus"
    private static let keyLastFloor = "library.last_floor"
    private static let keyLastArea = "library.last_area"
    private static let keyFavorites = "library.favorite_seats"
    private static let keyLastBooked = "library.last_booked_seat"
    private static let keyHintSeen = "library.first_use_hint_seen"

    init() {
        let savedCampus = LibraryCampus.byId(UserDefaults.standard.string(forKey: Self.keyCampus)) ?? .default
        self.campus = savedCampus
        self.selectedFloorCode = savedCampus.floorCodes.first ?? "xingqing2floor"
        self.viewMode = LibraryViewMode(rawValue: UserDefaults.standard.string(forKey: Self.keyViewMode) ?? "") ?? .plan
        let savedPref = LibraryAccessPreference(rawValue: UserDefaults.standard.string(forKey: Self.keyAccessPref) ?? "") ?? .auto
        self.accessPreference = savedPref
        self.favorites = Set(UserDefaults.standard.stringArray(forKey: Self.keyFavorites) ?? [])
        self.showFirstUseHint = !UserDefaults.standard.bool(forKey: Self.keyHintSeen)
        api.accessPreference = savedPref
    }

    var transportLabel: String { api.activeTransport.label }

    var selectedAreaName: String {
        floorAreas.first(where: { $0.code == selectedAreaCode })?.name ?? api.areaName(of: selectedAreaCode)
    }

    var openFloorAreas: [(code: String, name: String)] {
        floorAreas.filter { item in
            areaStatsMap[item.code]?.isOpen != false
        }
    }

    var activeBooking: LibraryMyBooking? {
        guard let myBooking, !myBooking.isInactive else { return nil }
        return myBooking
    }

    func markFirstUseHintSeen() {
        showFirstUseHint = false
        defaults.set(true, forKey: Self.keyHintSeen)
    }

    func toggleFavorite(_ seatId: String) {
        if favorites.contains(seatId) {
            favorites.remove(seatId)
        } else {
            favorites.insert(seatId)
        }
        defaults.set(Array(favorites).sorted(), forKey: Self.keyFavorites)
    }

    func setAccessPreference(_ pref: LibraryAccessPreference) {
        guard pref != accessPreference else { return }
        accessPreference = pref
        defaults.set(pref.rawValue, forKey: Self.keyAccessPref)
        api.accessPreference = pref
        hasBootstrapped = false
        Task { await bootstrap(force: true) }
    }

    func setViewMode(_ mode: LibraryViewMode) {
        guard mode != viewMode else { return }
        viewMode = mode
        defaults.set(mode.rawValue, forKey: Self.keyViewMode)
        if mode == .plan {
            Task { await refreshFloorPlan() }
        }
        if !selectedAreaCode.isEmpty {
            loadArea(selectedAreaCode, force: true)
        }
    }

    func ensureLoaded() async {
        guard !hasBootstrapped else { return }
        await bootstrap(force: false)
    }

    func handleLoginCompleted() async {
        api.invalidateSession(resetNetworkProbe: false)
        requiresLogin = false
        errorMessage = nil
        hasBootstrapped = false
        await bootstrap(force: true)
    }

    func bootstrap(force: Bool = false) async {
        if hasBootstrapped && !force { return }
        isLoading = true
        errorMessage = nil
        requiresLogin = false

        do {
            try await api.ensureLibraryPage(forceReload: force)
        } catch CampusAPIError.loginRequired {
            let renewed: Bool
            if api.activeTransport == .webvpn || api.prefersWebVPN {
                let seatURL = URL(string: "\(LibraryPages.baseURL)/seat/")!
                let vpnOk = await CasAuthClient.ensureWebVpnServiceSession(entryURL: seatURL, allowWebKit: true)
                if vpnOk {
                    renewed = true
                } else {
                    let casOk = (await onAttemptSilentCasRenewal?()) ?? false
                    if casOk {
                        renewed = await CasAuthClient.ensureWebVpnServiceSession(entryURL: seatURL, allowWebKit: true)
                    } else {
                        renewed = false
                    }
                }
            } else {
                renewed = (await onAttemptSilentCasRenewal?()) ?? false
            }

            if renewed {
                api.invalidateSession(resetNetworkProbe: false)
                do {
                    try await api.ensureLibraryPage(forceReload: true)
                } catch where CampusAPI.isCancellationError(error) {
                    isLoading = false
                    return
                } catch {
                    isLoading = false
                    requiresLogin = true
                    errorMessage = "请先通过学校统一身份认证连接图书馆座位系统。"
                    return
                }
            } else {
                isLoading = false
                requiresLogin = true
                errorMessage = "请先通过学校统一身份认证连接图书馆座位系统。"
                return
            }
        } catch where CampusAPI.isCancellationError(error) {
            isLoading = false
            return
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
            return
        }

        await onPersistCookies?()
        hasBootstrapped = true

        var actual = try? await api.getCurrentCampus()
        let pending = LibraryCampus.byId(defaults.string(forKey: Self.keyPendingHome))
        if let pending, let current = actual, current != pending {
            if (try? await api.switchCampus(pending)) == true {
                actual = pending
            }
        }
        if let pending, actual == pending {
            defaults.removeObject(forKey: Self.keyPendingHome)
        }
        homeCampus = pending ?? actual
        if let actual, actual != campus {
            applyCampus(actual)
            defaults.set(actual.id, forKey: Self.keyCampus)
        }

        await loadMyBookingInternal()

        let isFreeToRestore = myBookingKnown && activeBooking == nil
        if isFreeToRestore,
           let lastCampus = LibraryCampus.byId(defaults.string(forKey: Self.keyLastCampus)),
           lastCampus != campus,
           let home = homeCampus {
            defaults.set(home.id, forKey: Self.keyPendingHome)
            if (try? await api.switchCampus(lastCampus)) == true {
                applyCampus(lastCampus)
            } else {
                defaults.removeObject(forKey: Self.keyPendingHome)
            }
        }

        let targetFloor: String
        let preferredArea: String?
        if isFreeToRestore {
            targetFloor = decodeScopedValue(defaults.string(forKey: Self.keyLastFloor), for: campus)
                .flatMap { campus.floorCodes.contains($0) ? $0 : nil }
                ?? campus.floorCodes.first ?? selectedFloorCode
            preferredArea = decodeScopedValue(defaults.string(forKey: Self.keyLastArea), for: campus)
        } else {
            targetFloor = campus.floorCodes.first ?? selectedFloorCode
            preferredArea = nil
        }

        Task { await api.warmCampusAreas(campus) }
        await loadFloor(targetFloor, preferArea: preferredArea, remember: false)
        await refreshLastSeatSuggestion()
    }

    func restoreHomeCampusOnExitIfNeeded() {
        guard let home = homeCampus, campus != home else { return }
        let target = home
        applyCampus(target)
        defaults.set(target.id, forKey: Self.keyCampus)
        Task {
            if (try? await api.switchCampus(target)) == true {
                defaults.removeObject(forKey: Self.keyPendingHome)
            }
        }
    }

    func reloadAll() async {
        if !hasBootstrapped || requiresLogin {
            await bootstrap(force: true)
            return
        }
        errorMessage = nil
        async let bookingTask: Void = self.loadMyBookingInternal()
        if selectedAreaCode.isEmpty || floorAreas.isEmpty {
            await loadFloor(selectedFloorCode, preferArea: nil, remember: false)
        } else {
            await loadAreaAsync(selectedAreaCode, force: true)
        }
        await bookingTask
        await onPersistCookies?()
        await refreshLastSeatSuggestion()
    }

    func switchCampus(_ target: LibraryCampus) {
        guard target != campus, !isSwitchingCampus else { return }
        isSwitchingCampus = true
        Task {
            defer { isSwitchingCampus = false }
            let home = homeCampus
            let wasHome = (campus == home)
            if let home, target != home {
                defaults.set(home.id, forKey: Self.keyPendingHome)
            }
            let switched = (try? await api.switchCampus(target)) ?? false
            if switched {
                applyCampus(target)
                defaults.set(target.id, forKey: Self.keyCampus)
                defaults.set(target.id, forKey: Self.keyLastCampus)
                if target == home {
                    defaults.removeObject(forKey: Self.keyPendingHome)
                }
                floorAreas = []
                selectedAreaCode = ""
                seats = []
                areaStatsMap = [:]
                planLayout = nil
                planImages = nil
                planAreaCode = nil
                floorPlan = nil
                floorPlanForCode = nil
                Task { await api.warmCampusAreas(target) }
                if let firstFloor = target.floorCodes.first {
                    await loadFloor(firstFloor)
                }
                await refreshLastSeatSuggestion()
            } else {
                if wasHome {
                    defaults.removeObject(forKey: Self.keyPendingHome)
                }
                showBanner(LibraryBookResult(success: false, message: "切换到\(target.displayName)校区失败，请稍后重试"))
            }
        }
    }

    func resetForLogout() {
        hasBootstrapped = false
        floorGeneration += 1
        seatGeneration += 1
        planGeneration += 1
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        myBooking = nil
        myBookingKnown = false
        myBookingFailed = false
        isLoadingBooking = false
        lastSeatSuggestion = nil
        homeCampus = nil
        requiresLogin = false
        errorMessage = nil
        bannerResult = nil
        scanPrompt = nil
        highlightedSeatId = nil
        isBookingActionRunning = false
        isLoading = false
        isPlanLoading = false
        seats = []
        planLayout = nil
        planImages = nil
        planAreaCode = nil
        floorPlan = nil
        floorPlanForCode = nil
        defaults.removeObject(forKey: Self.keyPendingHome)
        defaults.removeObject(forKey: Self.keyLastBooked)
        api.invalidateSession(resetNetworkProbe: true)
    }

    func loadFloor(_ floorCode: String, preferArea: String? = nil, remember: Bool = true) async {
        let gen = floorGeneration + 1
        floorGeneration = gen
        selectedFloorCode = floorCode
        if remember {
            defaults.set(encodeScopedValue(floorCode, for: campus), forKey: Self.keyLastFloor)
        }
        isLoading = true
        errorMessage = nil
        if viewMode == .plan {
            Task { await refreshFloorPlan() }
        }

        do {
            var areas = try await api.getFloorAreas(floorCode: floorCode)
            guard gen == floorGeneration else { return }
            if areas.isEmpty {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard gen == floorGeneration else { return }
                areas = try await api.getFloorAreas(floorCode: floorCode)
                guard gen == floorGeneration else { return }
            }
            if areas.isEmpty, let actual = try? await api.getCurrentCampus(), actual != campus {
                guard gen == floorGeneration else { return }
                applyCampus(actual)
                defaults.set(actual.id, forKey: Self.keyCampus)
                Task { await api.warmCampusAreas(actual) }
                if let first = actual.floorCodes.first {
                    await loadFloor(first, remember: false)
                }
                return
            }
            floorAreas = areas
            areaStatsMap = api.cachedAreaStats
            if areas.isEmpty {
                selectedAreaCode = ""
                seats = []
                isLoading = false
                errorMessage = "当前楼层暂无开放区域。"
                return
            }
            let chosen: String = {
                if let preferArea, areas.contains(where: { $0.code == preferArea }) {
                    return preferArea
                }
                if let firstOpen = areas.first(where: { api.cachedAreaStats[$0.code]?.isOpen != false }) {
                    return firstOpen.code
                }
                return areas[0].code
            }()
            selectedAreaCode = chosen
            await loadAreaAsync(chosen, force: true)
        } catch CampusAPIError.loginRequired {
            guard gen == floorGeneration else { return }
            requiresLogin = true
            isLoading = false
            errorMessage = "图书馆会话已过期，请重新登录。"
        } catch where CampusAPI.isCancellationError(error) {
            guard gen == floorGeneration else { return }
            isLoading = false
            return
        } catch {
            guard gen == floorGeneration else { return }
            floorAreas = []
            seats = []
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    func selectArea(_ code: String) {
        guard code != selectedAreaCode, !code.isEmpty else { return }
        selectedAreaCode = code
        highlightedSeatId = nil
        defaults.set(encodeScopedValue(code, for: campus), forKey: Self.keyLastArea)
        loadArea(code, force: false)
    }

    func loadArea(_ code: String, force: Bool) {
        Task { await loadAreaAsync(code, force: force) }
    }

    private func loadAreaAsync(_ code: String, force: Bool) async {
        if viewMode == .plan {
            isLoading = false
            await loadPlan(areaCode: code, force: force)
        } else {
            await loadSeats(areaCode: code, force: force)
        }
    }

    private func loadSeats(areaCode: String, force: Bool) async {
        let gen = seatGeneration + 1
        seatGeneration = gen
        isLoading = true
        errorMessage = nil
        do {
            let result = try await api.getSeats(areaCode: areaCode)
            guard gen == seatGeneration else { return }
            seats = result.seats
            areaStatsMap = result.stats
            isLoading = false
        } catch CampusAPIError.loginRequired {
            guard gen == seatGeneration else { return }
            requiresLogin = true
            seats = []
            isLoading = false
            errorMessage = "图书馆会话已过期，请重新登录。"
        } catch where CampusAPI.isCancellationError(error) {
            guard gen == seatGeneration else { return }
            isLoading = false
            return
        } catch {
            guard gen == seatGeneration else { return }
            seats = []
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    func loadPlan(areaCode: String, force: Bool = false) async {
        guard !areaCode.isEmpty else { return }
        if !force, planAreaCode == areaCode, planLayout != nil, planImages != nil { return }
        let gen = planGeneration + 1
        planGeneration = gen
        planAreaCode = areaCode
        isPlanLoading = true
        planError = nil

        do {
            async let layoutTask = self.api.getSeatLayout(areaCode: areaCode)
            let cachedImg = planImageMemoryCache.first(where: { $0.code == areaCode })?.images
            let initialImages: LibraryPlanImages
            if let cachedImg {
                initialImages = cachedImg
            } else {
                let baseName = LibraryPages.planBaseImageName(areaCode: areaCode)
                guard let baseBytes = try await api.getPlanImageData(fileName: baseName),
                      let decoded = LibraryPlanImages.decode(baseData: baseBytes) else {
                    throw CampusAPIError.invalidResponse("当前区域暂未提供平面图，可切换为列表选座。")
                }
                initialImages = decoded
            }
            let layout = try await layoutTask
            guard gen == planGeneration else { return }
            cachePlanImage(code: areaCode, images: initialImages)
            planLayout = layout
            planImages = initialImages
            areaStatsMap = api.cachedAreaStats
            if layout.seats.isEmpty {
                planError = "该区域平面图暂无可选座位数据。"
            }
            isPlanLoading = false

            if initialImages.tiles.isEmpty {
                var tileBytes: [Int: Data] = [:]
                for (status, name) in LibraryPages.planTileImageNames(areaCode: areaCode) {
                    if let data = try? await api.getPlanImageData(fileName: name) {
                        tileBytes[status] = data
                    }
                }
                if !tileBytes.isEmpty, gen == planGeneration {
                    let enriched = initialImages.addingTiles(tileBytes)
                    planImages = enriched
                    cachePlanImage(code: areaCode, images: enriched)
                }
            }
        } catch CampusAPIError.loginRequired {
            guard gen == planGeneration else { return }
            requiresLogin = true
            isPlanLoading = false
            planError = "图书馆会话已过期，请重新登录。"
        } catch where CampusAPI.isCancellationError(error) {
            guard gen == planGeneration else { return }
            isPlanLoading = false
            return
        } catch {
            guard gen == planGeneration else { return }
            planLayout = nil
            planImages = nil
            isPlanLoading = false
            planError = error.localizedDescription
        }
    }

    private func cachePlanImage(code: String, images: LibraryPlanImages) {
        planImageMemoryCache.removeAll { $0.code == code }
        planImageMemoryCache.append((code, images))
        while planImageMemoryCache.count > 2 {
            planImageMemoryCache.removeFirst()
        }
    }

    private func refreshFloorPlan() async {
        guard viewMode == .plan, hasBootstrapped else { return }
        let code = selectedFloorCode
        if floorPlanForCode == code, floorPlan != nil { return }
        floorPlanForCode = code
        floorPlan = nil
        guard let layout = try? await api.getSeatLayout(areaCode: code),
              !layout.seats.isEmpty,
              let baseBytes = try? await api.getPlanImageData(fileName: "\(code).jpg"),
              let img = LibraryPlanImages.decode(baseData: baseBytes) else {
            return
        }
        if floorPlanForCode == code {
            floorPlan = LibraryFloorPlan(layout: layout, images: img)
        }
    }

    func refreshMyBooking() async {
        isLoadingBooking = true
        await loadMyBookingInternal()
        isLoadingBooking = false
        await refreshLastSeatSuggestion()
    }

    private func loadMyBookingInternal() async {
        do {
            let result = try await api.fetchMyBooking()
            myBooking = result
            myBookingKnown = true
            myBookingFailed = false
            rememberBookedSeatIfPossible(result)
        } catch {
            myBookingFailed = true
        }
    }

    private func rememberBookedSeatIfPossible(_ booking: LibraryMyBooking?) {
        guard let booking, !booking.isInactive,
              let seatId = booking.seatId?.trimmingCharacters(in: .whitespacesAndNewlines), !seatId.isEmpty,
              !api.isForeignArea(booking.area),
              let areaName = booking.area,
              let matched = floorAreas.first(where: { $0.name == areaName }) else { return }
        let record = LibraryLastSeatRecord(campusId: campus.id, areaCode: matched.code, seatId: seatId)
        defaults.set(record.encoded(), forKey: Self.keyLastBooked)
    }

    func refreshLastSeatSuggestion() async {
        guard myBookingKnown, activeBooking == nil,
              let last = LibraryLastSeatRecord.decode(defaults.string(forKey: Self.keyLastBooked)) else {
            lastSeatSuggestion = nil
            return
        }
        let initial = LibrarySeatSuggestion.build(last: last, campus: campus, states: nil)
        lastSeatSuggestion = initial
        if case .otherCampus = initial { return }

        var states: [String: LibrarySeatOccupancy]?
        if let layout = try? await api.getSeatLayout(areaCode: last.areaCode), !layout.seats.isEmpty {
            states = Dictionary(uniqueKeysWithValues: layout.seats.map { ($0.seatId, LibrarySeatOccupancy.of($0)) })
        } else if let seatResp = try? await api.getSeats(areaCode: last.areaCode), !seatResp.seats.isEmpty {
            states = Dictionary(uniqueKeysWithValues: seatResp.seats.map { ($0.seatId, LibrarySeatOccupancy.of($0)) })
        }
        if activeBooking == nil {
            lastSeatSuggestion = LibrarySeatSuggestion.build(last: last, campus: campus, states: states)
        }
    }

    func jumpToSuggestedSeat(areaCode: String, seatId: String) {
        highlightedSeatId = seatId
        showBanner(LibraryBookResult(success: true, message: "已定位到座位 \(seatId)，请确认后点击预约"))
        if areaCode == selectedAreaCode {
            return
        }
        if floorAreas.contains(where: { $0.code == areaCode }) {
            selectArea(areaCode)
            highlightedSeatId = seatId
            return
        }
        Task {
            await api.warmCampusAreas(campus)
            if let floor = api.floorCode(of: areaCode), campus.floorCodes.contains(floor) {
                await loadFloor(floor, preferArea: areaCode)
                highlightedSeatId = seatId
            }
        }
    }

    // MARK: - Booking, Swapping, Check-in, Leave, Cancel & QR Scan

    func bookSeat(_ seatId: String, areaOverride: String? = nil) {
        performSeatMutation(seatId: seatId, areaOverride: areaOverride) { area in
            await self.api.bookSeat(seatId: seatId, areaCode: area, autoSwap: true)
        }
    }

    func swapSeat(_ seatId: String, areaOverride: String? = nil) {
        performSeatMutation(seatId: seatId, areaOverride: areaOverride) { area in
            await self.api.swapSeat(seatId: seatId, areaCode: area)
        }
    }

    private func performSeatMutation(
        seatId: String,
        areaOverride: String?,
        operation: @escaping (String) async -> LibraryBookResult
    ) {
        guard !isBookingActionRunning else { return }
        let resolvedArea = areaOverride
            ?? (selectedAreaCode.isEmpty ? nil : selectedAreaCode)
            ?? guessLibraryAreaCode(seatId: seatId)
        guard let area = resolvedArea else {
            showBanner(LibraryBookResult(success: false, message: "无法确定该座位所属区域，请先选择区域。"))
            return
        }
        isBookingActionRunning = true
        bannerResult = nil
        Task {
            defer { isBookingActionRunning = false }
            let result = await operation(area)
            showBanner(result)
            if result.success {
                let record = LibraryLastSeatRecord(campusId: campus.id, areaCode: area, seatId: seatId)
                defaults.set(record.encoded(), forKey: Self.keyLastBooked)
                homeCampus = campus
                defaults.removeObject(forKey: Self.keyPendingHome)
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            await refreshAfterMutation()
        }
    }

    func executeBookingAction(label: String, url: String) {
        guard !isBookingActionRunning else { return }
        isBookingActionRunning = true
        Task {
            defer { isBookingActionRunning = false }
            let result = await api.executeAction(url)
            showBanner(LibraryBookResult(success: result.success, message: "\(label)：\(result.message)", finalURL: result.finalURL))
            await refreshAfterMutation()
        }
    }

    private func refreshAfterMutation() async {
        async let bookingTask: Void = self.loadMyBookingInternal()
        if !selectedAreaCode.isEmpty {
            if viewMode == .plan {
                await loadPlan(areaCode: selectedAreaCode, force: true)
            } else {
                await loadSeats(areaCode: selectedAreaCode, force: true)
            }
        }
        await bookingTask
        await onPersistCookies?()
        await refreshLastSeatSuggestion()
    }

    func handleScannedQR(_ qr: LibrarySeatQr) {
        Task {
            let targetCampus = qr.campus
            if targetCampus != campus {
                let home = homeCampus ?? campus
                defaults.set(home.id, forKey: Self.keyPendingHome)
                if (try? await api.switchCampus(targetCampus)) == true {
                    applyCampus(targetCampus)
                    defaults.set(targetCampus.id, forKey: Self.keyCampus)
                } else {
                    defaults.removeObject(forKey: Self.keyPendingHome)
                    showBanner(LibraryBookResult(success: false, message: "未能自动切换到\(targetCampus.displayName)校区，请先在右上角手动切换校区后再扫码。"))
                    return
                }
            }
            scanPrompt = LibraryScanPrompt(qr: qr, status: nil, checking: true)
            Task {
                let status = try? await api.checkSeatAvailability(qr: qr)
                if self.scanPrompt?.qr == qr {
                    self.scanPrompt = LibraryScanPrompt(qr: qr, status: status, checking: false)
                }
            }
            await api.warmCampusAreas(campus)
            if let floor = api.floorCode(of: qr.areaCode), campus.floorCodes.contains(floor) {
                viewMode = .plan
                await loadFloor(floor, preferArea: qr.areaCode, remember: false)
                highlightedSeatId = qr.seat
            }
            await loadMyBookingInternal()
        }
    }

    func showBanner(_ result: LibraryBookResult) {
        bannerDismissTask?.cancel()
        bannerResult = result
        let durationNs: UInt64 = result.success ? 4_000_000_000 : 6_000_000_000
        bannerDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            if self?.bannerResult == result {
                self?.bannerResult = nil
            }
        }
    }

    private func applyCampus(_ value: LibraryCampus) {
        campus = value
        selectedFloorCode = value.floorCodes.first ?? selectedFloorCode
    }

    private func encodeScopedValue(_ code: String, for campus: LibraryCampus) -> String {
        "\(campus.id)|\(code)"
    }

    private func decodeScopedValue(_ raw: String?, for campus: LibraryCampus) -> String? {
        guard let raw, raw.hasPrefix("\(campus.id)|") else { return nil }
        let code = String(raw.dropFirst(campus.id.count + 1))
        return code.isEmpty ? nil : code
    }
}
