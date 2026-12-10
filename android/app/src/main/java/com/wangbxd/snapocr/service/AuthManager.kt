package com.wangbxd.snapocr.service

import android.content.Context
import android.net.Uri
import com.wangbxd.snapocr.model.AuthLoginMethod
import com.wangbxd.snapocr.model.MembershipTier
import com.wangbxd.snapocr.model.UserProfile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder
import java.util.UUID

class AuthManager(context: Context) {
    companion object {
        const val DEFAULT_SUPABASE_URL = "https://jpwkjvbznzcavqttpfot.supabase.co"
        const val DEFAULT_SUPABASE_PUBLISHABLE_KEY = "sb_publishable_73WV748nYjK3oQ7ty1N6aw_04H-DKPu"
    }

    private val prefs = context.getSharedPreferences("snapocr_auth_prefs", Context.MODE_PRIVATE)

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

    /** 1. Direct Password Login (Email/Phone + Password) */
    suspend fun signInWithPassword(
        method: AuthLoginMethod,
        rawIdentifier: String,
        password: String
    ): UserProfile = withContext(Dispatchers.IO) {
        val identifier = normalizeIdentifier(method, rawIdentifier)
        val trimmedPwd = password.trim()
        require(trimmedPwd.length >= 6) { "登录密码至少需要 6 位字符" }

        val payload = JSONObject().apply {
            if (method == AuthLoginMethod.PHONE) put("phone", identifier) else put("email", identifier)
            put("password", trimmedPwd)
        }
        val respBody = supabaseRequest(
            method = "POST",
            urlStr = "$DEFAULT_SUPABASE_URL/auth/v1/token?grant_type=password",
            payload = payload,
            bearerToken = null,
            loginMethod = method
        )
        val obj = JSONObject(respBody)
        val userObj = obj.optJSONObject("user")
        val savedNick = userObj?.optJSONObject("user_metadata")?.optString("nickname").orEmpty().trim()
        val fallbackNick = if (method == AuthLoginMethod.PHONE) "手机用户 ${identifier.takeLast(4)}"
        else identifier.substringBefore("@")

        val profile = UserProfile(
            id = userObj?.optString("id").orEmpty().ifBlank { UUID.randomUUID().toString() },
            nickname = savedNick.ifEmpty { fallbackNick },
            phone = userObj?.optString("phone")?.takeIf { it.isNotBlank() }
                ?: if (method == AuthLoginMethod.PHONE) identifier else null,
            email = userObj?.optString("email")?.takeIf { it.isNotBlank() }
                ?: if (method == AuthLoginMethod.EMAIL) identifier else null,
            isCloudVerified = true
        )
        saveUser(profile, obj.optString("access_token"))
        profile
    }

    /** 2. Send 6-Digit Verification Code (For Registration / Password Reset) */
    suspend fun sendVerificationCode(method: AuthLoginMethod, rawIdentifier: String) =
        withContext(Dispatchers.IO) {
            val identifier = normalizeIdentifier(method, rawIdentifier)
            val payload = JSONObject().apply {
                if (method == AuthLoginMethod.PHONE) put("phone", identifier) else put("email", identifier)
                put("create_user", true)
            }
            supabaseRequest(
                method = "POST",
                urlStr = "$DEFAULT_SUPABASE_URL/auth/v1/otp",
                payload = payload,
                bearerToken = null,
                loginMethod = method
            )
        }

    /** 3. Verify 6-Digit OTP + Set User Password (Registration / Password Reset) */
    suspend fun verifyOTPAndSetPassword(
        method: AuthLoginMethod,
        rawIdentifier: String,
        code: String,
        password: String,
        confirmPassword: String,
        nickname: String
    ): UserProfile = withContext(Dispatchers.IO) {
        val identifier = normalizeIdentifier(method, rawIdentifier)
        val trimmedCode = code.trim()
        require(trimmedCode.length == 6 && trimmedCode.all { it.isDigit() }) { "请输入 6 位数字验证码" }
        val trimmedPwd = password.trim()
        require(trimmedPwd.length >= 6) { "登录密码至少需要 6 位字符" }
        require(trimmedPwd == confirmPassword.trim()) { "两次输入的密码不一致，请检查后重试" }

        // Step A: Verify 6-digit OTP
        val verifyPayload = JSONObject().apply {
            if (method == AuthLoginMethod.PHONE) {
                put("phone", identifier)
                put("type", "sms")
            } else {
                put("email", identifier)
                put("type", "email")
            }
            put("token", trimmedCode)
        }
        val verifyBody = supabaseRequest(
            method = "POST",
            urlStr = "$DEFAULT_SUPABASE_URL/auth/v1/verify",
            payload = verifyPayload,
            bearerToken = null,
            loginMethod = method
        )
        val verifyObj = JSONObject(verifyBody)
        val accessToken = verifyObj.optString("access_token")
        require(accessToken.isNotBlank()) { "验证成功但未获取到登录凭证，请重试" }

        val userObj = verifyObj.optJSONObject("user")
        val finalNick = nickname.trim().ifEmpty {
            userObj?.optJSONObject("user_metadata")?.optString("nickname").orEmpty().trim().ifEmpty {
                if (method == AuthLoginMethod.PHONE) "手机用户 ${identifier.takeLast(4)}"
                else identifier.substringBefore("@")
            }
        }

        // Step B: Bind password & nickname to the verified user
        val updatePayload = JSONObject().apply {
            put("password", trimmedPwd)
            put("data", JSONObject().put("nickname", finalNick))
        }
        supabaseRequest(
            method = "PUT",
            urlStr = "$DEFAULT_SUPABASE_URL/auth/v1/user",
            payload = updatePayload,
            bearerToken = accessToken,
            loginMethod = method
        )

        val profile = UserProfile(
            id = userObj?.optString("id").orEmpty().ifBlank { UUID.randomUUID().toString() },
            nickname = finalNick,
            phone = userObj?.optString("phone")?.takeIf { it.isNotBlank() }
                ?: if (method == AuthLoginMethod.PHONE) identifier else null,
            email = userObj?.optString("email")?.takeIf { it.isNotBlank() }
                ?: if (method == AuthLoginMethod.EMAIL) identifier else null,
            isCloudVerified = true
        )
        saveUser(profile, accessToken)
        profile
    }

    /** 4. Google OAuth One-Tap Sign In */
    fun googleOAuthUrl(): String {
        return "$DEFAULT_SUPABASE_URL/auth/v1/authorize?provider=google&redirect_to=snapocr%3A%2F%2Fauth%2Fcallback"
    }

    suspend fun completeOAuthCallback(uri: Uri): UserProfile = withContext(Dispatchers.IO) {
        val params = parseOAuthParams(uri)
        val errDesc = params["error_description"] ?: params["error"]
        if (!errDesc.isNullOrBlank()) {
            error("Google 登录失败：$errDesc")
        }
        val accessToken = params["access_token"]
        require(!accessToken.isNullOrBlank()) {
            "未获取到登录凭证，请确认 Supabase 已开启 Google 登录并配置了回调地址 snapocr://auth/callback。"
        }

        val conn = (URL("$DEFAULT_SUPABASE_URL/auth/v1/user").openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15000
            readTimeout = 25000
            setRequestProperty("apikey", DEFAULT_SUPABASE_PUBLISHABLE_KEY)
            setRequestProperty("Authorization", "Bearer $accessToken")
        }
        val code = conn.responseCode
        val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
            ?.bufferedReader()?.readText().orEmpty()
        if (code !in 200..299) {
            error("拉取 Google 用户信息失败，请稍后重试。")
        }

        val userObj = JSONObject(body)
        val emailStr = userObj.optString("email").takeIf { it.isNotBlank() }
        val meta = userObj.optJSONObject("user_metadata")
        val displayNick = listOfNotNull(
            meta?.optString("full_name")?.takeIf { it.isNotBlank() },
            meta?.optString("name")?.takeIf { it.isNotBlank() },
            meta?.optString("nickname")?.takeIf { it.isNotBlank() },
            emailStr?.substringBefore("@")
        ).firstOrNull() ?: "Google 用户"

        val profile = UserProfile(
            id = userObj.optString("id").ifBlank { UUID.randomUUID().toString() },
            nickname = displayNick,
            phone = userObj.optString("phone").takeIf { it.isNotBlank() },
            email = emailStr,
            isCloudVerified = true
        )
        saveUser(profile, accessToken)
        profile
    }

    private fun parseOAuthParams(uri: Uri): Map<String, String> {
        val result = mutableMapOf<String, String>()
        fun parsePairs(raw: String?) {
            if (raw.isNullOrBlank()) return
            raw.split("&").forEach { pair ->
                val idx = pair.indexOf('=')
                if (idx > 0) {
                    val k = URLDecoder.decode(pair.substring(0, idx), "UTF-8")
                    val v = URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
                    result[k] = v
                }
            }
        }
        parsePairs(uri.encodedQuery)
        parsePairs(uri.encodedFragment)
        return result
    }

    fun signOut() {
        prefs.edit().remove("user_profile_json").remove("access_token").apply()
    }

    fun deleteAccount() {
        prefs.edit().remove("user_profile_json").remove("access_token").apply()
    }

    private fun supabaseRequest(
        method: String,
        urlStr: String,
        payload: JSONObject,
        bearerToken: String?,
        loginMethod: AuthLoginMethod
    ): String {
        val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            doOutput = true
            connectTimeout = 15000
            readTimeout = 25000
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("apikey", DEFAULT_SUPABASE_PUBLISHABLE_KEY)
            if (!bearerToken.isNullOrBlank()) {
                setRequestProperty("Authorization", "Bearer $bearerToken")
            }
        }
        conn.outputStream.use { it.write(payload.toString().toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
            ?.bufferedReader()?.readText().orEmpty()
        if (code !in 200..299) {
            val lower = body.lowercase()
            val friendly = when {
                lower.contains("invalid_credentials") || lower.contains("invalid login credentials") ->
                    "账号或密码错误，请检查后重试（首次使用请切换到「注册」验证邮箱并设置密码）。"
                loginMethod == AuthLoginMethod.PHONE && (lower.contains("hook") || lower.contains("unexpected_failure") || lower.contains("sms")) ->
                    "短信通道正在运营商企业资质审核中，请先切换上方「邮箱」使用 6 位邮箱验证码。"
                lower.contains("rate_limit") || code == 429 ->
                    "发送过于频繁，请 60 秒后再试。"
                lower.contains("same_password") ->
                    "新密码不能与旧密码相同。"
                lower.contains("expired") || lower.contains("invalid") || lower.contains("token") ->
                    "验证码错误或已过期，请重新获取。"
                else -> "服务暂时不可用，请检查网络或稍后重试。"
            }
            error(friendly)
        }
        return body
    }
}
