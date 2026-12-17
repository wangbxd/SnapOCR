import Combine
import Foundation
import UIKit
import SwiftUI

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

struct LearningDay: Decodable, Equatable {
    let day: String
    let total: Int
}

struct LearningHead: Decodable, Identifiable, Equatable {
    let agent, live, revision: String
    let trial, previous, draft: String?
    let positive, negative: Int
    let trend: [LearningDay]
    var id: String { agent }
    var title: String { agent == "photo" ? "图片 Agent" : "文字 Agent" }
}

struct LearningScene: Decodable, Identifiable, Equatable {
    let scene, agent, state, revision: String
    let threshold, pending, processed, images, failures: Int
    let lastLimit: Int?
    let lastPath: String?
    let recent: [Int]?
    var id: String { scene }
    var title: String { EvalSceneTag(rawValue: scene)?.displayName ?? scene }
    var status: String {
        switch state {
        case "queued": return "已排队"
        case "running": return "学习中 · 本批门槛 \(lastLimit ?? threshold)"
        case "review": return "需核查"
        default: return "等待样本"
        }
    }
}

struct AdminOverviewData: Equatable {
    let requests: [AdminInviteRequestItem]
    let upgradeLogs: [AdminUpgradeLogItem]
    let policies: [AdminPolicyRecord]
    let pendingSampleCounts: [String: Int]
    var learning: [LearningScene] = []
    var heads: [LearningHead] = []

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

struct EvalSelectionGrid: Codable, Equatable {
    static let side = 64
    let bits: String

    init?(mask: UIImage, crop: CGRect? = nil) {
        guard var image = mask.cgImage else { return nil }
        if let crop {
            guard let cropped = image.cropping(to: crop) else { return nil }
            image = cropped
        }
        guard let rgba = Self.raster(image) else { return nil }
        self.init(cells: (0..<(Self.side * Self.side)).map { rgba[$0 * 4 + 3] > 0 })
    }

    private init?(cells: [Bool]) {
        guard cells.contains(true) else { return nil }
        var bytes = [UInt8](repeating: 0, count: cells.count / 8)
        for i in cells.indices where cells[i] { bytes[i / 8] |= UInt8(1 << (i % 8)) }
        bits = Data(bytes).base64EncodedString()
    }

    private var cells: [Bool]? {
        guard bits.utf8.count == 684, let bytes = Data(base64Encoded: bits), bytes.count == 512 else { return nil }
        return (0..<(Self.side * Self.side)).map { bytes[$0 / 8] & UInt8(1 << ($0 % 8)) != 0 }
    }

    private static func raster(_ image: CGImage) -> [UInt8]? {
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let success = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return success ? rgba : nil
    }

    func removing(_ redactions: UIImage) -> Self? {
        guard let cells, let image = redactions.cgImage, let rgba = Self.raster(image) else { return nil }
        return Self(cells: cells.indices.map { cells[$0] && rgba[$0 * 4 + 3] == 0 })
    }

    func overlay(in rect: CGRect) -> Path {
        guard let cells else { return Path() }
        let width = rect.width / CGFloat(Self.side), height = rect.height / CGFloat(Self.side)
        var path = Path()
        for i in cells.indices where cells[i] {
            path.addRect(CGRect(x: rect.minX + CGFloat(i % Self.side) * width,
                                y: rect.minY + CGFloat(i / Self.side) * height, width: width, height: height))
        }
        return path
    }

    var isValid: Bool { cells != nil }
}

struct EvalSessionStep: Codable, Equatable, Identifiable {
    var id: Int { step }
    let step: Int
    let operation: String
    let provider: String
    let model: String
    let instruction: String
    let notice: String
    var editSelection: EvalSelectionGrid? = nil
    var brushSelection: EvalSelectionGrid? = nil

    func sanitizedDictionary() -> [String: Any] {
        func scrub(_ raw: String, limit: Int) -> String {
            let trimmed = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            let noURL = trimmed.replacingOccurrences(of: #"https?://\S+"#, with: "[redacted]", options: .regularExpression)
            return noURL.replacingOccurrences(of: #"sk-[A-Za-z0-9_-]{8,}"#, with: "[redacted]", options: .regularExpression)
        }
        var payload: [String: Any] = [
            "step": step,
            "operation": scrub(operation, limit: 40),
            "provider": scrub(provider, limit: 40),
            "model": scrub(model, limit: 64),
            "instruction": scrub(instruction, limit: 200),
            "notice": scrub(notice, limit: 200)
        ]
        if let editSelection, editSelection.isValid { payload["edit_selection"] = ["bits": editSelection.bits] }
        if let brushSelection, brushSelection.isValid { payload["brush_selection"] = ["bits": brushSelection.bits] }
        return payload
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
        case "pending_review": return "待学习队列"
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
        AgentPolicyStore.shared.invalidateMemoryCache()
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
        styleNote: String,
        sessionHistory: [EvalSessionStep] = [],
        allowMemoryReuse: Bool = false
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
        var historyPayload = sessionHistory.suffix(12).map { $0.sanitizedDictionary() }
        while historyPayload.count > 1 {
            let bytes = try JSONSerialization.data(withJSONObject: historyPayload, options: .withoutEscapingSlashes).count
            if bytes <= 14_000 { break }
            historyPayload.removeFirst()
        }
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
            "session_history": historyPayload,
            "allow_memory_reuse": allowMemoryReuse,
            "consent_version": sceneTag.isPhoto ? "v0.7.5-photo" : "v0.7.5-text",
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
        AgentPolicyStore.shared.invalidateMemoryCache()
        await refreshInviteStatus()
        try? await fetchMySamples()
    }

    func revokeSampleMemoryReuse(id: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified, auth.backendMode == .supabaseCloud else {
            throw AuthError.serverError("请先登录云端账号。")
        }
        let body = try JSONSerialization.data(withJSONObject: ["p_sample_id": id])
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_user_revoke_memory",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("停用记忆复用失败（HTTP \(status)），请稍后重试。")
        }
        AgentPolicyStore.shared.invalidateMemoryCache()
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

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let learning = try decoder.decode([LearningScene].self, from: JSONSerialization.data(withJSONObject: root["learning"] ?? []))
        let heads = try decoder.decode([LearningHead].self, from: JSONSerialization.data(withJSONObject: root["heads"] ?? []))
        let pendingCounts = root["pending_sample_counts"] as? [String: Int] ?? [:]
        return AdminOverviewData(
            requests: requests,
            upgradeLogs: logs,
            policies: policies,
            pendingSampleCounts: pendingCounts, learning: learning, heads: heads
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

    func trialFeedback(_ loaded: String, agent: String? = nil, rating: Int = 0) async throws -> [String: Int] {
        let auth = AuthManager.shared
        guard let user = auth.currentUser else { throw AuthError.serverError("请先登录") }
        var payload: [String: Any] = ["p_loaded": loaded]
        if let agent {
            payload["p_agent"] = agent
            payload["p_rating"] = rating
        }
        let (data, code) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_trial_feedback", method: "POST",
            body: try JSONSerialization.data(withJSONObject: payload), contentType: "application/json",
            timeout: 20, expectedUserID: user.id.lowercased())
        guard (200..<300).contains(code) else { throw AuthError.serverError("请刷新灰度版本后重试") }
        return try JSONDecoder().decode([String: Int].self, from: data)
    }

    func updateLearning(subject: String, revision: String, action: String, value: String) async throws {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let payload: [String: Any] = [
            "p_subject": subject, "p_revision": revision,
            "p_action": action, "p_value": value
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (_, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/snapocr_admin_learning",
            method: "POST",
            body: body,
            contentType: "application/json",
            timeout: 20,
            expectedUserID: user.id.lowercased()
        )
        guard (200..<300).contains(status) else {
            throw EvalSampleError.uploadFailed("更新失败，请刷新后重试（HTTP \(status)）。")
        }
        if action != "threshold" && action != "resume" { await AgentPolicyStore.shared.refreshIfNeeded(force: true) }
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

struct AgentComparisonReport: Decodable, Identifiable {
    struct Scene: Decodable, Identifiable {
        let scene: String
        let expected, paired, failures, reviewed: Int
        let elapsedMs, reservedMicrocny: Int?
        let reviewDelta, ocrDelta, ssimDelta: Double?
        var id: String { scene }
        var title: String { EvalSceneTag(rawValue: scene)?.displayName ?? scene }
    }

    struct Sample: Decodable, Identifiable {
        let sample, scene, status: String
        let reviewed, regression: Bool
        var id: String { sample }
    }

    let id, baseline, candidate, setName, model, status: String
    let ceilingMicrocny, reservedMicrocny, unpriced: Int
    let estimatedMicrocny: Int?
    let ready: Bool
    let scenes: [Scene]
    let cases: [Sample]

    var statusLabel: String {
        switch status {
        case "running": return "实测中"
        case "review": return "待盲评"
        case "regression": return "指标退化"
        case "missing": return "结果缺失"
        case "budget": return "预算不足"
        case "uncertain": return "请求待核账"
        case "stopped": return "实测已停止"
        case "approved": return ready ? "审核通过" : "授权已失效"
        case "rejected": return "人工审核未通过"
        default: return status
        }
    }
}

struct AgentComparisonImages: Decodable {
    struct Metrics: Decodable {
        let ssim, mae, ocr: Double?
        let style: String?

        var description: String {
            var values = [String]()
            if let ocr { values.append("OCR \(ocr.formatted(.percent.precision(.fractionLength(1))))") }
            if let ssim { values.append("保护区 SSIM \(ssim.formatted(.number.precision(.fractionLength(4))))") }
            if let mae { values.append("像素误差 \(mae.formatted(.number.precision(.fractionLength(2))))") }
            if let style {
                values.append("字形样式 " + (["match": "匹配", "mismatch": "存在差异", "undetermined": "无法判定"][style] ?? style))
            }
            return values.joined(separator: " · ")
        }
    }

    let instruction: String
    let source, a, b: String
    let aVariant: String?
    let reviewable: Bool
    let secondsRemaining: Int
    let oldMetrics, newMetrics: Metrics?
}

extension EvalSampleService {
    func comparisonReports(agent: String) async throws -> [AgentComparisonReport] {
        let response = try await comparisonRequest("snapocr_admin_comparisons", ["p_agent": agent])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([AgentComparisonReport].self, from: response)
    }

    func comparisonImages(batch: String, sample: String) async throws -> AgentComparisonImages {
        let response = try await comparisonRequest("snapocr_admin_comparison_case", ["p_batch": batch, "p_sample": sample])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AgentComparisonImages.self, from: response)
    }

    func rateComparison(batch: String, sample: String, a: Int, b: Int, protected: Bool) async throws {
        _ = try await comparisonRequest("snapocr_admin_comparison_rate", [
            "p_batch": batch, "p_sample": sample, "p_a": a, "p_b": b, "p_protected": protected
        ])
    }

    func fetchAdminMemoryOverview() async throws -> AdminMemoryOverview {
        let response = try await comparisonRequest("snapocr_admin_memory_overview", [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminMemoryOverview.self, from: response)
    }

    func performAdminMemoryAction(action: String, target: String, value: String = "") async throws {
        _ = try await comparisonRequest("snapocr_admin_memory_action", [
            "p_action": action, "p_target": target, "p_value": value
        ])
        AgentPolicyStore.shared.invalidateMemoryCache()
    }

    func fetchAdminHybridOverview() async throws -> AdminHybridOverview {
        let response = try await comparisonRequest("snapocr_admin_hybrid_overview", [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminHybridOverview.self, from: response)
    }

    func performAdminHybridAction(action: String, agent: String, revision: String, payload: [String: Any] = [:]) async throws -> Data {
        try await comparisonRequest("snapocr_admin_hybrid_action", [
            "p_action": action, "p_agent": agent, "p_revision": revision, "p_payload": payload
        ])
    }

    func previewManualGlobalReview(agent: String, revision: String) async throws -> AdminHybridManualPreview {
        let data = try await performAdminHybridAction(action: "preview_manual_global", agent: agent, revision: revision)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminHybridManualPreview.self, from: data)
    }

    func fetchAdminBackendAIConfig() async throws -> AdminBackendAIConfig {
        let data = try await comparisonRequest("snapocr_admin_backend_ai_config", [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminBackendAIConfig.self, from: data)
    }

    func updateAdminBackendAIConfig(revision: String, payload: [String: Any]) async throws {
        _ = try await comparisonRequest("snapocr_admin_update_backend_ai_config", [
            "p_revision": revision, "p_payload": payload
        ])
    }

    func setAdminBackendSecret(slot: String, secret: String, revision: String) async throws {
        _ = try await comparisonRequest("snapocr_admin_set_backend_secret", [
            "p_slot": slot, "p_secret": secret, "p_revision": revision
        ])
    }

    func fetchAdminComparisonConfigs() async throws -> [AdminComparisonConfigItem] {
        let data = try await comparisonRequest("snapocr_admin_comparison_configs", [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([AdminComparisonConfigItem].self, from: data)
    }

    func queryAdminEvalSamples(
        scene: String?,
        userQuery: String?,
        status: String?,
        fromDate: Date?,
        toDate: Date?,
        limit: Int = 80
    ) async throws -> [AdminQueriedSample] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        var body: [String: Any] = ["p_limit": limit]
        if let scene, !scene.isEmpty, scene != "all" { body["p_scene"] = scene }
        if let userQuery, !userQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["p_user_query"] = userQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let status, !status.isEmpty, status != "all" { body["p_status"] = status }
        if let fromDate { body["p_from_ts"] = iso.string(from: fromDate) }
        if let toDate { body["p_to_ts"] = iso.string(from: toDate) }
        let data = try await comparisonRequest("snapocr_admin_query_eval_samples", body)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([AdminQueriedSample].self, from: data)
    }

    func fetchAdminSampleImage(path: String) async -> UIImage? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let user = AuthManager.shared.currentUser else { return nil }
        do {
            let (data, status) = try await AuthManager.shared.authorizedSupabaseRequest(
                path: "/storage/v1/object/authenticated/eval-samples/\(trimmed)",
                method: "GET",
                body: nil,
                contentType: nil,
                extraHeaders: [:],
                timeout: 25,
                expectedUserID: user.id.lowercased()
            )
            guard (200..<300).contains(status) else { return nil }
            return UIImage(data: data)
        } catch {
            return nil
        }
    }

    func fetchAdminQuotaConfig() async throws -> AdminQuotaConfig {
        let data = try await comparisonRequest("snapocr_admin_get_quota_config", [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminQuotaConfig.self, from: data)
    }

    func updateAdminQuotaConfig(mode: String, globalQuota: Int, tierQuotas: [String: Int]) async throws -> AdminQuotaConfig {
        let data = try await comparisonRequest("snapocr_admin_update_quota_config", [
            "p_allocation_mode": mode,
            "p_global_quota": globalQuota,
            "p_tier_quotas": tierQuotas
        ])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminQuotaConfig.self, from: data)
    }

    func setAdminContributorTier(userId: String, tier: String, customQuota: Int?) async throws -> AdminQuotaConfig {
        var payload: [String: Any] = [
            "p_user_id": userId,
            "p_tier": tier
        ]
        if let customQuota, customQuota > 0 {
            payload["p_custom_quota"] = customQuota
        } else {
            payload["p_custom_quota"] = NSNull()
        }
        let data = try await comparisonRequest("snapocr_admin_set_contributor_tier", payload)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AdminQuotaConfig.self, from: data)
    }

    func upsertAdminComparisonConfig(
        agent: String,
        enabled: Bool,
        ceilingCny: Double,
        totalCny: Double,
        validDays: Int = 30
    ) async throws {
        let payload: [String: Any] = [
            "p_agent": agent,
            "p_enabled": enabled,
            "p_ceiling_cny": ceilingCny,
            "p_total_cny": totalCny,
            "p_call_cny": 0.50,
            "p_valid_days": validDays,
            "p_timeout_seconds": 300
        ]
        _ = try await comparisonRequest("snapocr_admin_upsert_comparison_config", payload)
    }

    private func comparisonRequest(_ rpc: String, _ payload: [String: Any]) async throws -> Data {
        let auth = AuthManager.shared
        guard let user = auth.currentUser, user.isCloudVerified else {
            throw AuthError.serverError("请先登录管理员账号。")
        }
        let (data, status) = try await auth.authorizedSupabaseRequest(
            path: "/rest/v1/rpc/\(rpc)", method: "POST",
            body: try JSONSerialization.data(withJSONObject: payload),
            contentType: "application/json", timeout: 20, expectedUserID: user.id.lowercased()
        )
        guard auth.currentUser?.id == user.id, (200..<300).contains(status) else {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = (obj["message"] as? String ?? obj["error"] as? String), !msg.isEmpty {
                throw AuthError.serverError("操作失败（HTTP \(status)）：\(msg)")
            }
            throw AuthError.serverError("操作失败（HTTP \(status)），请刷新重试。")
        }
        return data
    }
}

struct AdminMemoryOverview: Decodable {
    struct Config: Decodable, Identifiable {
        let agent: String
        let enabled: Bool
        let maxResults: Int
        let cacheEpoch: Int
        let activeCount: Int
        let pendingCount: Int
        let uncertainCount: Int
        var id: String { agent }
        var title: String { agent == "photo" ? "图片 Agent" : "文字 Agent" }
    }

    struct UncertainAttribution: Decodable, Identifiable {
        let id: String
        let sampleId: String
        let agent: String
        let scene: String
        let attribution: String
        let confidence: Double
        let turnCount: Int
        let summary: String
        let createdAt: String
    }

    struct CaseMemoryItem: Decodable, Identifiable {
        let id: String
        let agent: String
        let scene: String
        let attribution: String
        let scope: String
        let status: String
        let title: String
        let lesson: String
        let avoidPitfall: String
        let hitCount: Int
        let createdAt: String

        var statusLabel: String {
            switch status {
            case "active": return "生效中"
            case "pending_review": return "待审核"
            case "disabled": return "已停用"
            case "withdrawn": return "已撤回"
            default: return status
            }
        }
    }

    struct CleanupLogItem: Decodable, Identifiable {
        let id: String
        let agent: String?
        let reason: String
        let removedMemoryCount: Int
        let newCacheEpoch: Int
        let cleanedAt: String
    }

    let configs: [Config]
    let uncertainAttributions: [UncertainAttribution]
    let memories: [CaseMemoryItem]
    let recentCleanups: [CleanupLogItem]
}

struct AdminHybridOverview: Decodable {
    struct Config: Decodable, Identifiable {
        let agent: String
        let historyRetrievalEnabled: Bool
        let specialReviewEnabled: Bool
        let globalReviewEnabled: Bool
        let successRefLimit: Int
        let failureRefLimit: Int
        let specialWindowDays: Int
        let specialRepeatThreshold: Int
        let specialCooldownHours: Int
        let globalSampleThreshold: Int
        let learnedSinceGlobal: Int
        let totalLearnedSamples: Int
        let lastGlobalReviewAt: String?
        let revision: String
        let activeFailureCount: Int
        let summaryVersion: Int?
        let summaryNeedsRegen: Bool
        var id: String { agent }
    }

    struct ReviewRun: Decodable, Identifiable {
        let id: String
        let agent: String
        let mode: String
        let triggerReasons: [String]
        let targetScenes: [String]
        let baselineVersion: String
        let candidateVersion: String?
        let status: String
        let newSampleCount: Int
        let successRefCount: Int
        let failureRefCount: Int
        let rangeEndLearned: Int
        let estimatedMicrocny: Int
        let blockReason: String
        let createdAt: String

        var modeLabel: String {
            switch mode {
            case "global": return "全局复盘"
            case "special": return "专项复盘"
            default: return "混合增量"
            }
        }
    }

    let configs: [Config]
    let runs: [ReviewRun]
}

struct AdminHybridManualPreview: Decodable {
    let agent: String
    let scenes: [String]
    let learnedSinceGlobal: Int
    let globalSampleThreshold: Int
    let estimatedMicrocny: Int
}

struct AdminBackendAIConfig: Decodable {
    let vlmEnabled: Bool
    let vlmProvider: String
    let vlmBaseUrl: String
    let vlmModel: String
    let textFallbackEnabled: Bool
    let textProvider: String
    let textBaseUrl: String
    let textModel: String
    let comparisonModel: String
    let comparisonHost: String
    let maxVisualPairs: Int
    let requestTimeoutSeconds: Int
    let vlmSecretMask: String
    let textSecretMask: String
    let vaultAvailable: Bool
    let revision: String
}

struct AdminComparisonConfigItem: Decodable, Identifiable {
    let agent: String
    let configured: Bool
    let enabled: Bool
    let approvalRef: String
    let expiresAt: String?
    let ceilingMicrocny: Int
    let totalMicrocny: Int
    let callMicrocny: Int
    let model: String
    let timeoutSeconds: Int
    var id: String { agent }
}

struct AdminQueriedSample: Decodable, Identifiable {
    let id: String
    let userId: String
    let userEmail: String
    let userNickname: String
    let contributorTier: String
    let sceneTag: String
    let sourceCropPath: String
    let resultCropPath: String?
    let originalText: String
    let targetText: String
    let engineUsed: String
    let provider: String
    let model: String
    let outcome: String
    let styleNote: String
    let status: String
    let sessionHistory: [EvalSessionStep]?
    let createdAt: String

    var sceneDisplayName: String {
        EvalSceneTag(rawValue: sceneTag)?.displayName ?? sceneTag
    }

    var outcomeDisplayName: String {
        EvalSampleOutcome(rawValue: outcome)?.displayName ?? outcome
    }

    var statusDisplayName: String {
        switch status {
        case "pending_review": return "待学习队列"
        case "approved": return "已入评测集"
        case "rejected": return "未采纳"
        case "withdrawn": return "已撤回"
        default: return status
        }
    }
}

struct AdminContributorQuotaItem: Decodable, Identifiable {
    let userId: String
    let email: String
    let nickname: String
    let enabled: Bool
    let contributorTier: String
    let customQuotaOverride: Int?
    let effectiveQuota: Int
    let usedThisMonth: Int
    var id: String { userId }
}

struct AdminQuotaConfig: Decodable {
    let allocationMode: String
    let globalQuota: Int
    let tierQuotas: [String: Int]
    let updatedAt: String?
    let contributors: [AdminContributorQuotaItem]
}
