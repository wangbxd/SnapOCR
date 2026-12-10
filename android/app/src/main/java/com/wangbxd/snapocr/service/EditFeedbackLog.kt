package com.wangbxd.snapocr.service

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import java.util.UUID

internal enum class EditFeedbackOutcome {
    CONFIRMED, DISCARDED, STYLE_MISMATCH, MANUAL_ADJUSTMENT, UNDONE, WRONG_TEXT, FAILED
}

internal data class EditFeedback(
    val engine: String,
    val id: String = UUID.randomUUID().toString(),
    val provider: String? = null,
    val model: String? = null,
    val milliseconds: Long = 0,
    val ocr: String = "not_applicable"
)

internal class EditFeedbackLog(context: Context) {
    private val settings = context.getSharedPreferences("snapocr_edit_feedback", Context.MODE_PRIVATE)

    private fun entries(): List<JSONObject> {
        val raw = settings.getString("entries", null) ?: return emptyList()
        val array = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
        return (0 until array.length()).mapNotNull(array::optJSONObject)
    }

    fun record(feedback: EditFeedback, outcome: EditFeedbackOutcome) {
        val items = entries().filterNot { it.optString("id") == feedback.id }
        val entry = JSONObject()
            .put("id", feedback.id)
            .put("engine", feedback.engine)
            .put("provider", feedback.provider)
            .put("model", feedback.model)
            .put("milliseconds", feedback.milliseconds)
            .put("ocr", feedback.ocr)
            .put("outcome", outcome.name)
        settings.edit().putString("entries", JSONArray((items + entry).takeLast(200)).toString()).apply()
    }

    fun summary(): String {
        val groups = entries().groupBy {
            val provider = it.optString("provider")
            val model = it.optString("model")
            if (provider.isNotBlank() && model.isNotBlank()) "$provider · $model" else it.optString("engine")
        }.toSortedMap()
        if (groups.isEmpty()) return "暂无改字反馈。确认、撤销或反馈样式后会计入本机统计。"
        return groups.entries.joinToString("\n\n") { (label, items) ->
            fun count(outcome: EditFeedbackOutcome) = items.count { it.optString("outcome") == outcome.name }
            val unclear = items.count { it.optString("ocr") == "unreadable" }
            val seconds = items.sumOf { it.optLong("milliseconds") }.toDouble() / items.size / 1000
            val duration = String.format(Locale.getDefault(), "%.1f", seconds)
            "$label\n${items.size} 次 · 确认 ${count(EditFeedbackOutcome.CONFIRMED)} · " +
                "撤销 ${count(EditFeedbackOutcome.UNDONE)} · 手动调整 ${count(EditFeedbackOutcome.MANUAL_ADJUSTMENT)}\n" +
                "样式不符 ${count(EditFeedbackOutcome.STYLE_MISMATCH)} · 文字不符 ${count(EditFeedbackOutcome.WRONG_TEXT)} · " +
                "OCR 未读清 $unclear\n放弃 ${count(EditFeedbackOutcome.DISCARDED)} · " +
                "处理失败 ${count(EditFeedbackOutcome.FAILED)} · 平均 $duration 秒"
        }
    }
}
