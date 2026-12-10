package com.wangbxd.snapocr.ui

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
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.AIServiceClient
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AISettingsDialog(
    store: AIProviderStore,
    onDismiss: () -> Unit,
    onOpenGuide: (AIProviderKind) -> Unit
) {
    val scope = rememberCoroutineScope()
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
        selectedProvider = p
        store.selectedProvider = p
        val cfg = store.getConfig(p)
        baseURL = if (p == AIProviderKind.CUSTOM) cfg.baseURL else p.defaultBaseURL
        chatModel = cfg.chatModel
        imageModel = cfg.imageEditModel
        apiKey = store.getApiKey(p)
        chatOptions = listOf(chatModel)
        imageOptions = if (imageModel.isNotBlank()) listOf(imageModel) else emptyList()
        statusMsg = null
    }

    fun saveAll() {
        val effUrl = if (selectedProvider == AIProviderKind.CUSTOM) baseURL.trim() else selectedProvider.defaultBaseURL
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
                    title = { Text("AI 模型配置", fontSize = 17.sp) },
                    navigationIcon = { TextButton(onClick = onDismiss) { Text("取消") } },
                    actions = {
                        Button(onClick = { saveAll(); onDismiss() }, modifier = Modifier.padding(end = 8.dp)) {
                            Text("保存")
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
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AIProviderKind.entries.take(2).forEach { p ->
                        FilterChip(
                            selected = selectedProvider == p,
                            onClick = { loadProvider(p) },
                            label = { Text(p.displayName, fontSize = 12.sp) }
                        )
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AIProviderKind.entries.drop(2).forEach { p ->
                        FilterChip(
                            selected = selectedProvider == p,
                            onClick = { loadProvider(p) },
                            label = { Text(p.displayName, fontSize = 12.sp) }
                        )
                    }
                }
                Text(selectedProvider.capabilitySummary, fontSize = 12.sp, color = Color.Gray)

                if (selectedProvider == AIProviderKind.CUSTOM) {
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
                                if (selectedProvider.supportsImageEditing && catalog.imageModels.isNotEmpty() && imageModel !in catalog.imageModels) {
                                    imageModel = catalog.imageModels.first()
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
                            imageOptions.forEach { m ->
                                DropdownMenuItem(text = { Text(m) }, onClick = { imageModel = m; expandImageMenu = false })
                            }
                        }
                    }
                }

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

                statusMsg?.let { msg ->
                    Spacer(Modifier.height(4.dp))
                    Text(msg, fontSize = 12.sp, color = Color(0xFF2563EB))
                }
            }
        }
    }
}
