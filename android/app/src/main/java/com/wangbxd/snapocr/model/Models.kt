package com.wangbxd.snapocr.model

import android.graphics.Color
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import java.util.UUID

data class RecognizedTextBlock(
    val id: String = UUID.randomUUID().toString(),
    val originalText: String,
    val currentText: String = originalText,
    /** Pixel-space bounding box in the upright bitmap */
    val boundingBox: RectF,
    /** Auto-detected clockwise rotation angle in degrees */
    val rotationDegrees: Float = 0f,
    val charBoxes: List<RectF?> = emptyList(),
    val isFragmentNoise: Boolean = false
)

enum class ReplacementFontFamily(val label: String) {
    SANS("黑体"),
    SERIF("宋体"),
    MONO("等宽"),
    BOLD_POSTER("海报粗体"),
    ITALIC_ART("斜体艺术"),
    DISPLAY("综艺粗体"),
    ROUNDED_HEAVY("特粗圆体"),
    BLACK_SANS("特粗黑体");

    fun toTypeface(weight: Int): Typeface {
        val isBold = weight >= 600
        val style = when {
            this == BOLD_POSTER -> Typeface.BOLD
            this == ITALIC_ART -> if (isBold) Typeface.BOLD_ITALIC else Typeface.ITALIC
            isBold -> Typeface.BOLD
            else -> Typeface.NORMAL
        }
        val base = when (this) {
            SANS, BOLD_POSTER, ITALIC_ART, BLACK_SANS -> Typeface.SANS_SERIF
            SERIF -> Typeface.SERIF
            MONO -> Typeface.MONOSPACE
            DISPLAY -> Typeface.create("sans-serif-condensed", Typeface.BOLD)
            ROUNDED_HEAVY -> Typeface.create("sans-serif-rounded", Typeface.BOLD)
        }
        val effectiveWeight = when (this) {
            DISPLAY, ROUNDED_HEAVY, BLACK_SANS -> 900
            BOLD_POSTER -> maxOf(weight, 700)
            else -> weight
        }
        if (Build.VERSION.SDK_INT >= 28) return Typeface.create(base, effectiveWeight, this == ITALIC_ART)
        if (effectiveWeight >= 800 && this in listOf(SANS, BLACK_SANS)) return Typeface.create("sans-serif-black", Typeface.NORMAL)
        if (this == DISPLAY || this == ROUNDED_HEAVY) return base
        return Typeface.create(base, style)
    }
}

enum class ReplacementTextAlignment(val label: String) {
    LEFT("左对齐"),
    CENTER("居中"),
    RIGHT("右对齐")
}

data class TextReplacementStyle(
    val fontSizeScale: Float = 1.0f,
    val isBold: Boolean = true,
    val fontFamily: ReplacementFontFamily = ReplacementFontFamily.SANS,
    val alignment: ReplacementTextAlignment = ReplacementTextAlignment.CENTER,
    val letterSpacing: Float = 0.0f,
    val rotationOffsetDegrees: Float = 0.0f,
    val italicSkew: Float = 0.0f,
    val customColor: Int? = null,
    val gradientEnabled: Boolean = false,
    val gradientEndColor: Int = Color.rgb(255, 149, 0),
    val strokeEnabled: Boolean = false,
    val strokeColor: Int = Color.BLACK,
    val strokeWidth: Float = 2.0f,
    val shadowEnabled: Boolean = false,
    val neonGlowEnabled: Boolean = false,
    val offsetX: Float = 0.0f,
    val offsetY: Float = 0.0f,
    val blendSoftness: Float = 0.35f,
    val textOpacity: Float = 0.94f,
    val autoMatchStyle: Boolean = true
)

enum class ImageEditEngineMode(val label: String) {
    LOCAL("本地极速修图"),
    AI("AI 无痕精修")
}

enum class AIProviderKind(
    val key: String,
    val displayName: String,
    val defaultBaseURL: String,
    val defaultChatModel: String,
    val defaultImageEditModel: String,
    val supportsImageEditing: Boolean,
    val capabilitySummary: String
) {
    DEEPSEEK(
        key = "deepseek",
        displayName = "DeepSeek",
        defaultBaseURL = "https://api.deepseek.com/v1",
        defaultChatModel = "deepseek-chat",
        defaultImageEditModel = "",
        supportsImageEditing = false,
        capabilitySummary = "支持文本纠错/翻译/总结（暂不支持直接修图）"
    ),
    DOUBAO(
        key = "doubao",
        displayName = "豆包（火山引擎）",
        defaultBaseURL = "https://ark.cn-beijing.volces.com/api/v3",
        defaultChatModel = "doubao-1-5-pro-32k-250115",
        defaultImageEditModel = "doubao-seedream-5-0-pro-260628",
        supportsImageEditing = true,
        capabilitySummary = "支持文本增强与 Seedream 图像局部重绘"
    ),
    OPENAI(
        key = "openai",
        displayName = "ChatGPT（OpenAI）",
        defaultBaseURL = "https://api.openai.com/v1",
        defaultChatModel = "gpt-4o-mini",
        defaultImageEditModel = "gpt-image-2.5-sunburst",
        supportsImageEditing = true,
        capabilitySummary = "支持文本增强、局部改字与整图精修"
    ),
    WANX(
        key = "wanx",
        displayName = "通义万相（阿里云百炼）",
        defaultBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1",
        defaultChatModel = "qwen3-vl-plus",
        defaultImageEditModel = "qwen-image-3.0-pro",
        supportsImageEditing = true,
        capabilitySummary = "支持千问视觉诊断与通义万相蒙版重绘"
    ),
    CUSTOM(
        key = "custom",
        displayName = "自定义 OpenAI 兼容",
        defaultBaseURL = "https://api.openai.com/v1",
        defaultChatModel = "gpt-4o-mini",
        defaultImageEditModel = "gpt-image-1",
        supportsImageEditing = true,
        capabilitySummary = "兼容 OpenAI 协议的任意自定义接口"
    );

    companion object {
        fun fromKey(key: String?): AIProviderKind =
            entries.firstOrNull { it.key == key } ?: DOUBAO
    }
}

data class AIProviderConfig(
    val provider: AIProviderKind,
    val baseURL: String,
    val chatModel: String,
    val imageEditModel: String
) {
    val visionModel: String
        get() = when (provider) {
            AIProviderKind.DOUBAO -> "doubao-seed-2-1-lite-260915"
            AIProviderKind.OPENAI -> "gpt-4o-mini"
            else -> chatModel
        }

    companion object {
        fun defaultFor(provider: AIProviderKind) = AIProviderConfig(
            provider = provider,
            baseURL = provider.defaultBaseURL,
            chatModel = provider.defaultChatModel,
            imageEditModel = provider.defaultImageEditModel
        )
    }
}

enum class AITextAction(val label: String, val promptPrefix: String) {
    PROOFREAD("纠错润色", "请帮我检查并修正以下 OCR 识别文本中的错别字、漏字和标点错误，尽量保持原意和原格式，只输出修正后的文本："),
    TRANSLATE("中英互译", "请将以下文本进行高质量中英互译（中文译为英文，英文译为中文），只输出译文："),
    SUMMARIZE("提炼总结", "请提炼以下 OCR 文本的核心要点，用简洁清晰的条目输出："),
    FORMAT("排版整理", "请重新整理以下 OCR 识别文本的换行、段落和排版，使其整洁易读，不要遗漏信息：")
}

enum class AuthLoginMethod(val label: String, val placeholder: String) {
    EMAIL("邮箱", "请输入邮箱地址（如 name@example.com）"),
    PHONE("手机号", "请输入 11 位手机号（或 +86...）")
}

enum class AuthBackendMode(val label: String) {
    SUPABASE_CLOUD("Supabase 云端"),
    DEMO_LOCAL("本地演示模式")
}

enum class MembershipTier(val label: String, val badgeText: String, val perkDescription: String) {
    FREE("免费版", "免费体验", "无限离线拍照识字 + 本地原位改字 + 自带 API Key 接入"),
    PRO_MONTHLY("Pro 月卡", "¥18/月（规划中）", "免配置官方 AI 额度包 + 批量高清无痕修图 + 云端历史同步"),
    PRO_YEARLY("Pro 年卡", "¥128/年（规划中）", "含全部 Pro 权益 + 更高 AI 修图额度 + 专属艺术字体包")
}

data class UserProfile(
    val id: String,
    val nickname: String,
    val phone: String?,
    val email: String?,
    val tier: MembershipTier = MembershipTier.FREE,
    val isCloudVerified: Boolean = true
) {
    val displayAccount: String
        get() = when {
            !email.isNullOrBlank() -> email
            !phone.isNullOrBlank() -> phone
            else -> "未绑定账号"
        }
}
