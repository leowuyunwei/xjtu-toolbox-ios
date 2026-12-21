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
        wv.load(URLRequest(url: url))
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

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        context.coordinator.url = url
        if let ql = uiViewController.viewControllers.first as? QLPreviewController {
            ql.reloadData()
        }
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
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
    @State private var loadingTopicIds: Set<Int> = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isLoading {
                        ProgressView("正在加载讨论区…").frame(maxWidth: .infinity).padding(28)
                    } else if let errorText {
                        InlineMessage(text: errorText, icon: "exclamationmark.triangle.fill")
                    } else if topics.isEmpty {
                        EmptyState(icon: "bubble.left.and.bubble.right", title: "暂无讨论话题", detail: "老师或同学发帖后会显示在这里。")
                    } else {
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
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                isLoading = true
                errorText = nil
                do {
                    topics = try await lms.api.fetchForumTopics(categoryId: categoryId)
                } catch where CampusAPI.isCancellationError(error) {
                    // ignore task cancellation
                } catch {
                    errorText = error.localizedDescription
                }
                isLoading = false
            }
        }
    }

    private func toggleReplies(topicId: Int) async {
        if expandedReplies[topicId] != nil {
            expandedReplies.removeValue(forKey: topicId)
            return
        }
        loadingTopicIds.insert(topicId)
        defer { loadingTopicIds.remove(topicId) }
        if let fetched = try? await lms.api.fetchForumReplies(topicId: topicId) {
            expandedReplies[topicId] = fetched
        } else {
            expandedReplies[topicId] = []
        }
    }
}
