package com.wangbxd.snapocr.service

import android.content.Context
import com.wangbxd.snapocr.BuildConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

enum class EvalSceneTag(val rawValue: String, val displayName: String) {
    DOCUMENT("document", "白底文档"),
    EMBOSSED("embossed", "塑料/金属浮雕"),
    CURVED_PACK("curved_pack", "曲面包装"),
    RECEIPT("receipt", "小票/票据"),
    SIGNAGE("signage", "招牌/艺术字"),
    TRANSLATION("translation", "全图无痕译图"),
    PHOTO_REMOVE("photo_remove", "图片消除"),
    PHOTO_REPLACE("photo_replace", "局部替换"),
    PHOTO_BACKGROUND("photo_background", "更换背景"),
    PHOTO_GLOBAL("photo_global", "整图精修"),
    PHOTO_LOCAL("photo_local", "本地修图");

    val isPhoto get() = rawValue.startsWith("photo_")
    val photoPrompt get() = when (this) {
        PHOTO_REMOVE -> "清除目标及残影，延续周围纹理、光照和透视。"
        PHOTO_REPLACE -> "按要求替换目标，保持比例、阴影和边缘自然。"
        PHOTO_BACKGROUND -> "保护主体边缘、细节和标识，保持背景光影协调。"
        PHOTO_GLOBAL -> "基于当前版本继续编辑，保留此前已完成的修改及未指定内容。"
        PHOTO_LOCAL -> "保留用户已确认的本地调整。"
        else -> ""
    }

    companion object {
        val textScenes = listOf(DOCUMENT, EMBOSSED, CURVED_PACK, RECEIPT, SIGNAGE)

        fun inferTextScene(text: String): EvalSceneTag {
            val clues = mapOf(
                RECEIPT to listOf("收银员", "实付金额", "找零", "交易流水", "小票编号"),
                CURVED_PACK to listOf("净含量", "配料表", "营养成分表", "瓶身"),
                EMBOSSED to listOf("钢印", "压印编号", "浮雕"),
                SIGNAGE to listOf("营业时间", "欢迎光临", "门店招牌")
            )
            return clues.filterValues { words -> words.any { text.contains(it) } }
                .keys.singleOrNull() ?: DOCUMENT
        }

        fun fromRaw(raw: String): EvalSceneTag? = entries.firstOrNull { it.rawValue == raw }
    }
}

data class SceneAgentPolicy(
    val promptTemplate: String,
    val cropMarginRatio: Double,
    val featherRatio: Double,
    val recommendedModels: List<String>,
    val timeoutSeconds: Int
) {
    val isValid: Boolean
        get() {
            if (cropMarginRatio !in 0.15..0.80) return false
            if (featherRatio !in 0.05..0.25) return false
            if (timeoutSeconds !in 15..60) return false
            val trimmed = promptTemplate.trim()
            if (trimmed.isEmpty() || trimmed.length > 400) return false
            val lower = trimmed.lowercase()
            if (lower.contains("http://") || lower.contains("https://") || lower.contains("sk-")) return false
            val modelRegex = Regex("^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$")
            return recommendedModels.all { m ->
                !m.lowercase().startsWith("sk-") && modelRegex.matches(m)
            }
        }

    fun toJson(): JSONObject = JSONObject().apply {
        put("prompt_template", promptTemplate)
        put("crop_margin_ratio", cropMarginRatio)
        put("feather_ratio", featherRatio)
        put("recommended_models", JSONArray(recommendedModels))
        put("timeout_seconds", timeoutSeconds)
    }

    companion object {
        fun fromJson(obj: JSONObject): SceneAgentPolicy? {
            val modelsArr = obj.optJSONArray("recommended_models")
            val models = buildList {
                if (modelsArr != null) {
                    for (i in 0 until modelsArr.length()) {
                        val m = modelsArr.optString(i).trim()
                        if (m.isNotEmpty()) add(m)
                    }
                }
            }
            val policy = SceneAgentPolicy(
                promptTemplate = obj.optString("prompt_template", ""),
                cropMarginRatio = obj.optDouble("crop_margin_ratio", Double.NaN),
                featherRatio = obj.optDouble("feather_ratio", Double.NaN),
                recommendedModels = models,
                timeoutSeconds = obj.optInt("timeout_seconds", -1)
            )
            return policy.takeIf { it.isValid }
        }

        fun defaultPolicy(scene: EvalSceneTag): SceneAgentPolicy = when (scene) {
            EvalSceneTag.DOCUMENT -> SceneAgentPolicy(
                promptTemplate = "只编辑目标位置，逐字模仿相邻原字的字形、字重、斜切、描边、阴影、材质、曲面和反光。严格保持画布尺寸比例、原始构图、位置和周边背景，不移动目标行之外的文字。",
                cropMarginRatio = 0.40,
                featherRatio = 0.10,
                recommendedModels = listOf("qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"),
                timeoutSeconds = 35
            )
            EvalSceneTag.EMBOSSED -> SceneAgentPolicy(
                promptTemplate = "只编辑目标位置，精准还原塑料或金属表面的凹凸立体浮雕、高光边缘与投影方向，保持原材质反光不变。",
                cropMarginRatio = 0.48,
                featherRatio = 0.14,
                recommendedModels = listOf("doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"),
                timeoutSeconds = 45
            )
            EvalSceneTag.CURVED_PACK -> SceneAgentPolicy(
                promptTemplate = "只编辑目标位置，使替换文字顺应瓶身或包装曲面透视弯曲，匹配包装印刷油墨、光泽与环境光影。",
                cropMarginRatio = 0.50,
                featherRatio = 0.14,
                recommendedModels = listOf("doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"),
                timeoutSeconds = 45
            )
            EvalSceneTag.RECEIPT -> SceneAgentPolicy(
                promptTemplate = "只编辑目标位置，模仿热敏小票点阵或针打字体的笔画粗细、微弱褪色与纸张噪点，严格对齐列宽与小数点。",
                cropMarginRatio = 0.36,
                featherRatio = 0.09,
                recommendedModels = listOf("qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"),
                timeoutSeconds = 35
            )
            EvalSceneTag.SIGNAGE -> SceneAgentPolicy(
                promptTemplate = "只编辑目标位置，逐字模仿招牌艺术字的字体风格、描边、立体阴影、材质肌理与透视角度，周边背景严禁改动。",
                cropMarginRatio = 0.52,
                featherRatio = 0.14,
                recommendedModels = listOf("doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"),
                timeoutSeconds = 45
            )
            EvalSceneTag.PHOTO_REMOVE,
            EvalSceneTag.PHOTO_REPLACE,
            EvalSceneTag.PHOTO_BACKGROUND,
            EvalSceneTag.PHOTO_GLOBAL,
            EvalSceneTag.PHOTO_LOCAL ->
                SceneAgentPolicy(promptTemplate = scene.photoPrompt, cropMarginRatio = 0.33,
                    featherRatio = 0.1, recommendedModels = emptyList(), timeoutSeconds = 50)
            EvalSceneTag.TRANSLATION -> SceneAgentPolicy(
                promptTemplate = "将图中文字无痕翻译并替换为目标语言，自动适配原有排版区域、字体风格、配色与背景纹理，严禁改变画面主体。",
                cropMarginRatio = 0.40,
                featherRatio = 0.12,
                recommendedModels = listOf("qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"),
                timeoutSeconds = 50
            )
        }
    }
}

data class CachedAgentPolicy(
    val version: String,
    val rolloutStage: String,
    val minClientVersion: String,
    val scenes: Map<String, SceneAgentPolicy>
)

class AgentPolicyStore private constructor(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("snapocr_agent_policy", Context.MODE_PRIVATE)
    private val throttleMs = 6L * 3600L * 1000L

    private val account = AuthManager(context.applicationContext)
    private fun owner() = account.loadCurrentUser()?.id ?: "guest"
    private val _activePolicy = MutableStateFlow(loadCached())
    val activePolicy = _activePolicy.asStateFlow()

    private val _isRefreshing = MutableStateFlow(false)
    val isRefreshing = _isRefreshing.asStateFlow()

    val activeVersionLabel: String
        get() {
            val policy = _activePolicy.value ?: return "内置默认"
            val suffix = if (policy.rolloutStage == "canary_invited") "（灰度）" else ""
            return "v${policy.version}$suffix"
        }

    fun policy(scene: EvalSceneTag): SceneAgentPolicy {
        if (prefs.getString("policy_owner", null) != owner()) return SceneAgentPolicy.defaultPolicy(scene)
        val remote = _activePolicy.value?.scenes?.get(scene.rawValue)
        return if (remote != null && remote.isValid) remote else SceneAgentPolicy.defaultPolicy(scene)
    }

    suspend fun refreshIfNeeded(authManager: AuthManager, force: Boolean = false) = withContext(Dispatchers.IO) {
        val user = owner()
        if (prefs.getString("policy_owner", null) != user) {
            _activePolicy.value = null
            prefs.edit().clear().apply()
        }
        if (_isRefreshing.value) return@withContext
        if (!force) {
            val last = prefs.getLong("last_fetch_ms", 0L)
            if (last > 0L && System.currentTimeMillis() - last < throttleMs) return@withContext
        }
        _isRefreshing.value = true
        try {
            val payload = JSONObject().apply {
                put("p_client_version", BuildConfig.VERSION_NAME)
                put("p_platform", "android")
            }
            fun execute(bearerToken: String?): Pair<Int, String> {
                val conn = (URL("${AuthManager.DEFAULT_SUPABASE_URL}/rest/v1/rpc/snapocr_get_active_policy")
                    .openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    doOutput = true
                    connectTimeout = 12000
                    readTimeout = 15000
                    setRequestProperty("apikey", AuthManager.DEFAULT_SUPABASE_PUBLISHABLE_KEY)
                    setRequestProperty("Content-Type", "application/json")
                    if (!bearerToken.isNullOrBlank()) {
                        setRequestProperty("Authorization", "Bearer $bearerToken")
                    }
                }
                return try {
                    conn.outputStream.use { it.write(payload.toString().toByteArray(Charsets.UTF_8)) }
                    val code = conn.responseCode
                    val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
                        ?.bufferedReader()?.use { it.readText() }.orEmpty()
                    code to body
                } finally {
                    conn.disconnect()
                }
            }

            val token = authManager.currentAccessToken()
            var (code, body) = execute(token)
            if (code !in 200..299 && !token.isNullOrBlank()) {
                val fallback = execute(null)
                code = fallback.first
                body = fallback.second
            }
            if (user == owner() && code in 200..299) {
                val parsed = parseAndValidate(body)
                if (parsed != null) {
                    _activePolicy.value = parsed
                    saveCached(parsed, user)
                }
            }
        } catch (_: Exception) {
            // Silently keep cached or default policy
        } finally {
            _isRefreshing.value = false
        }
    }

    private fun parseAndValidate(rawJson: String): CachedAgentPolicy? = runCatching {
        val root = JSONObject(rawJson)
        val version = root.optString("version", "").trim()
        val stage = root.optString("rollout_stage", "").trim()
        if (version.isEmpty() || stage !in setOf("canary_invited", "production")) return null
        val policyObj = root.optJSONObject("policy_json") ?: return null
        val scenesObj = policyObj.optJSONObject("scenes") ?: return null

        val allowed = EvalSceneTag.entries.map { it.rawValue }.toSet()
        val validScenes = mutableMapOf<String, SceneAgentPolicy>()
        val keys = scenesObj.keys()
        while (keys.hasNext()) {
            val tag = keys.next()
            if (tag !in allowed) continue
            val sceneObj = scenesObj.optJSONObject(tag) ?: continue
            val parsed = SceneAgentPolicy.fromJson(sceneObj) ?: continue
            validScenes[tag] = parsed
        }
        if (validScenes.isEmpty()) return null
        CachedAgentPolicy(
            version = version,
            rolloutStage = stage,
            minClientVersion = root.optString("min_client_version", "1.5.0"),
            scenes = validScenes
        )
    }.getOrNull()

    private fun saveCached(policy: CachedAgentPolicy, user: String) {
        val scenesObj = JSONObject()
        policy.scenes.forEach { (k, v) -> scenesObj.put(k, v.toJson()) }
        val root = JSONObject().apply {
            put("version", policy.version)
            put("rollout_stage", policy.rolloutStage)
            put("min_client_version", policy.minClientVersion)
            put("policy_json", JSONObject().put("scenes", scenesObj))
        }
        prefs.edit().putString("policy_owner", user).putLong("last_fetch_ms", System.currentTimeMillis())
            .putString("cached_policy_json", root.toString()).apply()
    }

    private fun loadCached(): CachedAgentPolicy? {
        if (prefs.getString("policy_owner", null) != owner()) return null
        val raw = prefs.getString("cached_policy_json", null) ?: return null
        return parseAndValidate(raw)
    }

    companion object {
        @Volatile
        private var instance: AgentPolicyStore? = null

        fun getInstance(context: Context): AgentPolicyStore =
            instance ?: synchronized(this) {
                instance ?: AgentPolicyStore(context).also { instance = it }
            }

        fun latestPolicy(scene: EvalSceneTag): SceneAgentPolicy =
            instance?.policy(scene) ?: SceneAgentPolicy.defaultPolicy(scene)
    }
}
