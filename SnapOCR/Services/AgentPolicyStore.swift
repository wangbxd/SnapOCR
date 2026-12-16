import Combine
import Foundation

enum EvalSceneTag: String, CaseIterable, Identifiable, Codable {
    case document = "document"
    case embossed = "embossed"
    case curvedPack = "curved_pack"
    case receipt = "receipt"
    case signage = "signage"
    case translation = "translation"
    case ocrPost = "ocr_post"
    case photoRemove = "photo_remove"
    case photoReplace = "photo_replace"
    case photoBackground = "photo_background"
    case photoGlobal = "photo_global"
    case photoLocal = "photo_local"
    case docScan = "doc_scan"

    static let textScenes: [EvalSceneTag] = [.document, .embossed, .curvedPack, .receipt, .signage]

    // Only use existing OCR. Conflicting signals stay on the document baseline.
    static func inferTextScene(_ text: String, keywords: [String: [String]]? = nil) -> EvalSceneTag {
        let map = keywords ?? AgentPolicyStore.currentOCRParamsSnapshot().sceneKeywords
        let ordered: [EvalSceneTag] = [.receipt, .curvedPack, .embossed, .signage]
        let matches = ordered.filter { tag in
            let words = map[tag.rawValue] ?? OCRPolicyParams.defaultKeywords[tag.rawValue] ?? []
            return words.contains { text.contains($0) }
        }
        return matches.count == 1 ? matches[0] : .document
    }

    var isPhoto: Bool { rawValue.hasPrefix("photo_") }

    var photoPrompt: String {
        switch self {
        case .photoRemove: return "清除目标及残影，延续周围纹理、光照和透视。"
        case .photoReplace: return "按要求替换目标，保持比例、阴影和边缘自然。"
        case .photoBackground: return "保护主体边缘、细节和标识，保持背景光影协调。"
        case .photoGlobal: return "基于当前版本继续编辑，保留此前已完成的修改及未指定内容。"
        case .photoLocal: return "保留用户已确认的本地调整。"
        default: return ""
        }
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .document: return "白底文档"
        case .embossed: return "塑料/金属浮雕"
        case .curvedPack: return "曲面包装"
        case .receipt: return "小票/票据"
        case .signage: return "招牌/艺术字"
        case .translation: return "全图无痕译图"
        case .ocrPost: return "OCR 后处理"
        case .photoRemove: return "图片消除"
        case .photoReplace: return "局部替换"
        case .photoBackground: return "更换背景"
        case .photoGlobal: return "整图精修"
        case .photoLocal: return "本地修图/消除笔"
        case .docScan: return "文档/证件扫描"
        }
    }
}

struct LocalRenderParams: Codable, Equatable {
    var bgSampleMarginPx: Int
    var featherRatio: Double
    var noiseMatchStrength: Double
    var softBlurRadius: Double
    var lightingBlendStrength: Double
    var fontScaleBias: Double
    var patchSizePx: Int
    var patchSearchRadiusPx: Int
    var patchIterations: Int
    var texturePatchmatchStddev: Double
    var inkWeightSemibold: Double
    var inkWeightHeavy: Double
    var neuralMinMaskAreaRatio: Double
    var neuralMinBorderStddev: Double

    enum CodingKeys: String, CodingKey {
        case bgSampleMarginPx = "bg_sample_margin_px"
        case featherRatio = "feather_ratio"
        case noiseMatchStrength = "noise_match_strength"
        case softBlurRadius = "soft_blur_radius"
        case lightingBlendStrength = "lighting_blend_strength"
        case fontScaleBias = "font_scale_bias"
        case patchSizePx = "patch_size_px"
        case patchSearchRadiusPx = "patch_search_radius_px"
        case patchIterations = "patch_iterations"
        case texturePatchmatchStddev = "texture_patchmatch_stddev"
        case inkWeightSemibold = "ink_weight_semibold"
        case inkWeightHeavy = "ink_weight_heavy"
        case neuralMinMaskAreaRatio = "neural_min_mask_area_ratio"
        case neuralMinBorderStddev = "neural_min_border_stddev"
    }

    init(
        bgSampleMarginPx: Int,
        featherRatio: Double,
        noiseMatchStrength: Double,
        softBlurRadius: Double,
        lightingBlendStrength: Double,
        fontScaleBias: Double,
        patchSizePx: Int,
        patchSearchRadiusPx: Int,
        patchIterations: Int,
        texturePatchmatchStddev: Double = 18.0,
        inkWeightSemibold: Double = 0.27,
        inkWeightHeavy: Double = 0.43,
        neuralMinMaskAreaRatio: Double = 0.03,
        neuralMinBorderStddev: Double = 24.0
    ) {
        self.bgSampleMarginPx = bgSampleMarginPx
        self.featherRatio = featherRatio
        self.noiseMatchStrength = noiseMatchStrength
        self.softBlurRadius = softBlurRadius
        self.lightingBlendStrength = lightingBlendStrength
        self.fontScaleBias = fontScaleBias
        self.patchSizePx = patchSizePx
        self.patchSearchRadiusPx = patchSearchRadiusPx
        self.patchIterations = patchIterations
        self.texturePatchmatchStddev = texturePatchmatchStddev
        self.inkWeightSemibold = inkWeightSemibold
        self.inkWeightHeavy = inkWeightHeavy
        self.neuralMinMaskAreaRatio = neuralMinMaskAreaRatio
        self.neuralMinBorderStddev = neuralMinBorderStddev
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = LocalRenderParams.defaultParams(for: .document)
        self.bgSampleMarginPx = try container.decodeIfPresent(Int.self, forKey: .bgSampleMarginPx) ?? fallback.bgSampleMarginPx
        self.featherRatio = try container.decodeIfPresent(Double.self, forKey: .featherRatio) ?? fallback.featherRatio
        self.noiseMatchStrength = try container.decodeIfPresent(Double.self, forKey: .noiseMatchStrength) ?? fallback.noiseMatchStrength
        self.softBlurRadius = try container.decodeIfPresent(Double.self, forKey: .softBlurRadius) ?? fallback.softBlurRadius
        self.lightingBlendStrength = try container.decodeIfPresent(Double.self, forKey: .lightingBlendStrength) ?? fallback.lightingBlendStrength
        self.fontScaleBias = try container.decodeIfPresent(Double.self, forKey: .fontScaleBias) ?? fallback.fontScaleBias
        self.patchSizePx = try container.decodeIfPresent(Int.self, forKey: .patchSizePx) ?? fallback.patchSizePx
        self.patchSearchRadiusPx = try container.decodeIfPresent(Int.self, forKey: .patchSearchRadiusPx) ?? fallback.patchSearchRadiusPx
        self.patchIterations = try container.decodeIfPresent(Int.self, forKey: .patchIterations) ?? fallback.patchIterations
        self.texturePatchmatchStddev = try container.decodeIfPresent(Double.self, forKey: .texturePatchmatchStddev) ?? fallback.texturePatchmatchStddev
        self.inkWeightSemibold = try container.decodeIfPresent(Double.self, forKey: .inkWeightSemibold) ?? fallback.inkWeightSemibold
        self.inkWeightHeavy = try container.decodeIfPresent(Double.self, forKey: .inkWeightHeavy) ?? fallback.inkWeightHeavy
        self.neuralMinMaskAreaRatio = try container.decodeIfPresent(Double.self, forKey: .neuralMinMaskAreaRatio) ?? fallback.neuralMinMaskAreaRatio
        self.neuralMinBorderStddev = try container.decodeIfPresent(Double.self, forKey: .neuralMinBorderStddev) ?? fallback.neuralMinBorderStddev
    }

    static func defaultParams(for scene: EvalSceneTag) -> LocalRenderParams {
        switch scene {
        case .document, .receipt, .translation, .ocrPost:
            return LocalRenderParams(
                bgSampleMarginPx: 5,
                featherRatio: 0.10,
                noiseMatchStrength: 0.20,
                softBlurRadius: 0.15,
                lightingBlendStrength: 0.25,
                fontScaleBias: 1.00,
                patchSizePx: 7,
                patchSearchRadiusPx: 32,
                patchIterations: 2
            )
        case .curvedPack, .embossed:
            return LocalRenderParams(
                bgSampleMarginPx: 8,
                featherRatio: 0.18,
                noiseMatchStrength: 0.60,
                softBlurRadius: 0.45,
                lightingBlendStrength: 0.70,
                fontScaleBias: 0.98,
                patchSizePx: 9,
                patchSearchRadiusPx: 56,
                patchIterations: 3
            )
        case .signage:
            return LocalRenderParams(
                bgSampleMarginPx: 10,
                featherRatio: 0.16,
                noiseMatchStrength: 0.45,
                softBlurRadius: 0.35,
                lightingBlendStrength: 0.55,
                fontScaleBias: 1.02,
                patchSizePx: 11,
                patchSearchRadiusPx: 64,
                patchIterations: 3
            )
        case .photoLocal, .photoRemove, .photoReplace, .photoBackground, .photoGlobal, .docScan:
            return LocalRenderParams(
                bgSampleMarginPx: 8,
                featherRatio: 0.20,
                noiseMatchStrength: 0.50,
                softBlurRadius: 0.25,
                lightingBlendStrength: 0.00,
                fontScaleBias: 1.00,
                patchSizePx: 9,
                patchSearchRadiusPx: 56,
                patchIterations: 3
            )
        }
    }

    func clamped() -> LocalRenderParams {
        var patchSize = max(5, min(15, patchSizePx))
        if patchSize % 2 == 0 {
            patchSize = min(15, patchSize + 1)
        }
        let semibold = max(0.18, min(0.38, inkWeightSemibold))
        let heavy = max(max(0.34, semibold + 0.06), min(0.54, inkWeightHeavy))
        return LocalRenderParams(
            bgSampleMarginPx: max(2, min(20, bgSampleMarginPx)),
            featherRatio: max(0.0, min(0.35, featherRatio)),
            noiseMatchStrength: max(0.0, min(1.0, noiseMatchStrength)),
            softBlurRadius: max(0.0, min(1.5, softBlurRadius)),
            lightingBlendStrength: max(0.0, min(1.0, lightingBlendStrength)),
            fontScaleBias: max(0.85, min(1.15, fontScaleBias)),
            patchSizePx: patchSize,
            patchSearchRadiusPx: max(16, min(96, patchSearchRadiusPx)),
            patchIterations: max(1, min(5, patchIterations)),
            texturePatchmatchStddev: max(10.0, min(35.0, texturePatchmatchStddev)),
            inkWeightSemibold: semibold,
            inkWeightHeavy: heavy,
            neuralMinMaskAreaRatio: max(0.005, min(0.25, neuralMinMaskAreaRatio)),
            neuralMinBorderStddev: max(10.0, min(45.0, neuralMinBorderStddev))
        )
    }
}

struct OCRPolicyParams: Codable, Equatable {
    var trailingGapRatio: Double
    var trailingAspectRatio: Double
    var trailingNarrowRatio: Double
    var trailingMaxConfidence: Double
    var fragmentTiltRad: Double
    var fragmentShortLatinHeight: Double
    var fragmentMinConfidence: Double
    var sceneKeywords: [String: [String]]

    enum CodingKeys: String, CodingKey {
        case trailingGapRatio = "trailing_gap_ratio"
        case trailingAspectRatio = "trailing_aspect_ratio"
        case trailingNarrowRatio = "trailing_narrow_ratio"
        case trailingMaxConfidence = "trailing_max_confidence"
        case fragmentTiltRad = "fragment_tilt_rad"
        case fragmentShortLatinHeight = "fragment_short_latin_height"
        case fragmentMinConfidence = "fragment_min_confidence"
        case sceneKeywords = "scene_keywords"
    }

    static let defaultKeywords: [String: [String]] = [
        "receipt": ["收银员", "实付金额", "找零", "交易流水", "小票编号"],
        "curved_pack": ["净含量", "配料表", "营养成分表", "瓶身"],
        "embossed": ["钢印", "压印编号", "浮雕"],
        "signage": ["营业时间", "欢迎光临", "门店招牌"]
    ]

    static let defaultParams = OCRPolicyParams(
        trailingGapRatio: 1.15,
        trailingAspectRatio: 3.20,
        trailingNarrowRatio: 0.28,
        trailingMaxConfidence: 0.72,
        fragmentTiltRad: 0.34,
        fragmentShortLatinHeight: 0.045,
        fragmentMinConfidence: 0.42,
        sceneKeywords: defaultKeywords
    )

    init(
        trailingGapRatio: Double = 1.15,
        trailingAspectRatio: Double = 3.20,
        trailingNarrowRatio: Double = 0.28,
        trailingMaxConfidence: Double = 0.72,
        fragmentTiltRad: Double = 0.34,
        fragmentShortLatinHeight: Double = 0.045,
        fragmentMinConfidence: Double = 0.42,
        sceneKeywords: [String: [String]] = defaultKeywords
    ) {
        self.trailingGapRatio = trailingGapRatio
        self.trailingAspectRatio = trailingAspectRatio
        self.trailingNarrowRatio = trailingNarrowRatio
        self.trailingMaxConfidence = trailingMaxConfidence
        self.fragmentTiltRad = fragmentTiltRad
        self.fragmentShortLatinHeight = fragmentShortLatinHeight
        self.fragmentMinConfidence = fragmentMinConfidence
        self.sceneKeywords = sceneKeywords
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OCRPolicyParams.defaultParams
        self.trailingGapRatio = try c.decodeIfPresent(Double.self, forKey: .trailingGapRatio) ?? d.trailingGapRatio
        self.trailingAspectRatio = try c.decodeIfPresent(Double.self, forKey: .trailingAspectRatio) ?? d.trailingAspectRatio
        self.trailingNarrowRatio = try c.decodeIfPresent(Double.self, forKey: .trailingNarrowRatio) ?? d.trailingNarrowRatio
        self.trailingMaxConfidence = try c.decodeIfPresent(Double.self, forKey: .trailingMaxConfidence) ?? d.trailingMaxConfidence
        self.fragmentTiltRad = try c.decodeIfPresent(Double.self, forKey: .fragmentTiltRad) ?? d.fragmentTiltRad
        self.fragmentShortLatinHeight = try c.decodeIfPresent(Double.self, forKey: .fragmentShortLatinHeight) ?? d.fragmentShortLatinHeight
        self.fragmentMinConfidence = try c.decodeIfPresent(Double.self, forKey: .fragmentMinConfidence) ?? d.fragmentMinConfidence
        self.sceneKeywords = try c.decodeIfPresent([String: [String]].self, forKey: .sceneKeywords) ?? d.sceneKeywords
    }

    func clamped() -> OCRPolicyParams {
        var merged: [String: [String]] = [:]
        for (sceneKey, coreWords) in OCRPolicyParams.defaultKeywords {
            var list = coreWords
            var seen = Set(coreWords)
            if let remoteWords = sceneKeywords[sceneKey] {
                for raw in remoteWords {
                    let w = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lower = w.lowercased()
                    guard w.count >= 2, w.count <= 12,
                          !lower.contains("http://"), !lower.contains("https://"),
                          !lower.contains("sk-"), !seen.contains(w) else { continue }
                    seen.insert(w)
                    list.append(w)
                    if list.count >= 20 { break }
                }
            }
            merged[sceneKey] = list
        }
        return OCRPolicyParams(
            trailingGapRatio: max(0.80, min(2.00, trailingGapRatio)),
            trailingAspectRatio: max(2.20, min(5.00, trailingAspectRatio)),
            trailingNarrowRatio: max(0.15, min(0.50, trailingNarrowRatio)),
            trailingMaxConfidence: max(0.45, min(0.90, trailingMaxConfidence)),
            fragmentTiltRad: max(0.20, min(0.65, fragmentTiltRad)),
            fragmentShortLatinHeight: max(0.02, min(0.09, fragmentShortLatinHeight)),
            fragmentMinConfidence: max(0.25, min(0.65, fragmentMinConfidence)),
            sceneKeywords: merged
        )
    }
}

struct DocScanPolicyParams: Codable, Equatable {
    var edgeMinConfidence: Double
    var rectMinConfidence: Double
    var enhanceEv: Double
    var enhanceShadow: Double
    var enhanceContrast: Double
    var enhanceSharpness: Double
    var bwBrightness: Double
    var bwContrast: Double
    var bwSharpness: Double
    var blurLaplacianThreshold: Double
    var darkLumaThreshold: Double
    var overexposedRatioThreshold: Double

    enum CodingKeys: String, CodingKey {
        case edgeMinConfidence = "edge_min_confidence"
        case rectMinConfidence = "rect_min_confidence"
        case enhanceEv = "enhance_ev"
        case enhanceShadow = "enhance_shadow"
        case enhanceContrast = "enhance_contrast"
        case enhanceSharpness = "enhance_sharpness"
        case bwBrightness = "bw_brightness"
        case bwContrast = "bw_contrast"
        case bwSharpness = "bw_sharpness"
        case blurLaplacianThreshold = "blur_laplacian_threshold"
        case darkLumaThreshold = "dark_luma_threshold"
        case overexposedRatioThreshold = "overexposed_ratio_threshold"
    }

    static let defaultParams = DocScanPolicyParams(
        edgeMinConfidence: 0.50,
        rectMinConfidence: 0.55,
        enhanceEv: 0.22,
        enhanceShadow: 0.70,
        enhanceContrast: 1.16,
        enhanceSharpness: 0.45,
        bwBrightness: 0.10,
        bwContrast: 2.10,
        bwSharpness: 0.60,
        blurLaplacianThreshold: 65.0,
        darkLumaThreshold: 55.0,
        overexposedRatioThreshold: 0.28
    )

    init(
        edgeMinConfidence: Double = 0.50,
        rectMinConfidence: Double = 0.55,
        enhanceEv: Double = 0.22,
        enhanceShadow: Double = 0.70,
        enhanceContrast: Double = 1.16,
        enhanceSharpness: Double = 0.45,
        bwBrightness: Double = 0.10,
        bwContrast: Double = 2.10,
        bwSharpness: Double = 0.60,
        blurLaplacianThreshold: Double = 65.0,
        darkLumaThreshold: Double = 55.0,
        overexposedRatioThreshold: Double = 0.28
    ) {
        self.edgeMinConfidence = edgeMinConfidence
        self.rectMinConfidence = rectMinConfidence
        self.enhanceEv = enhanceEv
        self.enhanceShadow = enhanceShadow
        self.enhanceContrast = enhanceContrast
        self.enhanceSharpness = enhanceSharpness
        self.bwBrightness = bwBrightness
        self.bwContrast = bwContrast
        self.bwSharpness = bwSharpness
        self.blurLaplacianThreshold = blurLaplacianThreshold
        self.darkLumaThreshold = darkLumaThreshold
        self.overexposedRatioThreshold = overexposedRatioThreshold
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DocScanPolicyParams.defaultParams
        self.edgeMinConfidence = try c.decodeIfPresent(Double.self, forKey: .edgeMinConfidence) ?? d.edgeMinConfidence
        self.rectMinConfidence = try c.decodeIfPresent(Double.self, forKey: .rectMinConfidence) ?? d.rectMinConfidence
        self.enhanceEv = try c.decodeIfPresent(Double.self, forKey: .enhanceEv) ?? d.enhanceEv
        self.enhanceShadow = try c.decodeIfPresent(Double.self, forKey: .enhanceShadow) ?? d.enhanceShadow
        self.enhanceContrast = try c.decodeIfPresent(Double.self, forKey: .enhanceContrast) ?? d.enhanceContrast
        self.enhanceSharpness = try c.decodeIfPresent(Double.self, forKey: .enhanceSharpness) ?? d.enhanceSharpness
        self.bwBrightness = try c.decodeIfPresent(Double.self, forKey: .bwBrightness) ?? d.bwBrightness
        self.bwContrast = try c.decodeIfPresent(Double.self, forKey: .bwContrast) ?? d.bwContrast
        self.bwSharpness = try c.decodeIfPresent(Double.self, forKey: .bwSharpness) ?? d.bwSharpness
        self.blurLaplacianThreshold = try c.decodeIfPresent(Double.self, forKey: .blurLaplacianThreshold) ?? d.blurLaplacianThreshold
        self.darkLumaThreshold = try c.decodeIfPresent(Double.self, forKey: .darkLumaThreshold) ?? d.darkLumaThreshold
        self.overexposedRatioThreshold = try c.decodeIfPresent(Double.self, forKey: .overexposedRatioThreshold) ?? d.overexposedRatioThreshold
    }

    func clamped() -> DocScanPolicyParams {
        DocScanPolicyParams(
            edgeMinConfidence: max(0.30, min(0.80, edgeMinConfidence)),
            rectMinConfidence: max(0.35, min(0.85, rectMinConfidence)),
            enhanceEv: max(-0.10, min(0.55, enhanceEv)),
            enhanceShadow: max(0.20, min(1.00, enhanceShadow)),
            enhanceContrast: max(1.00, min(1.50, enhanceContrast)),
            enhanceSharpness: max(0.10, min(0.90, enhanceSharpness)),
            bwBrightness: max(-0.10, min(0.30, bwBrightness)),
            bwContrast: max(1.40, min(2.80, bwContrast)),
            bwSharpness: max(0.10, min(1.00, bwSharpness)),
            blurLaplacianThreshold: max(25.0, min(160.0, blurLaplacianThreshold)),
            darkLumaThreshold: max(30.0, min(95.0, darkLumaThreshold)),
            overexposedRatioThreshold: max(0.12, min(0.55, overexposedRatioThreshold))
        )
    }
}

struct SceneAgentPolicy: Codable, Equatable {
    let promptTemplate: String
    let cropMarginRatio: Double
    let featherRatio: Double
    let recommendedModels: [String]
    let timeoutSeconds: Int
    let localParams: LocalRenderParams?

    enum CodingKeys: String, CodingKey {
        case promptTemplate = "prompt_template"
        case cropMarginRatio = "crop_margin_ratio"
        case featherRatio = "feather_ratio"
        case recommendedModels = "recommended_models"
        case timeoutSeconds = "timeout_seconds"
        case localParams = "local_params"
    }

    init(
        promptTemplate: String,
        cropMarginRatio: Double,
        featherRatio: Double,
        recommendedModels: [String],
        timeoutSeconds: Int,
        localParams: LocalRenderParams? = nil
    ) {
        self.promptTemplate = promptTemplate
        self.cropMarginRatio = cropMarginRatio
        self.featherRatio = featherRatio
        self.recommendedModels = recommendedModels
        self.timeoutSeconds = timeoutSeconds
        self.localParams = localParams?.clamped()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.promptTemplate = try container.decode(String.self, forKey: .promptTemplate)
        self.cropMarginRatio = try container.decode(Double.self, forKey: .cropMarginRatio)
        self.featherRatio = try container.decode(Double.self, forKey: .featherRatio)
        self.recommendedModels = try container.decode([String].self, forKey: .recommendedModels)
        self.timeoutSeconds = try container.decode(Int.self, forKey: .timeoutSeconds)
        self.localParams = try container.decodeIfPresent(LocalRenderParams.self, forKey: .localParams)?.clamped()
    }

    func resolvedLocalParams(for scene: EvalSceneTag) -> LocalRenderParams {
        (localParams ?? LocalRenderParams.defaultParams(for: scene)).clamped()
    }

    static func defaultPolicy(for scene: EvalSceneTag) -> SceneAgentPolicy {
        switch scene {
        case .document:
            return SceneAgentPolicy(
                promptTemplate: "只编辑目标位置，逐字模仿相邻原字的字形、字重、斜切、描边、阴影、材质、曲面和反光。严格保持画布尺寸比例、原始构图、位置和周边背景，不移动目标行之外的文字。",
                cropMarginRatio: 0.40,
                featherRatio: 0.10,
                recommendedModels: ["qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"],
                timeoutSeconds: 35
            )
        case .embossed:
            return SceneAgentPolicy(
                promptTemplate: "只编辑目标位置，精准还原塑料或金属表面的凹凸立体浮雕、高光边缘与投影方向，保持原材质反光不变。",
                cropMarginRatio: 0.48,
                featherRatio: 0.14,
                recommendedModels: ["doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"],
                timeoutSeconds: 45
            )
        case .curvedPack:
            return SceneAgentPolicy(
                promptTemplate: "只编辑目标位置，使替换文字顺应瓶身或包装曲面透视弯曲，匹配包装印刷油墨、光泽与环境光影。",
                cropMarginRatio: 0.50,
                featherRatio: 0.14,
                recommendedModels: ["doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"],
                timeoutSeconds: 45
            )
        case .receipt:
            return SceneAgentPolicy(
                promptTemplate: "只编辑目标位置，模仿热敏小票点阵或针打字体的笔画粗细、微弱褪色与纸张噪点，严格对齐列宽与小数点。",
                cropMarginRatio: 0.36,
                featherRatio: 0.09,
                recommendedModels: ["qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"],
                timeoutSeconds: 35
            )
        case .signage:
            return SceneAgentPolicy(
                promptTemplate: "只编辑目标位置，逐字模仿招牌艺术字的字体风格、描边、立体阴影、材质肌理与透视角度，周边背景严禁改动。",
                cropMarginRatio: 0.52,
                featherRatio: 0.14,
                recommendedModels: ["doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"],
                timeoutSeconds: 45
            )
        case .photoRemove, .photoReplace, .photoBackground, .photoGlobal, .photoLocal:
            return SceneAgentPolicy(promptTemplate: scene.photoPrompt, cropMarginRatio: 0.33,
                                    featherRatio: 0.1, recommendedModels: [], timeoutSeconds: 50)
        case .translation:
            return SceneAgentPolicy(
                promptTemplate: "将图中文字无痕翻译并替换为目标语言，自动适配原有排版区域、字体风格、配色与背景纹理，严禁改变画面主体。",
                cropMarginRatio: 0.40,
                featherRatio: 0.12,
                recommendedModels: ["qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"],
                timeoutSeconds: 50
            )
        case .ocrPost:
            return SceneAgentPolicy(
                promptTemplate: "优化本机 OCR 行尾伪字清洗、散碎字过滤与场景关键词路由参数。",
                cropMarginRatio: 0.40,
                featherRatio: 0.10,
                recommendedModels: [],
                timeoutSeconds: 35
            )
        case .docScan:
            return SceneAgentPolicy(
                promptTemplate: "优化文档与证件扫描切边置信度、增强/黑白滤镜参数与清晰度校验阈值。",
                cropMarginRatio: 0.33,
                featherRatio: 0.10,
                recommendedModels: [],
                timeoutSeconds: 40
            )
        }
    }

    var isValid: Bool {
        guard (0.15...0.80).contains(cropMarginRatio),
              (0.05...0.25).contains(featherRatio),
              (15...60).contains(timeoutSeconds),
              !promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              promptTemplate.count <= 400 else {
            return false
        }
        let lowerPrompt = promptTemplate.lowercased()
        if lowerPrompt.contains("http://") || lowerPrompt.contains("https://") || lowerPrompt.contains("sk-") {
            return false
        }
        let modelRegex = #"^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$"#
        for model in recommendedModels {
            if model.lowercased().hasPrefix("sk-") || model.range(of: modelRegex, options: .regularExpression) == nil {
                return false
            }
        }
        return true
    }
}

struct CachedAgentPolicy: Codable, Equatable {
    let version: String
    let rolloutStage: String
    let minClientVersion: String
    let publishedAt: String?
    let scenes: [String: SceneAgentPolicy]
    let ocrParams: OCRPolicyParams?
    let docParams: DocScanPolicyParams?

    init(
        version: String,
        rolloutStage: String,
        minClientVersion: String,
        publishedAt: String?,
        scenes: [String: SceneAgentPolicy],
        ocrParams: OCRPolicyParams? = nil,
        docParams: DocScanPolicyParams? = nil
    ) {
        self.version = version
        self.rolloutStage = rolloutStage
        self.minClientVersion = minClientVersion
        self.publishedAt = publishedAt
        self.scenes = scenes
        self.ocrParams = ocrParams?.clamped()
        self.docParams = docParams?.clamped()
    }
}

@MainActor
final class AgentPolicyStore: ObservableObject {
    static let shared = AgentPolicyStore()

    private static let snapshotLock = NSLock()
    private nonisolated(unsafe) static var cachedOCRParams: OCRPolicyParams = .defaultParams
    private nonisolated(unsafe) static var cachedDocParams: DocScanPolicyParams = .defaultParams

    nonisolated static func currentOCRParamsSnapshot() -> OCRPolicyParams {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return cachedOCRParams
    }

    nonisolated static func currentDocParamsSnapshot() -> DocScanPolicyParams {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return cachedDocParams
    }

    private static func updateSnapshots(ocr: OCRPolicyParams?, doc: DocScanPolicyParams?) {
        let resolvedOCR = (ocr ?? .defaultParams).clamped()
        let resolvedDoc = (doc ?? .defaultParams).clamped()
        snapshotLock.lock()
        cachedOCRParams = resolvedOCR
        cachedDocParams = resolvedDoc
        snapshotLock.unlock()
    }

    private let cacheDefaultsKey = "snapocr.agentPolicy.cache.v1"
    private let lastFetchDefaultsKey = "snapocr.agentPolicy.lastFetch.v1"
    private let throttleInterval: TimeInterval = 6 * 3600

    @Published private(set) var activePolicy: CachedAgentPolicy? {
        didSet { Self.updateSnapshots(ocr: activePolicy?.ocrParams, doc: activePolicy?.docParams) }
    }
    @Published private(set) var isRefreshing = false

    private let ownerKey = "snapocr.policy.owner"
    private var currentOwner: String { AuthManager.shared.currentUser?.id ?? "guest" }

    private init() {
        if UserDefaults.standard.string(forKey: ownerKey) == currentOwner,
           let data = UserDefaults.standard.data(forKey: cacheDefaultsKey),
           let decoded = try? JSONDecoder().decode(CachedAgentPolicy.self, from: data),
           Self.validateCachedPolicy(decoded) {
            self.activePolicy = decoded
            Self.updateSnapshots(ocr: decoded.ocrParams, doc: decoded.docParams)
        }
    }

    var activeVersionLabel: String {
        guard let policy = activePolicy else { return "内置默认" }
        let suffix = policy.rolloutStage == "canary_invited" ? "（灰度）" : ""
        return "v\(policy.version)\(suffix)"
    }

    func policy(for scene: EvalSceneTag) -> SceneAgentPolicy {
        if let remote = activePolicy?.scenes[scene.rawValue], remote.isValid {
            return remote
        }
        return SceneAgentPolicy.defaultPolicy(for: scene)
    }

    func localParams(for scene: EvalSceneTag) -> LocalRenderParams {
        policy(for: scene).resolvedLocalParams(for: scene)
    }

    func ocrParams() -> OCRPolicyParams {
        (activePolicy?.ocrParams ?? .defaultParams).clamped()
    }

    func docParams() -> DocScanPolicyParams {
        (activePolicy?.docParams ?? .defaultParams).clamped()
    }

    func refreshIfNeeded(force: Bool = false) async {
        let owner = currentOwner
        if UserDefaults.standard.string(forKey: ownerKey) != owner {
            activePolicy = nil
            UserDefaults.standard.removeObject(forKey: cacheDefaultsKey)
            UserDefaults.standard.removeObject(forKey: lastFetchDefaultsKey)
        }
        guard !isRefreshing else { return }
        if !force {
            let last = UserDefaults.standard.double(forKey: lastFetchDefaultsKey)
            if last > 0, Date().timeIntervalSince1970 - last < throttleInterval {
                return
            }
        }

        let auth = AuthManager.shared
        guard auth.backendMode == .supabaseCloud else { return }
        let root = auth.supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let apiKey = auth.supabaseAnonKey
        guard URL(string: root)?.scheme == "https", !apiKey.isEmpty else { return }

        isRefreshing = true
        defer {
            isRefreshing = false
            if owner != currentOwner {
                Task { await self.refreshIfNeeded(force: true) }
            }
        }

        let clientVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.0"
        let payload: [String: Any] = [
            "p_client_version": clientVersion,
            "p_platform": "ios"
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }

        func fetchPublicPolicy() async throws -> (Data, Int) {
            guard let url = URL(string: root + "/rest/v1/rpc/snapocr_get_active_policy") else {
                throw URLError(.badURL)
            }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.httpMethod = "POST"
            req.setValue(apiKey, forHTTPHeaderField: "apikey")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (respData, resp) = try await URLSession.shared.data(for: req)
            return (respData, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        }

        do {
            var data = Data()
            var status = 0
            if auth.isLoggedIn {
                if let authed = try? await auth.authorizedSupabaseRequest(
                    path: "/rest/v1/rpc/snapocr_get_active_policy",
                    method: "POST",
                    body: body,
                    contentType: "application/json",
                    timeout: 15
                ), (200..<300).contains(authed.1) {
                    (data, status) = authed
                } else {
                    (data, status) = try await fetchPublicPolicy()
                }
            } else {
                (data, status) = try await fetchPublicPolicy()
            }

            guard owner == currentOwner, (200..<300).contains(status) else { return }
            if let parsed = Self.parseAndValidateRPCResponse(data) {
                UserDefaults.standard.set(owner, forKey: ownerKey)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastFetchDefaultsKey)
                activePolicy = parsed
                if let encoded = try? JSONEncoder().encode(parsed) {
                    UserDefaults.standard.set(encoded, forKey: cacheDefaultsKey)
                }
            }
        } catch {
            // Silently fall back to cached or built-in defaults
        }
    }

    private static func parseAndValidateRPCResponse(_ data: Data) -> CachedAgentPolicy? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = root["version"] as? String, !version.isEmpty,
              let rolloutStage = root["rollout_stage"] as? String,
              ["canary_invited", "production"].contains(rolloutStage),
              let policyObj = root["policy_json"] as? [String: Any],
              let scenesObj = policyObj["scenes"] as? [String: Any] else {
            return nil
        }

        let allowedScenes = Set(EvalSceneTag.allCases.map(\.rawValue))
        var validatedScenes: [String: SceneAgentPolicy] = [:]
        for (tag, rawScene) in scenesObj {
            guard allowedScenes.contains(tag),
                  let sceneData = try? JSONSerialization.data(withJSONObject: rawScene),
                  let decoded = try? JSONDecoder().decode(SceneAgentPolicy.self, from: sceneData),
                  decoded.isValid else {
                continue
            }
            validatedScenes[tag] = decoded
        }

        var decodedOCR: OCRPolicyParams? = nil
        if let rawOCR = policyObj["ocr_params"],
           let ocrData = try? JSONSerialization.data(withJSONObject: rawOCR),
           let parsedOCR = try? JSONDecoder().decode(OCRPolicyParams.self, from: ocrData) {
            decodedOCR = parsedOCR.clamped()
        }
        var decodedDoc: DocScanPolicyParams? = nil
        if let rawDoc = policyObj["doc_params"],
           let docData = try? JSONSerialization.data(withJSONObject: rawDoc),
           let parsedDoc = try? JSONDecoder().decode(DocScanPolicyParams.self, from: docData) {
            decodedDoc = parsedDoc.clamped()
        }

        guard !validatedScenes.isEmpty else { return nil }
        let cached = CachedAgentPolicy(
            version: version,
            rolloutStage: rolloutStage,
            minClientVersion: (root["min_client_version"] as? String) ?? "1.5.0",
            publishedAt: root["published_at"] as? String,
            scenes: validatedScenes,
            ocrParams: decodedOCR,
            docParams: decodedDoc
        )
        return validateCachedPolicy(cached) ? cached : nil
    }

    private static func validateCachedPolicy(_ policy: CachedAgentPolicy) -> Bool {
        guard !policy.version.isEmpty, !policy.scenes.isEmpty else { return false }
        return policy.scenes.values.allSatisfy(\.isValid)
    }

    // MARK: - V0.7.5 Case Memory Retrieval & Safe Prompt Composition

    private struct CachedMemoryEntry {
        let owner: String
        let epoch: Int
        let fetchedAt: Date
        let items: [RetrievedCaseMemory]
    }

    private var memoryCache: [String: CachedMemoryEntry] = [:]
    private var lastKnownEpoch: [String: Int] = [:]

    func invalidateMemoryCache() {
        memoryCache.removeAll()
        lastKnownEpoch.removeAll()
    }

    func retrieveMemories(for scene: EvalSceneTag, userInstruction: String, limit: Int = 3) async -> [RetrievedCaseMemory] {
        guard scene != .photoLocal else { return [] }
        let auth = AuthManager.shared
        guard auth.backendMode == .supabaseCloud else { return [] }
        let root = auth.supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let apiKey = auth.supabaseAnonKey
        guard URL(string: root)?.scheme == "https", !apiKey.isEmpty else { return [] }

        let agent = scene.isPhoto ? "photo" : "text"
        let owner = currentOwner
        let cacheKey = "\(owner)|\(agent)|\(scene.rawValue)|\(userInstruction.prefix(40))"

        if let cached = memoryCache[cacheKey],
           cached.owner == owner,
           Date().timeIntervalSince(cached.fetchedAt) < 90,
           (lastKnownEpoch[agent] ?? cached.epoch) == cached.epoch {
            return cached.items
        }

        let payload: [String: Any] = [
            "p_agent": agent,
            "p_scene": scene.rawValue,
            "p_query": String(userInstruction.prefix(200)),
            "p_limit": max(1, min(5, limit))
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return [] }

        do {
            var data = Data()
            var status = 0
            if auth.isLoggedIn {
                if let authed = try? await auth.authorizedSupabaseRequest(
                    path: "/rest/v1/rpc/snapocr_retrieve_memories",
                    method: "POST",
                    body: body,
                    contentType: "application/json",
                    timeout: 2.5
                ), (200..<300).contains(authed.1) {
                    (data, status) = authed
                }
            }
            if !(200..<300).contains(status),
               let url = URL(string: root + "/rest/v1/rpc/snapocr_retrieve_memories") {
                var req = URLRequest(url: url, timeoutInterval: 2.5)
                req.httpMethod = "POST"
                req.setValue(apiKey, forHTTPHeaderField: "apikey")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
                let (respData, resp) = try await URLSession.shared.data(for: req)
                data = respData
                status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            }

            guard owner == currentOwner, (200..<300).contains(status) else { return [] }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let response = try decoder.decode(MemoryRetrievalResponse.self, from: data)
            if let prev = lastKnownEpoch[agent], prev != response.cacheEpoch {
                memoryCache = memoryCache.filter { !$0.key.contains("|\(agent)|") }
            }
            lastKnownEpoch[agent] = response.cacheEpoch
            guard response.enabled else {
                memoryCache = memoryCache.filter { !$0.key.contains("|\(agent)|") }
                return []
            }
            let safeItems = response.items.filter { $0.isSafe }
            memoryCache[cacheKey] = CachedMemoryEntry(owner: owner, epoch: response.cacheEpoch, fetchedAt: Date(), items: safeItems)
            return safeItems
        } catch {
            return []
        }
    }

    nonisolated static func composePromptWithMemories(
        basePrompt: String,
        userInstruction: String,
        memories: [RetrievedCaseMemory]
    ) -> String {
        let base = basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !memories.isEmpty else { return base }
        let conflictPairs: [([String], [String])] = [
            (["换背景", "更换背景", "替换背景", "背景换成"], ["保留原背景", "不改背景", "背景保持不变"]),
            (["消除", "去掉", "删除", "移除"], ["保留全部主体", "不要删除任何元素"]),
            (["调暖", "暖色调"], ["保持冷色调", "不要调暖"]),
            (["调冷", "冷色调"], ["保持暖色调", "不要调冷"])
        ]
        let lowerUser = userInstruction.lowercased()
        var lines: [String] = []
        var total = 0
        for item in memories.prefix(3) where item.isSafe {
            let lesson = item.lesson.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lesson.isEmpty else { continue }
            let lowerLesson = lesson.lowercased()
            let hasConflict = conflictPairs.contains { pair in
                pair.0.contains { lowerUser.contains($0) } && pair.1.contains { lowerLesson.contains($0) }
            }
            if hasConflict { continue }
            let clipped = String(lesson.prefix(120))
            if total + clipped.count > 240 { break }
            lines.append("- \(clipped)")
            total += clipped.count
        }
        guard !lines.isEmpty else { return base }
        let header = "【历史经验参考（仅作辅助，若与当前用户指令冲突以当前用户指令为准）】\n" + lines.joined(separator: "\n")
        return base.isEmpty ? header : "\(base)\n\(header)"
    }
}

struct RetrievedCaseMemory: Codable, Equatable, Identifiable {
    let id: String
    let scene: String
    let title: String
    let lesson: String
    let avoidPitfall: String
    let score: Double

    var isSafe: Bool {
        let low = (lesson + " " + avoidPitfall).lowercased()
        return !lesson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && lesson.count <= 260
            && !low.contains("http://")
            && !low.contains("https://")
            && !low.contains("sk-")
    }
}

private struct MemoryRetrievalResponse: Decodable {
    let enabled: Bool
    let cacheEpoch: Int
    let items: [RetrievedCaseMemory]
}
