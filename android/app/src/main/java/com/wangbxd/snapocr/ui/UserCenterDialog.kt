package com.wangbxd.snapocr.ui

import android.content.Intent
import android.net.Uri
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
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
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var isRegisterMode by remember { mutableStateOf(false) }
    val method = AuthLoginMethod.EMAIL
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
                        text = "— 或使用邮箱账号 —",
                        fontSize = 11.sp,
                        color = Color.Gray,
                        modifier = Modifier.align(Alignment.CenterHorizontally)
                    )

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
                        label = { Text("请输入邮箱地址（如 name@example.com）") },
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
                        Text("云端账号已安全认证（支持密码直登）", fontSize = 12.sp, color = Color(0xFF16A34A))
                    }

                    Text("会员权益", fontWeight = FontWeight.SemiBold)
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
