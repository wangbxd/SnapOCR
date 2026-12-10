import Foundation

enum AuthLoginMethod: String, CaseIterable, Identifiable, Codable {
    case phone = "手机号"
    case email = "邮箱"

    var id: String { rawValue }

    var placeholder: String {
        switch self {
        case .phone: return "请输入 11 位手机号（或 +86...）"
        case .email: return "请输入邮箱地址（如 name@example.com）"
        }
    }
}

enum AuthBackendMode: String, CaseIterable, Identifiable, Codable {
    case demoLocal = "本地演示模式"
    case supabaseCloud = "Supabase 云端"

    var id: String { rawValue }
}

enum MembershipTier: String, Codable, CaseIterable, Identifiable {
    case free = "免费版"
    case proMonthly = "Pro 月卡"
    case proYearly = "Pro 年卡"

    var id: String { rawValue }

    var badgeText: String {
        switch self {
        case .free: return "免费体验"
        case .proMonthly: return "¥18/月（规划中）"
        case .proYearly: return "¥128/年（规划中）"
        }
    }

    var perkDescription: String {
        switch self {
        case .free:
            return "无限离线拍照识字 + 本地原位改字 + 自带 API Key 接入"
        case .proMonthly:
            return "免配置官方 AI 额度包 + 批量高清无痕修图 + 云端历史同步"
        case .proYearly:
            return "含全部 Pro 权益 + 更高 AI 修图额度 + 专属艺术字体包"
        }
    }
}

struct UserProfile: Codable, Equatable {
    let id: String
    var nickname: String
    var phone: String?
    var email: String?
    var tier: MembershipTier
    var createdAt: Date
    var isCloudVerified: Bool

    var displayAccount: String {
        if let phone = phone, !phone.isEmpty {
            return phone
        }
        if let email = email, !email.isEmpty {
            return email
        }
        return "未绑定账号"
    }
}
