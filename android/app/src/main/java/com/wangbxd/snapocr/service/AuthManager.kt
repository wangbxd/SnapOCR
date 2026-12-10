package com.wangbxd.snapocr.service

import android.content.Context
import com.wangbxd.snapocr.model.AuthBackendMode
import com.wangbxd.snapocr.model.AuthLoginMethod
import com.wangbxd.snapocr.model.MembershipTier
import com.wangbxd.snapocr.model.UserProfile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import kotlin.random.Random

class AuthManager(context: Context) {
    companion object {
        const val DEFAULT_SUPABASE_URL = "https://jpwkjvbznzcavqttpfot.supabase.co"
        const val DEFAULT_SUPABASE_PUBLISHABLE_KEY = "sb_publishable_73WV748nYjK3oQ7ty1N6aw_04H-DKPu"
    }

    private val prefs = context.getSharedPreferences("snapocr_auth_prefs", Context.MODE_PRIVATE)
    private var pendingDemoCode: String? = null
    private var pendingIdentifier: String? = null
    private var pendingExpiryMs: Long = 0L

    var backendMode: AuthBackendMode
        get() = if (prefs.getString("backend_mode", "cloud") == "demo") {
            AuthBackendMode.DEMO_LOCAL
        } else {
            AuthBackendMode.SUPABASE_CLOUD
        }
        set(value) {
            prefs.edit().putString("backend_mode", if (value == AuthBackendMode.DEMO_LOCAL) "demo" else "cloud").apply()
        }

    var supabaseUrl: String
        get() = prefs.getString("supabase_url", DEFAULT_SUPABASE_URL).orEmpty().ifBlank { DEFAULT_SUPABASE_URL }
        set(value) { prefs.edit().putString("supabase_url", value.trim()).apply() }

    var supabaseAnonKey: String
        get() = prefs.getString("supabase_key", DEFAULT_SUPABASE_PUBLISHABLE_KEY).orEmpty().ifBlank { DEFAULT_SUPABASE_PUBLISHABLE_KEY }
        set(value) { prefs.edit().putString("supabase_key", value.trim()).apply() }

    fun loadCurrentUser(): UserProfile? {
        val raw = prefs.getString("user_profile_json", null) ?: return null
        return runCatching {
            val obj = JSONObject(raw)
            UserProfile(
                id = obj.getString("id"),
                nickname = obj.getString("nickname"),
                phone = obj.optString("phone").takeIf { it.isNotBlank() },
                email = obj.optString("email").takeIf { it.isNotBlank() },
                tier = MembershipTier.FREE,
                isCloudVerified = obj.optBoolean("isCloudVerified", true)
            )
        }.getOrNull()
    }

    private fun saveUser(user: UserProfile, token: String?) {
        val json = JSONObject().apply {
            put("id", user.id)
            put("nickname", user.nickname)
            put("phone", user.phone.orEmpty())
            put("email", user.email.orEmpty())
            put("isCloudVerified", user.isCloudVerified)
        }.toString()
        prefs.edit().apply {
            putString("user_profile_json", json)
            if (!token.isNullOrBlank()) putString("access_token", token)
        }.apply()
    }

    fun normalizeIdentifier(method: AuthLoginMethod, raw: String): String {
        val trimmed = raw.trim()
        return when (method) {
            AuthLoginMethod.PHONE -> {
                val digits = trimmed.replace(" ", "")
                when {
                    Regex("^1[3-9][0-9]{9}$").matches(digits) -> "+86$digits"
                    Regex("^\\+[0-9]{8,15}$").matches(digits) -> digits
                    else -> throw IllegalArgumentException("请输入正确的 11 位中国大陆手机号（或带国际区号如 +86...）")
                }
            }
            AuthLoginMethod.EMAIL -> {
                if (!Regex("^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$").matches(trimmed)) {
                    throw IllegalArgumentException("请输入有效的邮箱地址")
                }
                trimmed.lowercase()
            }
        }
    }

    suspend fun sendVerificationCode(method: AuthLoginMethod, rawIdentifier: String): String =
        withContext(Dispatchers.IO) {
            val identifier = normalizeIdentifier(method, rawIdentifier)
            if (backendMode == AuthBackendMode.DEMO_LOCAL) {
                val code = Random.nextInt(100000, 999999).toString()
                pendingDemoCode = code
                pendingIdentifier = identifier
                pendingExpiryMs = System.currentTimeMillis() + 300_000L
                return@withContext code
            }

            val base = supabaseUrl.trimEnd('/')
            val key = supabaseAnonKey
            val payload = JSONObject().apply {
                if (method == AuthLoginMethod.PHONE) put("phone", identifier) else put("email", identifier)
                put("create_user", true)
            }
            supabasePost("$base/auth/v1/otp", key, payload)
            ""
        }

    suspend fun verifyAndSignIn(
        method: AuthLoginMethod,
        rawIdentifier: String,
        code: String,
        nickname: String
    ): UserProfile = withContext(Dispatchers.IO) {
        val identifier = normalizeIdentifier(method, rawIdentifier)
        val trimmedCode = code.trim()
        require(trimmedCode.length == 6 && trimmedCode.all { it.isDigit() }) { "请输入 6 位数字验证码" }

        val defaultNick = nickname.trim().ifEmpty {
            if (method == AuthLoginMethod.PHONE) "手机用户 ${identifier.takeLast(4)}"
            else identifier.substringBefore("@")
        }

        if (backendMode == AuthBackendMode.DEMO_LOCAL) {
            if (pendingDemoCode != trimmedCode || pendingIdentifier != identifier || System.currentTimeMillis() > pendingExpiryMs) {
                throw IllegalArgumentException("验证码错误或已过期，请重新获取")
            }
            val profile = UserProfile(
                id = UUID.randomUUID().toString(),
                nickname = defaultNick,
                phone = if (method == AuthLoginMethod.PHONE) identifier else null,
                email = if (method == AuthLoginMethod.EMAIL) identifier else null,
                isCloudVerified = false
            )
            saveUser(profile, "demo_local_token")
            pendingDemoCode = null
            return@withContext profile
        }

        val base = supabaseUrl.trimEnd('/')
        val key = supabaseAnonKey
        val payload = JSONObject().apply {
            if (method == AuthLoginMethod.PHONE) {
                put("phone", identifier)
                put("type", "sms")
            } else {
                put("email", identifier)
                put("type", "email")
            }
            put("token", trimmedCode)
        }
        val respBody = supabasePost("$base/auth/v1/verify", key, payload)
        val obj = JSONObject(respBody)
        val userObj = obj.optJSONObject("user")
        val profile = UserProfile(
            id = userObj?.optString("id").orEmpty().ifBlank { UUID.randomUUID().toString() },
            nickname = defaultNick,
            phone = userObj?.optString("phone")?.takeIf { it.isNotBlank() }
                ?: if (method == AuthLoginMethod.PHONE) identifier else null,
            email = userObj?.optString("email")?.takeIf { it.isNotBlank() }
                ?: if (method == AuthLoginMethod.EMAIL) identifier else null,
            isCloudVerified = true
        )
        saveUser(profile, obj.optString("access_token"))
        profile
    }

    fun updateNickname(newNick: String): UserProfile? {
        val current = loadCurrentUser() ?: return null
        val trimmed = newNick.trim()
        if (trimmed.isEmpty()) return current
        val updated = current.copy(nickname = trimmed)
        saveUser(updated, null)
        return updated
    }

    fun signOut() {
        prefs.edit().remove("user_profile_json").remove("access_token").apply()
    }

    fun deleteAccount() {
        pendingDemoCode = null
        pendingIdentifier = null
        prefs.edit().remove("user_profile_json").remove("access_token").apply()
    }

    private fun supabasePost(urlStr: String, apiKey: String, payload: JSONObject): String {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 15000
            readTimeout = 25000
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("apikey", apiKey)
            if (!apiKey.startsWith("sb_publishable_")) {
                setRequestProperty("Authorization", "Bearer $apiKey")
            }
        }
        conn.outputStream.use { it.write(payload.toString().toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
            ?.bufferedReader()?.readText().orEmpty()
        if (code !in 200..299) {
            val lower = body.lowercase()
            val friendly = when {
                lower.contains("hook") || lower.contains("unexpected_failure") || lower.contains("sms") ->
                    "短信通道正在运营商企业资质审核中，请先切换上方「邮箱」使用 6 位邮箱验证码登录。"
                lower.contains("rate_limit") || code == 429 ->
                    "发送过于频繁，请 60 秒后再试。"
                lower.contains("expired") || lower.contains("invalid") || lower.contains("token") ->
                    "验证码错误或已过期，请重新获取。"
                else -> "服务暂时不可用，请检查网络或稍后重试。"
            }
            error(friendly)
        }
        return body
    }
}
