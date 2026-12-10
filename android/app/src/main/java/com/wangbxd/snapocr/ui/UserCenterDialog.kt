package com.wangbxd.snapocr.ui

import androidx.compose.foundation.background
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
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangbxd.snapocr.model.AuthBackendMode
import com.wangbxd.snapocr.model.AuthLoginMethod
import com.wangbxd.snapocr.model.MembershipTier
import com.wangbxd.snapocr.model.UserProfile
import com.wangbxd.snapocr.service.AuthManager
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun UserCenterDialog(
    authManager: AuthManager,
    currentUser: UserProfile?,
    onUserChanged: (UserProfile?) -> Unit,
    onDismiss: () -> Unit
) {
    val scope = rememberCoroutineScope()
    var method by remember { mutableStateOf(AuthLoginMethod.EMAIL) }
    var backendMode by remember { mutableStateOf(authManager.backendMode) }
    var identifier by remember { mutableStateOf("") }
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
                    title = { Text(if (currentUser != null) "个人中心" else "登录 / 注册", fontSize = 17.sp) },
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
                    Text("欢迎使用拍照识字 · SnapOCR", fontWeight = FontWeight.Bold, fontSize = 18.sp)
                    Text("支持邮箱与手机号 6 位验证码登录/注册，与 iOS 端共用同一云端账号。", fontSize = 12.sp, color = Color.Gray)

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        AuthLoginMethod.entries.forEach { m ->
                            FilterChip(
                                selected = method == m,
                                onClick = { method = m; identifier = ""; code = ""; errorMsg = null },
                                label = { Text("${m.label}验证码") }
                            )
                        }
                    }

                    OutlinedTextField(
                        value = identifier,
                        onValueChange = { identifier = it },
                        label = { Text(method.placeholder) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )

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
                                        .onSuccess { demo ->
                                            countdown = 60
                                            if (demo.isNotEmpty()) {
                                                code = demo
                                                hintMsg = "【演示模式】验证码：$demo"
                                            } else {
                                                hintMsg = "6 位验证码已发送，请查收${if (method == AuthLoginMethod.EMAIL) "邮件" else "短信"}"
                                            }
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
                        value = nickname,
                        onValueChange = { nickname = it },
                        label = { Text("昵称（选填，首次注册生效）") },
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
                                runCatching { authManager.verifyAndSignIn(method, identifier, code, nickname) }
                                    .onSuccess { user ->
                                        onUserChanged(user)
                                        code = ""
                                    }
                                    .onFailure { errorMsg = it.message }
                                isBusy = false
                            }
                        },
                        enabled = !isBusy && agreed && code.trim().length == 6,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        if (isBusy) CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        else Text("验证并登录 / 注册")
                    }

                    hintMsg?.let { Text(it, fontSize = 12.sp, color = Color(0xFF2563EB)) }
                    errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
                } else {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(currentUser.nickname, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                        Text(currentUser.displayAccount, fontSize = 13.sp, color = Color.Gray)
                        Text(
                            text = if (currentUser.isCloudVerified) "Supabase 云端已认证（双端互通）" else "本地演示账号",
                            fontSize = 12.sp,
                            color = if (currentUser.isCloudVerified) Color(0xFF16A34A) else Color(0xFFD97706)
                        )
                    }

                    Text("会员权益与收费方案（预留）", fontWeight = FontWeight.SemiBold)
                    MembershipTier.entries.forEach { tier ->
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .padding(12.dp)
                        ) {
                            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                Text(tier.label, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                                Text(tier.badgeText, fontSize = 12.sp, color = Color(0xFF2563EB))
                            }
                            Spacer(Modifier.height(4.dp))
                            Text(tier.perkDescription, fontSize = 12.sp, color = Color.Gray)
                        }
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

                Spacer(Modifier.height(6.dp))
                Text("认证后端模式", fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AuthBackendMode.entries.forEach { m ->
                        FilterChip(
                            selected = backendMode == m,
                            onClick = { backendMode = m; authManager.backendMode = m },
                            label = { Text(m.label, fontSize = 12.sp) }
                        )
                    }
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
