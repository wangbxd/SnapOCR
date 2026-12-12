package com.wangbxd.snapocr.service

import android.content.Context
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.wangbxd.snapocr.model.AuthLoginMethod
import com.wangbxd.snapocr.model.MembershipTier
import com.wangbxd.snapocr.model.AccountEditPreferences
import com.wangbxd.snapocr.model.PersonalEditPreferences
import com.wangbxd.snapocr.model.UserProfile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class AuthManager(context: Context) {
    companion object {
        const val DEFAULT_SUPABASE_URL = "https://jpwkjvbznzcavqttpfot.supabase.co"
        const val DEFAULT_SUPABASE_PUBLISHABLE_KEY = "sb_publishable_73WV748nYjK3oQ7ty1N6aw_04H-DKPu"
    }

    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences("snapocr_auth_prefs", Context.MODE_PRIVATE)
    private val preferenceSyncLock = Mutex()
    private val preferenceChanges = MutableStateFlow(0L)
    val preferenceUpdates = preferenceChanges.asStateFlow()
    private val refreshKeyAlias = "snapocr_session_refresh_v1"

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

    private fun saveUser(user: UserProfile, token: String?, refreshToken: String? = null) {
        val json = JSONObject().apply {
            put("id", user.id)
            put("nickname", user.nickname)
            put("phone", user.phone.orEmpty())
            put("email", user.email.orEmpty())
            put("isCloudVerified", user.isCloudVerified)
        }.toString()
        synchronized(prefs) {
            prefs.edit().apply {
                putString("user_profile_json", json)
                if (!token.isNullOrBlank()) {
                    putString("access_token", token)
                    val encrypted = refreshToken?.takeIf { it.isNotBlank() }?.let(::encryptRefreshToken)
                    if (encrypted == null) remove("refresh_token") else putString("refresh_token", encrypted)
                }
            }.apply()
        }
    }

    fun normalizeIdentifier(method: AuthLoginMethod, raw: String): String {
        val trimmed = raw.trim()
        return when (method) {
            AuthLoginMethod.PHONE -> {
                val digits = trimmed.replace(" ", "")
                when {
                    Regex("^1[3-9][0-9]{9}$").matches(digits) -> "+86$digits"
                    Regex("^\\+861[3-9][0-9]{9}$").matches(digits) -> digits
                    else -> throw IllegalArgumentException("请输入正确的 11 位中国大陆手机号（可加 +86）")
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
        saveUser(profile, obj.optString("access_token"), obj.optString("refresh_token"))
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
        saveUser(profile, accessToken, verifyObj.optString("refresh_token"))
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
        saveUser(profile, accessToken, params["refresh_token"])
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

    fun currentAccessToken(): String? = prefs.getString("access_token", null)

    fun signOut() {
        synchronized(prefs) {
            prefs.edit().remove("user_profile_json").remove("access_token").remove("refresh_token").apply()
        }
        EvalSampleService.resetState()
        DocumentVaultStore.getInstance(appContext).handleAccountChange(null)
    }

    suspend fun deleteAccountAndCloudData() = withContext(Dispatchers.IO) {
        val user = loadCurrentUser()
        if (user != null && user.isCloudVerified) {
            val (code, _) = authorizedSupabaseRequest(
                path = "/rest/v1/rpc/snapocr_delete_account_data",
                method = "POST",
                bodyBytes = "{}".toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            check(code in 200..299) { "云端账号数据清理失败（HTTP $code），请稍后重试。" }
            synchronized(prefs) {
                prefs.edit()
                    .remove(preferenceKey(user.id))
                    .remove("${preferenceKey(user.id)}.offered")
                    .apply()
            }
            DocumentVaultStore.getInstance(appContext).clearCloudReferences(user.id)
        }
        signOut()
    }

    fun deleteAccount() {
        signOut()
    }

    suspend fun authorizedSupabaseRequest(
        path: String,
        method: String = "GET",
        bodyBytes: ByteArray? = null,
        contentType: String? = null,
        extraHeaders: Map<String, String> = emptyMap()
    ): Pair<Int, String> = withContext(Dispatchers.IO) {
        val user = loadCurrentUser() ?: error("请先登录云端账号。")
        require(user.isCloudVerified) { "请先登录云端账号。" }
        val originalToken = prefs.getString("access_token", null)
        require(originalToken != null && tokenSubject(originalToken) == user.id) { "登录凭证无效，请重新登录。" }

        fun perform(accessToken: String): Pair<Int, String> {
            val conn = (URL(DEFAULT_SUPABASE_URL + path).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 15000
                readTimeout = 25000
                setRequestProperty("apikey", DEFAULT_SUPABASE_PUBLISHABLE_KEY)
                setRequestProperty("Authorization", "Bearer $accessToken")
                if (contentType != null) setRequestProperty("Content-Type", contentType)
                extraHeaders.forEach { (k, v) -> setRequestProperty(k, v) }
                if (bodyBytes != null) doOutput = true
            }
            return try {
                if (bodyBytes != null) {
                    conn.outputStream.use { it.write(bodyBytes) }
                }
                val code = conn.responseCode
                val resp = (if (code in 200..299) conn.inputStream else conn.errorStream)
                    ?.bufferedReader()?.use { it.readText() }.orEmpty()
                code to resp
            } finally {
                conn.disconnect()
            }
        }

        var (status, respBody) = perform(originalToken)
        if (status == 401 || status == 403) {
            val refresh = synchronized(prefs) {
                if (loadCurrentUser()?.id != user.id || prefs.getString("access_token", null) != originalToken) null
                else prefs.getString("refresh_token", null)?.let(::decryptRefreshToken)
            }
            if (refresh != null) {
                val (sCode, sJson) = preferenceRequest(
                    "/auth/v1/token?grant_type=refresh_token",
                    null,
                    JSONObject().put("refresh_token", refresh)
                )
                val nextAccess = sJson.optString("access_token")
                val nextRefresh = sJson.optString("refresh_token")
                if (sCode in 200..299 && tokenSubject(nextAccess) == user.id && nextRefresh.isNotBlank()) {
                    synchronized(prefs) {
                        if (loadCurrentUser()?.id == user.id && prefs.getString("access_token", null) == originalToken) {
                            encryptRefreshToken(nextRefresh)?.let { enc ->
                                prefs.edit().putString("access_token", nextAccess).putString("refresh_token", enc).apply()
                            }
                        }
                    }
                    val retried = perform(nextAccess)
                    status = retried.first
                    respBody = retried.second
                }
            }
        }
        status to respBody
    }

    suspend fun authorizedSupabaseDownloadBytes(path: String): Pair<Int, ByteArray> = withContext(Dispatchers.IO) {
        val user = loadCurrentUser() ?: error("请先登录云端账号。")
        require(user.isCloudVerified) { "请先登录云端账号。" }
        val token = prefs.getString("access_token", null)
        require(token != null && tokenSubject(token) == user.id) { "登录凭证无效，请重新登录。" }
        val conn = (URL(DEFAULT_SUPABASE_URL + path).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15000
            readTimeout = 45000
            setRequestProperty("apikey", DEFAULT_SUPABASE_PUBLISHABLE_KEY)
            setRequestProperty("Authorization", "Bearer $token")
        }
        try {
            val code = conn.responseCode
            val bytes = if (code in 200..299) conn.inputStream.use { it.readBytes() } else ByteArray(0)
            code to bytes
        } finally {
            conn.disconnect()
        }
    }

    private fun preferenceKey(userID: String) = "account_preference_sync.$userID"

    fun accountEditPreferences(userID: String): AccountEditPreferences? =
        if (loadCurrentUser()?.let { it.id == userID && it.isCloudVerified } == true) {
            AccountEditPreferences.decode(prefs.getString(preferenceKey(userID), null))
        } else null

    fun availableEditPreferences(userID: String): PersonalEditPreferences? =
        accountEditPreferences(userID)?.takeIf { it.enabled }?.snapshot

    fun shouldOfferPreferenceSync(userID: String): Boolean = synchronized(prefs) {
        val key = "${preferenceKey(userID)}.offered"
        if (accountEditPreferences(userID)?.enabled != false || prefs.getBoolean(key, false)) return@synchronized false
        prefs.edit().putBoolean(key, true).apply()
        true
    }

    suspend fun syncEditPreferences(
        userID: String, enabled: Boolean? = null, save: PersonalEditPreferences? = null, revision: Long? = null
    ): AccountEditPreferences = preferenceSyncLock.withLock {
        withContext(Dispatchers.IO) {
            require(loadCurrentUser()?.let { it.id == userID && it.isCloudVerified } == true) { "请先登录账号。" }
            require(save?.isValid != false) { "请填写有效的图像模型 ID。" }
            val originalToken = prefs.getString("access_token", null)
            require(originalToken != null && tokenSubject(originalToken) == userID) { "请重新登录后同步偏好。" }
            var token: String = originalToken
            val body = JSONObject().put("desired_enabled", enabled)
                .put("new_snapshot", save?.toJson()).put("expected_revision", revision)
            val path = "/rest/v1/rpc/snapocr_sync_edit_preferences"
            var (status, result) = preferenceRequest(path, token, body)
            if (status == 401 || status == 403) {
                val refresh = synchronized(prefs) {
                    check(loadCurrentUser()?.id == userID && prefs.getString("access_token", null) == token) { "登录状态已改变。" }
                    prefs.getString("refresh_token", null)?.let(::decryptRefreshToken)
                } ?: error("登录凭证已过期，请重新登录后同步偏好。")
                val (sessionStatus, session) = preferenceRequest("/auth/v1/token?grant_type=refresh_token", null,
                    JSONObject().put("refresh_token", refresh))
                val access = session.optString("access_token")
                val next = session.optString("refresh_token")
                check(sessionStatus in 200..299 && tokenSubject(access) == userID && next.isNotBlank()) {
                    "无法续期登录，请重新登录后同步偏好。"
                }
                synchronized(prefs) {
                    check(loadCurrentUser()?.id == userID && prefs.getString("access_token", null) == token) { "登录状态已改变。" }
                    val encrypted = encryptRefreshToken(next) ?: error("无法在此设备保存登录凭证，请重新登录。")
                    prefs.edit().putString("access_token", access).putString("refresh_token", encrypted).apply()
                    token = access
                }
                val retried = preferenceRequest(path, token, body)
                status = retried.first
                result = retried.second
            }
            check(status in 200..299) { "偏好同步失败，请稍后重试。" }
            val account = AccountEditPreferences.decode(result.toString()) ?: error("无法读取账号偏好。")
            synchronized(prefs) {
                check(loadCurrentUser()?.id == userID && prefs.getString("access_token", null) == token) {
                    "登录状态已改变。"
                }
                prefs.edit().putString(preferenceKey(userID), result.toString()).apply()
                preferenceChanges.value += 1
            }
            account
        }
    }

    private fun tokenSubject(token: String): String? = runCatching {
        val parts = token.split('.')
        require(parts.size == 3)
        val json = Base64.decode(parts[1], Base64.URL_SAFE or Base64.NO_WRAP).toString(Charsets.UTF_8)
        JSONObject(json).getString("sub")
    }.getOrNull()

    private fun refreshKey(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(refreshKeyAlias, null) as? SecretKey
        if (existing != null || !create) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(refreshKeyAlias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build())
        return generator.generateKey()
    }

    private fun encryptRefreshToken(token: String): String? = runCatching {
        val key = refreshKey(create = true) ?: error("No device key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
        val content = Base64.encodeToString(cipher.doFinal(token.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
        "$iv.$content"
    }.getOrNull()

    private fun decryptRefreshToken(value: String): String? = runCatching {
        val key = refreshKey(create = false) ?: error("No device key")
        val (iv, content) = value.split('.', limit = 2)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)))
        cipher.doFinal(Base64.decode(content, Base64.NO_WRAP)).toString(Charsets.UTF_8)
    }.getOrNull()

    private fun preferenceRequest(path: String, token: String?, body: JSONObject?): Pair<Int, JSONObject> {
        val conn = (URL(DEFAULT_SUPABASE_URL + path).openConnection() as HttpURLConnection).apply {
            connectTimeout = 12000
            readTimeout = 20000
            setRequestProperty("apikey", DEFAULT_SUPABASE_PUBLISHABLE_KEY)
            if (token != null) setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                requestMethod = "POST"
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
        }
        try {
            if (body != null) conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val status = conn.responseCode
            val data = (if (status in 200..299) conn.inputStream else conn.errorStream)
                ?.bufferedReader()?.use { it.readText() }.orEmpty()
            return status to (runCatching { JSONObject(data) }.getOrNull() ?: JSONObject())
        } finally {
            conn.disconnect()
        }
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
                    "短信暂时发送失败，请稍后重试或使用邮箱验证码。"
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
