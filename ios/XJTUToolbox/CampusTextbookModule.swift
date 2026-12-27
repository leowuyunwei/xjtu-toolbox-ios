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

struct TextbookPage: Identifiable, Equatable {
    var id: Int { index }
    let index: Int
    let typeIndex: Int
    let numInType: Int
    let fileName: String

    var typeName: String {
        guard typeIndex >= 0, typeIndex < TextbookPaging.typeNames.count else { return "页面" }
        return TextbookPaging.typeNames[typeIndex]
    }

    var label: String {
        if typeIndex == TextbookPaging.typeContent {
            return "第 \(numInType) 页"
        }
        if TextbookPaging.singlePageTypes.contains(typeIndex) {
            return typeName
        }
        return "\(typeName) \(numInType)"
    }
}

struct TextbookBookHandle: Equatable {
    let ssno: String
    let title: String
    let jpgPath: String
    let pages: [TextbookPage]
    let bookPages: Int
}

enum TextbookPaging {
    static let typeCount = 8
    static let typeContent = 5
    static let prefixes = ["cov", "bok", "leg", "fow", "!", "", "att", "cov"]
    static let typeNames = ["封面", "书名页", "版权页", "前言", "目录", "正文", "附录", "封底"]
    static let singlePageTypes: Set<Int> = [0, 1, 2, 7]

    static func fileName(numInType: Int, typeIndex: Int) -> String {
        let prefix = (typeIndex >= 0 && typeIndex < prefixes.count) ? prefixes[typeIndex] : ""
        let digits = String(numInType)
        let padCount = max(0, 6 - prefix.count - digits.count)
        return prefix + String(repeating: "0", count: padCount) + digits
    }

    /// Expands 8 `(start, end)` pairs into a flat linear page list, safely skipping empty (`start > end` or `start <= 0`) sections.
    static func flatten(pairs: [(Int, Int)]) -> [TextbookPage] {
        var out: [TextbookPage] = []
        for (typeIndex, pair) in pairs.enumerated() {
            let start = pair.0
            let end = pair.1
            guard start > 0, start <= end else { continue }
            for num in start...end {
                out.append(TextbookPage(
                    index: out.count,
                    typeIndex: typeIndex,
                    numInType: num,
                    fileName: fileName(numInType: num, typeIndex: typeIndex)
                ))
            }
        }
        return out
    }

    static func sectionStarts(pages: [TextbookPage]) -> [(typeIndex: Int, typeName: String, pageIndex: Int)] {
        var seen = Set<Int>()
        var result: [(typeIndex: Int, typeName: String, pageIndex: Int)] = []
        for page in pages where seen.insert(page.typeIndex).inserted {
            result.append((page.typeIndex, page.typeName, page.index))
        }
        return result
    }
}

private enum TextbookPageDiskCache {
    private static let maxBytes: Int64 = 120 * 1024 * 1024

    private static var rootURL: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("jiaocai1", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func sanitize(_ raw: String) -> String {
        raw.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
    }

    static func looksLikeImage(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let b = [UInt8](data.prefix(8))
        let isJPEG = b[0] == 0xFF && b[1] == 0xD8
        let isPNG = b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47
        let isGIF = b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46
        let isWEBP = b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
        let isBMP = b[0] == 0x42 && b[1] == 0x4D
        return isJPEG || isPNG || isGIF || isWEBP || isBMP
    }

    static func read(ssno: String, fileName: String) -> Data? {
        guard let root = rootURL else { return nil }
        let file = root
            .appendingPathComponent(sanitize(ssno), isDirectory: true)
            .appendingPathComponent("\(sanitize(fileName)).img")
        guard let data = try? Data(contentsOf: file), looksLikeImage(data) else { return nil }
        return data
    }

    static func write(_ data: Data, ssno: String, fileName: String) {
        guard looksLikeImage(data), let root = rootURL else { return }
        let dir = root.appendingPathComponent(sanitize(ssno), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("\(sanitize(fileName)).img")
        try? data.write(to: target, options: .atomic)
        trimIfNeeded(root: root)
    }

    private static func trimIfNeeded(root: URL) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for dir in dirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            var dirSize: Int64 = 0
            var latest = Date.distantPast
            for file in files {
                let vals = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                dirSize += Int64(vals?.fileSize ?? 0)
                if let m = vals?.contentModificationDate, m > latest { latest = m }
            }
            total += dirSize
            entries.append((dir, dirSize, latest))
        }
        guard total > maxBytes else { return }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard total > maxBytes else { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

// MARK: - Redirect & Cookie Delegate

private final class TextbookRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar
    private let lock = NSLock()
    private var usingWebVPN = true

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
    }

    func setUsingWebVPN(_ enabled: Bool) {
        lock.lock()
        usingWebVPN = enabled
        lock.unlock()
    }

    private func isUsingWebVPN() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return usingWebVPN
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
        if isUsingWebVPN() {
            if let url = next.url {
                let host = url.host?.lowercased() ?? ""
                if host != "login.xjtu.edu.cn",
                   host != WebVPNCodec.institution,
                   let wrapped = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
                    next.url = wrapped
                }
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
        }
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
            saveCookies(from: http)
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

// MARK: - Textbook API (`jiaocai.lib.xjtu.edu.cn`)

@MainActor
final class CampusTextbookAPI {
    static let portalURL = URL(string: "https://jiaocai.lib.xjtu.edu.cn/")!
    private static let baseURL = "https://jiaocai.lib.xjtu.edu.cn"
    private static let readerBaseURL = "https://jiaocai1.lib.xjtu.edu.cn"
    private static let guajieBaseURL = "http://jiaocai1.lib.xjtu.edu.cn:9088"
    private static let casEntryURL = URL(string: "https://login.xjtu.edu.cn/cas/login?service=https://jiaocai.lib.xjtu.edu.cn/sso/login/3rd/17071")!
    private static let fid = "17071"
    private static let pageId = "13858"
    private static let searchId = "10700"
    private static let channel = "100"
    private static let allowedPortalHosts: Set<String> = [
        "jiaocai.lib.xjtu.edu.cn",
        "jiaocai1.lib.xjtu.edu.cn",
        "login.xjtu.edu.cn"
    ]

    private static let logoutRegex = try? NSRegularExpression(pattern: #"var\s+logoutUrl\s*=\s*"([^"]+)""#)
    private static let unicodeRegex = try? NSRegularExpression(pattern: #"\\u([0-9a-fA-F]{4})"#)
    private static let ssnoRegex = try? NSRegularExpression(pattern: #"jiaocai1\.lib\.xjtu\.edu\.cn[^"'<>\s]*?[?&]ssno=(\d+)"#)
    private static let jpgPathRegex = try? NSRegularExpression(pattern: #"jpgPath:\s*"([^"]+)""#)
    private static let pagesArrayRegex = try? NSRegularExpression(pattern: #"var\s+pages\s*=\s*(\[\[.*?\]\]);"#, options: [.dotMatchesLineSeparators])
    private static let pairRegex = try? NSRegularExpression(pattern: #"\[\s*(-?\d+)\s*,\s*(-?\d+)\s*\]"#)
    private static let bookPagesRegex = try? NSRegularExpression(pattern: #"var\s+bookPages\s*=\s*(\d+)"#)
    private static let headTitleRegex = try? NSRegularExpression(pattern: #"<title[^>]*>(.*?)</title>"#, options: [.dotMatchesLineSeparators, .caseInsensitive])

    private static let gbkEncoding: String.Encoding = {
        let cfEnc = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return String.Encoding(rawValue: cfEnc)
    }()

    private let cookieJar = CampusCookieJar()
    private let delegate: TextbookRedirectDelegate
    private let session: URLSession
    var usingWebVPN = true
    private var primedJpgPaths = Set<String>()

    var onAttemptSilentCasRenewal: (() async -> Bool)?

    init() {
        let del = TextbookRedirectDelegate(cookieJar: cookieJar)
        del.setUsingWebVPN(true)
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
        usingWebVPN = true
        cookieJar.clear()
        primedJpgPaths.removeAll()
        delegate.setUsingWebVPN(true)
    }

    func currentPortalWebURL() -> URL {
        let plain = "\(Self.baseURL)/"
        let target = usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
        return URL(string: target) ?? Self.portalURL
    }

    func prepareWebCookies() async {
        await syncCookiesToWebKit()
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
            let plain = "\(Self.readerBaseURL)/front/reader/goRead?ssno=\(ssno)&channel=\(Self.channel)&jpgread=1"
            let target = usingWebVPN ? WebVPNCodec.toVpnURL(plain) : plain
            if let url = URL(string: target) { return url }
        }
        let numericId = book.id.split(separator: "_").last.map(String.init) ?? book.id
        let fallbackPlain = "\(Self.baseURL)/engine2/d/\(numericId)/\(book.engineInstanceId)/0/\(book.appId)?pageId=\(Self.pageId)&engineInstanceId=\(book.engineInstanceId)"
        let fallbackTarget = usingWebVPN ? WebVPNCodec.toVpnURL(fallbackPlain) : fallbackPlain
        return URL(string: fallbackTarget) ?? Self.portalURL
    }

    // MARK: - Native Reader (`jiaocai1.lib.xjtu.edu.cn`)

    func openBook(ssno: String) async throws -> TextbookBookHandle {
        let cleanSsno = ssno.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSsno.isEmpty else {
            throw CampusAPIError.service("缺少电子教材编号（ssno）。")
        }

        let primaryURL = "\(Self.readerBaseURL)/front/reader/goRead?ssno=\(cleanSsno)&channel=\(Self.channel)&jpgread=1"
        let primaryHTML = try await getWithPortalRedirect(
            urlString: primaryURL,
            referer: "\(Self.readerBaseURL)/front/"
        )
        if let handle = Self.parseReaderHandle(ssno: cleanSsno, html: primaryHTML) {
            return handle
        }

        let fallbackURL = "\(Self.guajieBaseURL)/guajie/common?ssno=\(cleanSsno)&cpage=1&channel=\(Self.channel)"
        if let fallbackHTML = try? await getWithPortalRedirect(
            urlString: fallbackURL,
            referer: "\(Self.readerBaseURL)/front/"
        ), let handle = Self.parseReaderHandle(ssno: cleanSsno, html: fallbackHTML) {
            return handle
        }

        throw CampusAPIError.service("未能读取该电子教材的页面目录，该书目可能暂未开放全文阅读。")
    }

    func fetchPageImageData(
        handle: TextbookBookHandle,
        page: TextbookPage,
        allowReopen: Bool = true
    ) async throws -> (data: Data, refreshedHandle: TextbookBookHandle?) {
        if let cached = TextbookPageDiskCache.read(ssno: handle.ssno, fileName: page.fileName) {
            return (cached, nil)
        }

        await primeBookIfNeeded(handle)
        let plainURL = "\(Self.readerBaseURL)/jpath/\(handle.jpgPath)\(page.fileName).jpg?zoom=0"
        let plainReferer = "\(Self.readerBaseURL)/jpath/reader/reader.shtml"

        let bytes = try await rawGETImage(urlString: plainURL, referer: plainReferer)
        if TextbookPageDiskCache.looksLikeImage(bytes) {
            TextbookPageDiskCache.write(bytes, ssno: handle.ssno, fileName: page.fileName)
            return (bytes, nil)
        }

        if allowReopen {
            primedJpgPaths.remove(handle.jpgPath)
            let fresh = try await openBook(ssno: handle.ssno)
            let targetPage = fresh.pages.first(where: { $0.fileName == page.fileName })
                ?? (page.index < fresh.pages.count ? fresh.pages[page.index] : fresh.pages.first)
            if let targetPage {
                let retry = try await fetchPageImageData(handle: fresh, page: targetPage, allowReopen: false)
                return (retry.data, fresh)
            }
        }

        throw CampusAPIError.service("本页图像加载失败，可点击右上角刷新或切换网页阅读。")
    }

    private func primeBookIfNeeded(_ handle: TextbookBookHandle) async {
        guard let first = handle.pages.first else { return }
        guard primedJpgPaths.insert(handle.jpgPath).inserted else { return }
        let plainURL = "\(Self.readerBaseURL)/jpath/\(handle.jpgPath)\(first.fileName).jpg?pi=2&zoom=0"
        let plainReferer = "\(Self.readerBaseURL)/jpath/reader/reader.shtml"
        _ = try? await rawGETImage(urlString: plainURL, referer: plainReferer)
    }

    private func rawGETImage(urlString: String, referer: String) async throws -> Data {
        delegate.setUsingWebVPN(usingWebVPN)
        let targetString = usingWebVPN ? WebVPNCodec.toVpnURL(urlString) : urlString
        let targetReferer = usingWebVPN ? WebVPNCodec.toVpnURL(referer) : referer
        guard let url = URL(string: targetString) else {
            throw CampusAPIError.service("教材页面地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = "GET"
        req.setValue("image/avif,image/webp,image/png,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        req.setValue(targetReferer, forHTTPHeaderField: "Referer")
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            if let finalURL = http?.url, usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
                CasAuthClient.resetWebVpnCache()
                throw CampusAPIError.loginRequired
            }
            if status == 401 || status == 403 {
                throw CampusAPIError.loginRequired
            }
            if status >= 500 {
                throw CampusAPIError.service("教材图像服务暂不可用（HTTP \(status)）")
            }
            return data
        } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
            usingWebVPN = true
            delegate.setUsingWebVPN(true)
            _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
            await syncCookiesFromSystem()
            return try await rawGETImage(urlString: urlString, referer: referer)
        }
    }

    private static func parseReaderHandle(ssno: String, html: String) -> TextbookBookHandle? {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        guard let jpgMatch = jpgPathRegex?.firstMatch(in: html, range: fullRange),
              jpgMatch.numberOfRanges > 1,
              let pagesMatch = pagesArrayRegex?.firstMatch(in: html, range: fullRange),
              pagesMatch.numberOfRanges > 1 else {
            return nil
        }

        let jpgPath = ns.substring(with: jpgMatch.range(at: 1))
        let rangesRaw = ns.substring(with: pagesMatch.range(at: 1))
        guard let pairRegex else { return nil }

        let rangesNS = rangesRaw as NSString
        let pairs = pairRegex.matches(in: rangesRaw, range: NSRange(location: 0, length: rangesNS.length)).compactMap { m -> (Int, Int)? in
            guard m.numberOfRanges > 2,
                  let a = Int(rangesNS.substring(with: m.range(at: 1))),
                  let b = Int(rangesNS.substring(with: m.range(at: 2))) else {
                return nil
            }
            return (a, b)
        }
        guard pairs.count == TextbookPaging.typeCount else { return nil }

        let pages = TextbookPaging.flatten(pairs: pairs)
        guard !pages.isEmpty else { return nil }

        let title: String = {
            if let tMatch = headTitleRegex?.firstMatch(in: html, range: fullRange),
               tMatch.numberOfRanges > 1 {
                return stripHTML(ns.substring(with: tMatch.range(at: 1)))
            }
            return ""
        }()

        let bookPages: Int = {
            if let bMatch = bookPagesRegex?.firstMatch(in: html, range: fullRange),
               bMatch.numberOfRanges > 1 {
                return Int(ns.substring(with: bMatch.range(at: 1))) ?? 0
            }
            return 0
        }()

        return TextbookBookHandle(
            ssno: ssno,
            title: title,
            jpgPath: jpgPath,
            pages: pages,
            bookPages: bookPages
        )
    }

    // MARK: - Portal Redirect Chain (`PortalRedirect.kt`)

    private func getWithPortalRedirect(
        urlString: String,
        referer: String = "https://jiaocai.lib.xjtu.edu.cn/"
    ) async throws -> String {
        if usingWebVPN {
            _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
        }
        await syncCookiesFromSystem()
        delegate.setUsingWebVPN(usingWebVPN)

        var didTryRenewal = false

        while true {
            do {
                var body = try await rawGET(urlString: urlString, referer: referer)
                var round = 0
                while Self.needsPortalLogin(body) && round < 3 {
                    round += 1
                    let ok = await followPortalChain(startPage: body, referer: referer)
                    if !ok { break }
                    body = try await rawGET(urlString: urlString, referer: referer)
                }

                if Self.needsPortalLogin(body) || Self.looksLikeCasForm(body) {
                    if !didTryRenewal {
                        didTryRenewal = true
                        let ok = await performSilentTextbookRenewal()
                        if ok {
                            await syncCookiesFromSystem()
                            continue
                        }
                    }
                    throw CampusAPIError.loginRequired
                }

                await persistCampusCookies()
                return body
            } catch CampusAPIError.loginRequired {
                if !didTryRenewal {
                    didTryRenewal = true
                    let ok = await performSilentTextbookRenewal()
                    if ok {
                        await syncCookiesFromSystem()
                        continue
                    }
                }
                throw CampusAPIError.loginRequired
            }
        }
    }

    private func performSilentTextbookRenewal() async -> Bool {
        if usingWebVPN {
            let vpnOk = await CasAuthClient.ensureWebVpnServiceSession(entryURL: Self.casEntryURL, allowWebKit: true)
            if vpnOk { return true }
            let casOk = (await onAttemptSilentCasRenewal?()) ?? false
            guard casOk else { return false }
            return await CasAuthClient.ensureWebVpnServiceSession(entryURL: Self.casEntryURL, allowWebKit: true)
        } else {
            let casOk = (await onAttemptSilentCasRenewal?()) ?? false
            if casOk {
                await syncCookiesFromSystem()
                _ = try? await rawGET(urlString: Self.casEntryURL.absoluteString, referer: "\(Self.baseURL)/", ajax: false)
            }
            return casOk
        }
    }

    private func followPortalChain(startPage: String, referer: String) async -> Bool {
        var page = startPage
        var seen = Set<String>()
        for _ in 0..<5 {
            guard let next = Self.nextPortalHop(from: page) else {
                return true
            }
            guard seen.insert(next).inserted else {
                return false
            }
            guard let fetched = try? await rawGET(urlString: next, referer: referer, ajax: false) else {
                return false
            }
            page = fetched
        }
        return false
    }

    private func rawGET(urlString: String, referer: String, ajax: Bool = true) async throws -> String {
        delegate.setUsingWebVPN(usingWebVPN)
        let targetString = usingWebVPN ? WebVPNCodec.toVpnURL(urlString) : urlString
        let targetReferer = usingWebVPN ? WebVPNCodec.toVpnURL(referer) : referer
        guard let url = URL(string: targetString) else {
            throw CampusAPIError.service("教材系统请求地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "GET"
        req.setValue(targetReferer, forHTTPHeaderField: "Referer")
        if ajax {
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        req.setValue(CampusHTTPConstants.userAgent, forHTTPHeaderField: "User-Agent")
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            if let finalURL = http?.url, usingWebVPN && WebVPNCodec.isLoginLanding(finalURL) {
                CasAuthClient.resetWebVpnCache()
                throw CampusAPIError.loginRequired
            }
            if status == 401 || status == 403 {
                throw CampusAPIError.loginRequired
            }
            if status >= 500 {
                throw CampusAPIError.service("教材系统暂不可用（HTTP \(status)）")
            }
            return Self.decodeSmart(data)
        } catch let err as URLError where !usingWebVPN && Self.shouldFallbackWebVPN(err) {
            usingWebVPN = true
            delegate.setUsingWebVPN(true)
            _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
            await syncCookiesFromSystem()
            return try await rawGET(urlString: urlString, referer: referer, ajax: ajax)
        }
    }

    private static func decodeSmart(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let gbk = String(data: data, encoding: gbkEncoding) {
            return gbk
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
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
        case .timedOut,
             .cannotConnectToHost,
             .cannotFindHost,
             .networkConnectionLost,
             .dnsLookupFailed,
             .cannotLoadFromNetwork,
             .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return true
        default:
            let nsErr = err as NSError
            return nsErr.domain == NSURLErrorDomain && (-1206 ... -1200).contains(nsErr.code)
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
        let all = cookieJar.allCookies().filter { SessionCookieVault.isCampusDomain($0.domain) }
        guard !all.isEmpty else { return }
        let promoted = SessionCookieVault.promoteSessionCookies(all)
        SessionCookieVault.save(promoted)
        await syncCookiesToWebKit(promoted)
    }

    private func syncCookiesToWebKit(_ cookies: [HTTPCookie]? = nil) async {
        let targets = cookies ?? cookieJar.allCookies().filter { SessionCookieVault.isCampusDomain($0.domain) }
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in targets {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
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
    @Published private(set) var usingWebVPN = true
    @Published var errorMessage: String?

    let api = CampusTextbookAPI()
    private var searchGeneration = 0
    private var sessionGeneration = 0
    private let pageSize = 20

    var onAttemptSilentCasRenewal: (() async -> Bool)? {
        didSet { api.onAttemptSilentCasRenewal = onAttemptSilentCasRenewal }
    }

    func toggleWebVPN() async {
        searchGeneration += 1
        errorMessage = nil
        api.usingWebVPN = true
        usingWebVPN = true
        api.resetForLogout()
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await search()
        }
    }

    func syncUsingWebVPN() {
        usingWebVPN = api.usingWebVPN
    }

    func resetForLogout() {
        searchGeneration += 1
        sessionGeneration += 1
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
            usingWebVPN = api.usingWebVPN
            results = items
            hasMore = items.count >= pageSize
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            guard gen == searchGeneration else { return }
            usingWebVPN = api.usingWebVPN
            requiresLogin = true
            errorMessage = "请先登录统一身份认证后检索交大电子教材。"
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == searchGeneration else { return }
            usingWebVPN = api.usingWebVPN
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
            usingWebVPN = api.usingWebVPN
            let existingIDs = Set(results.map(\.id))
            let uniqueMore = more.filter { !existingIDs.contains($0.id) }
            results.append(contentsOf: uniqueMore)
            currentPage = nextPage
            hasMore = more.count >= pageSize
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == searchGeneration else { return }
            usingWebVPN = api.usingWebVPN
            errorMessage = error.localizedDescription
        }
    }

    func resolveSsno(for book: TextbookItem) async throws -> String? {
        if let ssno = book.ssno?.nilIfBlank {
            return ssno
        }
        let sessionGen = sessionGeneration
        isResolvingReader = true
        defer { if sessionGen == sessionGeneration { isResolvingReader = false } }
        let fetched = try await api.fetchSsno(for: book)
        guard sessionGen == sessionGeneration else { return nil }
        usingWebVPN = api.usingWebVPN
        if let fetched, let idx = results.firstIndex(where: { $0.id == book.id }) {
            results[idx].ssno = fetched
        }
        return fetched?.nilIfBlank
    }

    func prepareWebCookies() async {
        if api.usingWebVPN {
            _ = await CasAuthClient.ensureWebVpnGatewaySession(allowWebKit: true)
        }
        await api.prepareWebCookies()
    }

    func resolveReaderURL(for book: TextbookItem) async -> URL {
        let ssno = try? await resolveSsno(for: book)
        usingWebVPN = api.usingWebVPN
        await prepareWebCookies()
        return api.readerURL(for: book, resolvedSsno: ssno)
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
        .safeRefreshable {
            if !textbookStore.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await textbookStore.search()
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await textbookStore.prepareWebCookies()
                        showPortalWeb = true
                    }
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
            SharedSessionWebSheet(url: textbookStore.api.currentPortalWebURL(), title: "交大教材中心")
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
            HStack {
                Text("交大教材教参")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Spacer()
                Label("WebVPN", systemImage: "network.badge.shield.half.filled")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.22), in: Capsule())
            }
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
                .accessibilityLabel("清空搜索")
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
    @State private var nativeReaderTarget: NativeReaderTarget?
    @State private var webReaderTarget: ReaderTarget?
    @State private var readerNotice: String?

    private struct ReaderTarget: Identifiable {
        let id = UUID()
        let url: URL
    }

    private struct NativeReaderTarget: Identifiable {
        let id = UUID()
        let ssno: String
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

                    if let readerNotice {
                        InlineMessage(text: readerNotice, icon: "info.circle.fill")
                    }

                    Button {
                        Task {
                            readerNotice = nil
                            do {
                                if let ssno = try await textbookStore.resolveSsno(for: book) {
                                    await textbookStore.prepareWebCookies()
                                    nativeReaderTarget = NativeReaderTarget(ssno: ssno)
                                } else {
                                    readerNotice = "该书目暂无电子全文（仅纸本馆藏），可点击下方打开馆藏详情页查看。"
                                }
                            } catch where CampusAPI.isCancellationError(error) {
                                return
                            } catch {
                                readerNotice = error.localizedDescription
                            }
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

                    Button {
                        Task {
                            let url = await textbookStore.resolveReaderURL(for: book)
                            webReaderTarget = ReaderTarget(url: url)
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "safari")
                            Text("打开馆藏详情 / 网页阅读")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                        }
                        .foregroundStyle(Color.campusBlue)
                        .padding(.vertical, 10)
                        .campusCard()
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
            .fullScreenCover(item: $nativeReaderTarget) { target in
                TextbookNativeReaderSheet(
                    book: book,
                    ssno: target.ssno,
                    textbookStore: textbookStore
                )
            }
            .sheet(item: $webReaderTarget) { target in
                SharedSessionWebSheet(url: target.url, title: book.title)
            }
        }
    }
}

private struct TextbookNativeReaderSheet: View {
    let book: TextbookItem
    let ssno: String
    @ObservedObject var textbookStore: CampusTextbookStore
    @Environment(\.dismiss) private var dismiss

    @State private var handle: TextbookBookHandle?
    @State private var currentIndex: Int = 0
    @State private var currentImage: UIImage?
    @State private var isOpeningBook = true
    @State private var isLoadingPage = false
    @State private var errorMessage: String?
    @State private var webFallbackURL: IdentifiableFallbackURL?
    @State private var sliderValue: Double = 0
    @State private var isDraggingSlider = false

    private struct IdentifiableFallbackURL: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var dragOffset: CGSize = .zero
    @State private var lastDragOffset: CGSize = .zero
    @State private var canvasSize: CGSize = .zero
    @State private var pageLoadTask: Task<Void, Never>?
    @State private var pageLoadGeneration = 0

    private var bookTitle: String { book.title }
    private var lastPageKey: String { "xjtu.textbook.lastpage.\(ssno)" }

    private var currentPage: TextbookPage? {
        guard let handle, currentIndex >= 0, currentIndex < handle.pages.count else { return nil }
        return handle.pages[currentIndex]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                readerCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.campusCanvas)

                if let handle, !handle.pages.isEmpty {
                    bottomControls(handle: handle)
                }
            }
            .navigationTitle(handle?.title.nilIfBlank ?? bookTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await loadPage(index: currentIndex, forceReloadBook: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新加载当前页")

                    Button {
                        Task {
                            await textbookStore.prepareWebCookies()
                            let url = textbookStore.api.readerURL(for: book, resolvedSsno: ssno)
                            webFallbackURL = IdentifiableFallbackURL(url: url)
                        }
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("在网页阅读器中打开")
                }
            }
            .sheet(item: $webFallbackURL) { target in
                SharedSessionWebSheet(url: target.url, title: bookTitle)
            }
            .onDisappear {
                pageLoadTask?.cancel()
                pageLoadTask = nil
            }
            .task {
                await openBookAndLoadInitialPage()
            }
        }
    }

    @ViewBuilder
    private var readerCanvas: some View {
        if isOpeningBook {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在打开电子教材…")
                    .font(.subheadline)
                    .foregroundStyle(Color.campusMuted)
            }
        } else if let errorMessage, currentImage == nil {
            VStack(spacing: 14) {
                Image(systemName: "book.closed")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.campusMuted)
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(Color.campusMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                HStack(spacing: 12) {
                    Button("重试") {
                        Task { await openBookAndLoadInitialPage() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("网页阅读") {
                        Task {
                            await textbookStore.prepareWebCookies()
                            let url = textbookStore.api.readerURL(for: book, resolvedSsno: ssno)
                            webFallbackURL = IdentifiableFallbackURL(url: url)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        } else {
            GeometryReader { geo in
                ZStack {
                    if let uiImage = currentImage {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(zoomScale)
                            .offset(dragOffset)
                            .gesture(magnificationGesture)
                            .simultaneousGesture(panGesture(containerSize: geo.size))
                            .onTapGesture(count: 2) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    if zoomScale > 1.05 {
                                        resetZoom()
                                    } else {
                                        zoomScale = 2.2
                                        lastZoomScale = 2.2
                                    }
                                }
                            }
                    }

                    if isLoadingPage {
                        ProgressView()
                            .padding(14)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }

                    if let errorMessage, currentImage != nil {
                        VStack {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Color.campusOrange)
                                Text(errorMessage)
                                    .font(.caption)
                                    .foregroundStyle(Color.campusInk)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Button("重试") {
                                    pageLoadTask?.cancel()
                                    let idx = currentIndex
                                    pageLoadTask = Task { await loadPage(index: idx, forceReloadBook: false) }
                                }
                                .font(.caption.weight(.semibold))
                                Button("网页") {
                                    Task {
                                        await textbookStore.prepareWebCookies()
                                        let url = textbookStore.api.readerURL(for: book, resolvedSsno: ssno)
                                        webFallbackURL = IdentifiableFallbackURL(url: url)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .padding(12)
                            Spacer()
                        }
                    }

                    if zoomScale > 1.05 {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        resetZoom()
                                    }
                                } label: {
                                    Label("复位缩放", systemImage: "arrow.down.right.and.arrow.up.left")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.campusInk)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 7)
                                        .background(.ultraThinMaterial, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .padding(14)
                            }
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .onAppear { canvasSize = geo.size }
                .onChange(of: geo.size) { _, newSize in
                    canvasSize = newSize
                    dragOffset = clampedOffset(dragOffset, for: zoomScale, in: newSize)
                    lastDragOffset = dragOffset
                }
            }
        }
    }

    private func clampedOffset(_ raw: CGSize, for scale: CGFloat, in container: CGSize) -> CGSize {
        guard scale > 1.02, container.width > 0, container.height > 0 else { return .zero }
        let maxX = max(0, (container.width * (scale - 1.0)) / 2.0)
        let maxY = max(0, (container.height * (scale - 1.0)) / 2.0)
        return CGSize(
            width: min(maxX, max(-maxX, raw.width)),
            height: min(maxY, max(-maxY, raw.height))
        )
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let next = max(1.0, min(4.0, lastZoomScale * value))
                zoomScale = next
                dragOffset = clampedOffset(dragOffset, for: next, in: canvasSize)
            }
            .onEnded { _ in
                lastZoomScale = zoomScale
                if zoomScale <= 1.02 {
                    resetZoom()
                } else {
                    dragOffset = clampedOffset(dragOffset, for: zoomScale, in: canvasSize)
                    lastDragOffset = dragOffset
                }
            }
    }

    private func panGesture(containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard zoomScale > 1.02 else { return }
                let raw = CGSize(
                    width: lastDragOffset.width + value.translation.width,
                    height: lastDragOffset.height + value.translation.height
                )
                dragOffset = clampedOffset(raw, for: zoomScale, in: containerSize)
            }
            .onEnded { value in
                if zoomScale > 1.02 {
                    lastDragOffset = dragOffset
                } else {
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 55, abs(dx) > abs(dy) * 1.4 else { return }
                    if dx < 0 {
                        goToPage(currentIndex + 1)
                    } else {
                        goToPage(currentIndex - 1)
                    }
                }
            }
    }

    private func bottomControls(handle: TextbookBookHandle) -> some View {
        let sections = TextbookPaging.sectionStarts(pages: handle.pages)
        let previewIndex = max(0, min(handle.pages.count - 1, isDraggingSlider ? Int(sliderValue.rounded()) : currentIndex))
        let previewPage = handle.pages[previewIndex]

        return VStack(spacing: 10) {
            if sections.count > 1 {
                ScrollViewReader { secProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(sections, id: \.typeIndex) { sec in
                                let isCurrent = currentPage?.typeIndex == sec.typeIndex
                                Button {
                                    goToPage(sec.pageIndex)
                                } label: {
                                    Text(sec.typeName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isCurrent ? .white : Color.campusInk)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(isCurrent ? Color.campusOrange : Color.campusSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .id(sec.typeIndex)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .onChange(of: currentPage?.typeIndex) { _, newType in
                        guard let newType else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            secProxy.scrollTo(newType, anchor: .center)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    goToPage(currentIndex - 1)
                } label: {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.title2)
                        .foregroundStyle(currentIndex > 0 ? Color.campusOrange : Color.campusMuted.opacity(0.4))
                }
                .disabled(currentIndex <= 0)

                VStack(spacing: 2) {
                    if handle.pages.count > 1 {
                        Slider(
                            value: Binding(
                                get: { isDraggingSlider ? sliderValue : Double(currentIndex) },
                                set: { sliderValue = $0 }
                            ),
                            in: 0...Double(handle.pages.count - 1),
                            step: 1
                        ) { editing in
                            isDraggingSlider = editing
                            if !editing {
                                goToPage(Int(sliderValue.rounded()))
                            }
                        }
                        .tint(Color.campusOrange)
                    }

                    HStack {
                        Text(previewPage.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isDraggingSlider ? Color.campusOrange : Color.campusInk)
                        Spacer()
                        Text("\(previewIndex + 1) / \(handle.pages.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(isDraggingSlider ? Color.campusOrange : Color.campusMuted)
                    }
                }

                Button {
                    goToPage(currentIndex + 1)
                } label: {
                    Image(systemName: "chevron.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(currentIndex + 1 < handle.pages.count ? Color.campusOrange : Color.campusMuted.opacity(0.4))
                }
                .disabled(currentIndex + 1 >= handle.pages.count)
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 10)
        .background(Color.campusSurface)
    }

    private func resetZoom() {
        zoomScale = 1.0
        lastZoomScale = 1.0
        dragOffset = .zero
        lastDragOffset = .zero
    }

    private func goToPage(_ target: Int) {
        guard let handle, !handle.pages.isEmpty else { return }
        let clamped = max(0, min(handle.pages.count - 1, target))
        guard clamped != currentIndex || currentImage == nil else { return }
        pageLoadTask?.cancel()
        currentIndex = clamped
        sliderValue = Double(clamped)
        UserDefaults.standard.set(clamped, forKey: lastPageKey)
        resetZoom()
        pageLoadTask = Task { await loadPage(index: clamped, forceReloadBook: false) }
    }

    private func openBookAndLoadInitialPage() async {
        pageLoadTask?.cancel()
        pageLoadGeneration += 1
        let gen = pageLoadGeneration
        isOpeningBook = true
        errorMessage = nil
        do {
            let opened = try await textbookStore.api.openBook(ssno: ssno)
            guard gen == pageLoadGeneration else { return }
            textbookStore.syncUsingWebVPN()
            handle = opened
            let saved = UserDefaults.standard.integer(forKey: lastPageKey)
            let startIdx = (saved >= 0 && saved < opened.pages.count) ? saved : 0
            currentIndex = startIdx
            sliderValue = Double(startIdx)
            isOpeningBook = false
            await loadPage(index: startIdx, forceReloadBook: false)
        } catch where CampusAPI.isCancellationError(error) {
            if gen == pageLoadGeneration {
                isOpeningBook = false
            }
        } catch {
            guard gen == pageLoadGeneration else { return }
            isOpeningBook = false
            errorMessage = error.localizedDescription
        }
    }

    private func loadPage(index: Int, forceReloadBook: Bool) async {
        if forceReloadBook {
            await openBookAndLoadInitialPage()
            return
        }
        guard let activeHandle = handle, index >= 0, index < activeHandle.pages.count else { return }
        pageLoadGeneration += 1
        let gen = pageLoadGeneration
        isLoadingPage = true
        errorMessage = nil
        let targetPage = activeHandle.pages[index]
        do {
            let (data, refreshed) = try await textbookStore.api.fetchPageImageData(handle: activeHandle, page: targetPage)
            guard gen == pageLoadGeneration else { return }
            if let refreshed {
                handle = refreshed
            }
            if index == currentIndex {
                if let img = UIImage(data: data) {
                    currentImage = img
                } else {
                    errorMessage = "当前页面图像解析失败，请点击重试或切换网页阅读。"
                }
            }
            isLoadingPage = false
            prefetchNeighbors(handle: refreshed ?? activeHandle, around: index)
        } catch where CampusAPI.isCancellationError(error) {
            if gen == pageLoadGeneration {
                isLoadingPage = false
            }
        } catch {
            guard gen == pageLoadGeneration else { return }
            isLoadingPage = false
            if currentIndex == index {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func prefetchNeighbors(handle: TextbookBookHandle, around index: Int) {
        let targets = [index + 1, index + 2].filter { $0 >= 0 && $0 < handle.pages.count }
        for idx in targets {
            let page = handle.pages[idx]
            Task {
                _ = try? await textbookStore.api.fetchPageImageData(handle: handle, page: page)
            }
        }
    }
}
