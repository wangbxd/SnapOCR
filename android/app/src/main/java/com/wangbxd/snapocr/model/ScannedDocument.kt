package com.wangbxd.snapocr.model

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

enum class DocumentCategory(val raw: String, val title: String) {
    ID_CARD("idCard", "证件"),
    CONTRACT("contract", "合同文件"),
    RECEIPT("receipt", "票据发票"),
    NOTE("note", "笔记资料");

    companion object {
        fun fromRaw(raw: String?): DocumentCategory =
            entries.firstOrNull { it.raw == raw } ?: CONTRACT
    }
}

enum class DocumentFilterMode(val raw: String, val title: String) {
    ORIGINAL("original", "原图"),
    ENHANCE("enhance", "增亮去阴影"),
    BLACK_AND_WHITE("blackAndWhite", "黑白打印"),
    GRAYSCALE("grayscale", "柔和灰度");

    companion object {
        fun fromRaw(raw: String?): DocumentFilterMode =
            entries.firstOrNull { it.raw == raw } ?: ORIGINAL
    }
}

enum class IDCardTemplate(
    val raw: String,
    val title: String,
    val sideTitles: List<String>,
    val widthMM: Float?,
    val heightMM: Float?,
    val cornerRadiusMM: Float
) {
    CHINA_ID("chinaIDCard", "身份证", listOf("人像面", "国徽面"), 85.6f, 54.0f, 3.18f),
    BANK_CARD("bankCard", "银行卡 / 社保卡", listOf("正面", "反面"), 85.6f, 54.0f, 3.18f),
    DRIVER_LICENSE("driverLicense", "驾驶证 / 行驶证", listOf("主页", "副页"), 88.0f, 60.0f, 2.0f),
    PASSPORT("passport", "护照信息页", listOf("信息页"), 125.0f, 88.0f, 0f),
    HUKOU_BOOK("hukouBook", "户口本", listOf("首页", "个人页"), 143.0f, 105.0f, 0f),
    BUSINESS_LICENSE("businessLicense", "营业执照", listOf("正本"), null, null, 0f);

    companion object {
        fun fromRaw(raw: String?): IDCardTemplate? =
            entries.firstOrNull { it.raw == raw }
    }
}

enum class WatermarkSize(val raw: String, val title: String, val widthRatio: Float) {
    SMALL("small", "小", 0.030f),
    MEDIUM("medium", "中", 0.042f),
    LARGE("large", "大", 0.058f);

    companion object {
        fun fromRaw(raw: String?): WatermarkSize =
            entries.firstOrNull { it.raw == raw } ?: MEDIUM
    }
}

enum class WatermarkColor(val raw: String, val title: String, val rgb: Triple<Int, Int, Int>) {
    GRAY("gray", "经典灰", Triple(89, 89, 97)),
    RED("red", "淡红", Triple(219, 46, 51)),
    BLUE("blue", "淡蓝", Triple(41, 92, 219));

    companion object {
        fun fromRaw(raw: String?): WatermarkColor =
            entries.firstOrNull { it.raw == raw } ?: GRAY
    }
}

data class WatermarkConfig(
    val enabled: Boolean = false,
    val text: String = PRESETS[0],
    val appendDate: Boolean = true,
    val opacity: Float = 0.22f,
    val size: WatermarkSize = WatermarkSize.MEDIUM,
    val angleDegrees: Float = -30f,
    val color: WatermarkColor = WatermarkColor.GRAY
) {
    fun renderedText(now: Date = Date()): String {
        val base = text.trim().ifEmpty { PRESETS[0] }
        if (!appendDate) return base
        val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.CHINA)
        return "$base ${fmt.format(now)}"
    }

    fun toJson(): JSONObject = JSONObject()
        .put("enabled", enabled)
        .put("text", text)
        .put("appendDate", appendDate)
        .put("opacity", opacity.toDouble())
        .put("size", size.raw)
        .put("angleDegrees", angleDegrees.toDouble())
        .put("color", color.raw)

    companion object {
        val PRESETS = listOf(
            "仅供办理业务使用，他用无效",
            "仅限租房实名核验使用",
            "仅限入职备案使用，复印无效"
        )

        fun defaultForIDCard() = WatermarkConfig(enabled = true)

        fun fromJson(obj: JSONObject?): WatermarkConfig {
            if (obj == null) return WatermarkConfig()
            return WatermarkConfig(
                enabled = obj.optBoolean("enabled", false),
                text = obj.optString("text", PRESETS[0]),
                appendDate = obj.optBoolean("appendDate", true),
                opacity = obj.optDouble("opacity", 0.22).toFloat().coerceIn(0.12f, 0.45f),
                size = WatermarkSize.fromRaw(obj.optString("size")),
                angleDegrees = obj.optDouble("angleDegrees", -30.0).toFloat(),
                color = WatermarkColor.fromRaw(obj.optString("color"))
            )
        }
    }
}

data class NormalizedQuad(
    val topLeftX: Float, val topLeftY: Float,
    val topRightX: Float, val topRightY: Float,
    val bottomRightX: Float, val bottomRightY: Float,
    val bottomLeftX: Float, val bottomLeftY: Float
) {
    fun points(): List<Pair<Float, Float>> = listOf(
        topLeftX to topLeftY,
        topRightX to topRightY,
        bottomRightX to bottomRightY,
        bottomLeftX to bottomLeftY
    )

    fun withCorner(index: Int, x: Float, y: Float): NormalizedQuad {
        val cx = x.coerceIn(0f, 1f)
        val cy = y.coerceIn(0f, 1f)
        return when (index) {
            0 -> copy(topLeftX = cx, topLeftY = cy)
            1 -> copy(topRightX = cx, topRightY = cy)
            2 -> copy(bottomRightX = cx, bottomRightY = cy)
            else -> copy(bottomLeftX = cx, bottomLeftY = cy)
        }
    }

    companion object {
        val FULL = NormalizedQuad(0f, 0f, 1f, 0f, 1f, 1f, 0f, 1f)
        val INSET = NormalizedQuad(0.08f, 0.08f, 0.92f, 0.08f, 0.92f, 0.92f, 0.08f, 0.92f)
    }
}

data class ScannedPage(
    val id: String,
    val imageFilename: String,
    val filterMode: DocumentFilterMode,
    val quarterTurns: Int = 0,
    val ocrText: String? = null
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("imageFilename", imageFilename)
        .put("filterMode", filterMode.raw)
        .put("quarterTurns", quarterTurns)
        .apply { if (ocrText != null) put("ocrText", ocrText) }

    companion object {
        fun fromJson(obj: JSONObject): ScannedPage = ScannedPage(
            id = obj.optString("id"),
            imageFilename = obj.optString("imageFilename"),
            filterMode = DocumentFilterMode.fromRaw(obj.optString("filterMode")),
            quarterTurns = obj.optInt("quarterTurns", 0),
            ocrText = if (obj.has("ocrText") && !obj.isNull("ocrText")) obj.optString("ocrText") else null
        )
    }
}

data class ScannedDocument(
    val id: String,
    val title: String,
    val category: DocumentCategory,
    val isPinned: Boolean = false,
    val template: IDCardTemplate? = null,
    val watermark: WatermarkConfig = WatermarkConfig(),
    val pages: List<ScannedPage>,
    val createdAtMillis: Long,
    val updatedAtMillis: Long,
    val ownerUserID: String? = null,
    val cloudPDFPath: String? = null,
    val cloudCoverPath: String? = null
) {
    val isSyncedToCloud: Boolean get() = !cloudPDFPath.isNullOrBlank()
    val isIDDocument: Boolean get() = category == DocumentCategory.ID_CARD
    val isOCRPending: Boolean get() = pages.any { it.ocrText == null }
    val fullOCRText: String
        get() = pages.mapNotNull { it.ocrText?.takeIf { s -> s.isNotBlank() } }.joinToString("\n")

    fun detectedIDNumbers(): List<String> {
        val regex = Regex("[1-9]\\d{5}(18|19|20)\\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\\d|3[01])\\d{3}[0-9Xx]")
        val compact = fullOCRText.replace(" ", "")
        return regex.findAll(compact).map { it.value.uppercase(Locale.US) }.distinct().toList()
    }

    fun toJson(): JSONObject {
        val pagesArr = JSONArray()
        pages.forEach { pagesArr.put(it.toJson()) }
        return JSONObject()
            .put("id", id)
            .put("title", title)
            .put("category", category.raw)
            .put("isPinned", isPinned)
            .put("watermark", watermark.toJson())
            .put("pages", pagesArr)
            .put("createdAtMillis", createdAtMillis)
            .put("updatedAtMillis", updatedAtMillis)
            .apply {
                if (template != null) put("template", template.raw)
                if (ownerUserID != null) put("ownerUserID", ownerUserID)
                if (cloudPDFPath != null) put("cloudPDFPath", cloudPDFPath)
                if (cloudCoverPath != null) put("cloudCoverPath", cloudCoverPath)
            }
    }

    companion object {
        fun fromJson(obj: JSONObject): ScannedDocument {
            val pagesArr = obj.optJSONArray("pages") ?: JSONArray()
            val pages = buildList {
                for (i in 0 until pagesArr.length()) {
                    pagesArr.optJSONObject(i)?.let { add(ScannedPage.fromJson(it)) }
                }
            }
            return ScannedDocument(
                id = obj.optString("id"),
                title = obj.optString("title"),
                category = DocumentCategory.fromRaw(obj.optString("category")),
                isPinned = obj.optBoolean("isPinned", false),
                template = IDCardTemplate.fromRaw(obj.optString("template").takeIf { it.isNotBlank() }),
                watermark = WatermarkConfig.fromJson(obj.optJSONObject("watermark")),
                pages = pages,
                createdAtMillis = obj.optLong("createdAtMillis", System.currentTimeMillis()),
                updatedAtMillis = obj.optLong("updatedAtMillis", System.currentTimeMillis()),
                ownerUserID = obj.optString("ownerUserID").takeIf { it.isNotBlank() },
                cloudPDFPath = obj.optString("cloudPDFPath").takeIf { it.isNotBlank() },
                cloudCoverPath = obj.optString("cloudCoverPath").takeIf { it.isNotBlank() }
            )
        }
    }
}

data class CloudDocumentRow(
    val id: String,
    val userId: String,
    val title: String,
    val category: String,
    val pageCount: Int,
    val hasWatermark: Boolean,
    val pdfPath: String,
    val coverPath: String,
    val updatedAt: String
)
