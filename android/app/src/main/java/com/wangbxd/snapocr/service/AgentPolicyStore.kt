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
    OCR_POST("ocr_post", "OCR 后处理"),
    PHOTO_REMOVE("photo_remove", "图片消除"),
    PHOTO_REPLACE("photo_replace", "局部替换"),
    PHOTO_BACKGROUND("photo_background", "更换背景"),
    PHOTO_GLOBAL("photo_global", "整图精修"),
    PHOTO_LOCAL("photo_local", "本地修图/消除笔"),
    DOC_SCAN("doc_scan", "文档/证件扫描");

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

        fun inferTextScene(text: String, keywords: Map<String, List<String>>? = null): EvalSceneTag {
            val map = keywords ?: AgentPolicyStore.latestOcrParams().sceneKeywords
            val ordered = listOf(RECEIPT, CURVED_PACK, EMBOSSED, SIGNAGE)
            return ordered.filter { tag ->
                val words = map[tag.rawValue] ?: OCRPolicyParams.DEFAULT_KEYWORDS[tag.rawValue].orEmpty()
                words.any { text.contains(it) }
            }.singleOrNull() ?: DOCUMENT
        }

        fun fromRaw(raw: String): EvalSceneTag? = entries.firstOrNull { it.rawValue == raw }
    }
}

data class LocalRenderParams(
    val bgSampleMarginPx: Int,
    val featherRatio: Double,
    val noiseMatchStrength: Double,
    val softBlurRadius: Double,
    val lightingBlendStrength: Double,
    val fontScaleBias: Double,
    val patchSizePx: Int,
    val patchSearchRadiusPx: Int,
    val patchIterations: Int,
    val texturePatchmatchStddev: Double = 18.0,
    val inkWeightSemibold: Double = 0.27,
    val inkWeightHeavy: Double = 0.43,
    val neuralMinMaskAreaRatio: Double = 0.03,
    val neuralMinBorderStddev: Double = 24.0
) {
    fun clamped(): LocalRenderParams {
        var patchSize = patchSizePx.coerceIn(5, 15)
        if (patchSize % 2 == 0) {
            patchSize = (patchSize + 1).coerceAtMost(15)
        }
        val semibold = inkWeightSemibold.coerceIn(0.18, 0.38)
        val heavy = inkWeightHeavy.coerceIn(maxOf(0.34, semibold + 0.06), 0.54)
        return LocalRenderParams(
            bgSampleMarginPx = bgSampleMarginPx.coerceIn(2, 20),
            featherRatio = featherRatio.coerceIn(0.0, 0.35),
            noiseMatchStrength = noiseMatchStrength.coerceIn(0.0, 1.0),
            softBlurRadius = softBlurRadius.coerceIn(0.0, 1.5),
            lightingBlendStrength = lightingBlendStrength.coerceIn(0.0, 1.0),
            fontScaleBias = fontScaleBias.coerceIn(0.85, 1.15),
            patchSizePx = patchSize,
            patchSearchRadiusPx = patchSearchRadiusPx.coerceIn(16, 96),
            patchIterations = patchIterations.coerceIn(1, 5),
            texturePatchmatchStddev = texturePatchmatchStddev.coerceIn(10.0, 35.0),
            inkWeightSemibold = semibold,
            inkWeightHeavy = heavy,
            neuralMinMaskAreaRatio = neuralMinMaskAreaRatio.coerceIn(0.005, 0.25),
            neuralMinBorderStddev = neuralMinBorderStddev.coerceIn(10.0, 45.0)
        )
    }

    fun toJson(): JSONObject = JSONObject().apply {
        put("bg_sample_margin_px", bgSampleMarginPx)
        put("feather_ratio", featherRatio)
        put("noise_match_strength", noiseMatchStrength)
        put("soft_blur_radius", softBlurRadius)
        put("lighting_blend_strength", lightingBlendStrength)
        put("font_scale_bias", fontScaleBias)
        put("patch_size_px", patchSizePx)
        put("patch_search_radius_px", patchSearchRadiusPx)
        put("patch_iterations", patchIterations)
        put("texture_patchmatch_stddev", texturePatchmatchStddev)
        put("ink_weight_semibold", inkWeightSemibold)
        put("ink_weight_heavy", inkWeightHeavy)
        put("neural_min_mask_area_ratio", neuralMinMaskAreaRatio)
        put("neural_min_border_stddev", neuralMinBorderStddev)
    }

    companion object {
        fun defaultFor(scene: EvalSceneTag): LocalRenderParams = when (scene) {
            EvalSceneTag.DOCUMENT, EvalSceneTag.RECEIPT, EvalSceneTag.TRANSLATION, EvalSceneTag.OCR_POST -> LocalRenderParams(
                bgSampleMarginPx = 5,
                featherRatio = 0.10,
                noiseMatchStrength = 0.20,
                softBlurRadius = 0.15,
                lightingBlendStrength = 0.25,
                fontScaleBias = 1.00,
                patchSizePx = 7,
                patchSearchRadiusPx = 32,
                patchIterations = 2
            )
            EvalSceneTag.CURVED_PACK, EvalSceneTag.EMBOSSED -> LocalRenderParams(
                bgSampleMarginPx = 8,
                featherRatio = 0.18,
                noiseMatchStrength = 0.60,
                softBlurRadius = 0.45,
                lightingBlendStrength = 0.70,
                fontScaleBias = 0.98,
                patchSizePx = 9,
                patchSearchRadiusPx = 56,
                patchIterations = 3
            )
            EvalSceneTag.SIGNAGE -> LocalRenderParams(
                bgSampleMarginPx = 10,
                featherRatio = 0.16,
                noiseMatchStrength = 0.45,
                softBlurRadius = 0.35,
                lightingBlendStrength = 0.55,
                fontScaleBias = 1.02,
                patchSizePx = 11,
                patchSearchRadiusPx = 64,
                patchIterations = 3
            )
            EvalSceneTag.PHOTO_LOCAL,
            EvalSceneTag.PHOTO_REMOVE,
            EvalSceneTag.PHOTO_REPLACE,
            EvalSceneTag.PHOTO_BACKGROUND,
            EvalSceneTag.PHOTO_GLOBAL,
            EvalSceneTag.DOC_SCAN -> LocalRenderParams(
                bgSampleMarginPx = 8,
                featherRatio = 0.20,
                noiseMatchStrength = 0.50,
                softBlurRadius = 0.25,
                lightingBlendStrength = 0.00,
                fontScaleBias = 1.00,
                patchSizePx = 9,
                patchSearchRadiusPx = 56,
                patchIterations = 3
            )
        }

        fun fromJson(obj: JSONObject, fallbackScene: EvalSceneTag = EvalSceneTag.DOCUMENT): LocalRenderParams {
            val d = defaultFor(fallbackScene)
            fun optFiniteDouble(key: String, fallback: Double): Double {
                val v = obj.optDouble(key, Double.NaN)
                return if (v.isNaN() || v.isInfinite()) fallback else v
            }
            return LocalRenderParams(
                bgSampleMarginPx = obj.optInt("bg_sample_margin_px", d.bgSampleMarginPx),
                featherRatio = optFiniteDouble("feather_ratio", d.featherRatio),
                noiseMatchStrength = optFiniteDouble("noise_match_strength", d.noiseMatchStrength),
                softBlurRadius = optFiniteDouble("soft_blur_radius", d.softBlurRadius),
                lightingBlendStrength = optFiniteDouble("lighting_blend_strength", d.lightingBlendStrength),
                fontScaleBias = optFiniteDouble("font_scale_bias", d.fontScaleBias),
                patchSizePx = obj.optInt("patch_size_px", d.patchSizePx),
                patchSearchRadiusPx = obj.optInt("patch_search_radius_px", d.patchSearchRadiusPx),
                patchIterations = obj.optInt("patch_iterations", d.patchIterations),
                texturePatchmatchStddev = optFiniteDouble("texture_patchmatch_stddev", d.texturePatchmatchStddev),
                inkWeightSemibold = optFiniteDouble("ink_weight_semibold", d.inkWeightSemibold),
                inkWeightHeavy = optFiniteDouble("ink_weight_heavy", d.inkWeightHeavy),
                neuralMinMaskAreaRatio = optFiniteDouble("neural_min_mask_area_ratio", d.neuralMinMaskAreaRatio),
                neuralMinBorderStddev = optFiniteDouble("neural_min_border_stddev", d.neuralMinBorderStddev)
            ).clamped()
        }
    }
}

data class OCRPolicyParams(
    val trailingGapRatio: Double = 1.15,
    val trailingAspectRatio: Double = 3.20,
    val trailingNarrowRatio: Double = 0.28,
    val trailingMaxConfidence: Double = 0.72,
    val fragmentTiltRad: Double = 0.34,
    val fragmentShortLatinHeight: Double = 0.045,
    val fragmentMinConfidence: Double = 0.42,
    val sceneKeywords: Map<String, List<String>> = DEFAULT_KEYWORDS
) {
    fun clamped(): OCRPolicyParams {
        val merged = linkedMapOf<String, List<String>>()
        for ((sceneKey, coreWords) in DEFAULT_KEYWORDS) {
            val list = coreWords.toMutableList()
            val seen = coreWords.toMutableSet()
            sceneKeywords[sceneKey].orEmpty().forEach { raw ->
                val w = raw.trim()
                val lower = w.lowercase()
                if (w.length in 2..12 &&
                    !lower.contains("http://") &&
                    !lower.contains("https://") &&
                    !lower.contains("sk-") &&
                    seen.add(w) &&
                    list.size < 20
                ) {
                    list.add(w)
                }
            }
            merged[sceneKey] = list
        }
        return OCRPolicyParams(
            trailingGapRatio = trailingGapRatio.coerceIn(0.80, 2.00),
            trailingAspectRatio = trailingAspectRatio.coerceIn(2.20, 5.00),
            trailingNarrowRatio = trailingNarrowRatio.coerceIn(0.15, 0.50),
            trailingMaxConfidence = trailingMaxConfidence.coerceIn(0.45, 0.90),
            fragmentTiltRad = fragmentTiltRad.coerceIn(0.20, 0.65),
            fragmentShortLatinHeight = fragmentShortLatinHeight.coerceIn(0.02, 0.09),
            fragmentMinConfidence = fragmentMinConfidence.coerceIn(0.25, 0.65),
            sceneKeywords = merged
        )
    }

    fun toJson(): JSONObject = JSONObject().apply {
        put("trailing_gap_ratio", trailingGapRatio)
        put("trailing_aspect_ratio", trailingAspectRatio)
        put("trailing_narrow_ratio", trailingNarrowRatio)
        put("trailing_max_confidence", trailingMaxConfidence)
        put("fragment_tilt_rad", fragmentTiltRad)
        put("fragment_short_latin_height", fragmentShortLatinHeight)
        put("fragment_min_confidence", fragmentMinConfidence)
        val kwObj = JSONObject()
        sceneKeywords.forEach { (k, v) -> kwObj.put(k, JSONArray(v)) }
        put("scene_keywords", kwObj)
    }

    companion object {
        val DEFAULT_KEYWORDS: Map<String, List<String>> = mapOf(
            "receipt" to listOf("收银员", "实付金额", "找零", "交易流水", "小票编号"),
            "curved_pack" to listOf("净含量", "配料表", "营养成分表", "瓶身"),
            "embossed" to listOf("钢印", "压印编号", "浮雕"),
            "signage" to listOf("营业时间", "欢迎光临", "门店招牌")
        )

        val DEFAULT = OCRPolicyParams()

        fun fromJson(obj: JSONObject): OCRPolicyParams {
            fun optFinite(key: String, fallback: Double): Double {
                val v = obj.optDouble(key, Double.NaN)
                return if (v.isNaN() || v.isInfinite()) fallback else v
            }
            val kwMap = mutableMapOf<String, List<String>>()
            val kwObj = obj.optJSONObject("scene_keywords")
            if (kwObj != null) {
                val it = kwObj.keys()
                while (it.hasNext()) {
                    val k = it.next()
                    val arr = kwObj.optJSONArray(k) ?: continue
                    val list = mutableListOf<String>()
                    for (i in 0 until arr.length()) {
                        val s = arr.optString(i, "").trim()
                        if (s.isNotEmpty()) list.add(s)
                    }
                    kwMap[k] = list
                }
            }
            return OCRPolicyParams(
                trailingGapRatio = optFinite("trailing_gap_ratio", DEFAULT.trailingGapRatio),
                trailingAspectRatio = optFinite("trailing_aspect_ratio", DEFAULT.trailingAspectRatio),
                trailingNarrowRatio = optFinite("trailing_narrow_ratio", DEFAULT.trailingNarrowRatio),
                trailingMaxConfidence = optFinite("trailing_max_confidence", DEFAULT.trailingMaxConfidence),
                fragmentTiltRad = optFinite("fragment_tilt_rad", DEFAULT.fragmentTiltRad),
                fragmentShortLatinHeight = optFinite("fragment_short_latin_height", DEFAULT.fragmentShortLatinHeight),
                fragmentMinConfidence = optFinite("fragment_min_confidence", DEFAULT.fragmentMinConfidence),
                sceneKeywords = kwMap.ifEmpty { DEFAULT_KEYWORDS }
            ).clamped()
        }
    }
}

data class DocScanPolicyParams(
    val edgeMinConfidence: Double = 0.50,
    val rectMinConfidence: Double = 0.55,
    val enhanceEv: Double = 0.22,
    val enhanceShadow: Double = 0.70,
    val enhanceContrast: Double = 1.16,
    val enhanceSharpness: Double = 0.45,
    val bwBrightness: Double = 0.10,
    val bwContrast: Double = 2.10,
    val bwSharpness: Double = 0.60,
    val blurLaplacianThreshold: Double = 65.0,
    val darkLumaThreshold: Double = 55.0,
    val overexposedRatioThreshold: Double = 0.28
) {
    fun clamped(): DocScanPolicyParams = DocScanPolicyParams(
        edgeMinConfidence = edgeMinConfidence.coerceIn(0.30, 0.80),
        rectMinConfidence = rectMinConfidence.coerceIn(0.35, 0.85),
        enhanceEv = enhanceEv.coerceIn(-0.10, 0.55),
        enhanceShadow = enhanceShadow.coerceIn(0.20, 1.00),
        enhanceContrast = enhanceContrast.coerceIn(1.00, 1.50),
        enhanceSharpness = enhanceSharpness.coerceIn(0.10, 0.90),
        bwBrightness = bwBrightness.coerceIn(-0.10, 0.30),
        bwContrast = bwContrast.coerceIn(1.40, 2.80),
        bwSharpness = bwSharpness.coerceIn(0.10, 1.00),
        blurLaplacianThreshold = blurLaplacianThreshold.coerceIn(25.0, 160.0),
        darkLumaThreshold = darkLumaThreshold.coerceIn(30.0, 95.0),
        overexposedRatioThreshold = overexposedRatioThreshold.coerceIn(0.12, 0.55)
    )

    fun toJson(): JSONObject = JSONObject().apply {
        put("edge_min_confidence", edgeMinConfidence)
        put("rect_min_confidence", rectMinConfidence)
        put("enhance_ev", enhanceEv)
        put("enhance_shadow", enhanceShadow)
        put("enhance_contrast", enhanceContrast)
        put("enhance_sharpness", enhanceSharpness)
        put("bw_brightness", bwBrightness)
        put("bw_contrast", bwContrast)
        put("bw_sharpness", bwSharpness)
        put("blur_laplacian_threshold", blurLaplacianThreshold)
        put("dark_luma_threshold", darkLumaThreshold)
        put("overexposed_ratio_threshold", overexposedRatioThreshold)
    }

    companion object {
        val DEFAULT = DocScanPolicyParams()

        fun fromJson(obj: JSONObject): DocScanPolicyParams {
            fun optFinite(key: String, fallback: Double): Double {
                val v = obj.optDouble(key, Double.NaN)
                return if (v.isNaN() || v.isInfinite()) fallback else v
            }
            return DocScanPolicyParams(
                edgeMinConfidence = optFinite("edge_min_confidence", DEFAULT.edgeMinConfidence),
                rectMinConfidence = optFinite("rect_min_confidence", DEFAULT.rectMinConfidence),
                enhanceEv = optFinite("enhance_ev", DEFAULT.enhanceEv),
                enhanceShadow = optFinite("enhance_shadow", DEFAULT.enhanceShadow),
                enhanceContrast = optFinite("enhance_contrast", DEFAULT.enhanceContrast),
                enhanceSharpness = optFinite("enhance_sharpness", DEFAULT.enhanceSharpness),
                bwBrightness = optFinite("bw_brightness", DEFAULT.bwBrightness),
                bwContrast = optFinite("bw_contrast", DEFAULT.bwContrast),
                bwSharpness = optFinite("bw_sharpness", DEFAULT.bwSharpness),
                blurLaplacianThreshold = optFinite("blur_laplacian_threshold", DEFAULT.blurLaplacianThreshold),
                darkLumaThreshold = optFinite("dark_luma_threshold", DEFAULT.darkLumaThreshold),
                overexposedRatioThreshold = optFinite("overexposed_ratio_threshold", DEFAULT.overexposedRatioThreshold)
            ).clamped()
        }
    }
}

data class SceneAgentPolicy(
    val promptTemplate: String,
    val cropMarginRatio: Double,
    val featherRatio: Double,
    val recommendedModels: List<String>,
    val timeoutSeconds: Int,
    val localParams: LocalRenderParams? = null
) {
    fun resolvedLocalParams(scene: EvalSceneTag): LocalRenderParams =
        (localParams ?: LocalRenderParams.defaultFor(scene)).clamped()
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
        localParams?.let { put("local_params", it.clamped().toJson()) }
    }

    companion object {
        fun fromJson(obj: JSONObject, sceneHint: EvalSceneTag = EvalSceneTag.DOCUMENT): SceneAgentPolicy? {
            val modelsArr = obj.optJSONArray("recommended_models")
            val models = buildList {
                if (modelsArr != null) {
                    for (i in 0 until modelsArr.length()) {
                        val m = modelsArr.optString(i).trim()
                        if (m.isNotEmpty()) add(m)
                    }
                }
            }
            val parsedLocal = obj.optJSONObject("local_params")?.let {
                LocalRenderParams.fromJson(it, sceneHint)
            }
            val policy = SceneAgentPolicy(
                promptTemplate = obj.optString("prompt_template", ""),
                cropMarginRatio = obj.optDouble("crop_margin_ratio", Double.NaN),
                featherRatio = obj.optDouble("feather_ratio", Double.NaN),
                recommendedModels = models,
                timeoutSeconds = obj.optInt("timeout_seconds", -1),
                localParams = parsedLocal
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
            EvalSceneTag.OCR_POST -> SceneAgentPolicy(
                promptTemplate = "优化本机 OCR 行尾伪字清洗、散碎字过滤与场景关键词路由参数。",
                cropMarginRatio = 0.40,
                featherRatio = 0.10,
                recommendedModels = emptyList(),
                timeoutSeconds = 35
            )
            EvalSceneTag.DOC_SCAN -> SceneAgentPolicy(
                promptTemplate = "优化文档与证件扫描切边置信度、增强/黑白滤镜参数与清晰度校验阈值。",
                cropMarginRatio = 0.33,
                featherRatio = 0.10,
                recommendedModels = emptyList(),
                timeoutSeconds = 40
            )
        }
    }
}

data class CachedAgentPolicy(
    val version: String,
    val rolloutStage: String,
    val minClientVersion: String,
    val scenes: Map<String, SceneAgentPolicy>,
    val ocrParams: OCRPolicyParams? = null,
    val docParams: DocScanPolicyParams? = null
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

    fun localParams(scene: EvalSceneTag): LocalRenderParams =
        policy(scene).resolvedLocalParams(scene)

    fun ocrParams(): OCRPolicyParams {
        if (prefs.getString("policy_owner", null) != owner()) return OCRPolicyParams.DEFAULT
        return (_activePolicy.value?.ocrParams ?: OCRPolicyParams.DEFAULT).clamped()
    }

    fun docParams(): DocScanPolicyParams {
        if (prefs.getString("policy_owner", null) != owner()) return DocScanPolicyParams.DEFAULT
        return (_activePolicy.value?.docParams ?: DocScanPolicyParams.DEFAULT).clamped()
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
            val sceneEnum = EvalSceneTag.fromRaw(tag) ?: EvalSceneTag.DOCUMENT
            val parsed = SceneAgentPolicy.fromJson(sceneObj, sceneEnum) ?: continue
            validScenes[tag] = parsed
        }
        if (validScenes.isEmpty()) return null
        val ocrObj = policyObj.optJSONObject("ocr_params")
        val parsedOcr = ocrObj?.let { OCRPolicyParams.fromJson(it) }
        val docObj = policyObj.optJSONObject("doc_params")
        val parsedDoc = docObj?.let { DocScanPolicyParams.fromJson(it) }
        CachedAgentPolicy(
            version = version,
            rolloutStage = stage,
            minClientVersion = root.optString("min_client_version", "1.5.0"),
            scenes = validScenes,
            ocrParams = parsedOcr,
            docParams = parsedDoc
        )
    }.getOrNull()

    private fun saveCached(policy: CachedAgentPolicy, user: String) {
        val scenesObj = JSONObject()
        policy.scenes.forEach { (k, v) -> scenesObj.put(k, v.toJson()) }
        val policyJsonObj = JSONObject().put("scenes", scenesObj)
        policy.ocrParams?.let { policyJsonObj.put("ocr_params", it.clamped().toJson()) }
        policy.docParams?.let { policyJsonObj.put("doc_params", it.clamped().toJson()) }
        val root = JSONObject().apply {
            put("version", policy.version)
            put("rollout_stage", policy.rolloutStage)
            put("min_client_version", policy.minClientVersion)
            put("policy_json", policyJsonObj)
        }
        prefs.edit().putString("policy_owner", user).putLong("last_fetch_ms", System.currentTimeMillis())
            .putString("cached_policy_json", root.toString()).apply()
    }

    private fun loadCached(): CachedAgentPolicy? {
        if (prefs.getString("policy_owner", null) != owner()) return null
        val raw = prefs.getString("cached_policy_json", null) ?: return null
        return parseAndValidate(raw)
    }

    // V0.7.5: Case memory retrieval with cache_epoch invalidation & safe fallback.
    private data class CachedMemoryEntry(
        val owner: String,
        val epoch: Long,
        val fetchedAtMs: Long,
        val items: List<RetrievedCaseMemory>
    )

    private val memoryCache = mutableMapOf<String, CachedMemoryEntry>()
    private val lastKnownEpoch = mutableMapOf<String, Long>()

    @Synchronized
    fun invalidateMemoryCache() {
        memoryCache.clear()
        lastKnownEpoch.clear()
    }

    suspend fun retrieveMemories(
        scene: EvalSceneTag,
        userInstruction: String,
        limit: Int = 3
    ): List<RetrievedCaseMemory> = withContext(Dispatchers.IO) {
        if (scene == EvalSceneTag.PHOTO_LOCAL) return@withContext emptyList()
        val agent = if (scene.isPhoto) "photo" else "text"
        val user = owner()
        val cacheKey = "$user|$agent|${scene.rawValue}|${userInstruction.take(40)}"
        synchronized(this@AgentPolicyStore) {
            val cached = memoryCache[cacheKey]
            val knownEpoch = lastKnownEpoch[agent] ?: cached?.epoch
            if (cached != null &&
                cached.owner == user &&
                System.currentTimeMillis() - cached.fetchedAtMs < 90_000L &&
                knownEpoch == cached.epoch
            ) {
                return@withContext cached.items
            }
        }

        val payload = JSONObject().apply {
            put("p_agent", agent)
            put("p_scene", scene.rawValue)
            put("p_query", userInstruction.take(200))
            put("p_limit", limit.coerceIn(1, 5))
        }
        fun execute(bearerToken: String?): Pair<Int, String> {
            val conn = (URL("${AuthManager.DEFAULT_SUPABASE_URL}/rest/v1/rpc/snapocr_retrieve_memories")
                .openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = 2500
                readTimeout = 2500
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

        runCatching {
            val token = account.currentAccessToken()
            var (code, body) = execute(token)
            if (code !in 200..299 && !token.isNullOrBlank()) {
                val fallback = execute(null)
                code = fallback.first
                body = fallback.second
            }
            if (user != owner() || code !in 200..299) return@withContext emptyList()
            val root = JSONObject(body)
            val enabled = root.optBoolean("enabled", false)
            val epoch = root.optLong("cache_epoch", 1L)
            synchronized(this@AgentPolicyStore) {
                val prev = lastKnownEpoch[agent]
                if (prev != null && prev != epoch) {
                    memoryCache.keys.removeAll { it.contains("|$agent|") }
                }
                lastKnownEpoch[agent] = epoch
                if (!enabled) {
                    memoryCache.keys.removeAll { it.contains("|$agent|") }
                    return@withContext emptyList()
                }
            }
            val arr = root.optJSONArray("items") ?: JSONArray()
            val items = buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val mem = RetrievedCaseMemory(
                        id = o.optString("id"),
                        scene = o.optString("scene"),
                        title = o.optString("title"),
                        lesson = o.optString("lesson"),
                        avoidPitfall = o.optString("avoid_pitfall"),
                        score = o.optDouble("score", 0.0)
                    )
                    if (mem.isSafe) add(mem)
                }
            }
            synchronized(this@AgentPolicyStore) {
                memoryCache[cacheKey] = CachedMemoryEntry(user, epoch, System.currentTimeMillis(), items)
            }
            items
        }.getOrDefault(emptyList())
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

        fun latestLocalParams(scene: EvalSceneTag): LocalRenderParams =
            instance?.localParams(scene) ?: LocalRenderParams.defaultFor(scene)

        fun latestOcrParams(): OCRPolicyParams =
            instance?.ocrParams() ?: OCRPolicyParams.DEFAULT

        fun latestDocParams(): DocScanPolicyParams =
            instance?.docParams() ?: DocScanPolicyParams.DEFAULT

        fun invalidateAllMemoryCaches() {
            instance?.invalidateMemoryCache()
        }

        suspend fun retrieveLatestMemories(scene: EvalSceneTag, userInstruction: String, limit: Int = 3): List<RetrievedCaseMemory> =
            instance?.retrieveMemories(scene, userInstruction, limit) ?: emptyList()

        fun composePromptWithMemories(
            basePrompt: String,
            userInstruction: String,
            memories: List<RetrievedCaseMemory>
        ): String {
            val base = basePrompt.trim()
            if (memories.isEmpty()) return base
            val conflictPairs = listOf(
                listOf("换背景", "更换背景", "替换背景", "背景换成") to listOf("保留原背景", "不改背景", "背景保持不变"),
                listOf("消除", "去掉", "删除", "移除") to listOf("保留全部主体", "不要删除任何元素"),
                listOf("调暖", "暖色调") to listOf("保持冷色调", "不要调暖"),
                listOf("调冷", "冷色调") to listOf("保持暖色调", "不要调冷")
            )
            val lowUser = userInstruction.lowercase()
            val lines = mutableListOf<String>()
            var total = 0
            for (item in memories.take(3)) {
                if (!item.isSafe) continue
                val lesson = item.lesson.trim()
                if (lesson.isEmpty()) continue
                val lowLesson = lesson.lowercase()
                val conflict = conflictPairs.any { (uCues, mCues) ->
                    uCues.any { lowUser.contains(it) } && mCues.any { lowLesson.contains(it) }
                }
                if (conflict) continue
                val clipped = lesson.take(120)
                if (total + clipped.length > 240) break
                lines.add("- $clipped")
                total += clipped.length
            }
            if (lines.isEmpty()) return base
            val block = "【历史经验参考（仅作辅助，若与当前用户指令冲突以当前用户指令为准）】\n" + lines.joinToString("\n")
            return if (base.isEmpty()) block else "$base\n$block"
        }
    }
}

data class RetrievedCaseMemory(
    val id: String,
    val scene: String,
    val title: String,
    val lesson: String,
    val avoidPitfall: String,
    val score: Double
) {
    val isSafe: Boolean
        get() {
            val low = (lesson + " " + avoidPitfall).lowercase()
            return lesson.trim().isNotEmpty() &&
                lesson.length <= 260 &&
                !low.contains("http://") &&
                !low.contains("https://") &&
                !low.contains("sk-")
        }
}
