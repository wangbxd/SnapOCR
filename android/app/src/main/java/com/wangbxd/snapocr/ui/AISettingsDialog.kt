package com.wangbxd.snapocr.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.APIBalance
import com.wangbxd.snapocr.service.recentImageModels
import com.wangbxd.snapocr.service.AIServiceClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

enum class AISettingsModule(val title: String) {
    CONNECTION("服务商与密钥"), MODELS("模型选择"), BALANCE("余额与账单"), DIAGNOSTICS("连通性诊断")
}

@Composable
internal fun AICenterPanel(
    store: AIProviderStore,
    modifier: Modifier,
    open: (AISettingsModule?) -> Unit,
    onOpenGuide: (AIProviderKind) -> Unit
) {
    var selectedProvider by remember { mutableStateOf(store.selectedProvider) }
    var quickBalance by remember { mutableStateOf<APIBalance?>(null) }
    var loadingBalance by remember { mutableStateOf(false) }

    val config = store.getConfig(selectedProvider)
    val apiKey = store.getApiKey(selectedProvider).trim()
    val hasKey = apiKey.isNotEmpty()
    val balanceSummary = quickBalance?.currencies?.takeIf { it.isNotEmpty() }
        ?.joinToString(" · ") { (currency, amount) -> "$amount $currency" }

    LaunchedEffect(selectedProvider, apiKey) {
        quickBalance = null
        loadingBalance = false
        if (selectedProvider == AIProviderKind.DEEPSEEK && hasKey) {
            loadingBalance = true
            quickBalance = runCatching { AIServiceClient.fetchDeepSeekBalance(apiKey) }.getOrNull()
            loadingBalance = false
        }
    }

    Column(
        modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text("AI 中心", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)

        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            AIProviderKind.entries.forEach { kind ->
                val configured = store.getApiKey(kind).isNotBlank()
                FilterChip(
                    selected = selectedProvider == kind,
                    onClick = {
                        selectedProvider = kind
                        store.selectedProvider = kind
                    },
                    label = {
                        val shortName = when (kind) {
                            AIProviderKind.DEEPSEEK -> "DeepSeek"
                            AIProviderKind.DOUBAO -> "豆包"
                            AIProviderKind.OPENAI -> "ChatGPT"
                            AIProviderKind.WANX -> "通义百炼"
                            AIProviderKind.CUSTOM -> "自定义"
                        }
                        Text(if (configured) "● $shortName" else shortName, fontSize = 12.sp)
                    }
                )
            }
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(20.dp))
                .background(Brush.linearGradient(listOf(Color(0xFF36389E), Color(0xFF5745C7))))
                .padding(18.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    if (hasKey) "当前服务商 · 已就绪" else "当前服务商 · 待配置",
                    style = MaterialTheme.typography.labelMedium,
                    color = Color.White.copy(alpha = 0.85f)
                )
                Text(
                    selectedProvider.displayName,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    color = Color.White
                )
                Text(
                    buildString {
                        append("文本：${config.chatModel}")
                        if (selectedProvider.supportsImageEditing && config.imageEditModel.isNotBlank()) {
                            append("  ·  修图：${config.imageEditModel}")
                        }
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = Color.White.copy(alpha = 0.9f)
                )
                if (selectedProvider == AIProviderKind.DEEPSEEK && hasKey) {
                    Text(
                        when {
                            loadingBalance -> "正在获取账户余额…"
                            balanceSummary != null -> if (quickBalance?.available == false) {
                                "可用余额：$balanceSummary（余额不足）"
                            } else {
                                "可用余额：$balanceSummary"
                            }
                            else -> "点击下方「余额与账单」刷新余额"
                        },
                        style = MaterialTheme.typography.labelMedium,
                        color = if (quickBalance?.available == false) Color(0xFFFFE082) else Color.White
                    )
                }
            }
        }

        AISettingsModule.entries.chunked(2).forEach { modules ->
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                modules.forEach { item ->
                    Card(onClick = { open(item) }, modifier = Modifier.weight(1f)) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(item.title, fontWeight = FontWeight.SemiBold)
                            Text(
                                when (item) {
                                    AISettingsModule.CONNECTION -> if (hasKey) "已保存密钥与地址" else "尚未配置 API Key"
                                    AISettingsModule.MODELS -> if (config.imageEditModel.isBlank()) config.chatModel
                                        else "${config.chatModel}\n${config.imageEditModel}"
                                    AISettingsModule.BALANCE -> when {
                                        selectedProvider == AIProviderKind.DEEPSEEK && loadingBalance -> "查询余额中…"
                                        selectedProvider == AIProviderKind.DEEPSEEK && balanceSummary != null -> "余额：$balanceSummary"
                                        selectedProvider != AIProviderKind.CUSTOM -> "查看余额和官方账单"
                                        else -> "在控制台查询余额"
                                    }
                                    AISettingsModule.DIAGNOSTICS -> "检查接口连接与权限"
                                },
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 3
                            )
                        }
                    }
                }
            }
        }

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            OutlinedButton(onClick = { onOpenGuide(selectedProvider) }, modifier = Modifier.weight(1f)) {
                Text("获取 API Key 教程", fontSize = 12.sp)
            }
            OutlinedButton(onClick = { open(null) }, modifier = Modifier.weight(1f)) {
                Text("完整配置列表", fontSize = 12.sp)
            }
        }
    }
}

@Composable
internal fun AICenterDialog(
    store: AIProviderStore,
    onDismiss: () -> Unit,
    onOpenGuide: (AIProviderKind) -> Unit
) {
    var activeModule by remember { mutableStateOf<AISettingsModule?>(null) }
    var showFullSettings by remember { mutableStateOf(false) }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = MaterialTheme.colorScheme.background
        ) {
            Column(Modifier.fillMaxSize()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text("AI 中心", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    TextButton(onClick = onDismiss) { Text("完成") }
                }
                HorizontalDivider()
                AICenterPanel(
                    store = store,
                    modifier = Modifier.weight(1f),
                    open = { mod ->
                        if (mod == null) showFullSettings = true else activeModule = mod
                    },
                    onOpenGuide = onOpenGuide
                )
            }
        }
    }

    if (activeModule != null || showFullSettings) {
        AISettingsDialog(
            store = store,
            module = activeModule,
            onDismiss = {
                activeModule = null
                showFullSettings = false
            },
            onOpenGuide = onOpenGuide
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AISettingsDialog(
    store: AIProviderStore,
    module: AISettingsModule? = null,
    onDismiss: () -> Unit,
    onOpenGuide: (AIProviderKind) -> Unit
) {
    val scope = rememberCoroutineScope()
    val links = LocalUriHandler.current
    var balance by remember { mutableStateOf<APIBalance?>(null) }
    var balanceJob by remember { mutableStateOf<Job?>(null) }
    fun includes(section: AISettingsModule) = module == null || module == section
    var selectedProvider by remember { mutableStateOf(store.selectedProvider) }
    var baseURL by remember { mutableStateOf(store.getConfig(selectedProvider).baseURL) }
    var chatModel by remember { mutableStateOf(store.getConfig(selectedProvider).chatModel) }
    var imageModel by remember { mutableStateOf(store.getConfig(selectedProvider).imageEditModel) }
    var apiKey by remember { mutableStateOf(store.getApiKey(selectedProvider)) }

    var chatOptions by remember { mutableStateOf(listOf(chatModel)) }
    var imageOptions by remember { mutableStateOf(if (imageModel.isNotBlank()) listOf(imageModel) else emptyList()) }
    var expandChatMenu by remember { mutableStateOf(false) }
    var expandImageMenu by remember { mutableStateOf(false) }

    var isBusy by remember { mutableStateOf(false) }
    var statusMsg by remember { mutableStateOf<String?>(null) }

    fun loadProvider(p: AIProviderKind) {
        balanceJob?.cancel()
        balanceJob = null
        balance = null
        selectedProvider = p
        store.selectedProvider = p
        val cfg = store.getConfig(p)
        baseURL = cfg.baseURL
        chatModel = cfg.chatModel
        imageModel = cfg.imageEditModel
        apiKey = store.getApiKey(p)
        chatOptions = listOf(chatModel)
        imageOptions = if (imageModel.isNotBlank()) listOf(imageModel) else emptyList()
        statusMsg = null
    }

    fun saveAll() {
        val address = baseURL.trim().trimEnd('/')
        val effUrl = when {
            address.isBlank() -> selectedProvider.defaultBaseURL
            selectedProvider == AIProviderKind.WANX && !address.endsWith("/compatible-mode/v1") ->
                address.removeSuffix("/api/v1") + "/compatible-mode/v1"
            selectedProvider == AIProviderKind.CUSTOM || selectedProvider == AIProviderKind.WANX -> address
            else -> selectedProvider.defaultBaseURL
        }
        store.selectedProvider = selectedProvider
        store.saveConfig(AIProviderConfig(selectedProvider, effUrl, chatModel.trim(), imageModel.trim()))
        store.setApiKey(selectedProvider, apiKey)
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(module?.title ?: "AI 模型配置", fontSize = 17.sp) },
                    navigationIcon = { TextButton(onClick = onDismiss) { Text("取消") } },
                    actions = {
                        val editable = includes(AISettingsModule.MODELS) || includes(AISettingsModule.CONNECTION)
                        Button(onClick = { if (editable) saveAll(); onDismiss() }, modifier = Modifier.padding(end = 8.dp)) {
                            Text(if (editable) "保存" else "完成")
                        }
                    }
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
                Text("选择 AI 服务商", fontWeight = FontWeight.SemiBold)
                AIProviderKind.entries.chunked(2).forEach { providers ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        providers.forEach { p ->
                            FilterChip(
                                selected = selectedProvider == p,
                                onClick = { loadProvider(p) },
                                label = { Text(p.displayName, fontSize = 12.sp) }
                            )
                        }
                    }
                }
                if (includes(AISettingsModule.CONNECTION)) {
                Text(selectedProvider.capabilitySummary, fontSize = 12.sp, color = Color.Gray)
                if (selectedProvider == AIProviderKind.OPENAI) {
                    Text("SnapOCR 使用 OpenAI API Key。Plus／Pro 订阅与 API 独立计费。符合条件的 Pro 用户可领取额度至关联的 API 组织。",
                        fontSize = 12.sp, color = Color.Gray)
                }

                if (selectedProvider == AIProviderKind.CUSTOM || selectedProvider == AIProviderKind.WANX) {
                    OutlinedTextField(
                        value = baseURL,
                        onValueChange = { baseURL = it },
                        label = { Text("接口地址（Base URL）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                } else {
                    Text("接口地址（自动匹配）：$baseURL", fontSize = 12.sp, color = Color.Gray)
                }

                OutlinedTextField(
                    value = apiKey,
                    onValueChange = { apiKey = it },
                    label = { Text("粘贴 ${selectedProvider.displayName} API Key") },
                    visualTransformation = PasswordVisualTransformation(),
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )

                OutlinedButton(
                    onClick = { onOpenGuide(selectedProvider) },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("如何获取 API Key？（内置动画 + 视频教程）")
                }

                }
                if (includes(AISettingsModule.BALANCE)) {
                    if (selectedProvider == AIProviderKind.DEEPSEEK) {
                        Button(
                            onClick = {
                                statusMsg = null
                                balance = null
                                balanceJob = scope.launch {
                                    try {
                                        balance = AIServiceClient.fetchDeepSeekBalance(apiKey.trim())
                                    } catch (cancelled: CancellationException) {
                                        throw cancelled
                                    } catch (error: Exception) {
                                        statusMsg = error.message
                                    } finally {
                                        balanceJob = null
                                    }
                                }
                            },
                            enabled = apiKey.isNotBlank() && balanceJob == null
                        ) { Text(if (balanceJob == null) "查询 DeepSeek 余额" else "正在查询余额…") }
                        balance?.let { result ->
                            result.currencies.forEach { (currency, amount) -> Text("$currency  $amount") }
                            if (!result.available) Text("DeepSeek 提示余额不足，API 当前不可用。")
                        }
                    } else Text("余额由独立的服务商账单账户管理，请在官方控制台查看。")
                    val url = when (selectedProvider) {
                        AIProviderKind.DEEPSEEK -> "https://platform.deepseek.com/"
                        AIProviderKind.DOUBAO -> "https://console.volcengine.com/finance/account-overview/"
                        AIProviderKind.OPENAI -> "https://platform.openai.com/settings/organization/billing/overview"
                        AIProviderKind.WANX -> "https://usercenter2.aliyun.com/"
                        AIProviderKind.CUSTOM -> null
                    }
                    if (url != null) OutlinedButton(onClick = { links.openUri(url) }) { Text("打开服务商账单") }
                }

                if (includes(AISettingsModule.MODELS)) {
                Button(
                    onClick = {
                        saveAll()
                        isBusy = true
                        statusMsg = null
                        scope.launch {
                            runCatching {
                                AIServiceClient.fetchAvailableModels(store.activeConfig, store.activeApiKey)
                            }.onSuccess { catalog ->
                                chatOptions = catalog.chatModels
                                imageOptions = catalog.imageModels
                                if (chatModel !in catalog.chatModels && catalog.chatModels.isNotEmpty()) {
                                    chatModel = catalog.chatModels.first()
                                }
                                saveAll()
                                statusMsg = "已实时拉取 ${catalog.allModels.size} 个可用模型"
                            }.onFailure {
                                statusMsg = "拉取失败（保留推荐默认模型）：${it.message}"
                            }
                            isBusy = false
                        }
                    },
                    enabled = !isBusy && apiKey.isNotBlank(),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    if (isBusy) CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                    else Text("实时拉取可用模型列表")
                }

                // Chat Model Dropdown
                Column {
                    OutlinedButton(onClick = { expandChatMenu = true }, modifier = Modifier.fillMaxWidth()) {
                        Text("文本模型：$chatModel")
                    }
                    DropdownMenu(expanded = expandChatMenu, onDismissRequest = { expandChatMenu = false }) {
                        chatOptions.forEach { m ->
                            DropdownMenuItem(text = { Text(m) }, onClick = { chatModel = m; expandChatMenu = false })
                        }
                    }
                }

                if (selectedProvider.supportsImageEditing) {
                    Column {
                        OutlinedButton(onClick = { expandImageMenu = true }, modifier = Modifier.fillMaxWidth()) {
                            Text("修图模型：${imageModel.ifBlank { selectedProvider.defaultImageEditModel }}")
                        }
                        DropdownMenu(expanded = expandImageMenu, onDismissRequest = { expandImageMenu = false }) {
                            recentImageModels(imageOptions, selectedProvider, imageModel, selectedProvider.defaultImageEditModel).forEach { m ->
                                DropdownMenuItem(text = { Text(m) }, onClick = { imageModel = m; expandImageMenu = false })
                            }
                        }
                    }
                }

                }
                if (includes(AISettingsModule.DIAGNOSTICS)) {
                OutlinedButton(
                    onClick = {
                        saveAll()
                        isBusy = true
                        statusMsg = null
                        scope.launch {
                            runCatching {
                                AIServiceClient.testConnection(store.activeConfig, store.activeApiKey)
                            }.onSuccess { statusMsg = it }
                                .onFailure { statusMsg = "连接失败：${it.message}" }
                            isBusy = false
                        }
                    },
                    enabled = !isBusy && apiKey.isNotBlank(),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("测试对话连通性")
                }

                }
                statusMsg?.let { msg ->
                    Spacer(Modifier.height(4.dp))
                    Text(msg, fontSize = 12.sp, color = Color(0xFF2563EB))
                }
            }
        }
    }
}
