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
    private let refreshKeychainAccount = "snapocr_user_refresh_token_v1"
    private let supabaseKeychainAccount = "snapocr_supabase_anon_key_v1"
    private let backendModeDefaultsKey = "snapocr.auth.backendMode"
    private let supabaseURLDefaultsKey = "snapocr.auth.supabaseURL"

    @Published var currentUser: UserProfile?
    @Published var avatarImage: UIImage?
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
    @Published private(set) var preferenceSyncBusy = false

    private init() {
        let savedMode = UserDefaults.standard.string(forKey: backendModeDefaultsKey)
        self.backendMode = savedMode.flatMap(AuthBackendMode.init(rawValue:)) ?? .supabaseCloud
        let savedURL = UserDefaults.standard.string(forKey: supabaseURLDefaultsKey) ?? ""
        self.supabaseURL = savedURL.isEmpty ? Self.defaultSupabaseURL : savedURL

        if let json = KeychainStore.read(account: profileKeychainAccount),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(UserProfile.self, from: data) {
            self.currentUser = decoded
            self.avatarImage = loadCachedAvatar(for: decoded.id)
            Task { @MainActor in
                await self.refreshAvatarFromCloud()
                HistoryStore.shared.handleAccountChange(user: decoded)
                DocumentVaultStore.shared.handleAccountChange(user: decoded)
            }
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
            let intlRegex = "^\\+861[3-9][0-9]{9}$"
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
        let savedNick = decoded.user?.user_metadata?.nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackNick = (method == .phone)
            ? "手机用户 \(identifier.suffix(4))"
            : String(identifier.split(separator: "@").first ?? "用户")

        let profile = UserProfile(
            id: uid,
            nickname: (savedNick?.isEmpty == false) ? savedNick! : fallbackNick,
            phone: decoded.user?.phone ?? (method == .phone ? identifier : nil),
            email: decoded.user?.email ?? (method == .email ? identifier : nil),
            avatarPath: decoded.user?.user_metadata?.avatar_path,
            tier: .free,
            createdAt: Date(),
            isCloudVerified: true
        )
        saveProfile(profile, token: decoded.access_token ?? "", refreshToken: decoded.refresh_token)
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
            ?? decoded.user?.user_metadata?.nickname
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
            avatarPath: decoded.user?.user_metadata?.avatar_path,
            tier: .free,
            createdAt: Date(),
            isCloudVerified: true
        )
        saveProfile(profile, token: accessToken, refreshToken: decoded.refresh_token)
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
            avatarPath: userObj.user_metadata?.avatar_path,
            tier: .free,
            createdAt: Date(),
            isCloudVerified: true
        )
        saveProfile(profile, token: accessToken, refreshToken: params["refresh_token"])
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
            let avatar_path: String?
        }
        let id: String
        let email: String?
        let phone: String?
        let user_metadata: Meta?
    }

    // MARK: - Profile Update, Avatar, Sign Out & Delete Account

    @MainActor
    func updateNickname(_ newNickname: String) async throws {
        guard var user = currentUser else { return }
        let trimmed = newNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AuthError.serverError("昵称不能为空。") }
        if user.isCloudVerified && backendMode == .supabaseCloud {
            let payload = try JSONSerialization.data(withJSONObject: ["data": ["nickname": trimmed]])
            let (_, status) = try await authorizedSupabaseRequest(
                path: "/auth/v1/user",
                method: "PUT",
                body: payload,
                contentType: "application/json"
            )
            guard (200..<300).contains(status) else {
                throw AuthError.serverError("昵称同步云端失败（HTTP \(status)），请稍后重试。")
            }
        }
        user.nickname = trimmed
        saveProfile(user, token: nil, notifyAccountChange: false)
    }

    @MainActor
    func updateAvatar(_ image: UIImage) async throws {
        guard var user = currentUser else { return }
        let resized = Self.cropSquareAvatar(image, size: 320)
        guard let jpegData = resized.jpegData(compressionQuality: 0.82) else {
            throw AuthError.serverError("头像图片压缩失败。")
        }

        let uidLower = user.id.lowercased()
        let storagePath = "avatars/\(uidLower)/avatar.jpg"

        if user.isCloudVerified && backendMode == .supabaseCloud {
            let (_, uploadStatus) = try await authorizedSupabaseRequest(
                path: "/storage/v1/object/user-media/\(storagePath)",
                method: "POST",
                body: jpegData,
                contentType: "image/jpeg",
                extraHeaders: ["x-upsert": "true"],
                timeout: 30
            )
            guard (200..<300).contains(uploadStatus) else {
                throw AuthError.serverError("头像上传云端失败（HTTP \(uploadStatus)），请稍后重试。")
            }

            let metaBody = try JSONSerialization.data(withJSONObject: ["data": ["avatar_path": storagePath]])
            let (_, metaStatus) = try await authorizedSupabaseRequest(
                path: "/auth/v1/user",
                method: "PUT",
                body: metaBody,
                contentType: "application/json"
            )
            guard (200..<300).contains(metaStatus) else {
                throw AuthError.serverError("头像信息保存失败（HTTP \(metaStatus)），请稍后重试。")
            }
            user.avatarPath = storagePath
        }

        saveCachedAvatar(jpegData, for: user.id)
        avatarImage = resized
        saveProfile(user, token: nil, notifyAccountChange: false)
    }

    @MainActor
    func refreshAvatarFromCloud() async {
        guard let user = currentUser, user.isCloudVerified, backendMode == .supabaseCloud else { return }
        let path = user.avatarPath ?? "avatars/\(user.id.lowercased())/avatar.jpg"
        guard let (data, status) = try? await authorizedSupabaseRequest(
            path: "/storage/v1/object/authenticated/user-media/\(path)",
            method: "GET",
            timeout: 20
        ), (200..<300).contains(status), let img = UIImage(data: data) else {
            return
        }
        saveCachedAvatar(data, for: user.id)
        if currentUser?.id == user.id {
            avatarImage = img
        }
    }

    private var avatarCacheDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("SnapOCRAvatar", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func loadCachedAvatar(for userID: String) -> UIImage? {
        let url = avatarCacheDirectory.appendingPathComponent("\(userID.lowercased()).jpg")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private func saveCachedAvatar(_ data: Data, for userID: String) {
        let url = avatarCacheDirectory.appendingPathComponent("\(userID.lowercased()).jpg")
        try? data.write(to: url, options: .atomic)
    }

    private static func cropSquareAvatar(_ image: UIImage, size: CGFloat) -> UIImage {
        let normalized = image.normalizedUpImage()
        let side = min(normalized.size.width, normalized.size.height)
        let originX = (normalized.size.width - side) * 0.5
        let originY = (normalized.size.height - side) * 0.5
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { _ in
            let scale = size / max(side, 1)
            let drawRect = CGRect(
                x: -originX * scale,
                y: -originY * scale,
                width: normalized.size.width * scale,
                height: normalized.size.height * scale
            )
            normalized.draw(in: drawRect)
        }
    }

    func signOut() {
        KeychainStore.delete(account: profileKeychainAccount)
        KeychainStore.delete(account: tokenKeychainAccount)
        KeychainStore.delete(account: refreshKeychainAccount)
        DispatchQueue.main.async {
            self.currentUser = nil
            self.avatarImage = nil
            self.lastDemoCodeHint = nil
            Task { @MainActor in
                HistoryStore.shared.handleAccountChange(user: nil)
                DocumentVaultStore.shared.handleAccountChange(user: nil)
                EvalSampleService.shared.resetState()
                await AgentPolicyStore.shared.refreshIfNeeded(force: true)
            }
        }
    }

    @MainActor
    func deleteAccountAndCloudData() async throws {
        let userSnapshot = currentUser
        if let user = userSnapshot, user.isCloudVerified, backendMode == .supabaseCloud {
            let (_, status) = try await authorizedSupabaseRequest(
                path: "/rest/v1/rpc/snapocr_delete_account_data",
                method: "POST",
                body: Data("{}".utf8),
                contentType: "application/json",
                timeout: 30,
                expectedUserID: user.id.lowercased()
            )
            guard (200..<300).contains(status) else {
                throw AuthError.serverError("云端账号数据清理失败（HTTP \(status)），请稍后重试。")
            }
            let prefKey = preferenceKey(for: user.id)
            UserDefaults.standard.removeObject(forKey: prefKey)
            UserDefaults.standard.removeObject(forKey: prefKey + ".offered")
            let avatarURL = avatarCacheDirectory.appendingPathComponent("\(user.id.lowercased()).jpg")
            try? FileManager.default.removeItem(at: avatarURL)
            DocumentVaultStore.shared.clearCloudReferences(for: user.id)
        }
        deleteAccount()
    }

    func deleteAccount() {
        KeychainStore.delete(account: profileKeychainAccount)
        KeychainStore.delete(account: tokenKeychainAccount)
        KeychainStore.delete(account: refreshKeychainAccount)
        DispatchQueue.main.async {
            self.currentUser = nil
            self.avatarImage = nil
            self.lastDemoCodeHint = nil
            Task { @MainActor in
                HistoryStore.shared.handleAccountChange(user: nil)
                DocumentVaultStore.shared.handleAccountChange(user: nil)
                EvalSampleService.shared.resetState()
            }
        }
    }

    private struct SupabaseAuthResponse: Decodable {
        struct UserObj: Decodable {
            struct Metadata: Decodable {
                let nickname: String?
                let avatar_path: String?
            }
            let id: String
            let email: String?
            let phone: String?
            let user_metadata: Metadata?
        }
        let access_token: String?
        let refresh_token: String?
        let user: UserObj?
    }

    private func friendlyAuthErrorMessage(raw: String, method: AuthLoginMethod) -> String {
        let lower = raw.lowercased()
        if lower.contains("invalid_credentials") || lower.contains("invalid login credentials") {
            return "账号或密码错误，请检查后重试（首次使用请切换到「注册」验证邮箱并设置密码）。"
        }
        if method == .phone && (lower.contains("hook") || lower.contains("unexpected_failure") || lower.contains("sms")) {
            return "短信暂时发送失败，请稍后重试或使用邮箱验证码。"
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

    private func saveProfile(_ profile: UserProfile, token: String?, refreshToken: String? = nil, notifyAccountChange: Bool = true) {
        if let data = try? JSONEncoder().encode(profile),
           let json = String(data: data, encoding: .utf8) {
            KeychainStore.save(json, account: profileKeychainAccount)
        }
        if let token = token, !token.isEmpty {
            KeychainStore.save(token, account: tokenKeychainAccount)
            if let refreshToken, !refreshToken.isEmpty {
                KeychainStore.save(refreshToken, account: refreshKeychainAccount)
            } else {
                KeychainStore.delete(account: refreshKeychainAccount)
            }
        }
        DispatchQueue.main.async {
            self.currentUser = profile
            if notifyAccountChange {
                self.avatarImage = self.loadCachedAvatar(for: profile.id)
                Task { @MainActor in
                    await self.refreshAvatarFromCloud()
                    HistoryStore.shared.handleAccountChange(user: profile)
                    DocumentVaultStore.shared.handleAccountChange(user: profile)
                    await EvalSampleService.shared.refreshInviteStatus()
                    await AgentPolicyStore.shared.refreshIfNeeded(force: true)
                }
            }
        }
    }
}

@MainActor
extension AuthManager {
    private func preferenceKey(for userID: String) -> String {
        "snapocr.accountPreferenceSync.\(supabaseURL).\(userID)"
    }

    var accountEditPreferences: AccountEditPreferences? {
        guard let user = currentUser, user.isCloudVerified, backendMode == .supabaseCloud,
              let data = UserDefaults.standard.data(forKey: preferenceKey(for: user.id)) else { return nil }
        return try? JSONDecoder().decode(AccountEditPreferences.self, from: data)
    }

    var availableEditPreferences: PersonalEditPreferences? {
        guard let account = accountEditPreferences, account.enabled else { return nil }
        return account.snapshot
    }

    func shouldOfferPreferenceSync() -> Bool {
        guard let user = currentUser, accountEditPreferences?.enabled == false else { return false }
        let promptKey = preferenceKey(for: user.id) + ".offered"
        guard !UserDefaults.standard.bool(forKey: promptKey) else { return false }
        UserDefaults.standard.set(true, forKey: promptKey)
        return true
    }

    func syncEditPreferences(
        enabled: Bool? = nil, save: PersonalEditPreferences? = nil, revision: Int? = nil
    ) async throws {
        guard !preferenceSyncBusy else { throw AuthError.serverError("正在同步，请稍后重试。") }
        guard let user = currentUser, user.isCloudVerified, backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录账号。")
        }
        guard let token = KeychainStore.read(account: tokenKeychainAccount), Self.subject(of: token) == user.id else {
            throw AuthError.serverError("请重新登录后同步偏好。")
        }
        guard save?.isValid != false else { throw AuthError.serverError("请填写有效的图像模型 ID。") }
        let root = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard URL(string: root)?.scheme == "https" else { throw AuthError.missingSupabaseConfig }
        let owner = preferenceKey(for: user.id)
        let key = supabaseAnonKey
        preferenceSyncBusy = true
        defer { preferenceSyncBusy = false }

        func request(_ path: String, token: String? = nil, body: [String: Any]? = nil) async throws -> (Data, Int) {
            guard let url = URL(string: root + path) else { throw AuthError.missingSupabaseConfig }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue(key, forHTTPHeaderField: "apikey")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let body {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        var body: [String: Any] = [:]
        if let enabled { body["desired_enabled"] = enabled }
        if let revision { body["expected_revision"] = revision }
        if let save {
            body["new_snapshot"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(save))
        }
        let path = "/rest/v1/rpc/snapocr_sync_edit_preferences"
        var (data, status) = try await request(path, token: token, body: body)
        var sessionToken = token
        if status == 401 || status == 403 {
            guard currentUser?.id == user.id, preferenceKey(for: user.id) == owner,
                  KeychainStore.read(account: tokenKeychainAccount) == token else { return }
            guard let refresh = KeychainStore.read(account: refreshKeychainAccount) else {
                throw AuthError.serverError("登录凭证已过期，请重新登录后同步偏好。")
            }
            let (session, code) = try await request("/auth/v1/token?grant_type=refresh_token", body: ["refresh_token": refresh])
            guard (200..<300).contains(code),
                  let result = try? JSONDecoder().decode(SupabaseAuthResponse.self, from: session),
                  result.user?.id == user.id, let access = result.access_token, let next = result.refresh_token else {
                throw AuthError.serverError("无法续期登录，请重新登录后同步偏好。")
            }
            guard currentUser?.id == user.id, preferenceKey(for: user.id) == owner,
                  KeychainStore.read(account: tokenKeychainAccount) == token else { return }
            KeychainStore.save(access, account: tokenKeychainAccount)
            KeychainStore.save(next, account: refreshKeychainAccount)
            sessionToken = access
            (data, status) = try await request(path, token: access, body: body)
        }
        guard (200..<300).contains(status),
              let account = try? JSONDecoder().decode(AccountEditPreferences.self, from: data),
              account.snapshot.isValid else {
            throw AuthError.serverError("偏好同步失败，请稍后重试。")
        }
        guard currentUser?.id == user.id, preferenceKey(for: user.id) == owner,
              KeychainStore.read(account: tokenKeychainAccount) == sessionToken else {
            throw AuthError.serverError("登录状态已改变。")
        }
        UserDefaults.standard.set(data, forKey: owner)
        if account.conflict { throw PreferenceSyncError.conflict }
    }

    func authorizedSupabaseRequest(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        contentType: String? = nil,
        extraHeaders: [String: String] = [:],
        timeout: TimeInterval = 25,
        expectedUserID: String? = nil
    ) async throws -> (Data, Int) {
        guard let user = currentUser, user.isCloudVerified, backendMode == .supabaseCloud,
              expectedUserID == nil || user.id.lowercased() == expectedUserID else {
            throw AuthError.serverError("请先登录云端账号。")
        }
        guard let token = KeychainStore.read(account: tokenKeychainAccount), Self.subject(of: token) == user.id else {
            throw AuthError.serverError("登录凭证无效，请重新登录。")
        }
        let root = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard URL(string: root)?.scheme == "https" else { throw AuthError.missingSupabaseConfig }
        let key = supabaseAnonKey

        func perform(with accessToken: String) async throws -> (Data, Int) {
            guard let url = URL(string: root + path) else { throw AuthError.missingSupabaseConfig }
            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.httpMethod = method
            req.setValue(key, forHTTPHeaderField: "apikey")
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            for (hKey, hVal) in extraHeaders { req.setValue(hVal, forHTTPHeaderField: hKey) }
            req.httpBody = body
            let (data, response) = try await URLSession.shared.data(for: req)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        var (data, status) = try await perform(with: token)
        if status == 401 || status == 403 {
            guard currentUser?.id == user.id,
                  KeychainStore.read(account: tokenKeychainAccount) == token,
                  let refresh = KeychainStore.read(account: refreshKeychainAccount),
                  let refreshURL = URL(string: root + "/auth/v1/token?grant_type=refresh_token") else {
                return (data, status)
            }
            var refreshReq = URLRequest(url: refreshURL, timeoutInterval: 20)
            refreshReq.httpMethod = "POST"
            refreshReq.setValue(key, forHTTPHeaderField: "apikey")
            refreshReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            refreshReq.httpBody = try JSONSerialization.data(withJSONObject: ["refresh_token": refresh])
            let (sessionData, sessionResp) = try await URLSession.shared.data(for: refreshReq)
            let code = (sessionResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code),
                  let refreshed = try? JSONDecoder().decode(SupabaseAuthResponse.self, from: sessionData),
                  refreshed.user?.id == user.id,
                  let newAccess = refreshed.access_token,
                  let newRefresh = refreshed.refresh_token else {
                return (data, status)
            }
            guard currentUser?.id == user.id,
                  KeychainStore.read(account: tokenKeychainAccount) == token else {
                return (data, status)
            }
            KeychainStore.save(newAccess, account: tokenKeychainAccount)
            KeychainStore.save(newRefresh, account: refreshKeychainAccount)
            (data, status) = try await perform(with: newAccess)
        }
        return (data, status)
    }

    private static func subject(of token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["sub"] as? String
    }
}
