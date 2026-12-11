package com.wangbxd.snapocr.model

import org.json.JSONObject

data class PersonalEditPreferences(
    val provider: AIProviderKind? = null,
    val model: String? = null,
    val font: String? = null,
    val preferAI: Boolean? = null,
    val analyzeStyle: Boolean? = null,
    val autoMatchStyle: Boolean? = null
) {
    val isValid: Boolean get() = (provider == null || provider in providers) &&
        (font == null || font in fonts) &&
        (model == null || (!model.startsWith("sk-", ignoreCase = true) && model.matches(modelPattern)))

    fun toJson(): JSONObject = JSONObject()
        .put("provider", provider?.key).put("model", model).put("font", font)
        .put("preferAI", preferAI).put("analyzeStyle", analyzeStyle).put("autoMatchStyle", autoMatchStyle)

    companion object {
        val providers = listOf(AIProviderKind.DOUBAO, AIProviderKind.OPENAI, AIProviderKind.WANX)
        val fonts = listOf("黑体", "宋体", "海报粗体", "综艺粗体", "特粗圆体", "特粗黑体")
        private val modelPattern = Regex("^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$")

        fun fromJson(json: JSONObject): PersonalEditPreferences = PersonalEditPreferences(
            json.optString("provider").takeIf { it.isNotEmpty() }?.let { key -> providers.first { it.key == key } },
            json.optString("model").takeIf { json.has("model") },
            json.optString("font").takeIf { json.has("font") },
            json.optBoolean("preferAI").takeIf { json.has("preferAI") },
            json.optBoolean("analyzeStyle").takeIf { json.has("analyzeStyle") },
            json.optBoolean("autoMatchStyle").takeIf { json.has("autoMatchStyle") }
        ).also { require(it.isValid) }
    }
}

data class AccountEditPreferences(
    val enabled: Boolean,
    val revision: Long,
    val snapshot: PersonalEditPreferences,
    val conflict: Boolean
) {
    companion object {
        fun decode(raw: String?): AccountEditPreferences? = raw?.let {
            runCatching {
                val json = JSONObject(it)
                AccountEditPreferences(
                    json.getBoolean("enabled"), json.getLong("revision"),
                    PersonalEditPreferences.fromJson(json.getJSONObject("snapshot")), json.getBoolean("conflict")
                )
            }.getOrNull()
        }
    }
}
