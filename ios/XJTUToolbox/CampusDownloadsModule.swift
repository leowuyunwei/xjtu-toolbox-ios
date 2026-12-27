import Foundation
import SwiftUI

// MARK: - Offline Campus Files & Downloads Center (Wave 38)

enum CampusDownloadCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case transcript = "成绩单"
    case studyArchive = "学辅资料"
    case lms = "思源附件"
    case calendar = "校历原图"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "folder.fill"
        case .transcript: return "doc.richtext.fill"
        case .studyArchive: return "books.vertical.fill"
        case .lms: return "paperclip.circle.fill"
        case .calendar: return "calendar.badge.clock"
        }
    }

    var tint: Color {
        switch self {
        case .all: return Color.campusBlue
        case .transcript: return Color.campusPurple
        case .studyArchive: return Color.campusTeal
        case .lms: return Color.campusOrange
        case .calendar: return Color.campusGreen
        }
    }
}

struct CampusDownloadItem: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let name: String
    let category: CampusDownloadCategory
    let sizeBytes: Int64
    let modifiedAt: Date

    var displayName: String {
        if category == .calendar && url.pathExtension.lowercased() == "img" {
            let base = url.deletingPathExtension().lastPathComponent
            return "教务处校历原图 · \(String(base.prefix(6)))"
        }
        return name
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var fileIcon: String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf": return "doc.richtext.fill"
        case "doc", "docx": return "doc.text.fill"
        case "ppt", "pptx": return "rectangle.fill.on.rectangle.fill"
        case "xls", "xlsx": return "tablecells.fill"
        case "zip", "rar", "7z": return "archivebox.fill"
        case "png", "jpg", "jpeg", "webp", "img": return "photo.fill"
        default: return "doc.fill"
        }
    }
}

@MainActor
final class CampusDownloadsStore: ObservableObject {
    @Published private(set) var items: [CampusDownloadItem] = []
    @Published var selectedCategory: CampusDownloadCategory = .all
    @Published var searchText: String = ""
    @Published private(set) var isScanning = false

    var filteredItems: [CampusDownloadItem] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if selectedCategory != .all && item.category != selectedCategory {
                return false
            }
            if kw.isEmpty { return true }
            return item.name.lowercased().contains(kw)
                || item.displayName.lowercased().contains(kw)
                || item.category.rawValue.contains(kw)
        }
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.sizeBytes }
    }

    func categoryBytes(_ category: CampusDownloadCategory) -> Int64 {
        items.filter { $0.category == category }.reduce(0) { $0 + $1.sizeBytes }
    }

    func scan() {
        isScanning = true
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        let tmp = fm.temporaryDirectory

        var scanned: [CampusDownloadItem] = []
        if let docs {
            scanned.append(contentsOf: scanDirectory(docs.appendingPathComponent("Transcripts"), category: .transcript))
            scanned.append(contentsOf: scanDirectory(docs.appendingPathComponent("StudyArchive"), category: .studyArchive))
            scanned.append(contentsOf: scanDirectory(docs.appendingPathComponent("LmsAttachments"), category: .lms))
        }
        scanned.append(contentsOf: scanDirectory(tmp.appendingPathComponent("LmsDownloads"), category: .lms))
        if let caches {
            scanned.append(contentsOf: scanDirectory(caches.appendingPathComponent("school-calendar-images"), category: .calendar))
        }

        items = scanned.sorted { $0.modifiedAt > $1.modifiedAt }
        isScanning = false
    }

    func delete(_ item: CampusDownloadItem) {
        try? FileManager.default.removeItem(at: item.url)
        Self.removePreviewCache(for: item)
        items.removeAll { $0.id == item.id }
    }

    func clearCategory(_ category: CampusDownloadCategory) {
        let targets = category == .all ? items : items.filter { $0.category == category }
        for item in targets {
            try? FileManager.default.removeItem(at: item.url)
            Self.removePreviewCache(for: item)
        }
        scan()
    }

    private static func removePreviewCache(for item: CampusDownloadItem) {
        guard item.url.pathExtension.lowercased() == "img" else { return }
        let fm = FileManager.default
        let cacheDir = fm.temporaryDirectory.appendingPathComponent("CampusPreviewCache", isDirectory: true)
        let baseName = item.url.deletingPathExtension().lastPathComponent
        for ext in ["png", "jpg", "webp"] {
            let cached = cacheDir.appendingPathComponent("\(baseName).\(ext)")
            if fm.fileExists(atPath: cached.path) {
                try? fm.removeItem(at: cached)
            }
        }
    }

    static func previewableURL(for item: CampusDownloadItem) -> URL {
        guard item.url.pathExtension.lowercased() == "img" else { return item.url }
        let fm = FileManager.default
        let ext: String = {
            guard let handle = try? FileHandle(forReadingFrom: item.url) else { return "jpg" }
            defer { try? handle.close() }
            let header = (try? handle.read(upToCount: 12)) ?? Data()
            let bytes = [UInt8](header)
            if bytes.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return "png"
            }
            if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return "jpg"
            }
            if bytes.count >= 12
                && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
                && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
                return "webp"
            }
            return "jpg"
        }()

        let cacheDir = fm.temporaryDirectory.appendingPathComponent("CampusPreviewCache", isDirectory: true)
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let baseName = item.url.deletingPathExtension().lastPathComponent
        let dest = cacheDir.appendingPathComponent("\(baseName).\(ext)")
        if let srcSize = (try? item.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           let dstSize = (try? dest.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           srcSize == dstSize {
            return dest
        }
        try? fm.removeItem(at: dest)
        if (try? fm.copyItem(at: item.url, to: dest)) != nil {
            return dest
        }
        return item.url
    }

    private func scanDirectory(_ dir: URL, category: CampusDownloadCategory) -> [CampusDownloadItem] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
              let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var found: [CampusDownloadItem] = []
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else {
                continue
            }
            let size = Int64(vals.fileSize ?? 0)
            let mod = vals.contentModificationDate ?? .distantPast
            found.append(CampusDownloadItem(
                url: fileURL,
                name: fileURL.lastPathComponent,
                category: category,
                sizeBytes: size,
                modifiedAt: mod
            ))
        }
        return found
    }
}

struct CampusDownloadsView: View {
    @StateObject private var downloads = CampusDownloadsStore()
    @State private var previewItem: CampusDownloadItem?
    @State private var shareItem: CampusDownloadItem?
    @State private var deleteTarget: CampusDownloadItem?
    @State private var showClearCategoryConfirm = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = ExamCountdown.campusCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                storageHeroCard

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(CampusDownloadCategory.allCases) { cat in
                            let active = downloads.selectedCategory == cat
                            let count = cat == .all ? downloads.items.count : downloads.items.filter { $0.category == cat }.count
                            Button {
                                downloads.selectedCategory = cat
                            } label: {
                                Text("\(cat.rawValue) (\(count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(active ? .white : Color.campusInk)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(active ? cat.tint : Color.campusSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.campusMuted)
                    TextField("搜索已缓存的文件名…", text: $downloads.searchText)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                    if !downloads.searchText.isEmpty {
                        Button { downloads.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.campusMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .campusCard()

                if downloads.isScanning {
                    ProgressView("正在扫描本地文件…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else if downloads.filteredItems.isEmpty {
                    EmptyState(
                        icon: "folder",
                        title: "暂无离线文件",
                        detail: "下载电子成绩单、学辅真题、思源课件附件或教务处校历原图后，可在这里统一离线查看与管理。"
                    )
                } else {
                    HStack {
                        SectionTitle(
                            title: "文件列表",
                            subtitle: "共 \(downloads.filteredItems.count) 个文件"
                        )
                        Spacer()
                        Button(downloads.selectedCategory == .all ? "全部清理" : "清理当前分类") {
                            showClearCategoryConfirm = true
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusPink)
                    }

                    ForEach(downloads.filteredItems) { item in
                        HStack(spacing: 12) {
                            Button {
                                previewItem = item
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: item.fileIcon)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(item.category.tint)
                                        .frame(width: 40, height: 40)
                                        .background(item.category.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.displayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.campusInk)
                                            .lineLimit(1)
                                        Text("\(item.category.rawValue) · \(item.formattedSize) · \(Self.dateFormatter.string(from: item.modifiedAt))")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(Color.campusMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                shareItem = item
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusBlue)
                                    .frame(width: 30, height: 30)
                                    .background(Color.campusBlue.opacity(0.10), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("分享\(item.displayName)")

                            Button {
                                deleteTarget = item
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.campusPink)
                                    .frame(width: 30, height: 30)
                                    .background(Color.campusPink.opacity(0.10), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除\(item.displayName)")
                        }
                        .padding(13)
                        .campusCard()
                    }
                }
            }
            .padding(20)
        }
        .safeRefreshable {
            downloads.scan()
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("离线文件中心")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            downloads.scan()
        }
        .sheet(item: $previewItem) { item in
            QuickLookPreviewSheet(url: CampusDownloadsStore.previewableURL(for: item), embedInNavigation: true)
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(activityItems: [CampusDownloadsStore.previewableURL(for: item)])
        }
        .alert("确认删除文件？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    downloads.delete(target)
                }
                deleteTarget = nil
            }
        } message: {
            Text(deleteTarget.map { "删除「\($0.displayName)」后需重新下载才能离线查看。" } ?? "")
        }
        .alert("确认清理文件？", isPresented: $showClearCategoryConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                downloads.clearCategory(downloads.selectedCategory)
            }
        } message: {
            Text("将删除当前视图下的全部已缓存离线文件，此操作不可撤销。")
        }
    }

    private var storageHeroCard: some View {
        let total = max(1, downloads.totalBytes)
        let summaryCategories: [CampusDownloadCategory] = [.transcript, .studyArchive, .lms, .calendar]
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已占用空间")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))
                    Text(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                Spacer()
                Text("共 \(downloads.items.count) 个")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.20), in: Capsule())
            }

            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(summaryCategories) { cat in
                        let bytes = downloads.categoryBytes(cat)
                        if bytes > 0 {
                            let w = max(6, geo.size.width * CGFloat(bytes) / CGFloat(total))
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(cat == .transcript ? 0.95 : (cat == .studyArchive ? 0.72 : (cat == .lms ? 0.52 : 0.36))))
                                .frame(width: w, height: 8)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 8)

            HStack(spacing: 12) {
                ForEach(summaryCategories) { cat in
                    let bytes = downloads.categoryBytes(cat)
                    if bytes > 0 {
                        Text("\(cat.rawValue) \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.86))
                    }
                }
            }
        }
        .padding(20)
        .background(
            LinearGradient(colors: [Color.campusBlue, Color.campusTeal], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }
}
