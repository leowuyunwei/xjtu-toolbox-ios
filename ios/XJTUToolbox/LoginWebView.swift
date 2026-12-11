import SwiftUI
import WebKit

struct CampusLoginSheet: View {
    let initialTarget: LoginTarget
    let onComplete: (LoginTarget, [HTTPCookie], String?) -> Void
    @EnvironmentObject private var store: CampusStore
    @Environment(\.dismiss) private var dismiss
    @State private var target: LoginTarget
    @State private var isFinishing = false
    @State private var cardPortalReady = false

    init(initialTarget: LoginTarget, onComplete: @escaping (LoginTarget, [HTTPCookie], String?) -> Void) {
        self.initialTarget = initialTarget
        self.onComplete = onComplete
        _target = State(initialValue: initialTarget)
    }

    private var sheetTitle: String {
        switch target {
        case .jwxt: "连接教务系统"
        case .library: "连接图书馆选座"
        case .lms: "连接思源学堂"
        case .campusCard: "连接校园卡"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("使用学校统一身份认证")
                        .font(.headline).foregroundStyle(Color.campusInk)
                    Text("请在学校官方登录页完成认证。登录一次即可共享统一认证会话并自动刷新主页；此 App 不读取或保存你的密码。")
                        .font(.caption).foregroundStyle(Color.campusMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("登录目标", selection: $target) {
                        Text("教务").tag(LoginTarget.jwxt)
                        Text("图书馆").tag(LoginTarget.library)
                        Text("思源学堂").tag(LoginTarget.lms)
                        Text("校园卡").tag(LoginTarget.campusCard)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: target) { _, _ in
                        isFinishing = false
                        cardPortalReady = false
                    }
                }
                .padding(16)

                CampusAuthWebView(target: target, prefersWebVPN: store.library.api.prefersWebVPN) { cookies, ticket in
                    guard !isFinishing else { return }
                    isFinishing = true
                    onComplete(target, cookies, ticket)
                    if target == .campusCard {
                        isFinishing = false
                        cardPortalReady = true
                    }
                }
                .id(target)
                .overlay {
                    if isFinishing && target != .campusCard {
                        ProgressView("认证成功，正在返回并刷新主页…")
                            .padding(18)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    } else if cardPortalReady && target == .campusCard {
                        VStack(spacing: 7) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.campusGreen)
                            Text("已进入校园卡官方页面").font(.caption.weight(.semibold))
                            Text("余额和流水显示在网页中").font(.caption2).foregroundStyle(Color.campusMuted)
                        }
                        .padding(13).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                    }
                }
            }
            .background(Color.campusCanvas)
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct CampusAuthWebView: UIViewRepresentable {
    let target: LoginTarget
    let prefersWebVPN: Bool
    let onComplete: ([HTTPCookie], String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.startInitialLoad(in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: CampusAuthWebView
        private var didComplete = false
        private var didRetryJwxtEntry = false
        private var usingWebVPNForLibrary = false
        private var didRedirectWebVPNLanding = false
        private var didOpenLibraryAfterWebVPN = false
        private var didBridgeWebVPNCas = false
        private var didRedirectLmsCas = false
        private var probeTimeoutTask: Task<Void, Never>?

        private let jwxtURL = URL(string: "https://jwxt.xjtu.edu.cn/jwapp/sys/homeapp/index.do")!
        private let lmsCasURL = URL(string: "https://lms.xjtu.edu.cn/api/cas-login")!
        private let cardURL = URL(string: "https://ncard.xjtu.edu.cn/berserker-base/redirect?type=login&loginFrom=h5&synAccessSource=h5")!
        private let directLibraryURL = URL(string: "http://rg.lib.xjtu.edu.cn:8086/seat/")!
        private var webvpnLibraryURL: URL {
            URL(string: WebVPNCodec.toVpnURL("http://rg.lib.xjtu.edu.cn:8086/seat/"))!
        }

        init(parent: CampusAuthWebView) {
            self.parent = parent
            self.usingWebVPNForLibrary = parent.prefersWebVPN
        }

        func startInitialLoad(in webView: WKWebView) {
            switch parent.target {
            case .jwxt:
                webView.load(URLRequest(url: jwxtURL))
            case .lms:
                webView.load(URLRequest(url: lmsCasURL))
            case .campusCard:
                webView.load(URLRequest(url: cardURL))
            case .library:
                if usingWebVPNForLibrary {
                    webView.load(URLRequest(url: WebVPNCodec.loginURL))
                } else {
                    webView.load(URLRequest(url: directLibraryURL, timeoutInterval: 4.5))
                    probeTimeoutTask = Task { @MainActor [weak self, weak webView] in
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        guard let self, let webView, !Task.isCancelled, !self.didComplete, !self.usingWebVPNForLibrary else { return }
                        if webView.url == nil || webView.url?.host?.lowercased() == "rg.lib.xjtu.edu.cn" {
                            webView.stopLoading()
                            self.switchLibraryToWebVPN(in: webView)
                        }
                    }
                }
            }
        }

        private func switchLibraryToWebVPN(in webView: WKWebView) {
            probeTimeoutTask?.cancel()
            probeTimeoutTask = nil
            usingWebVPNForLibrary = true
            didRedirectWebVPNLanding = true
            didOpenLibraryAfterWebVPN = false
            didBridgeWebVPNCas = false
            webView.load(URLRequest(url: WebVPNCodec.loginURL))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if parent.target == .library,
               usingWebVPNForLibrary,
               let url = navigationAction.request.url,
               url.host?.lowercased() == "rg.lib.xjtu.edu.cn",
               let vpnURL = URL(string: WebVPNCodec.toVpnURL(url.absoluteString)) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: vpnURL))
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleLibraryFallbackIfNeeded(webView: webView, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleLibraryFallbackIfNeeded(webView: webView, error: error)
        }

        private func handleLibraryFallbackIfNeeded(webView: WKWebView, error: Error) {
            guard parent.target == .library, !didComplete, !usingWebVPNForLibrary else { return }
            if (error as NSError).code == NSURLErrorCancelled { return }
            switchLibraryToWebVPN(in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            probeTimeoutTask?.cancel()
            probeTimeoutTask = nil
            guard !didComplete, let url = webView.url else { return }
            let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ticket" })?.value

            switch parent.target {
            case .jwxt:
                guard url.host == "jwxt.xjtu.edu.cn" else { return }
                if url.query?.contains("ticket=") == true, !didRetryJwxtEntry {
                    didRetryJwxtEntry = true
                    webView.load(URLRequest(url: jwxtURL))
                    return
                }
                webView.evaluateJavaScript("Boolean(document.getElementById('loginForm'))") { [weak self, weak webView] result, _ in
                    guard let self, let webView, !self.didComplete else { return }
                    if (result as? Bool) == true { return }
                    self.emitCompletion(from: webView, ticket: ticket)
                }

            case .lms:
                guard WebVPNCodec.isAtTargetSite(url.absoluteString, targetHost: "lms.xjtu.edu.cn") else { return }
                let lowerPath = url.path.lowercased()
                if lowerPath.hasPrefix("/api/cas-login") { return }
                if lowerPath.hasPrefix("/login") || lowerPath == "/" {
                    if !didRedirectLmsCas {
                        didRedirectLmsCas = true
                        webView.load(URLRequest(url: lmsCasURL))
                    }
                    return
                }
                // Verify real authenticated LMS API access before closing the login sheet.
                Task { @MainActor [weak self, weak webView] in
                    guard let self, let webView, !self.didComplete else { return }
                    let ok = (try? await webView.callAsyncJavaScript(
                        """
                        try {
                            const r = await fetch('/api/my-courses', {
                                method: 'POST',
                                headers: { 'Accept': 'application/json, text/plain, */*' },
                                credentials: 'include',
                                cache: 'no-store'
                            });
                            return r.status >= 200 && r.status < 300;
                        } catch (e) {
                            return false;
                        }
                        """,
                        arguments: [:],
                        in: nil,
                        contentWorld: .page
                    ) as? Bool) ?? false
                    guard !self.didComplete else { return }
                    if ok {
                        self.emitCompletion(from: webView, ticket: ticket)
                    }
                }

            case .campusCard:
                guard url.host == "ncard.xjtu.edu.cn" else { return }
                if ticket?.isEmpty == false || !url.path.contains("redirect") {
                    emitCompletion(from: webView, ticket: ticket)
                }

            case .library:
                if WebVPNCodec.isLoginLanding(url), !didRedirectWebVPNLanding {
                    didRedirectWebVPNLanding = true
                    webView.load(URLRequest(url: WebVPNCodec.loginURL))
                    return
                }
                if usingWebVPNForLibrary,
                   let decoded = WebVPNCodec.fromVpnURL(url.absoluteString),
                   let decodedURL = URL(string: decoded),
                   decodedURL.host?.lowercased() == "login.xjtu.edu.cn",
                   !didBridgeWebVPNCas {
                    didBridgeWebVPNCas = true
                    webView.load(URLRequest(url: decodedURL))
                    return
                }
                if usingWebVPNForLibrary,
                   url.host?.lowercased() == WebVPNCodec.institution,
                   !url.path.hasPrefix("/login"),
                   !url.absoluteString.localizedCaseInsensitiveContains("login.xjtu.edu.cn"),
                   !WebVPNCodec.isAtTargetSite(url.absoluteString, targetHost: "rg.lib.xjtu.edu.cn") {
                    if !didOpenLibraryAfterWebVPN {
                        didOpenLibraryAfterWebVPN = true
                        webView.load(URLRequest(url: webvpnLibraryURL))
                    }
                    return
                }
                guard WebVPNCodec.isAtTargetSite(url.absoluteString, targetHost: "rg.lib.xjtu.edu.cn") else { return }
                webView.evaluateJavaScript("Boolean(document.getElementById('loginForm'))") { [weak self, weak webView] result, _ in
                    guard let self, let webView, !self.didComplete else { return }
                    if (result as? Bool) == true { return }
                    self.emitCompletion(from: webView, ticket: ticket)
                }
            }
        }

        private func emitCompletion(from webView: WKWebView, ticket: String?) {
            guard !didComplete else { return }
            didComplete = true
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                DispatchQueue.main.async { self.parent.onComplete(cookies, ticket) }
            }
        }
    }
}
