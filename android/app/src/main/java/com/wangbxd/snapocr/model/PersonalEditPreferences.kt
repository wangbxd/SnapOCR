package com.wangbxd.snapocr.model

import org.json.JSONObject

data class PersonalEditPreferences(
    val provider: AIProviderKind = AIProviderKind.DOUBAO,
    val model: String = "",
    val font: String = "黑体",
    val preferAI: Boolean = false,
    val analyzeStyle: Boolean = false,
    val autoMatchStyle: Boolean = true
) {
    val isValid: Boolean get() = provider in providers && font in fonts &&
        (model.isEmpty() || (!model.startsWith("sk-", ignoreCase = true) && model.matches(modelPattern)))

    fun encode(): String = JSONObject()
        .put("provider", provider.key).put("model", model).put("font", font)
        .put("preferAI", preferAI).put("analyzeStyle", analyzeStyle).put("autoMatchStyle", autoMatchStyle)
        .toString()

    companion object {
        const val METADATA_KEY = "snapocr_edit_preferences_v1"
        val providers = listOf(AIProviderKind.DOUBAO, AIProviderKind.OPENAI, AIProviderKind.WANX)
        val fonts = listOf("黑体", "宋体", "海报粗体", "综艺粗体", "特粗圆体", "特粗黑体")
        private val modelPattern = Regex("^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$")

        fun decode(raw: String?): PersonalEditPreferences? {
            if (raw.isNullOrBlank() || raw.toByteArray().size >= 1024) return null
            return runCatching {
                val json = JSONObject(raw)
                val provider = providers.first { it.key == json.getString("provider") }
                PersonalEditPreferences(provider, json.getString("model"), json.getString("font"),
                    json.getBoolean("preferAI"), json.getBoolean("analyzeStyle"), json.getBoolean("autoMatchStyle"))
                    .takeIf { it.isValid }
            }.getOrNull()
        }
    }
}
