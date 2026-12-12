import Combine
import Foundation
import UIKit

struct EvalInviteStatus: Codable, Equatable {
    let invited: Bool
    let quotaPerMonth: Int
    let usedThisMonth: Int
    let isAdmin: Bool
    let requestStatus: String
    let requestNote: String

    enum CodingKeys: String, CodingKey {
        case invited
        case quotaPerMonth = "quota_per_month"
        case usedThisMonth = "used_this_month"
        case isAdmin = "is_admin"
        case requestStatus = "request_status"
        case requestNote = "request_note"
    }

    init(
        invited: Bool,
        quotaPerMonth: Int,
        usedThisMonth: Int,
        isAdmin: Bool = false,
        requestStatus: String = "none",
        requestNote: String = ""
    ) {
        self.invited = invited
        self.quotaPerMonth = quotaPerMonth
        self.usedThisMonth = usedThisMonth
        self.isAdmin = isAdmin
        self.requestStatus = requestStatus
        self.requestNote = requestNote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invited = (try? c.decode(Bool.self, forKey: .invited)) ?? false
        quotaPerMonth = (try? c.decode(Int.self, forKey: .quotaPerMonth)) ?? 0
        usedThisMonth = (try? c.decode(Int.self, forKey: .usedThisMonth)) ?? 0
        isAdmin = (try? c.decode(Bool.self, forKey: .isAdmin)) ?? false
        requestStatus = (try? c.decode(String.self, forKey: .requestStatus)) ?? "none"
        requestNote = (try? c.decode(String.self, forKey: .requestNote)) ?? ""
    }

    static let notInvited = EvalInviteStatus(invited: false, quotaPerMonth: 0, usedThisMonth: 0)

    var remainingQuota: Int {
        max(0, quotaPerMonth - usedThisMonth)
    }
}

struct AdminInviteRequestItem: Identifiable, Equatable {
    let id: String
    let userID: String
    let applicantDisplay: String
    let accountContact: String
    let reason: String
    let status: String
    let reviewNote: String
    let createdAt: String

    var statusDisplayName: String {
        switch status {
        case "pending": return "待审批"
        case "approved": return "已通过"
        case "rejected": return "已拒绝"
        default: return status
        }
    }
}

struct AdminUpgradeLogItem: Identifiable, Equatable {
    let id: String
    let createdAt: String
    let triggerSource: String
    let baselineVersion: String
    let candidateVersion: String
    let rolloutStage: String
    let tunedScenes: [String]
    let sampleCount: Int
    let summary: String
    let diffPrettyJSON: String
    let status: String

    var triggerDisplayName: String {
        switch triggerSource {
        case "github_actions": return "GitHub Actions 自动巡检"
        case "admin_app": return "管理员手机操作"
        case "system_seed": return "系统基线初始化"
        case "manual_cli": return "后台手动脚本"
        default: return triggerSource
        }
    }
}

struct AdminPolicyRecord: Identifiable, Equatable {
    var id: String { version }
    let version: String
    let minClientVersion: String
    let rolloutStage: String
    let rollbackTo: String
    let publishedAt: String
    let notes: String
    let prettyPolicyJSON: String

    var stageDisplayName: String {
        switch rolloutStage {
        case "production": return "全量正式"
        case "canary_invited": return "受邀灰度"
        case "draft": return "草稿"
        case "rolled_back": return "已回滚"
        default: return rolloutStage
        }
    }
}

struct AdminOverviewData: Equatable {
    let requests: [AdminInviteRequestItem]
    let upgradeLogs: [AdminUpgradeLogItem]
    let policies: [AdminPolicyRecord]
    let pendingSampleCounts: [String: Int]

    static let empty = AdminOverviewData(requests: [], upgradeLogs: [], policies: [], pendingSampleCounts: [:])
}

enum EvalSampleOutcome: String, CaseIterable, Identifiable, Codable {
    case success = "success"
    case styleMismatch = "style_mismatch"
    case wrongText = "wrong_text"
    case failed = "failed"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .success: return "满意"
        case .styleMismatch: return "字体/风格不符"
        case .wrongText: return "写错字/漏字"
        case .failed: return "生成失败"
        }
    }
}

struct EvalSampleRecord: Identifiable, Codable, Equatable {
    let id: String
    let sceneTag: String
    let originalText: String
    let targetText: String
    let engineUsed: String
    let provider: String
    let model: String
    let outcome: String
    let styleNote: String
    let status: String
    let createdAt: String
    let withdrawnAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sceneTag = "scene_tag"
        case originalText = "original_text"
        case targetText = "target_text"
        case engineUsed = "engine_used"
        case provider
        case model
        case outcome
        case styleNote = "style_note"
        case status
        case createdAt = "created_at"
        case withdrawnAt = "withdrawn_at"
    }

    var sceneDisplayName: String {
        EvalSceneTag(rawValue: sceneTag)?.displayName ?? sceneTag
    }

    var outcomeDisplayName: String {
        EvalSampleOutcome(rawValue: outcome)?.displayName ?? outcome
    }

    var statusDisplayName: String {
        switch status {
        case "pending_review": return "待审核"
        case "approved": return "已入评测集"
        case "rejected": return "未采纳"
        case "withdrawn": return "已撤回"
        default: return status
        }
    }

    var isWithdrawn: Bool {
        status == "withdrawn"
    }
}

enum EvalSampleError: LocalizedError {
    case notInvited
    case quotaExceeded
    case imageCompressionFailed
    case uploadFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInvited:
            return "当前账号暂未在受邀测试名单中，无法上传评测样本。"
        case .quotaExceeded:
            return "本月样本贡献配额已用完，感谢支持！"
        case .imageCompressionFailed:
            return "局部样本图压缩失败，请重试。"
        case .uploadFailed(let msg):
            return msg
        }
    }
}

@MainActor
final class EvalSampleService: ObservableObject {
    static let shared = EvalSampleService()

    @Published private(set) var inviteStatus: EvalInviteStatus = .notInvited
    @Published private(set) var mySamples: [EvalSampleRecord] = []
    @Published private(set) var isLoadingSamples = false

    private init() {}

    func resetState() {
        inviteStatus = .notInvited
        mySamples = []
    }

    func refreshInviteStatus() async {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            resetState()
            return
        }
        do {
            let (data, status) = try await auth.authorizedSupabaseRequest(
                path: "/rest/v1/rpc/snapocr_get_eval_invite_status",
                method: "POST",
                body: Data("{}".utf8),
                contentType: "application/json",
                timeout: 15,
                expectedUserID: user.id.lowercased()
            )
            guard (200..<300).contains(status),
                  let decoded = try? JSONDecoder().decode(EvalInviteStatus.self, from: data) else {
                return
            }
            inviteStatus = decoded
        } catch {
            // Keep existing status quietly on transient network error
        }
    }

    func fetchMySamples() async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            mySamples = []
            return
        }
        isLoadingSamples = true
        defer { isLoadingSamples = false }

        let selectCols = "id,scene_tag,original_text,target_text,engine_used,provider,model,outcome,style_note,status,created_at,withdrawn_at"
        let (data, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/snapocr_eval_samples?select=\(selectCols)&order=created_at.desc&limit=50",
            method: "GET",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("拉取贡献记录失败（HTTP \(status)）。")
        }
        mySamples = (try? JSONDecoder().decode([EvalSampleRecord].self, from: data)) ?? []
    }

    func contributeSample(
        sceneTag: EvalSceneTag,
        sourceCrop: UIImage,
        resultCrop: UIImage?,
        originalText: String,
        targetText: String,
        engineUsed: String,
        provider: String,
        model: String,
        outcome: EvalSampleOutcome,
        styleNote: String
    ) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw EvalSampleError.notInvited
        }
        await refreshInviteStatus()
        guard inviteStatus.invited else { throw EvalSampleError.notInvited }
        guard inviteStatus.remainingQuota > 0 else { throw EvalSampleError.quotaExceeded }

        guard let sourceData = Self.compressSampleImage(sourceCrop) else {
            throw EvalSampleError.imageCompressionFailed
        }
        let resultData = resultCrop.flatMap { Self.compressSampleImage($0) }

        let sampleID = UUID().uuidString.lowercased()
        let uidLower = user.id.lowercased()
        let sourcePath = "samples/\(uidLower)/\(sampleID)_source.jpg"
        let resultPath: String? = resultData != nil ? "samples/\(uidLower)/\(sampleID)_result.jpg" : nil

        let (_, srcStatus) = try await auth.authorizedSupabaseRequest(
            path: "/storage/v1/object/eval-samples/\(sourcePath)",
            method: "POST",
            body: sourceData,
            contentType: "image/jpeg",
            extraHeaders: ["x-upsert": "true"],
            timeout: 30,
            expectedUserID: uidLower
        )
        guard (200..<300).contains(srcStatus) else {
            throw EvalSampleError.uploadFailed("上传脱敏原图裁剪失败（HTTP \(srcStatus)）。")
        }

        if let rData = resultData, let rPath = resultPath {
            let (_, resStatus) = try await auth.authorizedSupabaseRequest(
                path: "/storage/v1/object/eval-samples/\(rPath)",
                method: "POST",
                body: rData,
                contentType: "image/jpeg",
                extraHeaders: ["x-upsert": "true"],
                timeout: 30,
                expectedUserID: uidLower
            )
            guard (200..<300).contains(resStatus) else {
                throw EvalSampleError.uploadFailed("上传效果裁剪图失败（HTTP \(resStatus)）。")
            }
        }

        let safeModel = model.lowercased().hasPrefix("sk-") ? "" : String(model.prefix(96))
        var recordBody: [String: Any] = [
            "id": sampleID,
            "user_id": uidLower,
            "scene_tag": sceneTag.rawValue,
            "source_crop_path": sourcePath,
            "original_text": String(originalText.prefix(500)),
            "target_text": String(targetText.prefix(500)),
            "engine_used": engineUsed,
            "provider": String(provider.prefix(64)),
            "model": safeModel,
            "outcome": outcome.rawValue,
            "style_note": String(styleNote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)),
            "consent_version": "v0.6.0",
            "status": "pending_review"
        ]
        if let resultPath {
            recordBody["result_crop_path"] = resultPath
        }

        let jsonData = try JSONSerialization.data(withJSONObject: recordBody)
        let (_, insertStatus) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/snapocr_eval_samples",
            method: "POST",
            body: jsonData,
            contentType: "application/json",
            extraHeaders: ["Prefer": "return=minimal"],
            timeout: 20,
            expectedUserID: uidLower
        )
        guard (200..<300).contains(insertStatus) else {
            throw EvalSampleError.uploadFailed("记录保存失败（HTTP \(insertStatus)），请检查配额或稍后重试。")
        }

        await refreshInviteStatus()
        try? await fetchMySamples()
    }

    func requestContributorInvite(reason: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录云端账号。")
        }
        let payload: [String: Any] = [
            "p_reason": String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)),
            "p_applicant_display": user.nickname
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_request_eval_invite",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("提交申请失败（HTTP \(status)），请稍后重试。")
        }
        await refreshInviteStatus()
    }

    func fetchAdminOverview() async throws -> AdminOverviewData {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let (data, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_overview",
            method: "POST",
            body: Data("{}".utf8),
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("拉取管理员控制台数据失败（HTTP \(status)）。")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .empty
        }

        let rawRequests = root["requests"] as? [[String: Any]] ?? []
        let requests = rawRequests.compactMap { item -> AdminInviteRequestItem? in
            guard let id = item["id"] as? String else { return nil }
            return AdminInviteRequestItem(
                id: id,
                userID: (item["user_id"] as? String) ?? "",
                applicantDisplay: (item["applicant_display"] as? String) ?? "用户",
                accountContact: (item["account_contact"] as? String) ?? "",
                reason: (item["reason"] as? String) ?? "",
                status: (item["status"] as? String) ?? "pending",
                reviewNote: (item["review_note"] as? String) ?? "",
                createdAt: (item["created_at"] as? String) ?? ""
            )
        }

        let rawLogs = root["upgrade_logs"] as? [[String: Any]] ?? []
        let logs = rawLogs.compactMap { item -> AdminUpgradeLogItem? in
            guard let id = item["id"] as? String else { return nil }
            let diffObj = item["diff_json"]
            let prettyDiff = Self.prettyJSONString(diffObj)
            return AdminUpgradeLogItem(
                id: id,
                createdAt: (item["created_at"] as? String) ?? "",
                triggerSource: (item["trigger_source"] as? String) ?? "",
                baselineVersion: (item["baseline_version"] as? String) ?? "",
                candidateVersion: (item["candidate_version"] as? String) ?? "",
                rolloutStage: (item["rollout_stage"] as? String) ?? "",
                tunedScenes: (item["tuned_scenes"] as? [String]) ?? [],
                sampleCount: (item["sample_count"] as? Int) ?? 0,
                summary: (item["summary"] as? String) ?? "",
                diffPrettyJSON: prettyDiff,
                status: (item["status"] as? String) ?? ""
            )
        }

        let rawPolicies = root["policies"] as? [[String: Any]] ?? []
        let policies = rawPolicies.compactMap { item -> AdminPolicyRecord? in
            guard let ver = item["version"] as? String else { return nil }
            return AdminPolicyRecord(
                version: ver,
                minClientVersion: (item["min_client_version"] as? String) ?? "1.5.0",
                rolloutStage: (item["rollout_stage"] as? String) ?? "draft",
                rollbackTo: (item["rollback_to"] as? String) ?? "",
                publishedAt: (item["published_at"] as? String) ?? "",
                notes: (item["notes"] as? String) ?? "",
                prettyPolicyJSON: Self.prettyJSONString(item["policy_json"])
            )
        }

        let pendingCounts = root["pending_sample_counts"] as? [String: Int] ?? [:]
        return AdminOverviewData(
            requests: requests,
            upgradeLogs: logs,
            policies: policies,
            pendingSampleCounts: pendingCounts
        )
    }

    func reviewInviteRequest(requestID: String, approve: Bool, quota: Int = 30, note: String = "") async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let payload: [String: Any] = [
            "p_request_id": requestID,
            "p_approve": approve,
            "p_quota": quota,
            "p_note": note
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_review_invite_request",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("审批操作失败（HTTP \(status)）。")
        }
    }

    func setPolicyStage(version: String, stage: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let payload: [String: Any] = [
            "p_version": version,
            "p_stage": stage
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_set_policy_stage",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("策略状态变更失败（HTTP \(status)）。")
        }
        await AgentPolicyStore.shared.refreshIfNeeded(force: true)
    }

    private static func prettyJSONString(_ obj: Any?) -> String {
        guard let obj, JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    func withdrawSample(id: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录云端账号。")
        }
        let body = try JSONSerialization.data(withJSONObject: ["p_sample_id": id])
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_withdraw_eval_sample",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("撤回失败（HTTP \(status)），请稍后重试。")
        }
        await refreshInviteStatus()
        try? await fetchMySamples()
    }

    func requestContributorInvite(reason: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录云端账号。")
        }
        let payload: [String: Any] = [
            "p_reason": String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)),
            "p_applicant_display": user.nickname
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_request_eval_invite",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("提交申请失败（HTTP \(status)），请稍后重试。")
        }
        await refreshInviteStatus()
    }

    func fetchAdminOverview() async throws -> AdminOverviewData {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let (data, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_overview",
            method: "POST",
            body: Data("{}".utf8),
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("拉取管理员控制台数据失败（HTTP \(status)）。")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .empty
        }

        let rawRequests = root["requests"] as? [[String: Any]] ?? []
        let requests = rawRequests.compactMap { item -> AdminInviteRequestItem? in
            guard let id = item["id"] as? String else { return nil }
            return AdminInviteRequestItem(
                id: id,
                userID: (item["user_id"] as? String) ?? "",
                applicantDisplay: (item["applicant_display"] as? String) ?? "用户",
                accountContact: (item["account_contact"] as? String) ?? "",
                reason: (item["reason"] as? String) ?? "",
                status: (item["status"] as? String) ?? "pending",
                reviewNote: (item["review_note"] as? String) ?? "",
                createdAt: (item["created_at"] as? String) ?? ""
            )
        }

        let rawLogs = root["upgrade_logs"] as? [[String: Any]] ?? []
        let logs = rawLogs.compactMap { item -> AdminUpgradeLogItem? in
            guard let id = item["id"] as? String else { return nil }
            let diffObj = item["diff_json"]
            let prettyDiff = Self.prettyJSONString(diffObj)
            return AdminUpgradeLogItem(
                id: id,
                createdAt: (item["created_at"] as? String) ?? "",
                triggerSource: (item["trigger_source"] as? String) ?? "",
                baselineVersion: (item["baseline_version"] as? String) ?? "",
                candidateVersion: (item["candidate_version"] as? String) ?? "",
                rolloutStage: (item["rollout_stage"] as? String) ?? "",
                tunedScenes: (item["tuned_scenes"] as? [String]) ?? [],
                sampleCount: (item["sample_count"] as? Int) ?? 0,
                summary: (item["summary"] as? String) ?? "",
                diffPrettyJSON: prettyDiff,
                status: (item["status"] as? String) ?? ""
            )
        }

        let rawPolicies = root["policies"] as? [[String: Any]] ?? []
        let policies = rawPolicies.compactMap { item -> AdminPolicyRecord? in
            guard let ver = item["version"] as? String else { return nil }
            return AdminPolicyRecord(
                version: ver,
                minClientVersion: (item["min_client_version"] as? String) ?? "1.5.0",
                rolloutStage: (item["rollout_stage"] as? String) ?? "draft",
                rollbackTo: (item["rollback_to"] as? String) ?? "",
                publishedAt: (item["published_at"] as? String) ?? "",
                notes: (item["notes"] as? String) ?? "",
                prettyPolicyJSON: Self.prettyJSONString(item["policy_json"])
            )
        }

        let pendingCounts = root["pending_sample_counts"] as? [String: Int] ?? [:]
        return AdminOverviewData(
            requests: requests,
            upgradeLogs: logs,
            policies: policies,
            pendingSampleCounts: pendingCounts
        )
    }

    func reviewInviteRequest(requestID: String, approve: Bool, quota: Int = 30, note: String = "") async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let payload: [String: Any] = [
            "p_request_id": requestID,
            "p_approve": approve,
            "p_quota": quota,
            "p_note": note
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_review_invite_request",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("审批操作失败（HTTP \(status)）。")
        }
    }

    func setPolicyStage(version: String, stage: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let payload: [String: Any] = [
            "p_version": version,
            "p_stage": stage
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_set_policy_stage",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("策略状态变更失败（HTTP \(status)）。")
        }
        await AgentPolicyStore.shared.refreshIfNeeded(force: true)
    }

    private static func prettyJSONString(_ obj: Any?) -> String {
        guard let obj, JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func compressSampleImage(_ image: UIImage) -> Data? {
        let normalized = image.normalizedUpImage()
        let maxSide: CGFloat = 1024
        let size = normalized.size
        let scale = min(1.0, maxSide / max(max(size.width, size.height), 1))
        let targetSize = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            normalized.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        for quality in [0.82, 0.68, 0.52] as [CGFloat] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= 1_800_000 {
                return data
            }
        }
        return resized.jpegData(compressionQuality: 0.42)
    }
}
