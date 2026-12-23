import Foundation
import SwiftUI

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - ZYXF Campus Study Archive Models (`zyxf.top/api`)

enum StudyArchiveSort: String, CaseIterable, Identifiable {
    case manual = "manual"
    case name = "name"
    case createdAt = "created_at"
    case size = "size"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "默认"
        case .name: return "名称"
        case .createdAt: return "时间"
        case .size: return "大小"
        }
    }
}

struct StudyArchiveBreadcrumb: Identifiable, Equatable {
    let id: Int
    let name: String
}

struct StudyArchiveEntry: Identifiable, Equatable {
    var id: String { "\(isFolder ? "d" : "f")-\(entryId)" }
    let entryId: Int
    let name: String
    let path: String
    let isFolder: Bool
    let sizeBytes: Int64
    let ext: String
    let createdAtMs: Int64

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = ExamCountdown.campusCalendar
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    var extNormalized: String {
        let trimmed = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
    }

    var sizeText: String {
        guard !isFolder, sizeBytes > 0 else { return "" }
        if sizeBytes < 1024 { return "\(sizeBytes) B" }
        if sizeBytes < 1024 * 1024 { return "\(sizeBytes / 1024) KB" }
        return String(format: "%.1f MB", Double(sizeBytes) / 1024.0 / 1024.0)
    }

    var isFresh: Bool {
        guard !isFolder, createdAtMs > 0 else { return false }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let age = nowMs - createdAtMs
        return age >= 0 && age < 7 * 86_400_000
    }

    var timeText: String {
        guard createdAtMs > 0 else { return "" }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let diffDays = (nowMs - createdAtMs) / 86_400_000
        if diffDays < 0 { return "" }
        if diffDays == 0 { return "今天" }
        if diffDays == 1 { return "昨天" }
        if diffDays < 30 { return "\(diffDays) 天前" }
        let date = Date(timeIntervalSince1970: TimeInterval(createdAtMs) / 1000.0)
        return Self.dayFormatter.string(from: date)
    }

    var symbolName: String {
        if isFolder { return "folder.fill" }
        switch extNormalized {
        case "pdf": return "doc.richtext.fill"
        case "doc", "docx", "wps", "rtf": return "doc.text.fill"
        case "ppt", "pptx", "pps", "ppsx": return "play.rectangle.fill"
        case "xls", "xlsx", "csv": return "tablecells.fill"
        case "zip", "rar", "7z", "tar", "gz": return "archivebox.fill"
        case "png", "jpg", "jpeg", "webp", "gif": return "photo.fill"
        case "md", "markdown", "txt", "tex", "json": return "doc.plaintext.fill"
        default: return "doc.fill"
        }
    }

    var tintColor: Color {
        if isFolder { return Color.campusBlue }
        switch extNormalized {
        case "pdf": return Color.campusPink
        case "ppt", "pptx": return Color.campusOrange
        case "doc", "docx": return Color.campusBlue
        case "xls", "xlsx", "csv": return Color.campusGreen
        case "zip", "rar", "7z": return Color.campusPurple
        default: return Color.campusTeal
        }
    }
}

struct StudyArchiveFileLink: Equatable {
    let url: String
    let name: String
    let ext: String
    let mimeType: String
    let sizeBytes: Int64
}

struct StudyArchiveFolderContents: Equatable {
    let entries: [StudyArchiveEntry]
    let breadcrumbs: [StudyArchiveBreadcrumb]
}

struct StudyArchiveSearchResult: Equatable {
    let entries: [StudyArchiveEntry]
    let truncated: Bool
}

struct StudyArchiveLocalFile: Identifiable, Equatable {
    var id: String { url.path }
    let fileId: Int
    let name: String
    let url: URL
    let sizeBytes: Int64

    var sizeText: String {
        if sizeBytes < 1024 { return "\(sizeBytes) B" }
        if sizeBytes < 1024 * 1024 { return "\(sizeBytes / 1024) KB" }
        return String(format: "%.1f MB", Double(sizeBytes) / 1024.0 / 1024.0)
    }
}

// MARK: - Study Archive API (`zyxf.top/api`)

@MainActor
final class StudyArchiveAPI {
    static let siteURL = URL(string: "https://zyxf.top")!
    private static let apiBase = "https://zyxf.top/api"
    private static let maxDownloadBytes: Int64 = 120 * 1024 * 1024

    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": CampusHTTPConstants.userAgent]
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Remote Endpoints (Anonymous Read-Only)

    func listFolder(
        folderId: Int = 0,
        sort: StudyArchiveSort = .manual,
        descending: Bool = false
    ) async throws -> StudyArchiveFolderContents {
        let order = descending ? "desc" : "asc"
        let urlString = "\(Self.apiBase)/folders/\(folderId)/contents?sort=\(sort.rawValue)&order=\(order)"
        let root = try await fetchJSONObject(urlString: urlString)

        let folders = ((root["folders"] as? [[String: Any]]) ?? []).compactMap(Self.parseFolder)
        let files = ((root["files"] as? [[String: Any]]) ?? []).compactMap(Self.parseFile)
        let breadcrumbs = ((root["breadcrumb"] as? [[String: Any]]) ?? []).compactMap { obj -> StudyArchiveBreadcrumb? in
            let id = Self.intValue(obj["id"])
            guard let name = Self.stringValue(obj["name"])?.nilIfBlank else { return nil }
            return StudyArchiveBreadcrumb(id: id, name: name)
        }

        return StudyArchiveFolderContents(entries: folders + files, breadcrumbs: breadcrumbs)
    }

    func search(keyword: String) async throws -> StudyArchiveSearchResult {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return StudyArchiveSearchResult(entries: [], truncated: false)
        }
        let encoded = Self.queryEncode(trimmed)
        let root = try await fetchJSONObject(urlString: "\(Self.apiBase)/search?q=\(encoded)")
        let folders = ((root["folders"] as? [[String: Any]]) ?? []).compactMap(Self.parseFolder)
        let files = ((root["files"] as? [[String: Any]]) ?? []).compactMap(Self.parseFile)
        let truncated = (root["truncated"] as? Bool) ?? false
        return StudyArchiveSearchResult(entries: folders + files, truncated: truncated)
    }

    func fetchFileLink(fileId: Int, forDownload: Bool = true) async throws -> StudyArchiveFileLink {
        let suffix = forDownload ? "?download=1" : ""
        let root = try await fetchJSONObject(urlString: "\(Self.apiBase)/files/\(fileId)/url\(suffix)")
        guard let url = Self.stringValue(root["url"])?.nilIfBlank else {
            throw CampusAPIError.service("未获取到资料下载链接。")
        }
        return StudyArchiveFileLink(
            url: url,
            name: Self.stringValue(root["name"])?.nilIfBlank ?? "study_file_\(fileId)",
            ext: Self.stringValue(root["ext"]) ?? "",
            mimeType: Self.stringValue(root["mime_type"]) ?? "application/octet-stream",
            sizeBytes: Self.int64Value(root["size"])
        )
    }

    // MARK: - Local Cache Management (`Documents/StudyArchive`)

    func cacheDirectoryURL() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("StudyArchive", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func cachedURLIfExists(for entry: StudyArchiveEntry) -> URL? {
        guard !entry.isFolder, let dir = try? cacheDirectoryURL() else { return nil }
        let prefix = "\(entry.entryId)_"
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for url in urls where url.lastPathComponent.hasPrefix(prefix) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0 { return url }
        }
        return nil
    }

    func downloadToLocalCache(entry: StudyArchiveEntry) async throws -> URL {
        if let cached = cachedURLIfExists(for: entry) {
            return cached
        }
        if entry.sizeBytes > Self.maxDownloadBytes {
            throw CampusAPIError.service("文件超过 120 MB，建议前往资料站网页版下载。")
        }

        let link = try await fetchFileLink(fileId: entry.entryId, forDownload: true)
        if link.sizeBytes > Self.maxDownloadBytes {
            throw CampusAPIError.service("文件超过 120 MB，建议前往资料站网页版下载。")
        }
        guard let remoteURL = URL(string: link.url) else {
            throw CampusAPIError.service("资料直链地址无效。")
        }

        var req = URLRequest(url: remoteURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        req.httpMethod = "GET"

        let (tempURL, response) = try await session.download(for: req)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        if let http = response as? HTTPURLResponse, http.statusCode < 200 || http.statusCode >= 300 {
            throw CampusAPIError.service("资料下载失败（HTTP \(http.statusCode)）")
        }

        let dir = try cacheDirectoryURL()
        let baseName = Self.sanitizeFilename(link.name.nilIfBlank ?? entry.name)
        let targetName = "\(entry.entryId)_\(baseName)"
        let targetURL = dir.appendingPathComponent(targetName)

        if FileManager.default.fileExists(atPath: targetURL.path) {
            try? FileManager.default.removeItem(at: targetURL)
        }
        try FileManager.default.copyItem(at: tempURL, to: targetURL)
        return targetURL
    }

    func listCachedFiles() -> [StudyArchiveLocalFile] {
        guard let dir = try? cacheDirectoryURL(),
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var items: [StudyArchiveLocalFile] = []
        for url in urls {
            let filename = url.lastPathComponent
            let parts = filename.split(separator: "_", maxSplits: 1)
            let fileId = parts.first.flatMap { Int($0) } ?? 0
            let displayName = parts.count > 1 ? String(parts[1]) : filename
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            guard size > 0 else { continue }
            items.append(StudyArchiveLocalFile(fileId: fileId, name: displayName, url: url, sizeBytes: size))
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func deleteCachedFile(_ file: StudyArchiveLocalFile) {
        try? FileManager.default.removeItem(at: file.url)
    }

    func clearAllCachedFiles() {
        for file in listCachedFiles() {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    // MARK: - HTTP & JSON Parsing

    private func fetchJSONObject(urlString: String) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            throw CampusAPIError.service("资料站请求地址无效")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://zyxf.top/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200

        if status < 200 || status >= 300 {
            if let errJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let serverMsg = Self.stringValue(errJson["error"])?.nilIfBlank {
                throw CampusAPIError.service(serverMsg)
            }
            if status == 429 {
                throw CampusAPIError.service("资料站请求过于频繁，请稍候再试。")
            }
            throw CampusAPIError.service("资料站返回异常（HTTP \(status)）")
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusAPIError.service("资料站返回数据格式异常")
        }
        return obj
    }

    private static func parseFolder(_ obj: [String: Any]) -> StudyArchiveEntry? {
        let id = intValue(obj["id"])
        guard id > 0, let name = stringValue(obj["name"])?.nilIfBlank else { return nil }
        return StudyArchiveEntry(
            entryId: id,
            name: name,
            path: stringValue(obj["folder_path"]) ?? "",
            isFolder: true,
            sizeBytes: 0,
            ext: "",
            createdAtMs: normalizeEpochMillis(obj["created_at"])
        )
    }

    private static func parseFile(_ obj: [String: Any]) -> StudyArchiveEntry? {
        let id = intValue(obj["id"])
        guard id > 0, let name = stringValue(obj["name"])?.nilIfBlank else { return nil }
        return StudyArchiveEntry(
            entryId: id,
            name: name,
            path: stringValue(obj["folder_path"]) ?? "",
            isFolder: false,
            sizeBytes: int64Value(obj["size"]),
            ext: stringValue(obj["ext"]) ?? "",
            createdAtMs: normalizeEpochMillis(obj["created_at"])
        )
    }

    private static func normalizeEpochMillis(_ raw: Any?) -> Int64 {
        let val = int64Value(raw)
        if val <= 0 { return 0 }
        return val > 1_000_000_000_000 ? val : val * 1000
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:\0\n\r?*\"<>|")
        let parts = name.components(separatedBy: invalid)
        let joined = parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? "study_material" : joined
    }

    private static func stringValue(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }

    private static func int64Value(_ any: Any?) -> Int64 {
        guard let any, !(any is NSNull) else { return 0 }
        if let n = any as? NSNumber { return n.int64Value }
        if let s = any as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        return 0
    }

    private static func queryEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Store

@MainActor
final class StudyArchiveStore: ObservableObject {
    @Published private(set) var currentFolderId: Int = 0
    @Published private(set) var breadcrumbs: [StudyArchiveBreadcrumb] = []
    @Published private(set) var entries: [StudyArchiveEntry] = []
    @Published var sort: StudyArchiveSort = .manual
    @Published var sortDescending: Bool = false

    @Published var searchQuery: String = ""
    @Published private(set) var isSearchMode: Bool = false
    @Published private(set) var searchResults: [StudyArchiveEntry] = []
    @Published private(set) var searchTruncated: Bool = false

    @Published private(set) var downloadingEntryId: Int?
    @Published private(set) var cachedFileIds: Set<Int> = []
    @Published private(set) var cachedFiles: [StudyArchiveLocalFile] = []

    @Published private(set) var isLoading: Bool = false
    @Published var errorMessage: String?

    let api = StudyArchiveAPI()
    private var requestGeneration = 0

    func refreshCachedFiles() {
        let list = api.listCachedFiles()
        cachedFiles = list
        cachedFileIds = Set(list.map(\.fileId).filter { $0 > 0 })
    }

    func loadFolder(_ folderId: Int, force: Bool = false) async {
        if !force && !isSearchMode && currentFolderId == folderId && !entries.isEmpty {
            return
        }
        requestGeneration += 1
        let gen = requestGeneration
        isLoading = true
        errorMessage = nil
        isSearchMode = false
        defer { if gen == requestGeneration { isLoading = false } }

        do {
            let content = try await api.listFolder(folderId: folderId, sort: sort, descending: sortDescending)
            guard gen == requestGeneration else { return }
            currentFolderId = folderId
            breadcrumbs = content.breadcrumbs
            entries = content.entries
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == requestGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func openFolder(_ entry: StudyArchiveEntry) async {
        guard entry.isFolder else { return }
        await loadFolder(entry.entryId, force: true)
    }

    func updateSort(_ newSort: StudyArchiveSort, descending: Bool) async {
        sort = newSort
        sortDescending = descending
        await loadFolder(currentFolderId, force: true)
    }

    func search(keyword: String? = nil) async {
        let target = (keyword ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        searchQuery = target
        guard !target.isEmpty else {
            await clearSearch()
            return
        }

        requestGeneration += 1
        let gen = requestGeneration
        isLoading = true
        errorMessage = nil
        isSearchMode = true
        defer { if gen == requestGeneration { isLoading = false } }

        do {
            let res = try await api.search(keyword: target)
            guard gen == requestGeneration else { return }
            searchResults = res.entries
            searchTruncated = res.truncated
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard gen == requestGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func clearSearch() async {
        searchQuery = ""
        isSearchMode = false
        searchResults = []
        searchTruncated = false
        if entries.isEmpty {
            await loadFolder(currentFolderId, force: true)
        }
    }

    func downloadAndPreparePreview(for entry: StudyArchiveEntry) async -> StudyArchiveLocalFile? {
        guard !entry.isFolder, downloadingEntryId == nil else { return nil }
        downloadingEntryId = entry.entryId
        errorMessage = nil
        defer { downloadingEntryId = nil }

        do {
            let localURL = try await api.downloadToLocalCache(entry: entry)
            refreshCachedFiles()
            let size = Int64((try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int(entry.sizeBytes))
            return StudyArchiveLocalFile(fileId: entry.entryId, name: entry.name, url: localURL, sizeBytes: size)
        } catch where CampusAPI.isCancellationError(error) {
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func deleteCachedFile(_ file: StudyArchiveLocalFile) {
        api.deleteCachedFile(file)
        refreshCachedFiles()
    }

    func clearAllCache() {
        api.clearAllCachedFiles()
        refreshCachedFiles()
    }
}

// MARK: - Views

struct StudyArchiveView: View {
    @ObservedObject var archiveStore: StudyArchiveStore
    var initialQuery: String? = nil
    @EnvironmentObject private var store: CampusStore

    @State private var didApplyInitialQuery = false
    @State private var previewFile: StudyArchiveLocalFile?
    @State private var showDownloadsSheet = false
    @State private var showSiteWeb = false

    private var courseSuggestions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for c in store.courses {
            let cleaned = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
        }
        return Array(result.prefix(12))
    }

    private var displayedEntries: [StudyArchiveEntry] {
        archiveStore.isSearchMode ? archiveStore.searchResults : archiveStore.entries
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                searchBarCard

                if !courseSuggestions.isEmpty && !archiveStore.isSearchMode {
                    courseQuickStrip
                }

                if archiveStore.isSearchMode {
                    searchStatusBar
                } else {
                    browseControlsBar
                }

                if let err = archiveStore.errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if archiveStore.isLoading && displayedEntries.isEmpty {
                    ProgressView(archiveStore.isSearchMode ? "正在全站检索学习资料…" : "正在加载目录…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if displayedEntries.isEmpty {
                    EmptyState(
                        icon: archiveStore.isSearchMode ? "magnifyingglass" : "folder",
                        title: archiveStore.isSearchMode ? "未找到匹配资料" : "当前目录为空",
                        detail: archiveStore.isSearchMode ? "可尝试缩短课程名关键词或返回目录浏览。" : "可返回上级目录或点击右上角浏览网页版。"
                    )
                } else {
                    VStack(spacing: 10) {
                        ForEach(displayedEntries) { entry in
                            Button {
                                handleTap(entry)
                            } label: {
                                StudyArchiveEntryRow(
                                    entry: entry,
                                    isCached: archiveStore.cachedFileIds.contains(entry.entryId),
                                    isDownloading: archiveStore.downloadingEntryId == entry.entryId
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("学辅资料库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    archiveStore.refreshCachedFiles()
                    showDownloadsSheet = true
                } label: {
                    Image(systemName: archiveStore.cachedFiles.isEmpty ? "arrow.down.circle" : "arrow.down.circle.fill")
                }
                .accessibilityLabel("已下载资料")

                Button {
                    showSiteWeb = true
                } label: {
                    Image(systemName: "safari")
                }
                .accessibilityLabel("打开仲英学辅资料站网页")
            }
        }
        .safeRefreshable {
            if archiveStore.isSearchMode {
                await archiveStore.search()
            } else {
                await archiveStore.loadFolder(archiveStore.currentFolderId, force: true)
            }
        }
        .task {
            archiveStore.refreshCachedFiles()
            if !didApplyInitialQuery, let preset = initialQuery?.nilIfBlank {
                didApplyInitialQuery = true
                await archiveStore.search(keyword: preset)
            } else if archiveStore.entries.isEmpty && !archiveStore.isSearchMode {
                await archiveStore.loadFolder(0)
            }
        }
        .sheet(item: $previewFile) { file in
            StudyArchivePreviewSheet(file: file)
        }
        .sheet(isPresented: $showDownloadsSheet) {
            StudyArchiveDownloadsSheet(archiveStore: archiveStore)
        }
        .sheet(isPresented: $showSiteWeb) {
            SharedSessionWebSheet(url: StudyArchiveAPI.siteURL, title: "仲英学辅资料站")
        }
    }

    private func handleTap(_ entry: StudyArchiveEntry) {
        if entry.isFolder {
            Task { await archiveStore.openFolder(entry) }
        } else {
            Task {
                if let file = await archiveStore.downloadAndPreparePreview(for: entry) {
                    previewFile = file
                }
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("学辅资料库")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("免登录检索历年真题、课程课件与复习笔记，支持本地缓存阅读")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusTeal, Color.campusBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private var searchBarCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.campusMuted)
            TextField("课程名 / 试卷 / 知识点", text: $archiveStore.searchQuery)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .onSubmit {
                    Task { await archiveStore.search() }
                }

            if !archiveStore.searchQuery.isEmpty || archiveStore.isSearchMode {
                Button {
                    Task { await archiveStore.clearSearch() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.campusMuted)
                }
                .buttonStyle(.plain)
            }

            Button {
                Task { await archiveStore.search() }
            } label: {
                Text("搜索")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.campusTeal, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(archiveStore.isLoading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .campusCard()
    }

    private var courseQuickStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("按本学期课程速查资料")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.campusMuted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(courseSuggestions, id: \.self) { courseName in
                        Button {
                            Task { await archiveStore.search(keyword: courseName) }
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

    private var browseControlsBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button {
                            Task { await archiveStore.loadFolder(0, force: true) }
                        } label: {
                            Text("根目录")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(archiveStore.currentFolderId == 0 ? .white : Color.campusInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    archiveStore.currentFolderId == 0 ? Color.campusBlue : Color.campusSurface,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)

                        ForEach(archiveStore.breadcrumbs) { crumb in
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                            Button {
                                Task { await archiveStore.loadFolder(crumb.id, force: true) }
                            } label: {
                                Text(crumb.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(crumb.id == archiveStore.currentFolderId ? .white : Color.campusInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        crumb.id == archiveStore.currentFolderId ? Color.campusBlue : Color.campusSurface,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Menu {
                    ForEach(StudyArchiveSort.allCases) { item in
                        Button {
                            Task { await archiveStore.updateSort(item, descending: archiveStore.sortDescending) }
                        } label: {
                            HStack {
                                Text(item.label)
                                if archiveStore.sort == item {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        Task { await archiveStore.updateSort(archiveStore.sort, descending: !archiveStore.sortDescending) }
                    } label: {
                        Text(archiveStore.sortDescending ? "切换为升序" : "切换为降序")
                    }
                } label: {
                    Label(archiveStore.sort.label, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.campusSurface, in: Capsule())
                }
            }
        }
    }

    private var searchStatusBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("检索结果（\(archiveStore.searchResults.count) 条）")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.campusInk)
                Spacer()
                Button {
                    Task { await archiveStore.clearSearch() }
                } label: {
                    Text("返回目录")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                }
                .buttonStyle(.plain)
            }
            if archiveStore.searchTruncated {
                Text("结果数量较多已截断，建议输入更具体的课程或年份关键词。")
                    .font(.caption)
                    .foregroundStyle(Color.campusOrange)
            }
        }
    }
}

private struct StudyArchiveEntryRow: View {
    let entry: StudyArchiveEntry
    let isCached: Bool
    let isDownloading: Bool

    private var metaLine: String {
        [
            entry.path.nilIfBlank,
            entry.sizeText.nilIfBlank,
            entry.timeText.nilIfBlank
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.symbolName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(entry.tintColor)
                .frame(width: 40, height: 40)
                .background(entry.tintColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusInk)
                        .multilineTextAlignment(.leading)

                    if entry.isFresh {
                        Text("新")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.campusOrange, in: Capsule())
                    }

                    if !entry.isFolder && isCached {
                        Text("已缓存")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusGreen)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.campusGreen.opacity(0.12), in: Capsule())
                    }
                }

                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                        .lineLimit(1)
                }
            }

            Spacer()

            if isDownloading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: entry.isFolder ? "chevron.right" : "arrow.down.doc")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
            }
        }
        .padding(13)
        .campusCard()
    }
}

struct StudyArchivePreviewSheet: View {
    let file: StudyArchiveLocalFile
    @Environment(\.dismiss) private var dismiss
    @State private var showShareSheet = false

    var body: some View {
        NavigationStack {
            QuickLookPreviewSheet(url: file.url, embedInNavigation: false)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(file.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showShareSheet = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("导出或分享文件")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") { dismiss() }
                    }
                }
                .sheet(isPresented: $showShareSheet) {
                    ActivityShareSheet(activityItems: [file.url])
                }
        }
    }
}

struct StudyArchiveDownloadsSheet: View {
    @ObservedObject var archiveStore: StudyArchiveStore
    @Environment(\.dismiss) private var dismiss
    @State private var previewTarget: StudyArchiveLocalFile?
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if archiveStore.cachedFiles.isEmpty {
                    EmptyState(
                        icon: "arrow.down.circle",
                        title: "暂无本地缓存资料",
                        detail: "点击资料列表中的文档或真题即可下载并离线预览。"
                    )
                    .padding(20)
                } else {
                    List {
                        ForEach(archiveStore.cachedFiles) { file in
                            Button {
                                previewTarget = file
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(file.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(Color.campusInk)
                                        Text(file.sizeText)
                                            .font(.caption)
                                            .foregroundStyle(Color.campusMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(Color.campusMuted)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    archiveStore.deleteCachedFile(file)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("已下载资料（\(archiveStore.cachedFiles.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !archiveStore.cachedFiles.isEmpty {
                        Button("清空", role: .destructive) {
                            showClearConfirm = true
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $previewTarget) { file in
                StudyArchivePreviewSheet(file: file)
            }
            .alert("清空全部本地资料缓存？", isPresented: $showClearConfirm) {
                Button("清空", role: .destructive) {
                    archiveStore.clearAllCache()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("已下载到本地的学习资料将被移除，后续仍可重新检索下载。")
            }
        }
    }
}
