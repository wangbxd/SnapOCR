package com.wangbxd.snapocr.service

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.util.Base64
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
    val usedThisMonth: Int = 0,
    val isAdmin: Boolean = false,
    val requestStatus: String = "none",
    val requestNote: String = ""
) {
    val remainingQuota: Int get() = max(0, quotaPerMonth - usedThisMonth)
}

data class AdminInviteRequestItem(
    val id: String,
    val userId: String,
    val applicantDisplay: String,
    val accountContact: String,
    val reason: String,
    val status: String,
    val reviewNote: String,
    val createdAt: String
) {
    val statusDisplayName: String
        get() = when (status) {
            "pending" -> "待审批"
            "approved" -> "已通过"
            "rejected" -> "已拒绝"
            else -> status
        }
}

data class AdminUpgradeLogItem(
    val id: String,
    val createdAt: String,
    val triggerSource: String,
    val baselineVersion: String,
    val candidateVersion: String,
    val rolloutStage: String,
    val sampleCount: Int,
    val summary: String,
    val diffPrettyJson: String,
    val status: String
)

data class AdminPolicyRecord(
    val version: String,
    val rolloutStage: String,
    val notes: String,
    val prettyPolicyJson: String
) {
    val stageDisplayName: String
        get() = when (rolloutStage) {
            "production" -> "全量正式"
            "canary_invited" -> "受邀灰度"
            "draft" -> "草稿"
            "rolled_back" -> "已回滚"
            else -> rolloutStage
        }
}

data class LearningHead(val agent: String, val live: String, val revision: String,
                        val trial: String?, val previous: String?, val draft: String?,
                        val positive: Int, val negative: Int, val trend: List<Pair<String, Int>>)
data class LearningScene(val scene: String, val agent: String, val revision: String, val state: String,
                         val threshold: Int, val pending: Int, val processed: Int, val images: Int,
                         val failures: Int, val lastLimit: Int, val lastPath: String, val recent: List<Int>)

data class AdminOverviewData(
    val requests: List<AdminInviteRequestItem> = emptyList(),
    val upgradeLogs: List<AdminUpgradeLogItem> = emptyList(),
    val policies: List<AdminPolicyRecord> = emptyList(),
    val pendingSampleCounts: Map<String, Int> = emptyMap(),
    val heads: List<LearningHead> = emptyList(),
    val learning: List<LearningScene> = emptyList()
)

enum class EvalSampleOutcome(val rawValue: String, val displayName: String) {
    SUCCESS("success", "满意"),
    STYLE_MISMATCH("style_mismatch", "字体/风格不符"),
    WRONG_TEXT("wrong_text", "写错字/漏字"),
    FAILED("failed", "生成失败");

    companion object {
        fun fromRaw(raw: String): EvalSampleOutcome? = entries.firstOrNull { it.rawValue == raw }
    }
}

data class EvalSelectionGrid(val bits: String) {
    fun cells(): BooleanArray? {
        if (bits.length != 684) return null
        val bytes = runCatching { Base64.decode(bits, Base64.NO_WRAP) }.getOrNull() ?: return null
        if (bytes.size != 512) return null
        return BooleanArray(SIDE * SIDE) { bytes[it / 8].toInt() and (1 shl (it % 8)) != 0 }
    }

    fun removing(redactions: Bitmap): EvalSelectionGrid? {
        val cells = cells() ?: return null
        for (i in cells.indices) {
            if (redactions.getPixel(i % SIDE, i / SIDE) ushr 24 != 0) cells[i] = false
        }
        return fromCells(cells)
    }

    companion object {
        const val SIDE = 64

        fun fromMask(mask: Bitmap, crop: Rect? = null): EvalSelectionGrid? {
            val grid = Bitmap.createBitmap(SIDE, SIDE, Bitmap.Config.ARGB_8888)
            Canvas(grid).drawBitmap(mask, crop, Rect(0, 0, SIDE, SIDE), Paint(Paint.FILTER_BITMAP_FLAG))
            return fromCells(BooleanArray(SIDE * SIDE) { grid.getPixel(it % SIDE, it / SIDE) ushr 24 != 0 })
        }

        private fun fromCells(cells: BooleanArray): EvalSelectionGrid? {
            if (cells.none { it }) return null
            val bytes = ByteArray(cells.size / 8)
            for (i in cells.indices) {
                if (cells[i]) bytes[i / 8] = (bytes[i / 8].toInt() or (1 shl (i % 8))).toByte()
            }
            return EvalSelectionGrid(Base64.encodeToString(bytes, Base64.NO_WRAP))
        }
    }
}

data class EvalSessionStep(
    val step: Int,
    val operation: String,
    val provider: String,
    val model: String,
    val instruction: String,
    val notice: String = "",
    val editSelection: EvalSelectionGrid? = null,
    val brushSelection: EvalSelectionGrid? = null
) {
    fun toSanitizedJson(): JSONObject {
        fun scrub(raw: String, limit: Int): String = raw.trim().take(limit)
            .replace(Regex("https?://\\S+", RegexOption.IGNORE_CASE), "[redacted]")
            .replace(Regex("sk-[A-Za-z0-9_-]{8,}", RegexOption.IGNORE_CASE), "[redacted]")
        return JSONObject().apply {
            put("step", step)
            put("operation", scrub(operation, 40))
            put("provider", scrub(provider, 40))
            put("model", scrub(model, 64))
            put("instruction", scrub(instruction, 200))
            put("notice", scrub(notice, 200))
            editSelection?.takeIf { it.cells() != null }?.let { put("edit_selection", JSONObject().put("bits", it.bits)) }
            brushSelection?.takeIf { it.cells() != null }?.let { put("brush_selection", JSONObject().put("bits", it.bits)) }
        }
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
            "pending_review" -> "待学习队列"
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
                    usedThisMonth = obj.optInt("used_this_month", 0),
                    isAdmin = obj.optBoolean("is_admin", false),
                    requestStatus = obj.optString("request_status", "none"),
                    requestNote = obj.optString("request_note", "")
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
        styleNote: String,
        sessionHistory: List<EvalSessionStep> = emptyList(),
        allowMemoryReuse: Boolean = false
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
        val history = sessionHistory.takeLast(12).map { it.toSanitizedJson() }.toMutableList()
        while (history.size > 1 && JSONArray(history).toString().toByteArray().size > 14_000) {
            history.removeAt(0)
        }
        val historyArr = JSONArray(history)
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
            put("session_history", historyArr)
            put("allow_memory_reuse", allowMemoryReuse)
            put("consent_version", if (sceneTag.isPhoto) "v0.7.5-photo" else "v0.7.5-text")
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
        AgentPolicyStore.invalidateAllMemoryCaches()
        refreshInviteStatus(authManager)
        runCatching { fetchMySamples(authManager) }
    }

    suspend fun revokeSampleMemoryReuse(authManager: AuthManager, sampleId: String) = withContext(Dispatchers.IO) {
        val body = JSONObject().put("p_sample_id", sampleId).toString().toByteArray(Charsets.UTF_8)
        val (code, _) = authManager.authorizedSupabaseRequest(
            path = "/rest/v1/rpc/snapocr_user_revoke_memory",
            method = "POST",
            bodyBytes = body,
            contentType = "application/json"
        )
        check(code in 200..299) { "停用记忆复用失败（HTTP $code），请稍后重试。" }
        AgentPolicyStore.invalidateAllMemoryCaches()
        runCatching { fetchMySamples(authManager) }
    }

    suspend fun requestContributorInvite(authManager: AuthManager, reason: String) = withContext(Dispatchers.IO) {
        val user = authManager.loadCurrentUser() ?: error("请先登录云端账号。")
        val payload = JSONObject().apply {
            put("p_reason", reason.trim().take(300))
            put("p_applicant_display", user.nickname)
        }
        val (code, _) = authManager.authorizedSupabaseRequest(
            path = "/rest/v1/rpc/snapocr_request_eval_invite",
            method = "POST",
            bodyBytes = payload.toString().toByteArray(Charsets.UTF_8),
            contentType = "application/json"
        )
        check(code in 200..299) { "提交申请失败（HTTP $code），请稍后重试。" }
        refreshInviteStatus(authManager)
    }

    suspend fun fetchAdminOverview(authManager: AuthManager): AdminOverviewData = withContext(Dispatchers.IO) {
        val (code, body) = authManager.authorizedSupabaseRequest(
            path = "/rest/v1/rpc/snapocr_admin_overview",
            method = "POST",
            bodyBytes = "{}".toByteArray(Charsets.UTF_8),
            contentType = "application/json"
        )
        check(code in 200..299) { "拉取管理员数据失败（HTTP $code）。" }
        val root = JSONObject(body)

        val reqArr = root.optJSONArray("requests") ?: JSONArray()
        val requests = buildList {
            for (i in 0 until reqArr.length()) {
                val o = reqArr.optJSONObject(i) ?: continue
                add(
                    AdminInviteRequestItem(
                        id = o.optString("id"),
                        userId = o.optString("user_id"),
                        applicantDisplay = o.optString("applicant_display", "用户"),
                        accountContact = o.optString("account_contact"),
                        reason = o.optString("reason"),
                        status = o.optString("status", "pending"),
                        reviewNote = o.optString("review_note"),
                        createdAt = o.optString("created_at")
                    )
                )
            }
        }

        val logArr = root.optJSONArray("upgrade_logs") ?: JSONArray()
        val logs = buildList {
            for (i in 0 until logArr.length()) {
                val o = logArr.optJSONObject(i) ?: continue
                val diffStr = o.optJSONObject("diff_json")?.toString(2) ?: "{}"
                add(
                    AdminUpgradeLogItem(
                        id = o.optString("id"),
                        createdAt = o.optString("created_at"),
                        triggerSource = o.optString("trigger_source"),
                        baselineVersion = o.optString("baseline_version"),
                        candidateVersion = o.optString("candidate_version"),
                        rolloutStage = o.optString("rollout_stage"),
                        sampleCount = o.optInt("sample_count", 0),
                        summary = o.optString("summary"),
                        diffPrettyJson = diffStr,
                        status = o.optString("status")
                    )
                )
            }
        }

        val polArr = root.optJSONArray("policies") ?: JSONArray()
        val policies = buildList {
            for (i in 0 until polArr.length()) {
                val o = polArr.optJSONObject(i) ?: continue
                val pJson = o.optJSONObject("policy_json")?.toString(2) ?: "{}"
                add(
                    AdminPolicyRecord(
                        version = o.optString("version"),
                        rolloutStage = o.optString("rollout_stage"),
                        notes = o.optString("notes"),
                        prettyPolicyJson = pJson
                    )
                )
            }
        }

        val countsObj = root.optJSONObject("pending_sample_counts") ?: JSONObject()
        val counts = mutableMapOf<String, Int>()
        val keys = countsObj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            counts[k] = countsObj.optInt(k, 0)
        }

        fun JSONObject.optional(key: String) = if (isNull(key)) null else getString(key)
        val versions = root.optJSONArray("heads") ?: JSONArray()
        val heads = List(versions.length()) { index ->
            with(versions.getJSONObject(index)) {
                LearningHead(getString("agent"), getString("live"), getString("revision"),
                    optional("trial"), optional("previous"), optional("draft"),
                    getInt("positive"), getInt("negative"), getJSONArray("trend").let { days ->
                        List(days.length()) { index ->
                            val day = days.getJSONObject(index)
                            day.getString("day") to day.getInt("total")
                        }
                    })
            }
        }
        val stats = root.optJSONArray("learning") ?: JSONArray()
        val learning = List(stats.length()) { index ->
            with(stats.getJSONObject(index)) {
                val recent = optJSONArray("recent") ?: JSONArray()
                LearningScene(getString("scene"), getString("agent"), getString("revision"),
                    getString("state"), getInt("threshold"), getInt("pending"), getInt("processed"),
                    getInt("images"), getInt("failures"), optInt("last_limit"),
                    optional("last_path").orEmpty(), List(recent.length()) { recent.getInt(it) })
            }
        }
        AdminOverviewData(requests, logs, policies, counts, heads, learning)
    }

    suspend fun reviewInviteRequest(authManager: AuthManager, requestId: String, approve: Boolean, quota: Int = 30) =
        withContext(Dispatchers.IO) {
            val payload = JSONObject().apply {
                put("p_request_id", requestId)
                put("p_approve", approve)
                put("p_quota", quota)
                put("p_note", "")
            }
            val (code, _) = authManager.authorizedSupabaseRequest(
                path = "/rest/v1/rpc/snapocr_admin_review_invite_request",
                method = "POST",
                bodyBytes = payload.toString().toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            check(code in 200..299) { "审批失败（HTTP $code）。" }
        }

    suspend fun trialFeedback(auth: AuthManager, loaded: String, agent: String? = null, rating: Int = 0) =
        withContext(Dispatchers.IO) {
            val payload = JSONObject().put("p_loaded", loaded)
            if (agent != null) payload.put("p_agent", agent).put("p_rating", rating)
            val (code, body) = auth.authorizedSupabaseRequest(
                path = "/rest/v1/rpc/snapocr_trial_feedback", method = "POST",
                bodyBytes = payload.toString().toByteArray(Charsets.UTF_8), contentType = "application/json")
            check(code in 200..299)
            val result = JSONObject(body)
            result.keys().asSequence().associateWith { result.getInt(it) }
        }

    suspend fun updateLearning(authManager: AuthManager, subject: String, revision: String, action: String, value: String) =
        withContext(Dispatchers.IO) {
            val payload = JSONObject().apply {
                put("p_subject", subject)
                put("p_revision", revision)
                put("p_action", action)
                put("p_value", value)
            }
            val (code, _) = authManager.authorizedSupabaseRequest(
                path = "/rest/v1/rpc/snapocr_admin_learning",
                method = "POST",
                bodyBytes = payload.toString().toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            check(code in 200..299) { "更新失败，请刷新后重试（HTTP $code）。" }
        }

    suspend fun comparisonReports(auth: AuthManager, agent: String): JSONArray =
        JSONArray(comparisonRequest(auth, "snapocr_admin_comparisons", JSONObject().put("p_agent", agent)))

    suspend fun comparisonCase(auth: AuthManager, batch: String, sample: String): JSONObject =
        JSONObject(comparisonRequest(auth, "snapocr_admin_comparison_case",
            JSONObject().put("p_batch", batch).put("p_sample", sample)))

    suspend fun rateComparison(auth: AuthManager, batch: String, sample: String, a: Int, b: Int, protection: Boolean) {
        comparisonRequest(auth, "snapocr_admin_comparison_rate", JSONObject().put("p_batch", batch)
            .put("p_sample", sample).put("p_a", a).put("p_b", b).put("p_protected", protection))
    }

    suspend fun adminMemoryOverview(auth: AuthManager): JSONObject =
        JSONObject(comparisonRequest(auth, "snapocr_admin_memory_overview", JSONObject()))

    suspend fun adminMemoryAction(auth: AuthManager, action: String, target: String, value: String = "") {
        comparisonRequest(
            auth,
            "snapocr_admin_memory_action",
            JSONObject().put("p_action", action).put("p_target", target).put("p_value", value)
        )
        AgentPolicyStore.invalidateAllMemoryCaches()
    }

    suspend fun adminHybridOverview(auth: AuthManager): JSONObject =
        JSONObject(comparisonRequest(auth, "snapocr_admin_hybrid_overview", JSONObject()))

    suspend fun adminHybridAction(
        auth: AuthManager,
        action: String,
        agent: String,
        revision: String,
        payload: JSONObject = JSONObject()
    ): JSONObject = JSONObject(
        comparisonRequest(
            auth,
            "snapocr_admin_hybrid_action",
            JSONObject()
                .put("p_action", action)
                .put("p_agent", agent)
                .put("p_revision", revision)
                .put("p_payload", payload)
        )
    )

    suspend fun adminBackendAIConfig(auth: AuthManager): JSONObject =
        JSONObject(comparisonRequest(auth, "snapocr_admin_backend_ai_config", JSONObject()))

    suspend fun adminUpdateBackendAIConfig(auth: AuthManager, revision: String, payload: JSONObject): JSONObject =
        JSONObject(
            comparisonRequest(
                auth,
                "snapocr_admin_update_backend_ai_config",
                JSONObject().put("p_revision", revision).put("p_payload", payload)
            )
        )

    suspend fun adminSetBackendSecret(auth: AuthManager, slot: String, secret: String, revision: String): JSONObject =
        JSONObject(
            comparisonRequest(
                auth,
                "snapocr_admin_set_backend_secret",
                JSONObject().put("p_slot", slot).put("p_secret", secret).put("p_revision", revision)
            )
        )

    suspend fun adminComparisonConfigs(auth: AuthManager): JSONArray =
        JSONArray(comparisonRequest(auth, "snapocr_admin_comparison_configs", JSONObject()))

    suspend fun adminUpsertComparisonConfig(
        auth: AuthManager,
        agent: String,
        enabled: Boolean,
        ceilingCny: Double,
        totalCny: Double,
        validDays: Int = 30
    ): JSONObject {
        val payload = JSONObject()
            .put("p_agent", agent)
            .put("p_enabled", enabled)
            .put("p_ceiling_cny", ceilingCny)
            .put("p_total_cny", totalCny)
            .put("p_call_cny", 0.50)
            .put("p_valid_days", validDays)
            .put("p_timeout_seconds", 300)
        return JSONObject(comparisonRequest(auth, "snapocr_admin_upsert_comparison_config", payload))
    }

    suspend fun adminQueryEvalSamples(
        auth: AuthManager,
        scene: String? = null,
        userQuery: String? = null,
        status: String? = null,
        fromIso: String? = null,
        toIso: String? = null,
        limit: Int = 80
    ): JSONArray {
        val payload = JSONObject().put("p_limit", limit)
        if (!scene.isNullOrBlank() && scene != "all") payload.put("p_scene", scene)
        if (!userQuery.isNullOrBlank()) payload.put("p_user_query", userQuery.trim())
        if (!status.isNullOrBlank() && status != "all") payload.put("p_status", status)
        if (!fromIso.isNullOrBlank()) payload.put("p_from_ts", fromIso)
        if (!toIso.isNullOrBlank()) payload.put("p_to_ts", toIso)
        return JSONArray(comparisonRequest(auth, "snapocr_admin_query_eval_samples", payload))
    }

    suspend fun adminFetchSampleBitmap(auth: AuthManager, path: String): Bitmap? = withContext(Dispatchers.IO) {
        val trimmed = path.trim()
        if (trimmed.isEmpty()) return@withContext null
        runCatching {
            val (code, bytes) = auth.authorizedSupabaseDownloadBytes("/storage/v1/object/authenticated/eval-samples/$trimmed")
            if (code in 200..299 && bytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size) else null
        }.getOrNull()
    }

    suspend fun adminGetQuotaConfig(auth: AuthManager): JSONObject =
        JSONObject(comparisonRequest(auth, "snapocr_admin_get_quota_config", JSONObject()))

    suspend fun adminUpdateQuotaConfig(
        auth: AuthManager,
        mode: String,
        globalQuota: Int,
        l1: Int,
        l2: Int,
        l3: Int
    ): JSONObject {
        val tiers = JSONObject().put("L1", l1).put("L2", l2).put("L3", l3)
        return JSONObject(
            comparisonRequest(
                auth,
                "snapocr_admin_update_quota_config",
                JSONObject()
                    .put("p_allocation_mode", mode)
                    .put("p_global_quota", globalQuota)
                    .put("p_tier_quotas", tiers)
            )
        )
    }

    suspend fun adminSetContributorTier(
        auth: AuthManager,
        userId: String,
        tier: String,
        customQuota: Int?
    ): JSONObject {
        val payload = JSONObject()
            .put("p_user_id", userId)
            .put("p_tier", tier)
        if (customQuota != null && customQuota > 0) payload.put("p_custom_quota", customQuota)
        else payload.put("p_custom_quota", JSONObject.NULL)
        return JSONObject(comparisonRequest(auth, "snapocr_admin_set_contributor_tier", payload))
    }

    private suspend fun comparisonRequest(auth: AuthManager, rpc: String, payload: JSONObject): String {
        val owner = auth.loadCurrentUser()?.id ?: error("请先登录管理员账号。")
        val (code, body) = auth.authorizedSupabaseRequest(
            "/rest/v1/rpc/$rpc", "POST", payload.toString().toByteArray(Charsets.UTF_8), "application/json"
        )
        if (auth.loadCurrentUser()?.id != owner || code !in 200..299) {
            val detail = runCatching {
                val obj = JSONObject(body)
                obj.optString("message").ifBlank { obj.optString("error") }
            }.getOrNull().orEmpty()
            error(if (detail.isNotBlank()) "操作失败（HTTP $code）：$detail" else "操作失败（HTTP $code），请刷新重试。")
        }
        return body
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
