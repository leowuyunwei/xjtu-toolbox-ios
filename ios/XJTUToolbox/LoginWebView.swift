import SwiftUI
import UIKit
import WebKit

/// Single, clean, long-term XJTU Unified Authentication sheet.
/// Keeps credentials in the on-device Keychain (when toggled on) for seamless auto-relogin.
struct CampusLoginSheet: View {
    let target: LoginTarget
    let onComplete: ([HTTPCookie]) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var authClient: CasAuthClient?
    @State private var username: String = CampusCredentialVault.load()?.username ?? ""
    @State private var password: String = ""
    @State private var keepSignedIn: Bool = CampusCredentialVault.load()?.autoReloginEnabled ?? true
    @State private var selectedAccountType: String = CampusCredentialVault.load()?.accountType ?? "undergraduate"

    @State private var isSubmitting = false
    @State private var errorMessage: String?

    @State private var mfaContext: CasMFAContext?
    @State private var smsCode: String = ""
    @State private var smsCooldown: Int = 0
    @State private var smsStatusNote: String?

    @State private var accountChoices: [CasAccountChoice] = []

    @State private var needsCaptcha = false
    @State private var captchaText: String = ""
    @State private var captchaImageData: Data?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerBanner

                    if !accountChoices.isEmpty {
                        accountChoiceSection
                    } else if mfaContext != nil {
                        mfaVerifySection
                    } else if needsCaptcha {
                        captchaSection
                    } else {
                        credentialsSection
                    }

                    if let err = errorMessage {
                        InlineMessage(text: err, icon: "exclamationmark.triangle.fill")
                    }
                }
                .padding(20)
            }
            .background(Color.campusCanvas.ignoresSafeArea())
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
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
                Text("登录岱宗盒子")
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

    private var captchaSection: some View {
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
                    if let data = captchaImageData, let uiImg = UIImage(data: data) {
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
                needsCaptcha = false
                captchaText = ""
                captchaImageData = nil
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
        needsCaptcha = false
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

    private func reloadCaptcha() async {
        guard let client = authClient else { return }
        captchaImageData = await client.fetchCaptchaImage()
    }

    private func submitCaptcha() async {
        guard let client = authClient else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let result = await client.submitWithCaptcha(captchaText)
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
            onComplete(cookies)

        case .requireMFA(let ctx):
            needsCaptcha = false
            mfaContext = ctx
            smsCode = ""
            if ctx.flow == .mfaDetect {
                await sendSms()
            } else {
                smsStatusNote = ctx.maskedPhone.map { "验证码已发送至 \($0)，若未收到可点击发送重试" }
            }

        case .requireAccountChoice(let choices):
            needsCaptcha = false
            accountChoices = choices

        case .requireCaptcha(let imageData):
            needsCaptcha = true
            captchaText = ""
            if let imageData {
                captchaImageData = imageData
            } else {
                await reloadCaptcha()
            }

        case .failure(let message, _):
            errorMessage = message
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

// MARK: - Standalone Campus Card Web Portal Sheet

struct CampusCardPortalSheet: View {
    let onReady: ([HTTPCookie]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cardPortalReady = false

    var body: some View {
        NavigationStack {
            CampusCardPortalWebView { cookies in
                cardPortalReady = true
                onReady(cookies)
            }
            .overlay(alignment: .top) {
                if cardPortalReady {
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

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = CampusHTTPConstants.userAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        let url = URL(string: "https://ncard.xjtu.edu.cn/berserker-base/redirect?type=login&loginFrom=h5&synAccessSource=h5")!
        webView.load(URLRequest(url: url))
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
    }
}
