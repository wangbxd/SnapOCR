import AuthenticationServices
import Combine
import Foundation
import UIKit

enum AuthError: LocalizedError {
    case invalidPhone
    case invalidEmail
    case invalidCode
    case weakPassword
    case passwordMismatch
    case codeExpiredOrMismatch
    case missingSupabaseConfig
    case oauthCancelled
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidPhone:
            return "请输入正确的 11 位中国大陆手机号（或带国际区号如 +8613800138000）。"
        case .invalidEmail:
            return "请输入有效的邮箱地址。"
        case .invalidCode:
            return "请输入 6 位数字验证码。"
        case .weakPassword:
            return "登录密码至少需要 6 位字符。"
        case .passwordMismatch:
            return "两次输入的密码不一致，请检查后重试。"
        case .codeExpiredOrMismatch:
            return "验证码错误或已过期，请重新获取。"
        case .missingSupabaseConfig:
            return "认证服务暂未配置，请稍后再试。"
        case .oauthCancelled:
            return "已取消登录。"
        case .serverError(let msg):
            return msg
        }
    }
}

private final class WebAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) {
            return keyWindow
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
    }
}

final class AuthManager: ObservableObject {
    static let shared = AuthManager()

    static let defaultSupabaseURL = "https://jpwkjvbznzcavqttpfot.supabase.co"
    static let defaultSupabasePublishableKey = "sb_publishable_73WV748nYjK3oQ7ty1N6aw_04H-DKPu"

    private let profileKeychainAccount = "snapocr_user_profile_v1"
    private let tokenKeychainAccount = "snapocr_user_access_token_v1"
    private let supabaseKeychainAccount = "snapocr_supabase_anon_key_v1"
    private let backendModeDefaultsKey = "snapocr.auth.backendMode"
    private let supabaseURLDefaultsKey = "snapocr.auth.supabaseURL"

    @Published var currentUser: UserProfile?
    @Published var backendMode: AuthBackendMode {
        didSet {
            UserDefaults.standard.set(backendMode.rawValue, forKey: backendModeDefaultsKey)
        }
    }
    @Published var supabaseURL: String {
        didSet {
            UserDefaults.standard.set(supabaseURL, forKey: supabaseURLDefaultsKey)
        }
    }
    @Published var lastDemoCodeHint: String?

    private init() {
        let savedMode = UserDefaults.standard.string(forKey: backendModeDefaultsKey)
        self.backendMode = savedMode.flatMap(AuthBackendMode.init(rawValue:)) ?? .supabaseCloud
        let savedURL = UserDefaults.standard.string(forKey: supabaseURLDefaultsKey) ?? ""
        self.supabaseURL = savedURL.isEmpty ? Self.defaultSupabaseURL : savedURL

        if let json = KeychainStore.read(account: profileKeychainAccount),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(UserProfile.self, from: data) {
            self.currentUser = decoded
        }
    }

    var isLoggedIn: Bool {
        currentUser != nil
    }

    var supabaseAnonKey: String {
        get {
            let stored = KeychainStore.read(account: supabaseKeychainAccount) ?? ""
            return stored.isEmpty ? Self.defaultSupabasePublishableKey : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainStore.delete(account: supabaseKeychainAccount)
            } else {
                KeychainStore.save(trimmed, account: supabaseKeychainAccount)
            }
            objectWillChange.send()
        }
    }

    // MARK: - Validation

    func normalizedIdentifier(method: AuthLoginMethod, raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch method {
        case .phone:
            let digits = trimmed.replacingOccurrences(of: " ", with: "")
            let cnRegex = "^1[3-9][0-9]{9}$"
            let intlRegex = "^\\+[0-9]{8,15}$"
            if digits.range(of: cnRegex, options: .regularExpression) != nil {
                return "+86\(digits)"
            }
            if digits.range(of: intlRegex, options: .regularExpression) != nil {
                return digits
            }
            throw AuthError.invalidPhone
        case .email:
            let emailRegex = "^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$"
            guard trimmed.range(of: emailRegex, options: .regularExpression) != nil else {
                throw AuthError.invalidEmail
            }
            return trimmed.lowercased()
        }
    }

    // MARK: - 1. Password Login (Account + Password)

    func signInWithPassword(
        method: AuthLoginMethod,
        rawIdentifier: String,
        password: String
    ) async throws {
        let identifier = try normalizedIdentifier(method: method, raw: rawIdentifier)
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPassword.count >= 6 else {
            throw AuthError.weakPassword
        }

        let base = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let anonKey = supabaseAnonKey
        guard !base.isEmpty, !anonKey.isEmpty,
              let url = URL(string: "\(base)/auth/v1/token?grant_type=password") else {
            throw AuthError.missingSupabaseConfig
        }

        let payload: [String: Any] = (method == .phone)
            ? ["phone": identifier, "password": trimmedPassword]
            : ["email": identifier, "password": trimmedPassword]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        if !anonKey.hasPrefix("sb_publishable_") {
            request.setValue("Bearer \(anonKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let rawMsg = String(data: data, encoding: .utf8) ?? ""
            throw AuthError.serverError(friendlyAuthErrorMessage(raw: rawMsg, method: method))
        }

        let decoded = try JSONDecoder().decode(SupabaseAuthResponse.self, from: data)
        let uid = decoded.user?.id ?? UUID().uuidString
        let savedNick = decoded.user?.user_metadata?["nickname"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackNick = (method == .phone)
            ? "手机用户 \(identifier.suffix(4))"
            : String(identifier.split(separator: "@").first ?? "用户")

        let profile = UserProfile(
            id: uid,
            nickname: (savedNick?.isEmpty == false) ? savedNick! : fallbackNick,
            phone: decoded.user?.phone ?? (method == .phone ? identifier : nil),
            email: decoded.user?.email ?? (method == .email ? identifier : nil),
            tier: .free,
            createdAt: Date(),
            isCloudVerified: true
        )
        saveProfile(profile, token: decoded.access_token ?? "")
        await MainActor.run {
            lastDemoCodeHint = nil
        }
    }

    // MARK: - 2. Send 6-Digit OTP (For Registration / Password Reset)

    func sendVerificationCode(method: AuthLoginMethod, rawIdentifier: String) async throws {
        let identifier = try normalizedIdentifier(method: method, raw: rawIdentifier)
        let base = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let anonKey = supabaseAnonKey
        guard !base.isEmpty, !anonKey.isEmpty, let url = URL(string: "\(base)/auth/v1/otp") else {
            throw AuthError.missingSupabaseConfig
        }

        let payload: [String: Any] = (method == .phone)
            ? ["phone": identifier, "create_user": true]
            : ["email": identifier, "create_user": true]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        if !anonKey.hasPrefix("sb_publishable_") {
            request.setValue("Bearer \(anonKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let rawMsg = String(data: data, encoding: .utf8) ?? ""
            throw AuthError.serverError(friendlyAuthErrorMessage(raw: rawMsg, method: method))
        }

        await MainActor.run {
            lastDemoCodeHint = "6 位验证码已发送至 \(identifier)，请查收\(method == .phone ? "短信" : "邮件")。"
        }
    }

    // MARK: - 3. Verify 6-Digit OTP + Set Password (Register or Reset Password)

    func verifyOTPAndSetPassword(
        method: AuthLoginMethod,
        rawIdentifier: String,
        code: String,
        password: String,
        confirmPassword: String,
        nickname: String? = nil
    ) async throws {
        let identifier = try normalizedIdentifier(method: method, raw: rawIdentifier)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCode.count == 6, trimmedCode.allSatisfy(\.isNumber) else {
            throw AuthError.invalidCode
        }
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPassword.count >= 6 else {
            throw AuthError.weakPassword
        }
        guard trimmedPassword == confirmPassword.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw AuthError.passwordMismatch
        }

        let base = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let anonKey = supabaseAnonKey
        guard !base.isEmpty, !anonKey.isEmpty,
              let verifyURL = URL(string: "\(base)/auth/v1/verify"),
              let updateUserURL = URL(string: "\(base)/auth/v1/user") else {
            throw AuthError.missingSupabaseConfig
        }

        // Step A: Verify 6-digit OTP to get authenticated user access_token
        let verifyPayload: [String: Any] = (method == .phone)
            ? ["phone": identifier, "token": trimmedCode, "type": "sms"]
            : ["email": identifier, "token": trimmedCode, "type": "email"]

        var verifyReq = URLRequest(url: verifyURL)
        verifyReq.httpMethod = "POST"
        verifyReq.timeoutInterval = 25
        verifyReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        verifyReq.setValue(anonKey, forHTTPHeaderField: "apikey")
        if !anonKey.hasPrefix("sb_publishable_") {
            verifyReq.setValue("Bearer \(anonKey)", forHTTPHeaderField: "Authorization")
        }
        verifyReq.httpBody = try JSONSerialization.data(withJSONObject: verifyPayload)

        let (verifyData, verifyResp) = try await URLSession.shared.data(for: verifyReq)
        guard let http = verifyResp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let rawMsg = String(data: verifyData, encoding: .utf8) ?? ""
            throw AuthError.serverError(friendlyAuthErrorMessage(raw: rawMsg, method: method))
        }

        let decoded = try JSONDecoder().decode(SupabaseAuthResponse.self, from: verifyData)
        guard let accessToken = decoded.access_token, !accessToken.isEmpty else {
            throw AuthError.serverError("验证成功但未获取到登录凭证，请重试。")
        }

        let finalNick = (nickname?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? decoded.user?.user_metadata?["nickname"]
            ?? (method == .phone ? "手机用户 \(identifier.suffix(4))" : String(identifier.split(separator: "@").first ?? "用户"))

        // Step B: Bind password & nickname to the verified Supabase user account
        let updatePayload: [String: Any] = [
            "password": trimmedPassword,
            "data": ["nickname": finalNick]
        ]

        var updateReq = URLRequest(url: updateUserURL)
        updateReq.httpMethod = "PUT"
        updateReq.timeoutInterval = 25
        updateReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        updateReq.setValue(anonKey, forHTTPHeaderField: "apikey")
        updateReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        updateReq.httpBody = try JSONSerialization.data(withJSONObject: updatePayload)

        let (updateData, updateResp) = try await URLSession.shared.data(for: updateReq)
        guard let updateHttp = updateResp as? HTTPURLResponse, (200..<300).contains(updateHttp.statusCode) else {
            let rawMsg = String(data: updateData, encoding: .utf8) ?? ""
            throw AuthError.serverError(friendlyAuthErrorMessage(raw: rawMsg, method: method))
        }

        let uid = decoded.user?.id ?? UUID().uuidString
        let profile = UserProfile(
            id: uid,
            nickname: finalNick,
            phone: decoded.user?.phone ?? (method == .phone ? identifier : nil),
            email: decoded.user?.email ?? (method == .email ? identifier : nil),
            tier: .free,
            createdAt: Date(),
            isCloudVerified: true
        )
        saveProfile(profile, token: accessToken)
        await MainActor.run {
            lastDemoCodeHint = nil
        }
    }

    private var activeWebAuthSession: ASWebAuthenticationSession?
    private let webAuthContextProvider = WebAuthPresentationContext()

    // MARK: - 4. Google OAuth One-Tap Sign In (Supabase + ASWebAuthenticationSession)

    func signInWithGoogle() async throws {
        let base = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let anonKey = supabaseAnonKey
        guard !base.isEmpty, !anonKey.isEmpty else {
            throw AuthError.missingSupabaseConfig
        }

        let callbackScheme = "snapocr"
        let redirectEncoded = "snapocr%3A%2F%2Fauth%2Fcallback"
        guard let authorizeURL = URL(string: "\(base)/auth/v1/authorize?provider=google&redirect_to=\(redirectEncoded)") else {
            throw AuthError.missingSupabaseConfig
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                let session = ASWebAuthenticationSession(
                    url: authorizeURL,
                    callbackURLScheme: callbackScheme
                ) { [weak self] url, error in
                    self?.activeWebAuthSession = nil
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        continuation.resume(throwing: AuthError.oauthCancelled)
                        return
                    }
                    if let error = error {
                        continuation.resume(throwing: AuthError.serverError("Google 登录未完成：\(error.localizedDescription)"))
                        return
                    }
                    guard let callback = url else {
                        continuation.resume(throwing: AuthError.serverError("未收到登录回调，请重试。"))
                        return
                    }
                    continuation.resume(returning: callback)
                }
                session.presentationContextProvider = self.webAuthContextProvider
                session.prefersEphemeralWebBrowserSession = false
                self.activeWebAuthSession = session
                if !session.start() {
                    self.activeWebAuthSession = nil
                    continuation.resume(throwing: AuthError.serverError("无法拉起系统安全登录窗口，请稍后重试。"))
                }
            }
        }

        try await completeOAuthCallback(url: callbackURL)
    }

    func completeOAuthCallback(url: URL) async throws {
        let params = extractOAuthParams(from: url)
        if let errDesc = params["error_description"] ?? params["error"], !errDesc.isEmpty {
            let decoded = errDesc.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? errDesc
            throw AuthError.serverError("Google 登录失败：\(decoded)")
        }

        guard let accessToken = params["access_token"], !accessToken.isEmpty else {
            throw AuthError.serverError("未从回调中获取到登录凭证，请确认 Supabase 已开启 Google 登录并配置了回调地址 snapocr://auth/callback。")
        }

        let base = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let anonKey = supabaseAnonKey
        guard let userURL = URL(string: "\(base)/auth/v1/user") else {
            throw AuthError.missingSupabaseConfig
        }

        var req = URLRequest(url: userURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 25
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let rawMsg = String(data: data, encoding: .utf8) ?? ""
            throw AuthError.serverError("拉取 Google 用户信息失败：\(rawMsg.isEmpty ? "请稍后重试" : rawMsg)")
        }

        let userObj = try JSONDecoder().decode(SupabaseOAuthUser.self, from: data)
        let emailStr = userObj.email
        let fallbackNick = emailStr.flatMap { String($0.split(separator: "@").first ?? "Google 用户") } ?? "Google 用户"
        let displayNick = [
            userObj.user_metadata?.full_name,
            userObj.user_metadata?.name,
            userObj.user_metadata?.nickname
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first(where: { !$0.isEmpty }) ?? fallbackNick

        let profile = UserProfile(
            id: userObj.id,
            nickname: displayNick,
            phone: userObj.phone,
            email: emailStr,
            tier: .free,
            createdAt: Date(),
            isCloudVerified: true
        )
        saveProfile(profile, token: accessToken)
        await MainActor.run {
            lastDemoCodeHint = nil
        }
    }

    private func extractOAuthParams(from url: URL) -> [String: String] {
        var result: [String: String] = [:]
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let queryItems = components.queryItems {
            for item in queryItems {
                if let value = item.value {
                    result[item.name] = value
                }
            }
        }
        if let fragment = url.fragment, !fragment.isEmpty {
            var fragComponents = URLComponents()
            fragComponents.query = fragment
            for item in fragComponents.queryItems ?? [] {
                if let value = item.value {
                    result[item.name] = value
                }
            }
        }
        return result
    }

    private struct SupabaseOAuthUser: Decodable {
        struct Meta: Decodable {
            let full_name: String?
            let name: String?
            let nickname: String?
        }
        let id: String
        let email: String?
        let phone: String?
        let user_metadata: Meta?
    }

    // MARK: - Profile Update, Sign Out & Delete Account

    func updateNickname(_ newNickname: String) {
        guard var user = currentUser else { return }
        let trimmed = newNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        user.nickname = trimmed
        saveProfile(user, token: nil)
    }

    func signOut() {
        KeychainStore.delete(account: profileKeychainAccount)
        KeychainStore.delete(account: tokenKeychainAccount)
        DispatchQueue.main.async {
            self.currentUser = nil
            self.lastDemoCodeHint = nil
        }
    }

    func deleteAccount() {
        KeychainStore.delete(account: profileKeychainAccount)
        KeychainStore.delete(account: tokenKeychainAccount)
        DispatchQueue.main.async {
            self.currentUser = nil
            self.lastDemoCodeHint = nil
        }
    }

    private struct SupabaseAuthResponse: Decodable {
        struct UserObj: Decodable {
            let id: String
            let email: String?
            let phone: String?
            let user_metadata: [String: String]?
        }
        let access_token: String?
        let user: UserObj?
    }

    private func friendlyAuthErrorMessage(raw: String, method: AuthLoginMethod) -> String {
        let lower = raw.lowercased()
        if lower.contains("invalid_credentials") || lower.contains("invalid login credentials") {
            return "账号或密码错误，请检查后重试（首次使用请切换到「注册」验证邮箱并设置密码）。"
        }
        if method == .phone && (lower.contains("hook") || lower.contains("unexpected_failure") || lower.contains("sms")) {
            return "短信通道正在运营商企业资质审核中，请先切换上方「邮箱」使用 6 位邮箱验证码。"
        }
        if lower.contains("rate_limit") || lower.contains("over_email_send_rate_limit") || lower.contains("429") {
            return "发送过于频繁，请 60 秒后再试。"
        }
        if lower.contains("same_password") {
            return "新密码不能与旧密码相同。"
        }
        if lower.contains("expired") || lower.contains("invalid") || lower.contains("token") {
            return "验证码错误或已过期，请重新获取。"
        }
        return "服务暂时不可用，请检查网络或稍后重试。"
    }

    private func saveProfile(_ profile: UserProfile, token: String?) {
        if let data = try? JSONEncoder().encode(profile),
           let json = String(data: data, encoding: .utf8) {
            KeychainStore.save(json, account: profileKeychainAccount)
        }
        if let token = token, !token.isEmpty {
            KeychainStore.save(token, account: tokenKeychainAccount)
        }
        DispatchQueue.main.async {
            self.currentUser = profile
        }
    }
}
