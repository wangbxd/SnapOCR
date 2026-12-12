package com.wangbxd.snapocr.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardType
import com.wangbxd.snapocr.BuildConfig
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangbxd.snapocr.model.AuthLoginMethod
import com.wangbxd.snapocr.model.MembershipTier
import com.wangbxd.snapocr.model.PersonalEditPreferences
import com.wangbxd.snapocr.model.UserProfile
import com.wangbxd.snapocr.service.AuthManager
import kotlinx.coroutines.delay
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun UserCenterDialog(
    authManager: AuthManager,
    currentUser: UserProfile?,
    onUserChanged: (UserProfile?) -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var isRegisterMode by remember { mutableStateOf(false) }
    var method by remember { mutableStateOf(AuthLoginMethod.EMAIL) }
    var identifier by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var confirmPassword by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var nickname by remember { mutableStateOf("") }
    var agreed by remember { mutableStateOf(true) }
    var countdown by remember { mutableIntStateOf(0) }

    var isBusy by remember { mutableStateOf(false) }
    var hintMsg by remember { mutableStateOf<String?>(null) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    LaunchedEffect(countdown) {
        if (countdown > 0) {
            delay(1000L)
            countdown -= 1
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = {
                        Text(
                            text = when {
                                currentUser != null -> "个人中心"
                                isRegisterMode -> "注册 / 重置密码"
                                else -> "账号登录"
                            },
                            fontSize = 17.sp
                        )
                    },
                    actions = { TextButton(onClick = onDismiss) { Text("完成") } }
                )
            }
        ) { pad ->
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(pad)
                    .verticalScroll(rememberScrollState())
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                if (currentUser == null) {
                    OutlinedButton(
                        onClick = {
                            runCatching {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(authManager.googleOAuthUrl()))
                                context.startActivity(intent)
                            }.onFailure {
                                errorMsg = "无法打开系统浏览器进行 Google 登录"
                            }
                        },
                        enabled = !isBusy,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("G  使用 Google 账号一键登录", fontWeight = FontWeight.SemiBold)
                    }

                    Text(
                        text = if (BuildConfig.PHONE_AUTH_ENABLED) "或使用邮箱 / 手机号" else "— 或使用邮箱账号 —",
                        fontSize = 11.sp,
                        color = Color.Gray,
                        modifier = Modifier.align(Alignment.CenterHorizontally)
                    )

                    if (BuildConfig.PHONE_AUTH_ENABLED) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            AuthLoginMethod.entries.forEach { option ->
                                FilterChip(selected = method == option, enabled = !isBusy, onClick = {
                                    if (method != option) {
                                        method = option
                                        identifier = ""
                                        code = ""
                                        password = ""
                                        confirmPassword = ""
                                        errorMsg = null
                                        hintMsg = null
                                    }
                                }, label = { Text(option.label) })
                            }
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(
                            selected = !isRegisterMode,
                            onClick = { isRegisterMode = false; errorMsg = null; hintMsg = null },
                            label = { Text("密码登录") }
                        )
                        FilterChip(
                            selected = isRegisterMode,
                            onClick = { isRegisterMode = true; errorMsg = null; hintMsg = null },
                            label = { Text("注册 / 重置密码") }
                        )
                    }

                    OutlinedTextField(
                        value = identifier,
                        onValueChange = { identifier = it },
                        label = { Text(method.placeholder) },
                        keyboardOptions = KeyboardOptions(
                            keyboardType = if (method == AuthLoginMethod.PHONE) KeyboardType.Phone else KeyboardType.Email
                        ),
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )

                    if (!isRegisterMode) {
                        OutlinedTextField(
                            value = password,
                            onValueChange = { password = it },
                            label = { Text("请输入登录密码") },
                            visualTransformation = PasswordVisualTransformation(),
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        Button(
                            onClick = {
                                isBusy = true; errorMsg = null
                                scope.launch {
                                    runCatching { authManager.signInWithPassword(method, identifier, password) }
                                        .onSuccess { user ->
                                            onUserChanged(user)
                                            password = ""
                                        }
                                        .onFailure { errorMsg = it.message }
                                    isBusy = false
                                }
                            },
                            enabled = !isBusy && identifier.isNotBlank() && password.length >= 6,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            if (isBusy) CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                            else Text("登录")
                        }

                        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                            TextButton(onClick = { isRegisterMode = true }) { Text("还没有账号？去注册", fontSize = 12.sp) }
                            TextButton(onClick = { isRegisterMode = true }) { Text("忘记密码？", fontSize = 12.sp, color = Color.Gray) }
                        }
                    } else {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                            OutlinedTextField(
                                value = code,
                                onValueChange = { if (it.length <= 6) code = it },
                                label = { Text("6 位验证码") },
                                singleLine = true,
                                modifier = Modifier.weight(1f)
                            )
                            OutlinedButton(
                                onClick = {
                                    isBusy = true; errorMsg = null; hintMsg = null
                                    scope.launch {
                                        runCatching { authManager.sendVerificationCode(method, identifier) }
                                            .onSuccess {
                                                countdown = 60
                                                hintMsg = "6 位验证码已发送，请查收${if (method == AuthLoginMethod.EMAIL) "邮件" else "短信"}"
                                            }
                                            .onFailure { errorMsg = it.message }
                                        isBusy = false
                                    }
                                },
                                enabled = !isBusy && countdown == 0 && identifier.isNotBlank()
                            ) {
                                Text(if (countdown > 0) "${countdown}s" else "获取验证码")
                            }
                        }

                        OutlinedTextField(
                            value = password,
                            onValueChange = { password = it },
                            label = { Text("设置登录密码（至少 6 位）") },
                            visualTransformation = PasswordVisualTransformation(),
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        OutlinedTextField(
                            value = confirmPassword,
                            onValueChange = { confirmPassword = it },
                            label = { Text("再次确认登录密码") },
                            visualTransformation = PasswordVisualTransformation(),
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        OutlinedTextField(
                            value = nickname,
                            onValueChange = { nickname = it },
                            label = { Text("昵称（选填）") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )

                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked = agreed, onCheckedChange = { agreed = it })
                            Text("我已阅读并同意《用户协议》与《隐私政策》", fontSize = 12.sp, color = Color.Gray)
                        }

                        Button(
                            onClick = {
                                isBusy = true; errorMsg = null
                                scope.launch {
                                    runCatching {
                                        authManager.verifyOTPAndSetPassword(
                                            method, identifier, code, password, confirmPassword, nickname
                                        )
                                    }.onSuccess { user ->
                                        onUserChanged(user)
                                        code = ""; password = ""; confirmPassword = ""
                                    }.onFailure { errorMsg = it.message }
                                    isBusy = false
                                }
                            },
                            enabled = !isBusy && agreed && code.trim().length == 6 && password.length >= 6 && confirmPassword.length >= 6,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            if (isBusy) CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                            else Text("验证并完成注册 / 设置密码")
                        }
                    }

                    hintMsg?.let { Text(it, fontSize = 12.sp, color = Color(0xFF2563EB)) }
                    errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
                } else {
                    val socialPrefs = remember(context) { context.getSharedPreferences("snapocr_social_prefs", Context.MODE_PRIVATE) }
                    val moodKey = "mood_${currentUser.id.lowercase()}"
                    val songTitleKey = "song_title_${currentUser.id.lowercase()}"
                    val songArtistKey = "song_artist_${currentUser.id.lowercase()}"
                    val songLinkKey = "song_link_${currentUser.id.lowercase()}"
                    val songNoteKey = "song_note_${currentUser.id.lowercase()}"
                    var currentMood by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(moodKey, "").orEmpty()) }
                    var songTitle by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songTitleKey, "").orEmpty()) }
                    var songArtist by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songArtistKey, "").orEmpty()) }
                    var songLink by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songLinkKey, "").orEmpty()) }
                    var songNote by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songNoteKey, "").orEmpty()) }
                    var showVipDialog by remember { mutableStateOf(false) }
                    var showSongDialog by remember { mutableStateOf(false) }
                    val moodPresets = listOf("😊 开心", "🎵 听歌中", "☕ 摸鱼中", "🔥 搬砖中", "✨ 灵感爆发", "🌙 有点emo", "🏖️ 度假中", "💪 干劲满满")

                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(currentUser.nickname, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                            Text(
                                "👑 VIP",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.ExtraBold,
                                color = Color(0xFF332005),
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(Color(0xFFF6C945))
                                    .clickable { showVipDialog = true }
                                    .padding(horizontal = 10.dp, vertical = 4.dp)
                            )
                        }
                        Text(currentUser.displayAccount, fontSize = 13.sp, color = Color.Gray)
                        Text("云端账号已安全认证（支持密码直登）", fontSize = 12.sp, color = Color(0xFF16A34A))
                        if (currentMood.isNotBlank()) {
                            Text("当前心情：$currentMood", fontSize = 12.sp, fontWeight = FontWeight.Medium)
                        }
                    }

                    // Mood Tag & Song Sharing Card
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text("今日心情与音乐", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                        Row(
                            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            moodPresets.forEach { preset ->
                                FilterChip(
                                    selected = currentMood == preset,
                                    onClick = {
                                        currentMood = if (currentMood == preset) "" else preset
                                        socialPrefs.edit().putString(moodKey, currentMood).apply()
                                    },
                                    label = { Text(preset, fontSize = 12.sp) }
                                )
                            }
                        }

                        if (songTitle.isNotBlank()) {
                            Text("🎵 《$songTitle》${if (songArtist.isNotBlank()) " - $songArtist" else ""}", fontWeight = FontWeight.Medium, fontSize = 14.sp)
                            if (songNote.isNotBlank()) Text("“$songNote”", fontSize = 12.sp, color = Color.Gray)
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                                Button(
                                    onClick = {
                                        val shareText = buildString {
                                            if (currentMood.isNotBlank()) appendLine("${currentUser.nickname} 此刻心情：$currentMood")
                                            append("🎵 分享一首歌：《$songTitle》")
                                            if (songArtist.isNotBlank()) append(" - $songArtist")
                                            if (songNote.isNotBlank()) append("\n💬 $songNote")
                                            if (songLink.isNotBlank()) append("\n🔗 $songLink")
                                        }
                                        val intent = Intent(Intent.ACTION_SEND).apply {
                                            type = "text/plain"
                                            putExtra(Intent.EXTRA_TEXT, shareText)
                                        }
                                        context.startActivity(Intent.createChooser(intent, "分享歌曲"))
                                    },
                                    modifier = Modifier.weight(1f)
                                ) { Text("分享歌曲", fontSize = 12.sp) }
                                OutlinedButton(onClick = { showSongDialog = true }) { Text("编辑", fontSize = 12.sp) }
                            }
                        } else {
                            OutlinedButton(onClick = { showSongDialog = true }, modifier = Modifier.fillMaxWidth()) {
                                Text("🎵 分享一首此刻在听的歌")
                            }
                        }
                    }

                    if (currentUser.isCloudVerified) PersonalPreferencePanel(authManager, currentUser.id)

                    if (showVipDialog) {
                        AlertDialog(
                            onDismissRequest = { showVipDialog = false },
                            title = { Text("👑 SnapOCR VIP 会员介绍") },
                            text = {
                                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    MembershipTier.entries.forEach { tier ->
                                        Column(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .clip(RoundedCornerShape(10.dp))
                                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                                .padding(10.dp)
                                        ) {
                                            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                                Text(tier.label, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                                                Text(tier.badgeText, fontSize = 12.sp, color = Color(0xFF2563EB))
                                            }
                                            Spacer(Modifier.height(4.dp))
                                            Text(tier.perkDescription, fontSize = 12.sp, color = Color.Gray)
                                        }
                                    }
                                }
                            },
                            confirmButton = { TextButton(onClick = { showVipDialog = false }) { Text("关闭") } }
                        )
                    }

                    if (showSongDialog) {
                        var draftTitle by remember(songTitle) { mutableStateOf(songTitle) }
                        var draftArtist by remember(songArtist) { mutableStateOf(songArtist) }
                        var draftLink by remember(songLink) { mutableStateOf(songLink) }
                        var draftNote by remember(songNote) { mutableStateOf(songNote) }
                        AlertDialog(
                            onDismissRequest = { showSongDialog = false },
                            title = { Text("分享一首歌") },
                            text = {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    OutlinedTextField(value = draftTitle, onValueChange = { draftTitle = it }, label = { Text("歌名（必填）") }, singleLine = true)
                                    OutlinedTextField(value = draftArtist, onValueChange = { draftArtist = it }, label = { Text("歌手（选填）") }, singleLine = true)
                                    OutlinedTextField(value = draftLink, onValueChange = { draftLink = it }, label = { Text("歌曲链接（选填）") }, singleLine = true)
                                    OutlinedTextField(value = draftNote, onValueChange = { draftNote = it }, label = { Text("分享语（选填）") }, singleLine = true)
                                }
                            },
                            confirmButton = {
                                TextButton(onClick = {
                                    songTitle = draftTitle.trim()
                                    songArtist = draftArtist.trim()
                                    songLink = draftLink.trim()
                                    songNote = draftNote.trim()
                                    socialPrefs.edit()
                                        .putString(songTitleKey, songTitle)
                                        .putString(songArtistKey, songArtist)
                                        .putString(songLinkKey, songLink)
                                        .putString(songNoteKey, songNote)
                                        .apply()
                                    showSongDialog = false
                                }) { Text("保存") }
                            },
                            dismissButton = { TextButton(onClick = { showSongDialog = false }) { Text("取消") } }
                        )
                    }

                    OutlinedButton(
                        onClick = { authManager.signOut(); onUserChanged(null) },
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("退出登录") }

                    Button(
                        onClick = { showDeleteConfirm = true },
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFDC2626)),
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("注销账号（永久删除本地凭证）") }
                }
            }
        }
    }

    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("确认注销账号？") },
            text = { Text("注销后将清除当前账号登录状态与本地凭证，确认继续？") },
            confirmButton = {
                TextButton(onClick = {
                    authManager.deleteAccount()
                    onUserChanged(null)
                    showDeleteConfirm = false
                }) { Text("确认注销", color = Color.Red) }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun PersonalPreferencePanel(auth: AuthManager, userID: String) {
    val scope = rememberCoroutineScope()
    val updates by auth.preferenceUpdates.collectAsState()
    var baseline by remember(userID) { mutableStateOf(auth.accountEditPreferences(userID)) }
    var draft by remember(userID) { mutableStateOf(baseline?.snapshot ?: PersonalEditPreferences()) }
    var askToEnable by remember(userID) { mutableStateOf(false) }
    var busy by remember(userID) { mutableStateOf(false) }
    var status by remember(userID) { mutableStateOf<String?>(null) }

    LaunchedEffect(userID, updates) {
        val latest = auth.accountEditPreferences(userID)
        if (latest?.enabled != true || baseline == null || draft == baseline?.snapshot) {
            baseline = latest
            draft = latest?.snapshot ?: PersonalEditPreferences()
        }
        if (auth.shouldOfferPreferenceSync(userID)) askToEnable = true
    }

    fun synchronize(enabled: Boolean? = null, save: PersonalEditPreferences? = null) {
        val revision = baseline?.revision
        busy = true
        scope.launch {
            try {
                val restored = auth.syncEditPreferences(userID, enabled, save, revision)
                baseline = restored
                draft = restored.snapshot
                status = when {
                    restored.conflict -> "账号偏好已在其他设备更新。已载入最新偏好，请确认后重新编辑。"
                    save != null -> "已保存到账号。"
                    restored.enabled -> "已恢复账号偏好。"
                    else -> "账号偏好同步已关闭。"
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                status = error.localizedMessage ?: "偏好同步失败，请稍后重试。"
            } finally {
                busy = false
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("个人偏好同步", fontWeight = FontWeight.SemiBold)
        if (baseline?.enabled == true) {
            PreferenceChoice("默认修图引擎", draft.preferAI, !busy, { draft = draft.copy(preferAI = it) },
                on = "AI 无痕精修", off = "本地极速修图")
            Text("首选服务商")
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(draft.provider == null, {
                    if (draft.provider != null) draft = draft.copy(provider = null, model = null)
                }, label = { Text("跟随推荐") }, enabled = !busy)
                PersonalEditPreferences.providers.forEach { provider ->
                    FilterChip(draft.provider == provider, {
                        if (draft.provider != provider) draft = draft.copy(provider = provider, model = null)
                    }, label = { Text(provider.displayName) }, enabled = !busy)
                }
            }
            OutlinedTextField(draft.model.orEmpty(), { draft = draft.copy(model = it.takeIf(String::isNotEmpty)) },
                label = { Text("图像模型 ID（留空跟随推荐）") }, singleLine = true, enabled = !busy,
                modifier = Modifier.fillMaxWidth())
            Text("默认本地字体")
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(draft.font == null, { draft = draft.copy(font = null) },
                    label = { Text("跟随推荐") }, enabled = !busy)
                PersonalEditPreferences.fonts.forEach { font ->
                    FilterChip(draft.font == font, { draft = draft.copy(font = font) },
                        label = { Text(font) }, enabled = !busy)
                }
            }
            PreferenceChoice("自动匹配原字样式", draft.autoMatchStyle, !busy, { draft = draft.copy(autoMatchStyle = it) })
            PreferenceChoice("视觉风格诊断", draft.analyzeStyle, !busy, { draft = draft.copy(analyzeStyle = it) })
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = {
                    synchronize(save = draft.copy(model = draft.model?.trim()?.takeIf { it.isNotEmpty() }))
                }, enabled = !busy && draft != baseline?.snapshot) { Text("保存到账号") }
                OutlinedButton(onClick = { synchronize() }, enabled = !busy) { Text("拉取偏好") }
            }
            TextButton(onClick = { synchronize(enabled = false) }, enabled = !busy) { Text("在账号上关闭同步") }
        } else if (baseline != null) {
            Text("开启后可用同一账号恢复常用模型和样式。同步范围包含设置，照片、改字记录和 API Key 留在本机。")
            Button(onClick = { askToEnable = true }, enabled = !busy) { Text("开启并恢复偏好") }
        } else {
            OutlinedButton(onClick = { synchronize() }, enabled = !busy) { Text("检查账号同步状态") }
        }
        if (busy) CircularProgressIndicator(modifier = Modifier.size(18.dp))
        status?.let { Text(it, fontSize = 12.sp) }
    }

    if (askToEnable) {
        AlertDialog(
            onDismissRequest = { askToEnable = false },
            title = { Text("开启个人偏好同步？") },
            text = { Text("同意后，登录当前账号的兼容设备可自动恢复偏好。") },
            confirmButton = {
                TextButton(onClick = { askToEnable = false; synchronize(enabled = true) }) { Text("同意并拉取") }
            },
            dismissButton = { TextButton(onClick = { askToEnable = false }) { Text("暂不开启") } }
        )
    }
}

@Composable
private fun PreferenceChoice(
    label: String, value: Boolean?, enabled: Boolean, onSelect: (Boolean?) -> Unit,
    on: String = "开启", off: String = "关闭"
) {
    Text(label)
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        FilterChip(value == null, { onSelect(null) }, label = { Text("跟随推荐") }, enabled = enabled)
        FilterChip(value == true, { onSelect(true) }, label = { Text(on) }, enabled = enabled)
        FilterChip(value == false, { onSelect(false) }, label = { Text(off) }, enabled = enabled)
    }
}
