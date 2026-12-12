package com.wangbxd.snapocr.service

import android.graphics.Bitmap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.UUID
import kotlin.math.max
import kotlin.math.min

data class EvalInviteStatus(
    val invited: Boolean = false,
    val quotaPerMonth: Int = 0,
    val usedThisMonth: Int = 0
) {
    val remainingQuota: Int get() = max(0, quotaPerMonth - usedThisMonth)
}

enum class EvalSampleOutcome(val rawValue: String, val displayName: String) {
    SUCCESS("success", "满意"),
    STYLE_MISMATCH("style_mismatch", "字体/风格不符"),
    WRONG_TEXT("wrong_text", "写错字/漏字"),
    FAILED("failed", "生成失败");

    companion object {
        fun fromRaw(raw: String): EvalSampleOutcome? = entries.firstOrNull { it.rawValue == raw }
    }
}

data class EvalSampleRecord(
    val id: String,
    val sceneTag: String,
    val originalText: String,
    val targetText: String,
    val engineUsed: String,
    val provider: String,
    val model: String,
    val outcome: String,
    val styleNote: String,
    val status: String,
    val createdAt: String
) {
    val isWithdrawn: Boolean get() = status == "withdrawn"
    val sceneDisplayName: String get() = EvalSceneTag.fromRaw(sceneTag)?.displayName ?: sceneTag
    val outcomeDisplayName: String get() = EvalSampleOutcome.fromRaw(outcome)?.displayName ?: outcome
    val statusDisplayName: String
        get() = when (status) {
            "pending_review" -> "待审核"
            "approved" -> "已入评测集"
            "rejected" -> "未采纳"
            "withdrawn" -> "已撤回"
            else -> status
        }
}

object EvalSampleService {
    private val _inviteStatus = MutableStateFlow(EvalInviteStatus())
    val inviteStatus = _inviteStatus.asStateFlow()

    private val _mySamples = MutableStateFlow<List<EvalSampleRecord>>(emptyList())
    val mySamples = _mySamples.asStateFlow()

    fun resetState() {
        _inviteStatus.value = EvalInviteStatus()
        _mySamples.value = emptyList()
    }

    suspend fun refreshInviteStatus(authManager: AuthManager) = withContext(Dispatchers.IO) {
        val user = authManager.loadCurrentUser()
        if (user == null || !user.isCloudVerified) {
            resetState()
            return@withContext
        }
        runCatching {
            val (code, body) = authManager.authorizedSupabaseRequest(
                path = "/rest/v1/rpc/snapocr_get_eval_invite_status",
                method = "POST",
                bodyBytes = "{}".toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            if (code in 200..299) {
                val obj = JSONObject(body)
                _inviteStatus.value = EvalInviteStatus(
                    invited = obj.optBoolean("invited", false),
                    quotaPerMonth = obj.optInt("quota_per_month", 0),
                    usedThisMonth = obj.optInt("used_this_month", 0)
                )
            }
        }
    }

    suspend fun fetchMySamples(authManager: AuthManager): List<EvalSampleRecord> = withContext(Dispatchers.IO) {
        val user = authManager.loadCurrentUser() ?: return@withContext emptyList()
        require(user.isCloudVerified) { "请先登录云端账号。" }
        val cols = "id,scene_tag,original_text,target_text,engine_used,provider,model,outcome,style_note,status,created_at"
        val (code, body) = authManager.authorizedSupabaseRequest(
            path = "/rest/v1/snapocr_eval_samples?select=$cols&order=created_at.desc&limit=50",
            method = "GET"
        )
        check(code in 200..299) { "拉取贡献记录失败（HTTP $code）。" }
        val arr = JSONArray(body)
        val list = buildList {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                add(
                    EvalSampleRecord(
                        id = o.optString("id"),
                        sceneTag = o.optString("scene_tag"),
                        originalText = o.optString("original_text"),
                        targetText = o.optString("target_text"),
                        engineUsed = o.optString("engine_used"),
                        provider = o.optString("provider"),
                        model = o.optString("model"),
                        outcome = o.optString("outcome"),
                        styleNote = o.optString("style_note"),
                        status = o.optString("status"),
                        createdAt = o.optString("created_at")
                    )
                )
            }
        }
        _mySamples.value = list
        list
    }

    suspend fun contributeSample(
        authManager: AuthManager,
        sceneTag: EvalSceneTag,
        sourceCrop: Bitmap,
        resultCrop: Bitmap?,
        originalText: String,
        targetText: String,
        engineUsed: String,
        provider: String,
        model: String,
        outcome: EvalSampleOutcome,
        styleNote: String
    ) = withContext(Dispatchers.IO) {
        val user = authManager.loadCurrentUser() ?: error("请先登录云端账号。")
        refreshInviteStatus(authManager)
        val status = _inviteStatus.value
        check(status.invited) { "当前账号暂未在受邀测试名单中。" }
        check(status.remainingQuota > 0) { "本月样本贡献配额已用完，感谢支持！" }

        val sourceBytes = compressBitmap(sourceCrop)
        val resultBytes = resultCrop?.let(::compressBitmap)
        val sampleId = UUID.randomUUID().toString().lowercase()
        val uidLower = user.id.lowercase()
        val sourcePath = "samples/$uidLower/${sampleId}_source.jpg"
        val resultPath = if (resultBytes != null) "samples/$uidLower/${sampleId}_result.jpg" else null

        val (srcCode, _) = authManager.authorizedSupabaseRequest(
            path = "/storage/v1/object/eval-samples/$sourcePath",
            method = "POST",
            bodyBytes = sourceBytes,
            contentType = "image/jpeg",
            extraHeaders = mapOf("x-upsert" to "true")
        )
        check(srcCode in 200..299) { "上传脱敏原图裁剪失败（HTTP $srcCode）。" }

        if (resultBytes != null && resultPath != null) {
            val (resCode, _) = authManager.authorizedSupabaseRequest(
                path = "/storage/v1/object/eval-samples/$resultPath",
                method = "POST",
                bodyBytes = resultBytes,
                contentType = "image/jpeg",
                extraHeaders = mapOf("x-upsert" to "true")
            )
            check(resCode in 200..299) { "上传效果裁剪图失败（HTTP $resCode）。" }
        }

        val safeModel = if (model.lowercase().startsWith("sk-")) "" else model.take(96)
        val record = JSONObject().apply {
            put("id", sampleId)
            put("user_id", uidLower)
            put("scene_tag", sceneTag.rawValue)
            put("source_crop_path", sourcePath)
            if (resultPath != null) put("result_crop_path", resultPath)
            put("original_text", originalText.take(500))
            put("target_text", targetText.take(500))
            put("engine_used", engineUsed)
            put("provider", provider.take(64))
            put("model", safeModel)
            put("outcome", outcome.rawValue)
            put("style_note", styleNote.trim().take(300))
            put("consent_version", "v0.6.0")
            put("status", "pending_review")
        }
        val (insertCode, _) = authManager.authorizedSupabaseRequest(
            path = "/rest/v1/snapocr_eval_samples",
            method = "POST",
            bodyBytes = record.toString().toByteArray(Charsets.UTF_8),
            contentType = "application/json",
            extraHeaders = mapOf("Prefer" to "return=minimal")
        )
        check(insertCode in 200..299) { "保存样本记录失败（HTTP $insertCode）。" }
        refreshInviteStatus(authManager)
        runCatching { fetchMySamples(authManager) }
    }

    suspend fun withdrawSample(authManager: AuthManager, sampleId: String) = withContext(Dispatchers.IO) {
        val body = JSONObject().put("p_sample_id", sampleId).toString().toByteArray(Charsets.UTF_8)
        val (code, _) = authManager.authorizedSupabaseRequest(
            path = "/rest/v1/rpc/snapocr_withdraw_eval_sample",
            method = "POST",
            bodyBytes = body,
            contentType = "application/json"
        )
        check(code in 200..299) { "撤回失败（HTTP $code），请稍后重试。" }
        refreshInviteStatus(authManager)
        runCatching { fetchMySamples(authManager) }
    }

    private fun compressBitmap(bitmap: Bitmap): ByteArray {
        val maxSide = 1024f
        val scale = min(1f, maxSide / max(bitmap.width, bitmap.height).coerceAtLeast(1))
        val target = if (scale < 1f) {
            Bitmap.createScaledBitmap(
                bitmap,
                (bitmap.width * scale).toInt().coerceAtLeast(1),
                (bitmap.height * scale).toInt().coerceAtLeast(1),
                true
            )
        } else bitmap
        for (q in listOf(82, 68, 52, 42)) {
            val out = ByteArrayOutputStream()
            target.compress(Bitmap.CompressFormat.JPEG, q, out)
            val bytes = out.toByteArray()
            if (bytes.size <= 1_800_000 || q == 42) {
                if (target !== bitmap) target.recycle()
                return bytes
            }
        }
        if (target !== bitmap) target.recycle()
        error("样本压缩失败")
    }
}
