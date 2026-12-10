package com.wangbxd.snapocr.service

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.model.AITextAction
import com.wangbxd.snapocr.model.RecognizedTextBlock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

data class FetchedModelCatalog(
    val chatModels: List<String>,
    val imageModels: List<String>,
    val allModels: List<String>
)

class AIProviderStore(context: Context) {
    private val prefs = context.getSharedPreferences("snapocr_ai_prefs", Context.MODE_PRIVATE)

    var selectedProvider: AIProviderKind
        get() = AIProviderKind.fromKey(prefs.getString("selected_provider", AIProviderKind.DOUBAO.key))
        set(value) { prefs.edit().putString("selected_provider", value.key).apply() }

    fun getConfig(provider: AIProviderKind): AIProviderConfig {
        val def = AIProviderConfig.defaultFor(provider)
        return AIProviderConfig(
            provider = provider,
            baseURL = prefs.getString("url_${provider.key}", def.baseURL) ?: def.baseURL,
            chatModel = prefs.getString("chat_${provider.key}", def.chatModel) ?: def.chatModel,
            imageEditModel = prefs.getString("img_${provider.key}", def.imageEditModel) ?: def.imageEditModel
        )
    }

    fun saveConfig(config: AIProviderConfig) {
        prefs.edit()
            .putString("url_${config.provider.key}", config.baseURL)
            .putString("chat_${config.provider.key}", config.chatModel)
            .putString("img_${config.provider.key}", config.imageEditModel)
            .apply()
    }

    fun getApiKey(provider: AIProviderKind): String =
        prefs.getString("key_${provider.key}", "") ?: ""

    fun setApiKey(provider: AIProviderKind, key: String) {
        prefs.edit().putString("key_${provider.key}", key.trim()).apply()
    }

    val activeConfig: AIProviderConfig get() = getConfig(selectedProvider)
    val activeApiKey: String get() = getApiKey(selectedProvider)
}

object AIServiceClient {

    suspend fun fetchAvailableModels(config: AIProviderConfig, apiKey: String): FetchedModelCatalog =
        withContext(Dispatchers.IO) {
            require(apiKey.isNotBlank()) { "请先填写 ${config.provider.displayName} 的 API Key" }
            val url = URL("${config.baseURL.trimEnd('/')}/models")
            val conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 15000
                readTimeout = 20000
                setRequestProperty("Authorization", "Bearer $apiKey")
            }
            val code = conn.responseCode
            val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.readText().orEmpty()
            if (code !in 200..299) error("HTTP $code: ${body.take(180)}")

            val dataArr = JSONObject(body).optJSONArray("data") ?: JSONArray()
            val ids = (0 until dataArr.length())
                .mapNotNull { dataArr.optJSONObject(it)?.optString("id")?.takeIf(String::isNotBlank) }
                .distinct().sorted()
            if (ids.isEmpty()) error("服务端返回模型列表为空")

            val imgKeywords = listOf("image", "seededit", "seedream", "dall-e", "flux", "edit", "i2i")
            val exclChat = listOf("embedding", "whisper", "tts", "moderation", "audio", "realtime", "dall-e", "seededit", "seedream", "gpt-image")
            val imageModels = ids.filter { id -> imgKeywords.any { id.lowercase().contains(it) } }
            val chatModels = ids.filter { id -> exclChat.none { id.lowercase().contains(it) } }
            FetchedModelCatalog(chatModels.ifEmpty { ids }, imageModels, ids)
        }

    suspend fun runTextAction(
        action: AITextAction,
        text: String,
        config: AIProviderConfig,
        apiKey: String
    ): String = withContext(Dispatchers.IO) {
        require(apiKey.isNotBlank()) { "请先在右上角「AI 配置」中填写 ${config.provider.displayName} 的 API Key" }
        val url = URL("${config.baseURL.trimEnd('/')}/chat/completions")
        val payload = JSONObject().apply {
            put("model", config.chatModel)
            put("temperature", 0.3)
            put("messages", JSONArray().apply {
                put(JSONObject().put("role", "system").put("content", "你是一个专业、严谨的中文与英文文字处理助手。"))
                put(JSONObject().put("role", "user").put("content", "${action.promptPrefix}\n\n$text"))
            })
        }
        val responseBody = postJson(url, payload.toString(), mapOf("Authorization" to "Bearer $apiKey"))
        val choices = JSONObject(responseBody).optJSONArray("choices")
        val content = choices?.optJSONObject(0)?.optJSONObject("message")?.optString("content")?.trim()
        if (content.isNullOrEmpty()) error("无法解析 AI 返回内容")
        content
    }

    suspend fun testConnection(config: AIProviderConfig, apiKey: String): String {
        val reply = runTextAction(AITextAction.PROOFREAD, "测试连接", config, apiKey)
        return "连接成功（模型：${config.chatModel}，返回：${reply.take(18)}）"
    }

    suspend fun editImage(
        image: Bitmap,
        target: RecognizedTextBlock,
        newText: String,
        config: AIProviderConfig,
        apiKey: String
    ): Bitmap = withContext(Dispatchers.IO) {
        require(config.provider.supportsImageEditing) {
            "${config.provider.displayName} 暂不支持图像修图，请在「AI 配置」切换到豆包或 ChatGPT。"
        }
        require(apiKey.isNotBlank()) { "请先配置 ${config.provider.displayName} 的 API Key" }

        val prompt = "Replace the text \"${target.currentText}\" inside the target region with \"$newText\". Keep the exact same font style, color, lighting, perspective, and surrounding background seamlessly unchanged."
        if (config.provider == AIProviderKind.DOUBAO) {
            val baos = ByteArrayOutputStream()
            image.compress(Bitmap.CompressFormat.JPEG, 92, baos)
            val dataUrl = "data:image/jpeg;base64," + Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
            val payload = JSONObject().apply {
                put("model", config.imageEditModel)
                put("prompt", prompt)
                put("image", dataUrl)
                put("response_format", "b64_json")
                put("watermark", false)
            }
            val resp = postJson(
                URL("${config.baseURL.trimEnd('/')}/images/generations"),
                payload.toString(),
                mapOf("Authorization" to "Bearer $apiKey"),
                readTimeoutMs = 90000
            )
            decodeImageResponse(resp)
        } else {
            val mask = ImageTextEditor.generateTransparentHoleMask(target, image)
            val imgBytes = ByteArrayOutputStream().also { image.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
            val maskBytes = ByteArrayOutputStream().also { mask.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
            val boundary = "Boundary-${UUID.randomUUID()}"
            val url = URL("${config.baseURL.trimEnd('/')}/images/edits")
            val conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = 20000
                readTimeout = 90000
                setRequestProperty("Authorization", "Bearer $apiKey")
                setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
            }
            conn.outputStream.use { os ->
                fun writeField(name: String, value: String) {
                    os.write("--$boundary\r\nContent-Disposition: form-data; name=\"$name\"\r\n\r\n$value\r\n".toByteArray())
                }
                fun writeFile(name: String, filename: String, bytes: ByteArray) {
                    os.write("--$boundary\r\nContent-Disposition: form-data; name=\"$name\"; filename=\"$filename\"\r\nContent-Type: image/png\r\n\r\n".toByteArray())
                    os.write(bytes)
                    os.write("\r\n".toByteArray())
                }
                writeField("model", config.imageEditModel)
                writeField("prompt", prompt)
                writeFile("image", "image.png", imgBytes)
                writeFile("mask", "mask.png", maskBytes)
                os.write("--$boundary--\r\n".toByteArray())
            }
            val code = conn.responseCode
            val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.readText().orEmpty()
            if (code !in 200..299) error("AI 修图失败 HTTP $code: ${body.take(180)}")
            decodeImageResponse(body)
        }
    }

    private fun decodeImageResponse(jsonStr: String): Bitmap {
        val item = JSONObject(jsonStr).optJSONArray("data")?.optJSONObject(0)
            ?: error("AI 未返回图像数据")
        val b64 = item.optString("b64_json")
        if (b64.isNotBlank()) {
            val bytes = Base64.decode(b64, Base64.DEFAULT)
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: error("图片解码失败")
        }
        val imageUrl = item.optString("url")
        if (imageUrl.isNotBlank()) {
            URL(imageUrl).openStream().use { stream ->
                return BitmapFactory.decodeStream(stream) ?: error("远程图片下载失败")
            }
        }
        error("AI 返回中缺少图像字段")
    }

    private fun postJson(
        url: URL,
        jsonBody: String,
        headers: Map<String, String>,
        readTimeoutMs: Int = 45000
    ): String {
        val conn = (url.openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 15000
            readTimeout = readTimeoutMs
            setRequestProperty("Content-Type", "application/json")
            headers.forEach { (k, v) -> setRequestProperty(k, v) }
        }
        conn.outputStream.use { it.write(jsonBody.toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
            ?.bufferedReader()?.readText().orEmpty()
        if (code !in 200..299) error("HTTP $code: ${body.take(180)}")
        return body
    }
}
