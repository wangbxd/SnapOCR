import Combine
import Foundation

enum AuthError: LocalizedError {
    case invalidPhone
    case invalidEmail
    case invalidCode
    case codeExpiredOrMismatch
    case missingSupabaseConfig
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidPhone:
            return "请输入正确的 11 位中国大陆手机号（或带国际区号如 +8613800138000）。"
        case .invalidEmail:
            return "请输入有效的邮箱地址。"
        case .invalidCode:
            return "请输入 6 位数字验证码。"
        case .codeExpiredOrMismatch:
            return "验证码错误或已过期，请重新获取。"
        case .missingSupabaseConfig:
            return "尚未配置 Supabase Project URL 或 Anon Key，请先填写或切换回「本地演示模式」。"
        case .serverError(let msg):
            return "云端认证失败：\(msg)"
        }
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

    private var pendingDemoCode: String?
    private var pendingIdentifier: String?
    private var pendingCodeExpiry: Date?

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

    // MARK: - Send OTP Verification Code

    func sendVerificationCode(method: AuthLoginMethod, rawIdentifier: String) async throws -> String {
        let identifier = try normalizedIdentifier(method: method, raw: rawIdentifier)

        switch backendMode {
        case .demoLocal:
            let code = String(format: "%06d", Int.random(in: 100000...999999))
            pendingDemoCode = code
            pendingIdentifier = identifier
            pendingCodeExpiry = Date().addingTimeInterval(300)
            await MainActor.run {
                lastDemoCodeHint = "【演示模式】验证码为 \(code)（5 分钟有效；接入 Supabase 后将下发真实短信/邮件）"
            }
            return code

        case .supabaseCloud:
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
                lastDemoCodeHint = "验证码已发送至 \(identifier)，请查收\(method == .phone ? "短信" : "邮件")。"
            }
            return ""
        }
    }

    // MARK: - Verify OTP & Login / Register

    func verifyAndSignIn(
        method: AuthLoginMethod,
        rawIdentifier: String,
        code: String,
        nickname: String? = nil
    ) async throws {
        let identifier = try normalizedIdentifier(method: method, raw: rawIdentifier)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCode.count == 6, trimmedCode.allSatisfy(\.isNumber) else {
            throw AuthError.invalidCode
        }

        switch backendMode {
        case .demoLocal:
            guard let expected = pendingDemoCode,
                  let expiry = pendingCodeExpiry,
                  pendingIdentifier == identifier,
                  Date() <= expiry,
                  trimmedCode == expected else {
                throw AuthError.codeExpiredOrMismatch
            }

            let defaultNick = (nickname?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? (method == .phone ? "手机用户 \(identifier.suffix(4))" : String(identifier.split(separator: "@").first ?? "用户"))

            let profile = UserProfile(
                id: UUID().uuidString,
                nickname: defaultNick,
                phone: method == .phone ? identifier : nil,
                email: method == .email ? identifier : nil,
                tier: .free,
                createdAt: Date(),
                isCloudVerified: false
            )
            saveProfile(profile, token: "demo_local_token")
            pendingDemoCode = nil
            await MainActor.run {
                lastDemoCodeHint = nil
            }

        case .supabaseCloud:
            let base = supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let anonKey = supabaseAnonKey
            guard !base.isEmpty, !anonKey.isEmpty, let url = URL(string: "\(base)/auth/v1/verify") else {
                throw AuthError.missingSupabaseConfig
            }

            let payload: [String: Any] = (method == .phone)
                ? ["phone": identifier, "token": trimmedCode, "type": "sms"]
                : ["email": identifier, "token": trimmedCode, "type": "email"]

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

            struct SupabaseVerifyResponse: Decodable {
                struct UserObj: Decodable {
                    let id: String
                    let email: String?
                    let phone: String?
                }
                let access_token: String?
                let user: UserObj?
            }

            let decoded = try JSONDecoder().decode(SupabaseVerifyResponse.self, from: data)
            let uid = decoded.user?.id ?? UUID().uuidString
            let defaultNick = (nickname?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? (method == .phone ? "手机用户 \(identifier.suffix(4))" : String(identifier.split(separator: "@").first ?? "用户"))

            let profile = UserProfile(
                id: uid,
                nickname: defaultNick,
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
        pendingDemoCode = nil
        pendingIdentifier = nil
        DispatchQueue.main.async {
            self.currentUser = nil
            self.lastDemoCodeHint = nil
        }
    }

    private func friendlyAuthErrorMessage(raw: String, method: AuthLoginMethod) -> String {
        let lower = raw.lowercased()
        if method == .phone && (lower.contains("hook") || lower.contains("unexpected_failure") || lower.contains("sms")) {
            return "短信通道正在运营商企业资质审核中，请先切换上方「邮箱」使用 6 位邮箱验证码登录。"
        }
        if lower.contains("rate_limit") || lower.contains("over_email_send_rate_limit") || lower.contains("429") {
            return "发送过于频繁，请 60 秒后再试。"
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
