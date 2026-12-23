import AVFoundation
import AVKit
import QuickLook
import SwiftUI
import UIKit
import WebKit

// MARK: - Submission & Exam URLs for Siyuan LMS H5

enum LmsSubmissionUrlHelper {
    static let h5BaseURL = "https://lms-h5.xjtu.edu.cn"

    static func homeworkSubmissionURL(activity: LmsActivityItem, studentId: Int?) -> URL? {
        let detail = "\(h5BaseURL)/course/\(activity.courseId)/homework/\(activity.id)"
        let committerId: Int? = {
            if activity.submitByGroup {
                if let gid = activity.groupId, gid > 0 { return gid }
                return studentId.flatMap { $0 > 0 ? $0 : nil }
            }
            return studentId.flatMap { $0 > 0 ? $0 : nil }
        }()
        if let cid = committerId {
            return URL(string: "\(detail)/submission/create/\(cid)")
        }
        return URL(string: detail)
    }

    static func examURL(activity: LmsActivityItem) -> URL? {
        URL(string: "\(h5BaseURL)/course/\(activity.courseId)/exam/\(activity.id)")
    }
}

// MARK: - Authenticated LMS H5 Web Sheet (Homework Submit / Online Exam)

struct LmsH5WebSheet: View {
    let title: String
    let url: URL
    @ObservedObject var lms: LmsStore
    let onDismissed: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isReady = false
    @State private var isLoading = true
    @State private var errorText: String?
    @State private var canGoBack = false
    @State private var navTrigger = 0
    @State private var navAction: LmsH5NavAction = .none

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isReady || isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.campusBlue)
                }
                if let errorText {
                    InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                if isReady {
                    LmsH5WebView(
                        url: url,
                        navAction: navAction,
                        navTrigger: navTrigger,
                        onLoadingChanged: { isLoading = $0 },
                        onCanGoBackChanged: { canGoBack = $0 },
                        onError: { errorText = $0 },
                        onCloseRequested: { dismiss() }
                    )
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 12) {
                        Spacer()
                        ProgressView("正在同步思源学堂登录态…")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if canGoBack {
                        Button {
                            navAction = .goBack
                            navTrigger += 1
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                    }
                    Button {
                        errorText = nil
                        navAction = .reload
                        navTrigger += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await lms.api.warmUpH5Session()
                isReady = true
            }
            .onDisappear {
                Task { await onDismissed() }
            }
        }
    }
}

private enum LmsH5NavAction {
    case none
    case goBack
    case reload
}

private struct LmsH5WebView: UIViewRepresentable {
    let url: URL
    let navAction: LmsH5NavAction
    let navTrigger: Int
    let onLoadingChanged: (Bool) -> Void
    let onCanGoBackChanged: (Bool) -> Void
    let onError: (String?) -> Void
    let onCloseRequested: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        let closeHookJS = """
        (function() {
            const origBack = history.back.bind(history);
            const origGo = history.go.bind(history);
            history.back = function() {
                if (history.length <= 1) {
                    window.webkit.messageHandlers.xjtuLmsClose?.postMessage('close');
                    return;
                }
                return origBack();
            };
            history.go = function(delta) {
                if ((delta || 0) < 0 && history.length <= 1) {
                    window.webkit.messageHandlers.xjtuLmsClose?.postMessage('close');
                    return;
                }
                return origGo(delta);
            };
        })();
        """
        contentController.addUserScript(WKUserScript(source: closeHookJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        contentController.add(context.coordinator, name: "xjtuLmsClose")

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController = contentController

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = CampusHTTPConstants.userAgent
        wv.allowsBackForwardNavigationGestures = true
        wv.navigationDelegate = context.coordinator
        context.coordinator.loadWithPersistedCookies(url: url, on: wv)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.lastTrigger != navTrigger else { return }
        context.coordinator.lastTrigger = navTrigger
        switch navAction {
        case .none:
            break
        case .goBack:
            if uiView.canGoBack { uiView.goBack() }
        case .reload:
            uiView.reload()
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "xjtuLmsClose")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: LmsH5WebView
        var lastTrigger = 0

        init(parent: LmsH5WebView) {
            self.parent = parent
        }

        func loadWithPersistedCookies(url: URL, on webView: WKWebView) {
            let saved = SessionCookieVault.load()
            let store = webView.configuration.websiteDataStore.httpCookieStore
            guard !saved.isEmpty else {
                webView.load(URLRequest(url: url))
                return
            }
            let group = DispatchGroup()
            for cookie in saved {
                group.enter()
                store.setCookie(cookie) { group.leave() }
            }
            group.notify(queue: .main) {
                webView.load(URLRequest(url: url))
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "xjtuLmsClose" {
                DispatchQueue.main.async { self.parent.onCloseRequested() }
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.onLoadingChanged(true)
            parent.onError(nil)
            parent.onCanGoBackChanged(webView.canGoBack)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoadingChanged(false)
            parent.onCanGoBackChanged(webView.canGoBack)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            parent.onLoadingChanged(false)
            parent.onCanGoBackChanged(webView.canGoBack)
            parent.onError("页面加载失败：\(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            parent.onLoadingChanged(false)
            parent.onCanGoBackChanged(webView.canGoBack)
            parent.onError("页面加载中断：\(error.localizedDescription)")
        }
    }
}

// MARK: - QuickLook Local File Preview Sheet

struct PreviewableLocalFile: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    let url: URL
    var embedInNavigation: Bool = true
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, onDismiss: { dismiss() })
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        if embedInNavigation {
            controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
                title: "关闭",
                style: .done,
                target: context.coordinator,
                action: #selector(Coordinator.handleClose)
            )
            return UINavigationController(rootViewController: controller)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.url = url
        context.coordinator.onDismiss = { dismiss() }
        let ql = (uiViewController as? QLPreviewController)
            ?? ((uiViewController as? UINavigationController)?.viewControllers.first as? QLPreviewController)
        ql?.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        var onDismiss: () -> Void

        init(url: URL, onDismiss: @escaping () -> Void) {
            self.url = url
            self.onDismiss = onDismiss
        }

        @objc func handleClose() {
            onDismiss()
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

// MARK: - Lecture Replay / Live Video Player (with Origin & Referer CDN Headers)

struct PlayableMediaItem: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
}

struct LmsMediaPlayerSheet: UIViewControllerRepresentable {
    let media: PlayableMediaItem

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let headers: [String: String] = [
            "Origin": "https://lms.xjtu.edu.cn",
            "Referer": "https://lms.xjtu.edu.cn/",
            "User-Agent": CampusHTTPConstants.userAgent
        ]
        let asset = AVURLAsset(url: media.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        controller.player = player
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        player.play()
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: ()) {
        uiViewController.player?.pause()
        uiViewController.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// MARK: - Shared Interactive Attachment Row

struct LmsUploadActionRow: View {
    let upload: LmsUploadItem
    let isDownloading: Bool
    let isDownloadingMarked: Bool
    let onOpen: () -> Void
    let onOpenMarked: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    if isDownloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down.doc.fill")
                            .foregroundStyle(Color.campusBlue)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(upload.name)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.campusInk)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if !upload.readableSize.isEmpty {
                            Text(upload.readableSize)
                                .font(.caption2)
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    Spacer(minLength: 4)
                    if !isDownloading {
                        Text("下载预览")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(isDownloading || isDownloadingMarked)

            if let onOpenMarked, upload.attachmentUrl != nil {
                Button(action: onOpenMarked) {
                    HStack(spacing: 4) {
                        if isDownloadingMarked {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                        Text("批改版")
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.campusGreen, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(isDownloading || isDownloadingMarked)
            }
        }
    }
}

// MARK: - Course Forum Sheet

struct LmsForumSheet: View {
    @ObservedObject var lms: LmsStore
    let title: String
    let categoryId: Int
    @Environment(\.dismiss) private var dismiss

    @State private var topics: [LmsForumTopic] = []
    @State private var isLoading = true
    @State private var errorText: String?
    @State private var expandedReplies: [Int: [LmsForumReply]] = [:]
    @State private var replyErrors: [Int: String] = [:]
    @State private var loadingTopicIds: Set<Int> = []
    @State private var downloadingUploadId: Int?
    @State private var downloadError: String?
    @State private var previewFile: PreviewableLocalFile?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let downloadError {
                        InlineMessage(text: downloadError, icon: "exclamationmark.triangle.fill")
                    }

                    if isLoading && topics.isEmpty {
                        ProgressView("正在加载讨论区…").frame(maxWidth: .infinity).padding(28)
                    } else if let errorText, topics.isEmpty {
                        VStack(spacing: 10) {
                            InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                            Button("重试") {
                                Task { await loadTopics() }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusBlue)
                        }
                    } else if topics.isEmpty {
                        EmptyState(icon: "bubble.left.and.bubble.right", title: "暂无讨论话题", detail: "老师或同学发帖后会显示在这里。")
                    } else {
                        if let errorText {
                            InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                        }

                        ForEach(topics) { topic in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(topic.title)
                                    .font(.headline)
                                    .foregroundStyle(Color.campusInk)
                                Text("\(topic.authorName) · \(topic.createdAt) · \(topic.replyCount) 回复 · \(topic.likeCount) 赞")
                                    .font(.caption2)
                                    .foregroundStyle(Color.campusMuted)
                                if !topic.contentText.isEmpty {
                                    Text(topic.contentText)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.campusInk.opacity(0.92))
                                        .textSelection(.enabled)
                                }

                                if !topic.uploads.isEmpty {
                                    VStack(spacing: 6) {
                                        ForEach(topic.uploads) { file in
                                            LmsUploadActionRow(
                                                upload: file,
                                                isDownloading: downloadingUploadId == file.id,
                                                isDownloadingMarked: false,
                                                onOpen: { Task { await downloadAndPreview(file) } },
                                                onOpenMarked: nil
                                            )
                                        }
                                    }
                                    .padding(.top, 2)
                                }

                                Button {
                                    Task { await toggleReplies(topicId: topic.id) }
                                } label: {
                                    HStack(spacing: 6) {
                                        if loadingTopicIds.contains(topic.id) {
                                            ProgressView().controlSize(.mini)
                                        }
                                        Text(expandedReplies[topic.id] != nil ? "收起回复" : "查看回复 (\(topic.replyCount))")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(Color.campusBlue)
                                }
                                .buttonStyle(.plain)
                                .disabled(loadingTopicIds.contains(topic.id))

                                if let replyErr = replyErrors[topic.id] {
                                    HStack(spacing: 8) {
                                        Text(replyErr)
                                            .font(.caption2)
                                            .foregroundStyle(Color.campusOrange)
                                            .lineLimit(2)
                                        Spacer(minLength: 4)
                                        Button("重试") {
                                            Task { await toggleReplies(topicId: topic.id) }
                                        }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.campusBlue)
                                    }
                                }

                                if let replies = expandedReplies[topic.id] {
                                    if replies.isEmpty {
                                        Text("暂无回复")
                                            .font(.caption)
                                            .foregroundStyle(Color.campusMuted)
                                    } else {
                                        VStack(alignment: .leading, spacing: 8) {
                                            ForEach(replies) { reply in
                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text("\(reply.authorName) · \(reply.createdAt)")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(Color.campusMuted)
                                                    Text(reply.contentText)
                                                        .font(.caption)
                                                        .foregroundStyle(Color.campusInk)
                                                    ForEach(reply.subReplies) { sub in
                                                        Text("↳ \(sub.authorName)：\(sub.contentText)")
                                                            .font(.caption2)
                                                            .foregroundStyle(Color.campusMuted)
                                                            .padding(.leading, 10)
                                                    }
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(10)
                                                .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 10))
                                            }
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .campusCard()
                        }
                    }
                }
                .padding(20)
            }
            .safeRefreshable {
                await loadTopics()
            }
            .sheet(item: $previewFile) { item in
                QuickLookPreviewSheet(url: item.url)
                    .ignoresSafeArea()
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await loadTopics()
            }
        }
    }

    private func loadTopics() async {
        isLoading = true
        errorText = nil
        defer { isLoading = false }
        do {
            topics = try await lms.api.fetchForumTopics(categoryId: categoryId)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func toggleReplies(topicId: Int) async {
        if expandedReplies[topicId] != nil {
            expandedReplies.removeValue(forKey: topicId)
            replyErrors.removeValue(forKey: topicId)
            return
        }
        guard !loadingTopicIds.contains(topicId) else { return }
        loadingTopicIds.insert(topicId)
        replyErrors.removeValue(forKey: topicId)
        defer { loadingTopicIds.remove(topicId) }
        do {
            let fetched = try await lms.api.fetchForumReplies(topicId: topicId)
            expandedReplies[topicId] = fetched
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            replyErrors[topicId] = "回复加载失败：\(error.localizedDescription)"
        }
    }

    private func downloadAndPreview(_ upload: LmsUploadItem) async {
        downloadingUploadId = upload.id
        downloadError = nil
        defer { downloadingUploadId = nil }
        do {
            let localURL = try await lms.api.downloadUploadFile(upload: upload)
            previewFile = PreviewableLocalFile(url: localURL, title: upload.name)
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            downloadError = error.localizedDescription
        }
    }
}
