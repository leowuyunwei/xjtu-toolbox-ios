import AVFoundation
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

// MARK: - CAS Desktop QR Login Parser & Result (`login.xjtu.edu.cn/cas/qr/...`)

enum CasQrLoginResult: Equatable {
    case scanned(ticket: String)
    case success
    case invalid(String)
    case expired(String)
    case loginRequired
    case failed(String)
}

enum CasQrTicketParser {
    private static let casHost = "login.xjtu.edu.cn"
    private static let reservedSegments: Set<String> = ["scan", "authorize", "auth", "qr"]

    static func parseTicket(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let plain = WebVPNCodec.fromVpnURL(trimmed) ?? trimmed
        guard let url = URL(string: plain),
              url.host?.lowercased() == casHost else {
            return nil
        }

        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard segments.contains("qr") else { return nil }

        let candidate: String?
        if let scanIndex = segments.firstIndex(of: "scan"), scanIndex + 1 < segments.count {
            candidate = segments[scanIndex + 1]
        } else {
            candidate = segments.last
        }

        guard let ticket = candidate?.nilIfBlank,
              !reservedSegments.contains(ticket.lowercased()) else {
            return nil
        }
        return ticket
    }

    static func isValidQrURL(_ raw: String) -> Bool {
        parseTicket(from: raw) != nil
    }
}

// MARK: - Redirect Delegate

private final class QrLoginRedirectDelegate: NSObject, URLSessionDataDelegate {
    let cookieJar: CampusCookieJar

    init(cookieJar: CampusCookieJar) {
        self.cookieJar = cookieJar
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
        if let nextURL = next.url,
           let header = cookieJar.cookieHeaderValue(for: nextURL) {
            next.setValue(header, forHTTPHeaderField: "Cookie")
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
        let fields = http.allHeaderFields as? [String: String] ?? [:]
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        if !incoming.isEmpty {
            cookieJar.setCookies(incoming)
        }
    }
}

// MARK: - CAS QR Login Service

@MainActor
final class CampusQrLoginService: ObservableObject {
    private static let host = "login.xjtu.edu.cn"
    /// CAS QR endpoints require the UA to end with " SuperApp"; this does not affect TGC binding.
    private static let superAppUA = CampusHTTPConstants.userAgent + " SuperApp"

    private let cookieJar = CampusCookieJar()
    private let delegate: QrLoginRedirectDelegate
    private let session: URLSession

    init() {
        let del = QrLoginRedirectDelegate(cookieJar: cookieJar)
        self.delegate = del
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpAdditionalHeaders = ["User-Agent": Self.superAppUA]
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        self.session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func markScanned(
        rawCode: String,
        fetchIdToken: () async throws -> String
    ) async -> CasQrLoginResult {
        guard let ticket = CasQrTicketParser.parseTicket(from: rawCode) else {
            return .invalid("这不是西安交大统一身份认证登录二维码")
        }

        let idToken: String
        do {
            idToken = try await fetchIdToken()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            return .loginRequired
        } catch where CampusAPI.isCancellationError(error) {
            return .failed("操作已取消")
        } catch {
            return .failed("获取登录状态失败：\(error.localizedDescription)")
        }

        await syncCookiesFromSystem()

        guard let scanURL = URL(string: "https://\(Self.host)/cas/qr/scan/\(ticket)?locale=zh"),
              let authorizeURL = URL(string: "https://\(Self.host)/cas/qr/authorize/\(ticket)?locale=zh_CN") else {
            return .invalid("二维码地址无效")
        }

        do {
            var scanReq = makeBaseRequest(url: scanURL, idToken: idToken)
            scanReq.httpMethod = "GET"
            let (scanData, scanResp) = try await session.data(for: scanReq)
            let scanHTTP = scanResp as? HTTPURLResponse
            let scanCode = scanHTTP?.statusCode ?? 200
            if scanCode == 404 || scanCode == 410 {
                return .expired("二维码已失效，请在电脑端刷新二维码后重扫。")
            }
            let scanBody = String(data: scanData, encoding: .utf8) ?? ""
            if Self.isLoginRedirectOrForm(response: scanHTTP, body: scanBody) {
                return .loginRequired
            }
            guard (200..<300).contains(scanCode) else {
                return .failed("通知电脑端失败（HTTP \(scanCode)）")
            }

            var authzReq = makeBaseRequest(url: authorizeURL, idToken: idToken)
            authzReq.httpMethod = "GET"
            let (authzData, authzResp) = try await session.data(for: authzReq)
            let authzHTTP = authzResp as? HTTPURLResponse
            let authzCode = authzHTTP?.statusCode ?? 200
            if authzCode == 404 || authzCode == 410 {
                return .expired("二维码已失效，请在电脑端刷新二维码后重扫。")
            }
            let authzBody = String(data: authzData, encoding: .utf8) ?? ""
            if Self.isLoginRedirectOrForm(response: authzHTTP, body: authzBody) {
                return .loginRequired
            }
            guard (200..<300).contains(authzCode) else {
                return .failed("通知电脑端失败（HTTP \(authzCode)）")
            }

            return .scanned(ticket: ticket)
        } catch where CampusAPI.isCancellationError(error) {
            return .failed("操作已取消")
        } catch {
            return .failed("通知电脑端失败：\(error.localizedDescription)")
        }
    }

    func confirmAuth(
        ticket: String,
        fetchIdToken: () async throws -> String
    ) async -> CasQrLoginResult {
        let idToken: String
        do {
            idToken = try await fetchIdToken()
        } catch CampusAPIError.loginRequired, CampusAPIError.authenticationFailure {
            return .loginRequired
        } catch where CampusAPI.isCancellationError(error) {
            return .failed("操作已取消")
        } catch {
            return .failed("获取登录状态失败：\(error.localizedDescription)")
        }

        await syncCookiesFromSystem()

        guard let authURL = URL(string: "https://\(Self.host)/cas/qr/auth/\(ticket)") else {
            return .invalid("授权地址无效")
        }

        var req = makeBaseRequest(url: authURL, idToken: idToken)
        req.httpMethod = "POST"
        req.httpBody = Data()
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "x-requested-with")
        req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        req.setValue("https://\(Self.host)", forHTTPHeaderField: "Origin")
        req.setValue("https://\(Self.host)/cas/qr/authorize/\(ticket)?locale=zh_CN", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 404 || status == 410 {
                return .expired("二维码已过期，请在电脑端重新生成后再扫。")
            }
            if status != 200 {
                return .failed("授权失败（HTTP \(status)）")
            }

            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let text = String(data: data, encoding: .utf8) ?? ""
                if Self.isLoginRedirectOrForm(response: http, body: text) {
                    return .loginRequired
                }
                return .failed("授权响应解析失败")
            }

            let code = Self.intValue(obj["code"])
            if code == 0 {
                return .success
            }
            let message = (obj["message"] as? String)?.nilIfBlank ?? "确认未成功"
            return .failed(message)
        } catch where CampusAPI.isCancellationError(error) {
            return .failed("操作已取消")
        } catch {
            return .failed("授权请求失败：\(error.localizedDescription)")
        }
    }

    private func makeBaseRequest(url: URL, idToken: String) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue(Self.superAppUA, forHTTPHeaderField: "User-Agent")
        req.setValue("com.supwisdom.xjtu", forHTTPHeaderField: "x-requested-with")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if !idToken.isEmpty {
            req.setValue(idToken, forHTTPHeaderField: "x-id-token")
        }
        if let header = cookieJar.cookieHeaderValue(for: url) {
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        return req
    }

    private static func isLoginRedirectOrForm(response: HTTPURLResponse?, body: String) -> Bool {
        if let url = response?.url, url.path.lowercased().contains("/cas/login") {
            return true
        }
        return CasLoginPages.isAuthFailureResponse(body)
            || body.contains("id=\"fm1\"")
            || body.contains("id=\"loginForm\"")
            || body.contains("name=\"execution\"")
            || body.contains("name=\"secState\"")
    }

    private static func intValue(_ any: Any?) -> Int {
        guard let any, !(any is NSNull) else { return -1 }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1 }
        return -1
    }

    private func syncCookiesFromSystem() async {
        cookieJar.setCookies(SessionCookieVault.load())
        let wkCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        cookieJar.setCookies(SessionCookieVault.promoteSessionCookies(wkCookies))
    }
}

// MARK: - Camera QR Scanner

private struct CasQrCameraScannerView: UIViewControllerRepresentable {
    let shouldAccept: (String) -> Bool

    func makeUIViewController(context: Context) -> ScannerController {
        let vc = ScannerController()
        vc.shouldAccept = shouldAccept
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerController, context: Context) {
        uiViewController.shouldAccept = shouldAccept
    }

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var shouldAccept: ((String) -> Bool)?
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "cn.xjtu.toolbox.casqr.session")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var didEmit = false
        private var isSessionConfigured = false
        private var lastInvalidRejectAt: Date = .distantPast
        private let messageLabel = UILabel()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = UIColor(red: 0.08, green: 0.11, blue: 0.18, alpha: 1)
            messageLabel.textColor = UIColor.white.withAlphaComponent(0.85)
            messageLabel.font = .preferredFont(forTextStyle: .footnote)
            messageLabel.numberOfLines = 0
            messageLabel.textAlignment = .center
            messageLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(messageLabel)
            NSLayoutConstraint.activate([
                messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
                messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            configureCamera()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if isSessionConfigured && !didEmit {
                sessionQueue.async { [session] in
                    if !session.isRunning {
                        session.startRunning()
                    }
                }
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            sessionQueue.async { [session] in
                if session.isRunning {
                    session.stopRunning()
                }
            }
        }

        private func configureCamera() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                setupSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted {
                            self?.setupSession()
                        } else {
                            self?.messageLabel.text = "未授予相机权限，请在系统设置中开启相机访问，或使用下方链接粘贴。"
                        }
                    }
                }
            default:
                messageLabel.text = "相机不可用或未授权，请在系统设置中允许相机权限，或使用下方链接粘贴。"
            }
        }

        private func setupSession() {
            guard !isSessionConfigured else { return }
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                messageLabel.text = "当前设备无法启用摄像头扫码，请使用下方链接粘贴。"
                return
            }
            let output = AVCaptureMetadataOutput()
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                messageLabel.text = "当前设备无法启用摄像头扫码，请使用下方链接粘贴。"
                return
            }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
            session.commitConfiguration()
            isSessionConfigured = true

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.insertSublayer(preview, at: 0)
            previewLayer = preview
            messageLabel.isHidden = true

            sessionQueue.async { [session] in
                if !session.isRunning {
                    session.startRunning()
                }
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didEmit,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  obj.type == .qr,
                  let value = obj.stringValue else {
                return
            }

            if shouldAccept?(value) == true {
                didEmit = true
                sessionQueue.async { [session] in
                    if session.isRunning {
                        session.stopRunning()
                    }
                }
            } else {
                let now = Date()
                if now.timeIntervalSince(lastInvalidRejectAt) > 1.5 {
                    lastInvalidRejectAt = now
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
            }
        }
    }
}

// MARK: - Main View

struct CampusQrLoginView: View {
    @EnvironmentObject private var store: CampusStore
    @StateObject private var service = CampusQrLoginService()
    @State private var phase: Phase = .scanning
    @State private var scanSessionID = UUID()
    @State private var manualLink = ""
    @State private var scannerHint: String?

    private enum Phase: Equatable {
        case scanning
        case marking(ticket: String)
        case awaitingConfirm(ticket: String)
        case confirming(ticket: String)
        case authorized
        case error(title: String, detail: String, needsLogin: Bool)
    }

    private var accountDisplayName: String {
        if let name = store.profile.profile?.name.nilIfBlank {
            if let acct = store.savedAccountName?.nilIfBlank {
                return "\(name)（\(acct)）"
            }
            return name
        }
        return store.savedAccountName?.nilIfBlank ?? "当前已登录校园账号"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                if !store.isAuthenticated {
                    LoginPrompt(
                        title: "请先登录统一身份认证",
                        detail: "本机保持登录态后，即可扫码授权电脑端一键登录。",
                        target: .jwxt
                    )
                } else {
                    phaseContent
                }
            }
            .padding(20)
        }
        .background(Color.campusCanvas.ignoresSafeArea())
        .navigationTitle("电脑扫码登录")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch phase {
        case .scanning:
            scannerCard

        case .marking:
            statusCard(
                icon: "qrcode",
                color: Color.campusBlue,
                title: "正在通知电脑端",
                detail: "已识别登录二维码，请稍候…",
                showsSpinner: true
            )

        case .awaitingConfirm(let ticket):
            confirmCard(ticket: ticket)

        case .confirming:
            statusCard(
                icon: "checkmark.shield",
                color: Color.campusBlue,
                title: "正在授权登录",
                detail: "正在完成电脑端身份认证授权…",
                showsSpinner: true
            )

        case .authorized:
            authorizedCard

        case .error(let title, let detail, let needsLogin):
            errorCard(title: title, detail: detail, needsLogin: needsLogin)
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("电脑扫码登录")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("扫描西安交大统一身份认证网页登录二维码，一键确认登录")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color.campusBlue, Color.campusTeal],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private var scannerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            CasQrCameraScannerView { raw in
                if let ticket = CasQrTicketParser.parseTicket(from: raw) {
                    scannerHint = nil
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    Task { await beginMarkScanned(rawCode: raw, ticket: ticket) }
                    return true
                } else {
                    scannerHint = "识别到的不是西安交大登录二维码，请对准网页端统一认证二维码。"
                    return false
                }
            }
            .id(scanSessionID)
            .frame(maxWidth: .infinity)
            .frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.campusBlue.opacity(0.35), lineWidth: 1.5)
            )

            Text("对准电脑端统一身份认证登录二维码，识别后将在手机端二次确认")
                .font(.caption)
                .foregroundStyle(Color.campusMuted)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)

            if let scannerHint {
                InlineMessage(text: scannerHint, icon: "exclamationmark.triangle.fill")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("或粘贴登录二维码链接")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.campusInk)
                HStack(spacing: 8) {
                    TextField("https://login.xjtu.edu.cn/cas/qr/scan/...", text: $manualLink)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Color.campusSurface, in: RoundedRectangle(cornerRadius: 10))
                    Button("识别") {
                        let raw = manualLink.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let ticket = CasQrTicketParser.parseTicket(from: raw) {
                            scannerHint = nil
                            Task { await beginMarkScanned(rawCode: raw, ticket: ticket) }
                        } else {
                            scannerHint = "链接格式不正确，请输入 login.xjtu.edu.cn 的扫码登录地址。"
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(14)
            .campusCard()
        }
    }

    private func confirmCard(ticket: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(Color.campusBlue)
                .frame(width: 86, height: 86)
                .background(Color.campusBlue.opacity(0.10), in: Circle())

            Text("确认登录电脑端")
                .font(.title3.bold())
                .foregroundStyle(Color.campusInk)

            Text("电脑端已收到扫码请求，是否授权以下账号登录？")
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
                .multilineTextAlignment(.center)

            Text(accountDisplayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.campusInk)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.campusSurface, in: Capsule())

            VStack(spacing: 10) {
                Button {
                    Task { await beginConfirmAuth(ticket: ticket) }
                } label: {
                    Text("确认授权登录")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.campusBlue, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)

                Button {
                    resetToScanner()
                } label: {
                    Text("取消并返回扫码")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.campusMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .campusCard()
    }

    private var authorizedCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 58))
                .foregroundStyle(Color.campusGreen)
            Text("电脑端已授权登录")
                .font(.title3.bold())
                .foregroundStyle(Color.campusInk)
            Text("请在电脑浏览器查看登录状态。")
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
            Button {
                resetToScanner()
            } label: {
                Text("继续扫码")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.campusBlue)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 11)
                    .background(Color.campusBlue.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .campusCard()
    }

    private func errorCard(title: String, detail: String, needsLogin: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 50))
                .foregroundStyle(Color.campusOrange)
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(Color.campusInk)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button {
                    resetToScanner()
                } label: {
                    Text("重新扫描")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Color.campusBlue, in: Capsule())
                }
                .buttonStyle(.plain)

                if needsLogin {
                    Button {
                        store.loginRequest = .jwxt
                    } label: {
                        Text("去登录")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.campusOrange)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(Color.campusOrange.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
        .padding(26)
        .frame(maxWidth: .infinity)
        .campusCard()
    }

    private func statusCard(
        icon: String,
        color: Color,
        title: String,
        detail: String,
        showsSpinner: Bool
    ) -> some View {
        VStack(spacing: 14) {
            if showsSpinner {
                ProgressView()
                    .controlSize(.large)
                    .tint(color)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 42))
                    .foregroundStyle(color)
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.campusInk)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Color.campusMuted)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .campusCard()
    }

    private func beginMarkScanned(rawCode: String, ticket: String) async {
        phase = .marking(ticket: ticket)
        let result = await service.markScanned(rawCode: rawCode) {
            try await store.inbox.api.ensureIdToken()
        }
        guard !Task.isCancelled else { return }
        switch result {
        case .scanned(let resolvedTicket):
            phase = .awaitingConfirm(ticket: resolvedTicket)
        case .invalid(let msg):
            phase = .error(title: "无法识别二维码", detail: msg, needsLogin: false)
        case .expired(let msg):
            phase = .error(title: "二维码已失效", detail: msg, needsLogin: false)
        case .loginRequired:
            phase = .error(title: "需要重新登录", detail: "统一身份认证会话已过期，请重新登录后再扫码。", needsLogin: true)
        case .failed(let msg):
            phase = .error(title: "扫码失败", detail: msg, needsLogin: false)
        case .success:
            phase = .authorized
        }
    }

    private func beginConfirmAuth(ticket: String) async {
        phase = .confirming(ticket: ticket)
        let result = await service.confirmAuth(ticket: ticket) {
            try await store.inbox.api.ensureIdToken()
        }
        guard !Task.isCancelled else { return }
        switch result {
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            phase = .authorized
        case .expired(let msg):
            phase = .error(title: "二维码已过期", detail: msg, needsLogin: false)
        case .loginRequired:
            phase = .error(title: "需要重新登录", detail: "统一身份认证会话已过期，请重新登录后再扫码。", needsLogin: true)
        case .invalid(let msg):
            phase = .error(title: "无效二维码", detail: msg, needsLogin: false)
        case .failed(let msg):
            phase = .error(title: "授权失败", detail: msg, needsLogin: false)
        case .scanned(let t):
            phase = .awaitingConfirm(ticket: t)
        }
    }

    private func resetToScanner() {
        manualLink = ""
        scannerHint = nil
        scanSessionID = UUID()
        phase = .scanning
    }
}
