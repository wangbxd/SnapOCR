package com.wangbxd.snapocr.ui

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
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
import com.wangbxd.snapocr.service.AgentPolicyStore
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.EvalSampleService
import kotlinx.coroutines.delay
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun UserCenterDialog(
    authManager: AuthManager,
    currentUser: UserProfile?,
    onUserChanged: (UserProfile?) -> Unit,
    onOpenDocuments: () -> Unit = {},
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
                    val songPreviewKey = "song_preview_${currentUser.id.lowercase()}"
                    var currentMood by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(moodKey, "").orEmpty()) }
                    var songTitle by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songTitleKey, "").orEmpty()) }
                    var songArtist by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songArtistKey, "").orEmpty()) }
                    var songLink by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songLinkKey, "").orEmpty()) }
                    var songNote by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songNoteKey, "").orEmpty()) }
                    var songPreview by remember(currentUser.id) { mutableStateOf(socialPrefs.getString(songPreviewKey, "").orEmpty()) }
                    var showVipDialog by remember { mutableStateOf(false) }
                    var showMoodMusicDropdown by remember { mutableStateOf(false) }
                    var customMoodDraft by remember { mutableStateOf("") }
                    var importStatus by remember { mutableStateOf<String?>(null) }
                    var importingSong by remember { mutableStateOf(false) }
                    var playingPreviewUrl by remember { mutableStateOf<String?>(null) }
                    var activePlayer by remember { mutableStateOf<MediaPlayer?>(null) }
                    val moodPresets = listOf("😊 开心", "🎵 听歌中", "☕ 摸鱼中", "🔥 搬砖中", "✨ 灵感爆发", "🌙 有点emo", "🏖️ 度假中", "💪 干劲满满")

                    fun stopMusic() {
                        runCatching { activePlayer?.stop(); activePlayer?.release() }
                        activePlayer = null
                        playingPreviewUrl = null
                    }

                    fun toggleMusic(url: String) {
                        if (url.isBlank()) return
                        if (playingPreviewUrl == url && activePlayer != null) {
                            stopMusic()
                            return
                        }
                        stopMusic()
                        playingPreviewUrl = url
                        runCatching {
                            val mp = MediaPlayer().apply {
                                setAudioAttributes(
                                    AudioAttributes.Builder()
                                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                                        .setUsage(AudioAttributes.USAGE_MEDIA)
                                        .build()
                                )
                                setDataSource(url)
                                setOnPreparedListener { it.start() }
                                setOnCompletionListener { stopMusic() }
                                setOnErrorListener { _, _, _ -> stopMusic(); true }
                                prepareAsync()
                            }
                            activePlayer = mp
                        }.onFailure { stopMusic() }
                    }

                    DisposableEffect(Unit) {
                        onDispose { stopMusic() }
                    }

                    fun persistSong(title: String, artist: String, link: String, note: String, preview: String) {
                        songTitle = title; songArtist = artist; songLink = link; songNote = note; songPreview = preview
                        socialPrefs.edit()
                            .putString(songTitleKey, title)
                            .putString(songArtistKey, artist)
                            .putString(songLinkKey, link)
                            .putString(songNoteKey, note)
                            .putString(songPreviewKey, preview)
                            .apply()
                    }

                    val capsuleText = when {
                        currentMood.isNotBlank() && songTitle.isNotBlank() -> "$currentMood · 🎵 $songTitle"
                        currentMood.isNotBlank() -> currentMood
                        songTitle.isNotBlank() -> "🎵 $songTitle"
                        else -> "✨ 选心情与音乐"
                    }

                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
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

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                if (showMoodMusicDropdown) "$capsuleText ⌃" else "$capsuleText ⌄",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(MaterialTheme.colorScheme.surface)
                                    .clickable { showMoodMusicDropdown = !showMoodMusicDropdown }
                                    .padding(horizontal = 10.dp, vertical = 6.dp)
                            )
                            if (songPreview.isNotBlank()) {
                                val isPlaying = playingPreviewUrl == songPreview
                                Text(
                                    if (isPlaying) "⏸" else "▶",
                                    fontSize = 12.sp,
                                    color = if (isPlaying) Color(0xFF332005) else MaterialTheme.colorScheme.onPrimary,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(if (isPlaying) Color(0xFFF6C945) else MaterialTheme.colorScheme.primary)
                                        .clickable { toggleMusic(songPreview) }
                                        .padding(horizontal = 9.dp, vertical = 5.dp)
                                )
                            }
                            if (songTitle.isNotBlank()) {
                                Text(
                                    "分享",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(MaterialTheme.colorScheme.surface)
                                        .clickable {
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
                                        }
                                        .padding(horizontal = 9.dp, vertical = 5.dp)
                                )
                            }
                        }
                    }

                    if (showMoodMusicDropdown) {
                        val knownMusicApps = listOf(
                            "QQ音乐" to "com.tencent.qqmusic",
                            "网易云音乐" to "com.netease.cloudmusic",
                            "酷狗音乐" to "com.kugou.android",
                            "汽水音乐" to "com.luna.music",
                            "酷我音乐" to "cn.kuwo.player",
                            "Apple Music" to "com.apple.android.music"
                        )
                        val installedMusicApps = remember(context) {
                            knownMusicApps.filter { (_, pkg) ->
                                runCatching { context.packageManager.getLaunchIntentForPackage(pkg) != null }.getOrDefault(false)
                            }
                        }

                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text("心情与音乐", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                                TextButton(onClick = { showMoodMusicDropdown = false }) { Text("收起", fontSize = 12.sp) }
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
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

                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                OutlinedTextField(
                                    value = customMoodDraft,
                                    onValueChange = { customMoodDraft = it },
                                    label = { Text("自定义心情") },
                                    singleLine = true,
                                    modifier = Modifier.weight(1f)
                                )
                                Button(
                                    enabled = customMoodDraft.isNotBlank(),
                                    onClick = {
                                        currentMood = "✨ ${customMoodDraft.trim().take(12)}"
                                        socialPrefs.edit().putString(moodKey, currentMood).apply()
                                        customMoodDraft = ""
                                    }
                                ) { Text("确定", fontSize = 12.sp) }
                            }

                            if (songTitle.isNotBlank()) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(MaterialTheme.colorScheme.surface)
                                        .padding(10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                                ) {
                                    Column(Modifier.weight(1f)) {
                                        Text("🎵 $songTitle", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                                        if (songArtist.isNotBlank()) Text(songArtist, fontSize = 11.sp, color = Color.Gray, maxLines = 1)
                                    }
                                    if (songPreview.isNotBlank()) {
                                        val isPlaying = playingPreviewUrl == songPreview
                                        TextButton(onClick = { toggleMusic(songPreview) }) {
                                            Text(if (isPlaying) "暂停" else "播放", fontSize = 12.sp)
                                        }
                                    }
                                    TextButton(onClick = {
                                        stopMusic()
                                        persistSong("", "", "", "", "")
                                        importStatus = null
                                    }) { Text("删除", color = Color(0xFFDC2626), fontSize = 12.sp) }
                                }
                            }

                            if (installedMusicApps.isNotEmpty()) {
                                Row(
                                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    installedMusicApps.forEach { (appName, pkg) ->
                                        OutlinedButton(onClick = {
                                            importStatus = "在$appName 复制歌曲链接后切回，点下方按钮自动识别并本地播放"
                                            context.packageManager.getLaunchIntentForPackage(pkg)?.let {
                                                context.startActivity(it)
                                            }
                                        }) { Text("去$appName 选歌", fontSize = 11.sp) }
                                    }
                                }
                            }

                            OutlinedButton(
                                enabled = !importingSong,
                                onClick = {
                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                    val raw = cm?.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty().trim()
                                    val parsed = parseSharedMusicClipboard(raw)
                                    if (parsed == null) {
                                        importStatus = "剪贴板里还没有音乐链接，请先去 QQ音乐 / 网易云复制链接。"
                                    } else {
                                        importingSong = true
                                        importStatus = "正在解析歌曲信息并匹配本地播放音源…"
                                        scope.launch {
                                            var finalTitle = parsed.first
                                            var finalArtist = parsed.second
                                            if (parsed.third.isNotBlank()) {
                                                val remote = runCatching { resolveMusicLinkMetadata(parsed.third) }.getOrNull()
                                                if (remote != null) {
                                                    if (remote.first.isNotBlank()) finalTitle = remote.first
                                                    if (remote.second.isNotBlank()) finalArtist = remote.second
                                                }
                                            }
                                            var preview = ""
                                            val queries = listOf("$finalTitle $finalArtist".trim(), finalTitle).filter { it.isNotBlank() }
                                            for (q in queries) {
                                                val hit = runCatching { searchOnlineMusic(q).firstOrNull() }.getOrNull()
                                                if (hit != null) {
                                                    preview = hit.previewUrl
                                                    if (finalArtist.isBlank()) finalArtist = hit.artist
                                                    break
                                                }
                                            }
                                            persistSong(finalTitle, finalArtist, parsed.third, "", preview)
                                            importStatus = if (preview.isNotBlank()) {
                                                "已识别《$finalTitle》，可直接点击 ▶ 在 App 内播放！"
                                            } else {
                                                "已识别《$finalTitle》，暂未匹配到试听流，可分享或跳回原音乐 App 播放。"
                                            }
                                            importingSong = false
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text(if (importingSong) "正在识别并匹配本地播放…" else "自动识别刚复制的音乐链接", fontSize = 12.sp)
                            }

                            importStatus?.let { Text(it, fontSize = 11.sp, color = Color.Gray) }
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

                    OutlinedButton(
                        onClick = { authManager.signOut(); onUserChanged(null) },
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("退出登录") }

                    val policyStore = remember(context) { AgentPolicyStore.getInstance(context) }
                    val activePolicy by policyStore.activePolicy.collectAsState()
                    val policyRefreshing by policyStore.isRefreshing.collectAsState()
                    val inviteStatus by EvalSampleService.inviteStatus.collectAsState()
                    var showMyContributions by remember { mutableStateOf(false) }
                    var showAdminConsole by remember { mutableStateOf(false) }
                    var showProfileDetail by remember { mutableStateOf(false) }
                    var showOfflineEngine by remember { mutableStateOf(false) }

                    if (inviteStatus.isAdmin) {
                        Button(
                            onClick = { showAdminConsole = true },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text("管理员控制台（审批 / Agent 升级日志 / 策略 JSON）")
                        }
                    }

                    if (showAdminConsole) {
                        AdminConsoleDialog(
                            authManager = authManager,
                            policyStore = policyStore,
                            onDismiss = { showAdminConsole = false }
                        )
                    }

                    OutlinedButton(
                        onClick = onOpenDocuments,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("我的文档（扫描归档与证件 1:1 拼版）")
                    }

                    OutlinedButton(
                        onClick = { showOfflineEngine = true },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("离线引擎与字体包管理（LaMa / 3500字子集）")
                    }

                    if (showOfflineEngine) {
                        OfflineEngineDialog(onDismiss = { showOfflineEngine = false })
                    }

                    OutlinedButton(
                        onClick = { showProfileDetail = true },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("个人资料（查看账号详情与 ID）")
                    }

                    if (showProfileDetail) {
                        UserProfileDetailDialog(
                            user = currentUser,
                            inviteInvited = inviteStatus.invited,
                            inviteUsed = inviteStatus.usedThisMonth,
                            inviteQuota = inviteStatus.quotaPerMonth,
                            policyVersion = activePolicy?.let { "v${it.version}" } ?: "内置默认",
                            onDismiss = { showProfileDetail = false }
                        )
                    }

                    OutlinedButton(
                        onClick = { showMyContributions = true },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(if (inviteStatus.invited) "我的贡献记录（已受邀）" else "我的贡献记录")
                    }

                    OutlinedButton(
                        onClick = {
                            scope.launch { policyStore.refreshIfNeeded(authManager, force = true) }
                        },
                        enabled = !policyRefreshing,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        val verText = activePolicy?.let { "v${it.version}" } ?: "内置默认"
                        Text(if (policyRefreshing) "正在检查编排策略…" else "编排策略：$verText（点击检查更新）")
                    }

                    if (showMyContributions) {
                        MyContributionsDialog(
                            authManager = authManager,
                            onDismiss = { showMyContributions = false }
                        )
                    }

                    Button(
                        onClick = { showDeleteConfirm = true },
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFDC2626)),
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("注销账号（永久删除云端与本地数据）") }
                }
            }
        }
    }

    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { if (!isBusy) showDeleteConfirm = false },
            title = { Text("确认注销账号？") },
            text = { Text("注销后将永久清除云端偏好、作品、头像、已贡献样本与本地登录凭证，且无法恢复，确认继续？") },
            confirmButton = {
                TextButton(
                    enabled = !isBusy,
                    onClick = {
                        isBusy = true
                        errorMsg = null
                        scope.launch {
                            runCatching { authManager.deleteAccountAndCloudData() }
                                .onSuccess {
                                    isBusy = false
                                    showDeleteConfirm = false
                                    onUserChanged(null)
                                }
                                .onFailure {
                                    isBusy = false
                                    showDeleteConfirm = false
                                    errorMsg = it.message ?: "注销失败，请稍后重试。"
                                }
                        }
                    }
                ) { Text("确认永久注销", color = Color.Red) }
            },
            dismissButton = {
                TextButton(enabled = !isBusy, onClick = { showDeleteConfirm = false }) { Text("取消") }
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

private data class AndroidMusicTrack(
    val title: String,
    val artist: String,
    val previewUrl: String,
    val trackUrl: String
)

private suspend fun searchOnlineMusic(term: String): List<AndroidMusicTrack> = withContext(Dispatchers.IO) {
    val encoded = URLEncoder.encode(term, "UTF-8")
    val endpoint = "https://itunes.apple.com/search?term=$encoded&media=music&entity=song&country=cn&lang=zh_cn&limit=10"
    val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
        requestMethod = "GET"
        connectTimeout = 10000
        readTimeout = 12000
    }
    try {
        val code = conn.responseCode
        if (code !in 200..299) return@withContext emptyList()
        val body = conn.inputStream.bufferedReader().use { it.readText() }
        val arr = JSONObject(body).optJSONArray("results") ?: return@withContext emptyList()
        val list = mutableListOf<AndroidMusicTrack>()
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            val preview = obj.optString("previewUrl").trim()
            if (preview.isEmpty()) continue
            list.add(
                AndroidMusicTrack(
                    title = obj.optString("trackName").ifBlank { "未知曲目" },
                    artist = obj.optString("artistName"),
                    previewUrl = preview,
                    trackUrl = obj.optString("trackViewUrl")
                )
            )
        }
        list
    } finally {
        conn.disconnect()
    }
}

private fun parseSharedMusicClipboard(raw: String): Triple<String, String, String>? {
    if (raw.isBlank()) return null
    val urlRegex = Regex("""https?://\S+""")
    val link = urlRegex.find(raw)?.value.orEmpty()
    val bookMatch = Regex("""《([^》]+)》""").find(raw)?.groupValues?.getOrNull(1)?.trim()
    val cornerMatch = Regex("""「([^」]+)」""").find(raw)?.groupValues?.getOrNull(1)?.trim()
    var title = bookMatch ?: cornerMatch ?: ""
    var artist = Regex("""分享(.+?)的单曲""").find(raw)?.groupValues?.getOrNull(1)?.trim().orEmpty()
    if (title.isBlank()) {
        val cleaned = raw.replace(link, "").trim()
        if (cleaned.contains(" - ")) {
            val parts = cleaned.split(" - ")
            title = parts.firstOrNull().orEmpty().trim()
            if (artist.isBlank() && parts.size > 1) artist = parts[1].trim()
        } else if (cleaned.isNotBlank()) {
            title = cleaned.take(36)
        }
    }
    if (title.isBlank() && link.isBlank()) return null
    return Triple(title.ifBlank { "分享的歌曲" }, artist, link)
}

private suspend fun resolveMusicLinkMetadata(urlString: String): Pair<String, String>? = withContext(Dispatchers.IO) {
    val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
        requestMethod = "GET"
        instanceFollowRedirects = true
        connectTimeout = 8000
        readTimeout = 8000
        setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36")
    }
    try {
        val html = conn.inputStream.bufferedReader().use { it.readText() }
        val og = Regex("""<meta[^>]*property=["']og:title["'][^>]*content=["']([^"']+)["']""", RegexOption.IGNORE_CASE)
            .find(html)?.groupValues?.getOrNull(1)
        val rawTitle = (og ?: Regex("""<title[^>]*>([^<]+)</title>""", RegexOption.IGNORE_CASE)
            .find(html)?.groupValues?.getOrNull(1))?.trim().orEmpty()
        if (rawTitle.isBlank()) return@withContext null
        var cleaned = rawTitle.replace("&amp;", "&").replace("&quot;", "\"").replace("&#39;", "'").trim()
        listOf("-QQ音乐", "- QQ音乐", "_QQ音乐", " - 网易云音乐", "-网易云音乐", " - 单曲 - 网易云音乐", " - 酷狗音乐", " - 汽水音乐", " - Apple Music", " on Apple Music")
            .forEach { suffix ->
                val idx = cleaned.indexOf(suffix)
                if (idx >= 0) cleaned = cleaned.substring(0, idx).trim()
            }
        val book = Regex("""《([^》]+)》""").find(cleaned)?.groupValues?.getOrNull(1)?.trim()
        if (!book.isNullOrBlank()) return@withContext book to ""
        if (cleaned.contains(" - ")) {
            val parts = cleaned.split(" - ").map { it.trim() }
            if (parts.size >= 2 && parts[0].isNotBlank()) return@withContext parts[0] to parts[1]
        }
        if (cleaned.contains("-")) {
            val parts = cleaned.split("-").map { it.trim() }
            if (parts.size >= 2 && parts[0].isNotBlank()) return@withContext parts[0] to parts[1]
        }
        cleaned to ""
    } catch (_: Exception) {
        null
    } finally {
        conn.disconnect()
    }
}


@Composable
private fun UserProfileDetailDialog(
    user: UserProfile,
    inviteInvited: Boolean,
    inviteUsed: Int,
    inviteQuota: Int,
    policyVersion: String,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("个人资料", fontWeight = FontWeight.Bold) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                ProfileInfoRow("昵称", user.nickname)
                ProfileInfoRow("绑定手机号", user.phone?.takeIf { it.isNotBlank() } ?: "未绑定")
                ProfileInfoRow("绑定邮箱", user.email?.takeIf { it.isNotBlank() } ?: "未绑定")
                ProfileInfoRow("会员等级", user.tier.label)
                ProfileInfoRow("认证状态", if (user.isCloudVerified) "云端安全认证" else "本地账号")
                ProfileInfoRow(
                    "受邀评测资格",
                    if (inviteInvited) "已受邀（本月 $inviteUsed / $inviteQuota）" else "未开通"
                )
                ProfileInfoRow("编排策略版本", policyVersion)
                ProfileInfoRow("客户端版本", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")

                HorizontalDivider()
                Text("账号 ID", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(user.id, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurface)
                TextButton(onClick = {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                    clipboard.setPrimaryClip(android.content.ClipData.newPlainText("SnapOCR User ID", user.id))
                    copied = true
                }) {
                    Text(if (copied) "已复制账号 ID" else "复制账号 ID", fontSize = 12.sp)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    )
}

@Composable
private fun ProfileInfoRow(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, fontSize = 13.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun OfflineEngineDialog(onDismiss: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    val progress by com.wangbxd.snapocr.service.OfflineNeuralEngine.downloadProgress.collectAsState()

    var enabled by remember {
        com.wangbxd.snapocr.service.OfflineNeuralEngine.init(context)
        mutableStateOf(com.wangbxd.snapocr.service.OfflineNeuralEngine.isEnabled())
    }
    var modelInstalled by remember {
        mutableStateOf(com.wangbxd.snapocr.service.OfflineNeuralEngine.installedModelFile(context) != null)
    }
    var installedFonts by remember {
        mutableStateOf(com.wangbxd.snapocr.service.OfflineNeuralEngine.installedFontIds(context))
    }
    var cacheMB by remember {
        mutableStateOf(com.wangbxd.snapocr.service.OfflineNeuralEngine.cacheSizeMB(context))
    }
    var manifest by remember {
        mutableStateOf<com.wangbxd.snapocr.service.OfflineAssetManifest?>(null)
    }
    var statusMsg by remember { mutableStateOf<String?>(null) }
    var activeJob by remember { mutableStateOf<Job?>(null) }

    fun refreshLocal() {
        modelInstalled = com.wangbxd.snapocr.service.OfflineNeuralEngine.installedModelFile(context) != null
        installedFonts = com.wangbxd.snapocr.service.OfflineNeuralEngine.installedFontIds(context)
        cacheMB = com.wangbxd.snapocr.service.OfflineNeuralEngine.cacheSizeMB(context)
    }

    LaunchedEffect(Unit) {
        val m = com.wangbxd.snapocr.service.OfflineNeuralEngine.fetchManifest()
        manifest = m
        if (m != null) statusMsg = "已同步离线资源清单 v${m.version}"
    }

    AlertDialog(
        onDismissRequest = {
            if (activeJob == null) onDismiss()
        },
        title = { Text("离线引擎与字体包管理", fontSize = 16.sp, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("启用高级离线消除（LaMa）", fontSize = 13.sp, fontWeight = FontWeight.Medium)
                        Text(
                            if (modelInstalled) "已安装 · 大面积/复杂纹理自动路由" else "未下载 · 自动使用极速 PatchMatch",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Switch(
                        checked = enabled,
                        onCheckedChange = {
                            enabled = it
                            com.wangbxd.snapocr.service.OfflineNeuralEngine.setEnabled(context, it)
                        }
                    )
                }

                ProfileInfoRow("本地缓存占用", String.format("%.1f MB", cacheMB))

                if (activeJob != null) {
                    LinearProgressIndicator(
                        progress = { progress.coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("下载并做 SHA-256 校验中… ${(progress * 100).toInt()}%", fontSize = 11.sp)
                        TextButton(onClick = {
                            activeJob?.cancel()
                            activeJob = null
                            statusMsg = "已取消下载"
                        }) { Text("取消", fontSize = 12.sp) }
                    }
                } else {
                    Button(
                        onClick = {
                            statusMsg = "正在拉取离线模型…"
                            activeJob = scope.launch {
                                try {
                                    statusMsg = com.wangbxd.snapocr.service.OfflineNeuralEngine.downloadLamaModel(context, manifest)
                                    refreshLocal()
                                } catch (e: kotlinx.coroutines.CancellationException) {
                                    statusMsg = "已取消下载"
                                } catch (e: Exception) {
                                    statusMsg = "下载失败：${e.message}"
                                } finally {
                                    activeJob = null
                                }
                            }
                        },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(if (modelInstalled) "重新检查/更新 LaMa 离线引擎" else "按需下载 LaMa 离线引擎（约 30 MB）", fontSize = 13.sp)
                    }
                }

                if (cacheMB > 0.05 || modelInstalled || installedFonts.isNotEmpty()) {
                    OutlinedButton(
                        onClick = {
                            com.wangbxd.snapocr.service.OfflineNeuralEngine.clearCache(context)
                            refreshLocal()
                            statusMsg = "已清理全部离线缓存"
                        },
                        enabled = activeJob == null,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("清理离线引擎与字体缓存", fontSize = 12.sp)
                    }
                }

                statusMsg?.let {
                    Text(it, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }

                HorizontalDivider()
                Text("高频印刷体 3500 字子集字体包", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                com.wangbxd.snapocr.service.OfflineNeuralEngine.availableFontPacks.forEach { spec ->
                    val installed = spec.id in installedFonts
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(spec.displayName, fontSize = 12.sp)
                            Text("约 ${spec.approxSizeMB} MB · SHA-256 校验", fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (installed) {
                            Text("已安装", fontSize = 11.sp, color = Color(0xFF2E7D32), fontWeight = FontWeight.SemiBold)
                        } else {
                            TextButton(
                                enabled = activeJob == null,
                                onClick = {
                                    activeJob = scope.launch {
                                        try {
                                            statusMsg = com.wangbxd.snapocr.service.OfflineNeuralEngine.downloadFontPack(context, spec, manifest)
                                            refreshLocal()
                                        } catch (e: kotlinx.coroutines.CancellationException) {
                                            statusMsg = "已取消下载"
                                        } catch (e: Exception) {
                                            statusMsg = "字体下载失败：${e.message}"
                                        } finally {
                                            activeJob = null
                                        }
                                    }
                                }
                            ) { Text("下载", fontSize = 12.sp) }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss, enabled = activeJob == null) { Text("关闭") }
        }
    )
}
