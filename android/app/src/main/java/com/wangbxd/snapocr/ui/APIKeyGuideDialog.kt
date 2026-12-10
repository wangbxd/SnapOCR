package com.wangbxd.snapocr.ui

import android.annotation.SuppressLint
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangbxd.snapocr.model.AIProviderKind
import kotlinx.coroutines.delay

private data class GuideStep(val title: String, val detail: String, val path: String)

private enum class GuideTab(
    val title: String,
    val consoleUrl: String,
    val biliUrl: String,
    val steps: List<GuideStep>
) {
    DOUBAO(
        "豆包（推荐）",
        "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey",
        "https://search.bilibili.com/all?keyword=%E7%81%AB%E5%B1%B1%E5%BC%95%E6%93%8E%E8%B1%86%E5%8C%85API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B",
        listOf(
            GuideStep("登录火山引擎方舟控制台", "支持手机号或抖音扫码登录，实名认证可领免费额度。", "控制台 → 火山方舟（Ark）"),
            GuideStep("开通 Doubao 与 Seedream", "在开通管理启用豆包对话和 Seedream 图像编辑模型。", "开通管理 → 选择模型"),
            GuideStep("创建并复制 API Key", "进入 API Key 管理新建并复制完整密钥。", "API Key 管理 → 创建"),
            GuideStep("回 App 粘贴并实时拉取模型", "在 AI 配置粘贴 Key 点击实时拉取模型即可。", "App → AI 配置 → 实时拉取")
        )
    ),
    DEEPSEEK(
        "DeepSeek",
        "https://platform.deepseek.com/api_keys",
        "https://search.bilibili.com/all?keyword=DeepSeek%20API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B",
        listOf(
            GuideStep("登录 DeepSeek 开放平台", "打开 platform.deepseek.com，支持微信/手机号登录。", "platform.deepseek.com"),
            GuideStep("微信/支付宝小额充值", "充值 5~10 元即可满足日常数千次文字纠错与翻译。", "充值 → 微信/支付宝"),
            GuideStep("创建 API Key", "进入 API keys 创建并立即复制 sk- 开头密钥。", "API keys → 创建并复制"),
            GuideStep("回 App 粘贴并拉取模型", "在 AI 配置选择 DeepSeek 粘贴保存即可。", "App → AI 配置 → 保存")
        )
    ),
    OPENAI(
        "ChatGPT",
        "https://platform.openai.com/api-keys",
        "https://search.bilibili.com/all?keyword=OpenAI%20ChatGPT%20API%20Key%E7%94%B3%E8%AF%B7%E6%95%99%E7%A8%8B",
        listOf(
            GuideStep("打开 OpenAI 开发者平台", "注意是 platform.openai.com（与 ChatGPT Pro 会员独立）。", "platform.openai.com"),
            GuideStep("在 Billing 充值 API 余额", "绑定卡片充值最低 $5 激活 API 调用权限。", "Settings → Billing"),
            GuideStep("创建 Secret Key", "进入 API keys 生成并复制 sk-proj- 开头密钥。", "API keys → Create key"),
            GuideStep("回 App 粘贴并拉取模型", "自动获取 gpt-4o 与 gpt-image-1 无痕改字模型。", "App → AI 配置 → 实时拉取")
        )
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun APIKeyGuideDialog(
    initialProvider: AIProviderKind,
    onDismiss: () -> Unit
) {
    if (initialProvider == AIProviderKind.WANX) {
        val uriHandler = LocalUriHandler.current
        androidx.compose.material3.AlertDialog(
            onDismissRequest = onDismiss,
            title = { Text("阿里云百炼 API Key") },
            text = { Text("在阿里云百炼北京地域创建 API Key，然后在 AI 设置中选择通义万相并粘贴密钥。") },
            confirmButton = {
                TextButton(onClick = { uriHandler.openUri("https://help.aliyun.com/zh/model-studio/get-api-key") }) {
                    Text("打开百炼文档")
                }
            },
            dismissButton = { TextButton(onClick = onDismiss) { Text("完成") } }
        )
        return
    }
    var tab by remember {
        mutableStateOf(
            when (initialProvider) {
                AIProviderKind.DEEPSEEK -> GuideTab.DEEPSEEK
                AIProviderKind.DOUBAO -> GuideTab.DOUBAO
                else -> GuideTab.OPENAI
            }
        )
    }
    var stepIndex by remember { mutableIntStateOf(0) }
    var isPlaying by remember { mutableStateOf(true) }
    var progress by remember { mutableFloatStateOf(0f) }
    var inAppUrl by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(tab, isPlaying) {
        while (isPlaying) {
            delay(100L)
            progress += 0.03f
            if (progress >= 1f) {
                progress = 0f
                stepIndex = (stepIndex + 1) % tab.steps.size
            }
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("API Key 图文与视频教程", fontSize = 17.sp) },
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
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    GuideTab.entries.forEach { t ->
                        FilterChip(
                            selected = tab == t,
                            onClick = { tab = t; stepIndex = 0; progress = 0f },
                            label = { Text(t.title) }
                        )
                    }
                }

                // Built-in Animated Walkthrough Player
                val activeStep = tab.steps[stepIndex]
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .background(
                            Brush.linearGradient(listOf(Color(0xFF101828), Color(0xFF1D4ED8)))
                        )
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text("内置动画演示 · ${tab.title}", color = Color.White.copy(alpha = 0.85f), fontSize = 11.sp)
                        Text("第 ${stepIndex + 1} / ${tab.steps.size} 步", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                    }
                    Text(activeStep.title, color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.Bold)
                    Text(activeStep.detail, color = Color.White.copy(alpha = 0.88f), fontSize = 13.sp)
                    Text(
                        text = "操作路径：${activeStep.path}",
                        color = Color(0xFFFDE047),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium
                    )
                    LinearProgressIndicator(
                        progress = { progress },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { isPlaying = !isPlaying }) {
                            Text(if (isPlaying) "暂停" else "播放", color = Color.White, fontSize = 12.sp)
                        }
                        OutlinedButton(onClick = { stepIndex = (stepIndex + 1) % tab.steps.size; progress = 0f }) {
                            Text("下一步", color = Color.White, fontSize = 12.sp)
                        }
                    }
                }

                Button(onClick = { inAppUrl = tab.consoleUrl }, modifier = Modifier.fillMaxWidth()) {
                    Text("在 App 内直接打开 ${tab.title} 官网申请")
                }
                OutlinedButton(onClick = { inAppUrl = tab.biliUrl }, modifier = Modifier.fillMaxWidth()) {
                    Text("在 App 内直接观看 B站实操视频教程")
                }

                Text("分步图文清单", fontWeight = FontWeight.SemiBold)
                tab.steps.forEachIndexed { idx, s ->
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .clickable { stepIndex = idx; progress = 0f }
                            .padding(12.dp)
                    ) {
                        Text("${idx + 1}. ${s.title}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Spacer(Modifier.height(4.dp))
                        Text(s.detail, fontSize = 12.sp, color = Color.Gray)
                    }
                }
            }
        }
    }

    inAppUrl?.let { url ->
        InAppWebViewDialog(url = url, onDismiss = { inAppUrl = null })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun InAppWebViewDialog(url: String, onDismiss: () -> Unit) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("App 内嵌浏览器", fontSize = 16.sp) },
                    actions = { TextButton(onClick = onDismiss) { Text("关闭") } }
                )
            }
        ) { pad ->
            Box(modifier = Modifier.fillMaxSize().padding(pad)) {
                AndroidView(
                    factory = { ctx ->
                        WebView(ctx).apply {
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            webViewClient = WebViewClient()
                            loadUrl(url)
                        }
                    },
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
    }
}
