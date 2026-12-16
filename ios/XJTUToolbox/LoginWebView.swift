import SwiftUI
import WebKit

private enum LoginEntryMode: String, CaseIterable, Identifiable {
    case quick = "快捷登录"
    case web = "网页登录"

    var id: String { rawValue }
}

struct CampusLoginSheet: View {
    let initialTarget: LoginTarget
    let onComplete: (LoginTarget, [HTTPCookie], String?) -> Void
    @EnvironmentObject private var store: CampusStore
    @Environment(\.dismiss) private var dismiss
    @State private var target: LoginTarget
    @State private var entryMode: LoginEntryMode
    @State private var isFinishing = false
    @State private var cardPortalReady = false

    init(initialTarget: LoginTarget, onComplete: @escaping (LoginTarget, [HTTPCookie], String?) -> Void) {
        self.initialTarget = initialTarget
        self.onComplete = onComplete
        _target = State(initialValue: initialTarget)
        _entryMode = State(initialValue: initialTarget == .campusCard ? .web : .quick)
    }

    private var sheetTitle: String {
        switch target {
        case .jwxt: "登录教务系统"
        case .library: "登录图书馆"
        case .lms: "登录思源学堂"
        case .campusCard: "校园卡"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("西安交通大学统一身份认证")
                        .font(.headline).foregroundStyle(Color.campusInk)
                    Text("请使用西安交通大学统一身份认证登录。")
                        .font(.caption).foregroundStyle(Color.campusMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("登录目标", selection: $target) {
                        Text("教务").tag(LoginTarget.jwxt)
                        Text("图书馆").tag(LoginTarget.library)
                        Text("思源学堂").tag(LoginTarget.lms)
                        Text("校园卡").tag(LoginTarget.campusCard)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: target) { _, newTarget in
                        isFinishing = false
                        cardPortalReady = false
                        if newTarget == .campusCard {
                            entryMode = .web
                        }
                    }

                    if target != .campusCard {
                        Picker("登录方式", selection: $entryMode) {
                            ForEach(LoginEntryMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .padding(16)

                if target != .campusCard && entryMode == .quick {
                    QuickCasLoginView(
                        onSuccess: { cookies in
                            guard !isFinishing else { return }
                            isFinishing = true
                            onComplete(target, cookies, nil)
                        },
                        onSwitchToWeb: {
                            entryMode = .web
                        }
                    )
                } else {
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
                            ProgressView("正在进入…")
                                .padding(18)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        } else if cardPortalReady && target == .campusCard {
                            VStack(spacing: 7) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.campusGreen)
                                Text("已进入校园卡页面").font(.caption.weight(.semibold))
                                Text("余额与近期消费账单显示在下方").font(.caption2).foregroundStyle(Color.campusMuted)
                            }
                            .padding(13).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                        }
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

// MARK: - Native Quick CAS Login (Supports Trusted Device MFA & Long-Term Keep-Alive)

private struct QuickCasLoginView: View {
    let onSuccess: ([HTTPCookie]) -> Void
    let onSwitchToWeb: () -> Void

    @State private var authClient: CasAuthClient?
    @State private var username: String = CampusCredentialVault.load()?.username ?? ""
    @State private var password: String = ""
    @State private var keepSignedIn: Bool = CampusCredentialVault.load()?.autoReloginEnabled ?? true
    @State private var selectedAccountType: String = CampusCredentialVault.load()?.accountType ?? "undergraduate"

    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var suggestWebLogin = false

    @State private var mfaContext: CasMFAContext?
    @State private var smsCode: String = ""
    @State private var smsCooldown: Int = 0
    @State private var smsStatusNote: String?
    @State private var accountChoices: [CasAccountChoice] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !accountChoices.isEmpty {
                    accountChoiceSection
                } else if mfaContext != nil {
                    mfaVerifySection
                } else {
                    credentialsSection
                }

                if let err = errorMessage {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                }

                if suggestWebLogin {
                    Button {
                        onSwitchToWeb()
                    } label: {
                        HStack {
                            Image(systemName: "safari")
                            Text("切换到网页登录")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.campusBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                    }
                }
            }
            .padding(20)
        }
    }

    private var credentialsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("学号 / 工号 / 手机号")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                TextField("请输入统一身份认证账号", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .padding(13)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("密码")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                SecureField("请输入统一身份认证密码", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(13)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
            }

            Toggle(isOn: $keepSignedIn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("长期保持登录状态")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.campusInk)
                    Text("开启后仅在本机安全保存凭据，会话到期时自动续期。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
            }
            .tint(Color.campusBlue)
            .padding(.top, 4)

            Button {
                Task { await performLogin() }
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView().tint(Color.white).controlSize(.small)
                    }
                    Text(isSubmitting ? "正在登录…" : "登录")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    (username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || isSubmitting)
                        ? Color.campusBlue.opacity(0.45)
                        : Color.campusBlue,
                    in: RoundedRectangle(cornerRadius: 14)
                )
            }
            .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || isSubmitting)
        }
        .padding(18)
        .campusCard()
    }

    private var mfaVerifySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(Color.campusBlue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("安全验证")
                        .font(.headline)
                        .foregroundStyle(Color.campusInk)
                    Text(mfaContext?.maskedPhone.map { "验证码将发送至 \($0)" } ?? "请完成手机短信验证，完成后将信任本机。")
                        .font(.caption)
                        .foregroundStyle(Color.campusMuted)
                }
            }

            HStack(spacing: 10) {
                TextField("请输入短信验证码", text: $smsCode)
                    .keyboardType(.numberPad)
                    .padding(13)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))

                Button {
                    Task { await sendSms() }
                } label: {
                    Text(smsCooldown > 0 ? "\(smsCooldown)s" : "发送验证码")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(Color.campusBlue.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(smsCooldown > 0 || isSubmitting)
            }

            if let note = smsStatusNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(Color.campusGreen)
            }

            Button {
                Task { await verifySms() }
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView().tint(Color.white).controlSize(.small)
                    }
                    Text(isSubmitting ? "正在验证…" : "确认并信任此设备")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(smsCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)

            Button("返回账号密码") {
                mfaContext = nil
                smsCode = ""
                smsStatusNote = nil
                errorMessage = nil
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.campusMuted)
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .campusCard()
    }

    private var accountChoiceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("选择登录身份")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            Text("检测到当前账号包含多个校园身份，请选择本次使用的身份。")
                .font(.caption)
                .foregroundStyle(Color.campusMuted)

            ForEach(accountChoices) { choice in
                Button {
                    Task { await selectAccount(choice) }
                } label: {
                    HStack {
                        Text(choice.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusInk)
                        Spacer()
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.campusMuted)
                        }
                    }
                    .padding(14)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(isSubmitting)
            }
        }
        .padding(18)
        .campusCard()
    }

    // MARK: - Actions

    private func performLogin() async {
        isSubmitting = true
        errorMessage = nil
        suggestWebLogin = false
        defer { isSubmitting = false }

        let client = CasAuthClient()
        authClient = client
        let result = await client.startLogin(
            username: username,
            password: password,
            accountType: selectedAccountType,
            silent: false
        )
        await handleStepResult(result)
    }

    private func sendSms() async {
        guard var ctx = mfaContext, let client = authClient else { return }
        errorMessage = nil
        do {
            let phone = try await client.sendSmsCode(context: &ctx)
            mfaContext = ctx
            smsStatusNote = "验证码已发送至 \(phone)"
            startCooldown()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifySms() async {
        guard var ctx = mfaContext, let client = authClient else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let result = await client.submitSmsCode(smsCode, context: &ctx, trustAgent: true)
        mfaContext = ctx
        await handleStepResult(result)
    }

    private func selectAccount(_ choice: CasAccountChoice) async {
        guard let client = authClient else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        selectedAccountType = choice.name.contains("研究") ? "postgraduate" : "undergraduate"
        let result = await client.submitAccountChoice(label: choice.label, trustAgent: true)
        await handleStepResult(result)
    }

    private func handleStepResult(_ result: CasAuthStepResult) async {
        switch result {
        case .success(let cookies):
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if keepSignedIn, !cleanUser.isEmpty, !password.isEmpty {
                let fp = CampusCredentialVault.stableFpVisitorId(for: cleanUser)
                let existing = CampusCredentialVault.load()
                let saved = SavedCampusAccount(
                    username: cleanUser,
                    password: password,
                    accountType: selectedAccountType,
                    autoReloginEnabled: true,
                    fpVisitorId: fp,
                    cachedRsaPublicKey: existing?.cachedRsaPublicKey,
                    rsaKeySavedAt: existing?.rsaKeySavedAt,
                    passwordInvalidated: false
                )
                CampusCredentialVault.save(saved)
            } else {
                CampusCredentialVault.clear()
            }
            onSuccess(cookies)

        case .requireMFA(let ctx):
            mfaContext = ctx
            smsCode = ""
            if ctx.flow == .mfaDetect {
                await sendSms()
            } else {
                smsStatusNote = ctx.maskedPhone.map { "验证码已发送至 \($0)，若未收到可点击发送重试" }
            }

        case .requireAccountChoice(let choices):
            accountChoices = choices

        case .requireCaptcha:
            errorMessage = "当前需要完成图形验证码验证，请切换到网页登录。"
            suggestWebLogin = true

        case .failure(let message, _):
            errorMessage = message
            suggestWebLogin = true
        }
    }

    private func startCooldown() {
        smsCooldown = 60
        Task {
            while smsCooldown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if smsCooldown > 0 { smsCooldown -= 1 }
            }
        }
    }
}

// MARK: - Official Webpage Login Fallback

private struct CampusAuthWebView: UIViewRepresentable {
    let target: LoginTarget
    let prefersWebVPN: Bool
    let onComplete: ([HTTPCookie], String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = CampusHTTPConstants.userAgent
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
