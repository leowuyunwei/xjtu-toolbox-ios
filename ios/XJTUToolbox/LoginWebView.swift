import SwiftUI
import UIKit
import WebKit

private enum LoginStep {
    case credentials
    case mfa(CasMFAContext)
    case captcha(Data?)
    case accountChoice([CasAccountChoice])
}

private enum LoginField {
    case username
    case password
}

/// Single, clean, long-term XJTU Unified Authentication sheet.
/// Keeps credentials in the on-device Keychain (when toggled on) for seamless auto-relogin.
struct CampusLoginSheet: View {
    let target: LoginTarget
    let onComplete: ([HTTPCookie]) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var authClient: CasAuthClient?
    @State private var username: String
    @State private var password: String = ""
    @State private var keepSignedIn: Bool
    @State private var selectedAccountType: String

    @State private var step: LoginStep = .credentials
    @State private var isSubmitting = false
    @State private var isSendingSms = false
    @State private var showPassword = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: LoginField?

    @State private var smsCode: String = ""
    @State private var smsCooldown: Int = 0
    @State private var smsStatusNote: String?
    @State private var cooldownTask: Task<Void, Never>?

    @State private var captchaText: String = ""

    init(target: LoginTarget, onComplete: @escaping ([HTTPCookie]) -> Void) {
        self.target = target
        self.onComplete = onComplete
        let saved = CampusCredentialVault.load()
        _username = State(initialValue: saved?.username ?? "")
        _keepSignedIn = State(initialValue: saved?.autoReloginEnabled ?? true)
        _selectedAccountType = State(initialValue: saved?.accountType ?? "undergraduate")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerBanner

                    switch step {
                    case .accountChoice(let choices):
                        accountChoiceSection(choices: choices)
                    case .mfa(let ctx):
                        mfaVerifySection(ctx: ctx)
                    case .captcha(let imageData):
                        captchaSection(imageData: imageData)
                    case .credentials:
                        credentialsSection
                    }

                    if let err = errorMessage {
                        InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onDisappear {
                stopCooldown()
            }
        }
    }

    private var headerBanner: some View {
        HStack(spacing: 14) {
            Image("AppLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.black.opacity(0.08), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 4) {
                Text("登录仙小帮")
                    .font(.title3.bold())
                    .foregroundStyle(Color.campusInk)
                Text("西安交通大学统一身份认证")
                    .font(.subheadline)
                    .foregroundStyle(Color.campusMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .campusCard()
    }

    private var canSubmitCredentials: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty && !isSubmitting
    }

    private var credentialsSection: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 6) {
                Text("学号 / 工号 / 手机号")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                TextField("请输入统一身份认证账号", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .focused($focusedField, equals: .username)
                    .submitLabel(.next)
                    .onSubmit {
                        focusedField = .password
                    }
                    .padding(13)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("密码")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusMuted)
                HStack(spacing: 8) {
                    Group {
                        if showPassword {
                            TextField("请输入统一身份认证密码", text: $password)
                        } else {
                            SecureField("请输入统一身份认证密码", text: $password)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .password)
                    .submitLabel(.go)
                    .onSubmit {
                        if canSubmitCredentials {
                            Task { await performLogin() }
                        }
                    }

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .font(.subheadline)
                            .foregroundStyle(Color.campusMuted)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
                .padding(13)
                .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))
            }

            Toggle(isOn: $keepSignedIn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("长期保持登录状态")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.campusInk)
                    Text("开启后安全保存登录信息至本机钥匙串，过期时自动续期。")
                        .font(.caption2)
                        .foregroundStyle(Color.campusMuted)
                }
            }
            .tint(Color.campusBlue)
            .padding(.top, 2)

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
                    canSubmitCredentials ? Color.campusBlue : Color.campusBlue.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 14)
                )
            }
            .disabled(!canSubmitCredentials)
        }
        .padding(18)
        .campusCard()
    }

    private func mfaVerifySection(ctx: CasMFAContext) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(Color.campusBlue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("安全验证")
                        .font(.headline)
                        .foregroundStyle(Color.campusInk)
                    Text(ctx.maskedPhone.map { "验证码将发送至 \($0)" } ?? "请完成手机短信验证，完成后将信任本机。")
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
                    Task { await sendSms(ctx: ctx) }
                } label: {
                    HStack(spacing: 6) {
                        if isSendingSms {
                            ProgressView().controlSize(.small)
                        }
                        Text(smsCooldown > 0 ? "\(smsCooldown)s" : (isSendingSms ? "发送中…" : "发送验证码"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color.campusBlue)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .background(Color.campusBlue.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(isSendingSms || smsCooldown > 0 || isSubmitting)
            }

            if let note = smsStatusNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(Color.campusGreen)
            }

            Button {
                Task { await verifySms(ctx: ctx) }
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
                resetToCredentials()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.campusMuted)
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .campusCard()
    }

    private func captchaSection(imageData: Data?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("图形验证码")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            Text("请输入下方图片中的字符完成验证。")
                .font(.caption)
                .foregroundStyle(Color.campusMuted)

            HStack(spacing: 12) {
                Button {
                    Task { await reloadCaptcha() }
                } label: {
                    if let data = imageData, let uiImg = UIImage(data: data) {
                        Image(uiImage: uiImg)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 120, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.campusCanvas)
                            .frame(width: 120, height: 44)
                            .overlay(ProgressView().controlSize(.small))
                    }
                }
                .buttonStyle(.plain)

                TextField("请输入验证码", text: $captchaText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(Color.campusCanvas, in: RoundedRectangle(cornerRadius: 12))

                Button {
                    Task { await reloadCaptcha() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.campusBlue)
                        .padding(12)
                        .background(Color.campusBlue.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            Button {
                Task { await submitCaptcha() }
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView().tint(Color.white).controlSize(.small)
                    }
                    Text(isSubmitting ? "正在验证…" : "提交并登录")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(captchaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)

            Button("返回账号密码") {
                resetToCredentials()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.campusMuted)
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .campusCard()
    }

    private func accountChoiceSection(choices: [CasAccountChoice]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("选择登录身份")
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            Text("检测到当前账号包含多个校园身份，请选择本次使用的身份。")
                .font(.caption)
                .foregroundStyle(Color.campusMuted)

            ForEach(choices) { choice in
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

            Button("返回账号密码") {
                resetToCredentials()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.campusMuted)
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .campusCard()
    }

    // MARK: - Actions

    private func resetToCredentials() {
        stopCooldown()
        step = .credentials
        smsCode = ""
        smsStatusNote = nil
        captchaText = ""
        errorMessage = nil
    }

    private func performLogin() async {
        guard !isSubmitting else { return }
        focusedField = nil
        isSubmitting = true
        errorMessage = nil
        step = .credentials
        defer { isSubmitting = false }

        let client = CasAuthClient()
        authClient = client
        let result = await client.startLogin(
            username: username,
            password: password,
            accountType: selectedAccountType,
            silent: false
        )
        guard !Task.isCancelled else { return }
        await handleStepResult(result)
    }

    private func sendSms(ctx initialCtx: CasMFAContext) async {
        guard !isSendingSms, let client = authClient else { return }
        var ctx = initialCtx
        isSendingSms = true
        errorMessage = nil
        defer { isSendingSms = false }
        do {
            let phone = try await client.sendSmsCode(context: &ctx)
            guard !Task.isCancelled else { return }
            step = .mfa(ctx)
            smsStatusNote = "验证码已发送至 \(phone)"
            startCooldown()
        } catch where CampusAPI.isCancellationError(error) {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func verifySms(ctx initialCtx: CasMFAContext) async {
        guard !isSubmitting, let client = authClient else { return }
        var ctx = initialCtx
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let result = await client.submitSmsCode(smsCode, context: &ctx, trustAgent: true)
        guard !Task.isCancelled else { return }
        if case .mfa = step {
            step = .mfa(ctx)
        }
        await handleStepResult(result)
    }

    private func reloadCaptcha() async {
        guard let client = authClient else { return }
        let data = await client.fetchCaptchaImage()
        guard !Task.isCancelled else { return }
        step = .captcha(data)
    }

    private func submitCaptcha() async {
        guard !isSubmitting, let client = authClient else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let result = await client.submitWithCaptcha(captchaText)
        guard !Task.isCancelled else { return }
        await handleStepResult(result)
    }

    private func selectAccount(_ choice: CasAccountChoice) async {
        guard !isSubmitting, let client = authClient else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        selectedAccountType = choice.name.contains("研究") ? "postgraduate" : "undergraduate"
        let result = await client.submitAccountChoice(label: choice.label, trustAgent: true)
        guard !Task.isCancelled else { return }
        await handleStepResult(result)
    }

    private func handleStepResult(_ result: CasAuthStepResult) async {
        switch result {
        case .success(let cookies):
            stopCooldown()
            let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if keepSignedIn, !cleanUser.isEmpty, !password.isEmpty {
                let fp = CampusCredentialVault.stableFpVisitorId(for: cleanUser)
                let existing = CampusCredentialVault.load()
                let rsaKey = authClient?.latestRsaPublicKey ?? existing?.cachedRsaPublicKey
                let rsaSavedAt: Date? = {
                    if let key = authClient?.latestRsaPublicKey, !key.isEmpty {
                        return key == existing?.cachedRsaPublicKey ? (existing?.rsaKeySavedAt ?? Date()) : Date()
                    }
                    return existing?.rsaKeySavedAt
                }()
                let saved = SavedCampusAccount(
                    username: cleanUser,
                    password: password,
                    accountType: selectedAccountType,
                    autoReloginEnabled: true,
                    fpVisitorId: fp,
                    cachedRsaPublicKey: rsaKey,
                    rsaKeySavedAt: rsaSavedAt,
                    passwordInvalidated: false
                )
                CampusCredentialVault.save(saved)
            } else {
                CampusCredentialVault.clear()
            }
            onComplete(cookies)

        case .requireMFA(let ctx):
            smsCode = ""
            smsStatusNote = nil
            step = .mfa(ctx)
            await sendSms(ctx: ctx)

        case .requireAccountChoice(let choices):
            stopCooldown()
            step = .accountChoice(choices)

        case .requireCaptcha(let imageData):
            stopCooldown()
            captchaText = ""
            if let imageData {
                step = .captcha(imageData)
            } else {
                step = .captcha(nil)
                await reloadCaptcha()
            }

        case .failure(let message, _):
            errorMessage = message
        }
    }

    private func startCooldown() {
        cooldownTask?.cancel()
        smsCooldown = 60
        cooldownTask = Task {
            while smsCooldown > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                if smsCooldown > 0 { smsCooldown -= 1 }
            }
        }
    }

    private func stopCooldown() {
        cooldownTask?.cancel()
        cooldownTask = nil
        smsCooldown = 0
    }
}

// MARK: - Standalone Campus Card Web Portal Sheet

struct CampusCardPortalSheet: View {
    let onReady: ([HTTPCookie]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cardPortalReady = false
    @State private var isPageLoading = true
    @State private var pageError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isPageLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.campusBlue)
                }
                if let err = pageError {
                    InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                CampusCardPortalWebView(
                    onReady: { cookies in
                        cardPortalReady = true
                        onReady(cookies)
                    },
                    onLoadingChanged: { isPageLoading = $0 },
                    onError: { pageError = $0 }
                )
            }
            .overlay(alignment: .top) {
                if cardPortalReady && !isPageLoading && pageError == nil {
                    VStack(spacing: 5) {
                        Label("已连接校园卡服务", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.campusGreen)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                }
            }
            .background(Color.campusCanvas)
            .navigationTitle("校园卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct CampusCardPortalWebView: UIViewRepresentable {
    let onReady: ([HTTPCookie]) -> Void
    let onLoadingChanged: (Bool) -> Void
    let onError: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = CampusHTTPConstants.userAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        let url = URL(string: "https://ncard.xjtu.edu.cn/berserker-base/redirect?type=login&loginFrom=h5&synAccessSource=h5")!
        let saved = SessionCookieVault.load()
        let cookieStore = config.websiteDataStore.httpCookieStore
        if saved.isEmpty {
            webView.load(URLRequest(url: url))
        } else {
            let group = DispatchGroup()
            for cookie in saved {
                group.enter()
                cookieStore.setCookie(cookie) { group.leave() }
            }
            group.notify(queue: .main) {
                webView.load(URLRequest(url: url))
            }
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: CampusCardPortalWebView
        private var didNotify = false

        init(parent: CampusCardPortalWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.onLoadingChanged(true)
                self.parent.onError(nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.onLoadingChanged(false)
            }
            guard !didNotify, let url = webView.url, url.host?.lowercased() == "ncard.xjtu.edu.cn" else { return }
            let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ticket" })?.value
            if ticket?.isEmpty == false || !url.path.contains("redirect") {
                didNotify = true
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                    DispatchQueue.main.async { self.parent.onReady(cookies) }
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.onLoadingChanged(false)
                self.parent.onError("校园卡页面加载失败：\(error.localizedDescription)")
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.onLoadingChanged(false)
                self.parent.onError("校园卡页面加载失败：\(error.localizedDescription)")
            }
        }
    }
}
