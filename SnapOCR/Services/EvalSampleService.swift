import Combine
import Foundation
import UIKit

struct EvalInviteStatus: Codable, Equatable {
    let invited: Bool
    let quotaPerMonth: Int
    let usedThisMonth: Int

    enum CodingKeys: String, CodingKey {
        case invited
        case quotaPerMonth = "quota_per_month"
        case usedThisMonth = "used_this_month"
    }

    static let notInvited = EvalInviteStatus(invited: false, quotaPerMonth: 0, usedThisMonth: 0)

    var remainingQuota: Int {
        max(0, quotaPerMonth - usedThisMonth)
    }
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
