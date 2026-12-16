package com.wangbxd.snapocr.ui

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.wangbxd.snapocr.model.ImageEditEngineMode
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.model.PersonalEditPreferences
import com.wangbxd.snapocr.model.RecognizedTextBlock
import com.wangbxd.snapocr.model.ReplacementFontFamily
import com.wangbxd.snapocr.model.ReplacementTextAlignment
import com.wangbxd.snapocr.model.TextReplacementStyle
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.recentImageModels
import com.wangbxd.snapocr.service.AIServiceClient
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.EvalSampleService
import com.wangbxd.snapocr.service.EvalSceneTag
import com.wangbxd.snapocr.service.EvalSessionStep
import com.wangbxd.snapocr.service.EditFeedback
import com.wangbxd.snapocr.service.ImageTextEditor
import com.wangbxd.snapocr.service.TextRecognizerService
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.max
import kotlin.math.min

private val swatchColors = listOf(
    AndroidColor.WHITE,
    AndroidColor.BLACK,
    AndroidColor.rgb(220, 38, 38),
    AndroidColor.rgb(245, 158, 11),
    AndroidColor.rgb(37, 99, 235),
    AndroidColor.rgb(16, 185, 129)
)

internal data class ImageEditVersion(val image: Bitmap, val description: String, val feedback: EditFeedback)

@Composable
internal fun ImageVersionStrip(original: Bitmap, canvas: Bitmap, versions: List<ImageEditVersion>,
                               selected: Int, enabled: Boolean = true, onSelect: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val entries = listOf(-2 to (canvas to "当前画布"), -1 to (original to "原图")) +
            versions.mapIndexed { index, version -> index to (version.image to "第 ${index + 1} 版") }
        entries.forEach { (index, entry) ->
            val (image, label) = entry
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Image(image.asImageBitmap(), contentDescription = label, contentScale = ContentScale.Crop,
                    modifier = Modifier.size(width = 84.dp, height = 55.dp).clip(RoundedCornerShape(6.dp))
                        .clickable(enabled = enabled) { onSelect(index) })
                FilterChip(selected = selected == index, onClick = { onSelect(index) }, enabled = enabled,
                    label = { Text(label, fontSize = 11.sp) })
            }
        }
    }
}


@Composable
private fun EditModelMenu(title: String, selected: String, options: List<String>,
                          enabled: Boolean = true, refresh: (() -> Unit)? = null, choose: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { open = true }, enabled = enabled) { Text("$title · $selected") }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.distinct().filter { it.isNotBlank() }.forEach { item ->
                DropdownMenuItem(text = { Text(item) }, onClick = { choose(item); open = false })
            }
            if (refresh != null) {
                DropdownMenuItem(text = { Text("刷新模型列表") }, onClick = { open = false; refresh() })
            }
        }
    }
}

@Composable
private fun rememberImageModels(store: AIProviderStore, provider: AIProviderKind): Pair<List<String>, () -> Unit> {
    var models by remember(provider) { mutableStateOf(emptyList<String>()) }
    var reload by remember { mutableIntStateOf(0) }
    val key = store.getApiKey(provider)
    LaunchedEffect(provider, key, reload) {
        if (key.isNotBlank()) {
            try {
                models = AIServiceClient.fetchAvailableModels(store.getConfig(provider), key).imageModels
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Leave saved model choices available on catalog errors.
            }
        }
    }
    val refresh: () -> Unit = { reload++ }
    return models to refresh
}

@Composable
internal fun WholeImageEditDialog(
    source: Bitmap,
    original: Bitmap,
    versions: List<ImageEditVersion>,
    onGenerated: (ImageEditVersion) -> Unit,
    store: AIProviderStore,
    configuring: Boolean,
    preferredConfig: AIProviderConfig? = null,
    onDismiss: () -> Unit,
    onConfigure: () -> Unit,
    onApply: (Bitmap, EditFeedback) -> Unit
) {
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    var providerOverride by remember { mutableStateOf(preferredConfig?.provider) }
    var chosenModel by remember { mutableStateOf(preferredConfig?.imageEditModel) }
    val provider = providerOverride ?: store.selectedProvider
    val savedConfig = store.getConfig(provider)
    val config = savedConfig.copy(imageEditModel = chosenModel ?: savedConfig.imageEditModel)
    val (modelOptions, reloadModels) = rememberImageModels(store, provider)
    val key = store.getApiKey(provider)
    var instruction by remember { mutableStateOf("") }
    var selected by remember { mutableIntStateOf(-2) }
    var running by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var showProviders by remember { mutableStateOf(false) }
    val revision = versions.getOrNull(selected)
    val preview = revision?.image ?: if (selected == -1) original else source

    var suggestions by remember(preview) { mutableStateOf(emptyList<String>()) }
    var analyzing by remember(preview) { mutableStateOf(false) }
    var lastPrompt by remember { mutableStateOf<Pair<Bitmap, String>?>(null) }

    LaunchedEffect(preview) {
        try {
            val ocr = TextRecognizerService.recognize(preview)
            val text = ocr.blocks.firstOrNull()?.currentText
            suggestions = if (ocr.blocks.any { AIServiceClient.hasAbnormalWordGap(listOf(it), it.currentText) }) {
                listOf("合拢图中文字的异常空白，保留其余内容与背景。")
            } else if (text != null) {
                listOf("增强「${text.take(24)}」所在区域的清晰度，保留原文字和构图。")
            } else listOf("改善主体清晰度与光线，保留原有构图。")
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            suggestions = listOf("改善主体清晰度与光线，保留原有构图。")
        }
    }

    fun generate(base: Bitmap, prompt: String) {
        if (running || prompt.isBlank()) return
        focus.clearFocus()
        running = true
        error = null
        lastPrompt = base to prompt
        scope.launch {
            try {
                val image = AIServiceClient.editWholeImage(base, prompt, config, key)
                onGenerated(ImageEditVersion(image, prompt, EditFeedback(
                    engine = "AI", provider = provider.displayName, model = config.imageEditModel, ocr = "not_applicable"
                )))
                selected = versions.size
                instruction = ""
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                error = failure.message ?: "整图精修失败"
            } finally { running = false }
        }
    }

    androidx.compose.material3.AlertDialog(
        modifier = Modifier.imePadding(),
        onDismissRequest = onDismiss,
        title = { Text("整图 AI 精修") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Box {
                    TextButton(onClick = { showProviders = true }, enabled = !running) {
                        Text("服务商：${provider.displayName}")
                    }
                    DropdownMenu(expanded = showProviders, onDismissRequest = { showProviders = false }) {
                        AIProviderKind.entries.filter { it.supportsImageEditing }.forEach { item ->
                            DropdownMenuItem(text = { Text(item.displayName) }, onClick = {
                                providerOverride = item
                                chosenModel = null
                                showProviders = false
                            })
                        }
                    }
                }
                EditModelMenu("修图模型", config.imageEditModel,
                    recentImageModels(modelOptions, provider, config.imageEditModel, savedConfig.imageEditModel), !running,
                    if (key.isNotBlank()) reloadModels else null) { chosenModel = it }
                TextButton(onClick = { providerOverride = null; chosenModel = null; onConfigure() }, enabled = !running) {
                    Text("管理 API Key")
                }
                if (provider.supportsImageEditing && key.isNotBlank()) {
                    Text("整张图和要求将发送给当前服务商。")
                }
                OutlinedTextField(
                    value = instruction,
                    onValueChange = { instruction = it },
                    label = { Text("整图修改要求") },
                    placeholder = { Text("例如：把背景改成天蓝色") },
                    modifier = Modifier.fillMaxWidth(),
                    minLines = 2,
                    maxLines = 4,
                    enabled = !running
                )
                suggestions.distinct().forEach { suggestion ->
                    val currentTrimmed = instruction.trim()
                    val isSelected = currentTrimmed.contains(suggestion)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        TextButton(
                            enabled = !running,
                            modifier = Modifier.weight(1f),
                            onClick = {
                                instruction = if (isSelected) {
                                    currentTrimmed
                                        .split("；", ";", "\n")
                                        .map { it.trim() }
                                        .filter { it.isNotEmpty() && it != suggestion }
                                        .joinToString("；")
                                } else if (currentTrimmed.isEmpty()) {
                                    suggestion
                                } else {
                                    "${currentTrimmed.trimEnd('；', ';', '。', ' ')}；$suggestion"
                                }
                            }
                        ) {
                            Text(if (isSelected) "✓ $suggestion" else "+ $suggestion")
                        }
                        TextButton(
                            enabled = !running,
                            onClick = {
                                suggestions = suggestions.filterNot { it == suggestion }
                                if (instruction.trim() == suggestion) instruction = ""
                            }
                        ) { Text("✕") }
                    }
                }
                if (key.isNotBlank()) {
                    TextButton(enabled = !running && !analyzing, onClick = {
                        analyzing = true
                        scope.launch {
                            try {
                                suggestions = suggestions + AIServiceClient.suggestImageEdits(preview, config, key)
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (_: Exception) {
                                error = "视觉分析暂不可用，可使用本机建议或输入要求。"
                            } finally { analyzing = false }
                        }
                    }) { Text(if (analyzing) "正在分析图片…" else "发送当前图片给视觉模型生成建议") }
                }
                lastPrompt?.let { (base, prompt) ->
                    TextButton(onClick = { generate(base, prompt) }, enabled = !running && provider.supportsImageEditing && key.isNotBlank()) {
                        Text("用当前模型重试上一轮")
                    }
                }
                if (versions.isNotEmpty()) {
                    ImageVersionStrip(original, source, versions, selected, enabled = !running) { selected = it }
                }
                Image(preview.asImageBitmap(), contentDescription = "整图预览",
                    modifier = Modifier.fillMaxWidth().height(150.dp), contentScale = ContentScale.Fit)
                if (revision != null) {
                    Text(revision.description)
                    if (revision.feedback.provider != null) {
                        Text("预览由 ${revision.feedback.provider} · ${revision.feedback.model} 生成")
                    }
                    val evalInvite by EvalSampleService.inviteStatus.collectAsState()
                    var showContrib by remember { mutableStateOf(false) }
                    if (evalInvite.invited) {
                        TextButton(onClick = { showContrib = true }, enabled = !running) {
                            Text("贡献本轮脱敏案例")
                        }
                    }
                    if (showContrib) {
                        val ctx = LocalContext.current
                        val auth = remember { AuthManager(ctx) }
                        val historySteps = versions.mapIndexed { idx, v ->
                            EvalSessionStep(
                                step = idx + 1,
                                operation = "整图精修",
                                provider = v.feedback.provider ?: "",
                                model = v.feedback.model ?: "",
                                instruction = v.description
                            )
                        }
                        EvalContributionDialog(
                            authManager = auth,
                            sourceCrop = original,
                            previousCrop = if (versions.size > 1) source else null,
                            resultCrop = revision.image,
                            originalText = "",
                            targetText = "",
                            engineUsed = "ai",
                            provider = revision.feedback.provider ?: provider.key,
                            model = revision.feedback.model ?: config.imageEditModel,
                            defaultScene = EvalSceneTag.PHOTO_GLOBAL,
                            sessionHistory = historySteps,
                            onDismiss = { showContrib = false }
                        )
                    }
                }
                if (running) Text("正在生成整图预览…")
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            Button(
                onClick = { generate(preview, instruction.trim()) },
                enabled = !configuring && !running && instruction.isNotBlank() && provider.supportsImageEditing && key.isNotBlank()
            ) { Text(if (revision == null) "开始精修" else "继续修改") }
        },
        dismissButton = {
            if (revision == null) {
                TextButton(onClick = onDismiss) { Text("关闭") }
            } else {
                TextButton(onClick = { onApply(revision.image, revision.feedback) }, enabled = !running) { Text("确认应用") }
            }
        }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TextEditDialog(
    sourceBitmap: Bitmap,
    block: RecognizedTextBlock,
    aiStore: AIProviderStore,
    onDismiss: () -> Unit,
    onOpenAISettings: () -> Unit,
    onOpenGuide: () -> Unit,
    initialText: String? = null,
    preferences: PersonalEditPreferences? = null,
    startInAI: Boolean = false,
    inferredScene: EvalSceneTag,
    initialScene: EvalSceneTag?,
    onApply: (String, TextReplacementStyle, ImageEditEngineMode, Boolean, AIProviderConfig?, AIProviderConfig, Boolean, EvalSceneTag) -> Unit
) {
    var provider by remember { mutableStateOf(preferences?.provider ?: aiStore.selectedProvider) }
    var chosenLocalModel by remember { mutableStateOf(preferences?.model) }
    val saved = aiStore.getConfig(provider)
    val config = saved.copy(imageEditModel = chosenLocalModel?.takeUnless {
        it.isBlank() || (provider == AIProviderKind.OPENAI && it == "gpt-image-1")
    } ?: saved.imageEditModel)
    val (modelOptions, refreshModels) = rememberImageModels(aiStore, provider)
    val hasKey = aiStore.getApiKey(provider).isNotBlank()
    var sceneOverride by remember(block.id) { mutableStateOf(initialScene) }
    var newText by remember(block.id, initialText) { mutableStateOf(initialText ?: block.currentText) }
    var engineMode by remember {
        mutableStateOf(if (startInAI || (initialText == null && preferences?.preferAI == true && hasKey)) ImageEditEngineMode.AI
            else ImageEditEngineMode.LOCAL)
    }
    var analyzeStyle by remember { mutableStateOf(preferences?.analyzeStyle ?: false) }
    var backupProvider by remember { mutableStateOf<AIProviderKind?>(null) }
    var backupModel by remember { mutableStateOf<String?>(null) }
    var verifyWithAI by remember { mutableStateOf(false) }
    val configured = AIProviderKind.entries.filter { it.supportsImageEditing && aiStore.getApiKey(it).isNotBlank() }
    val effectiveProvider = if (provider in configured) provider else configured.firstOrNull()
    val backupConfig = backupProvider?.let { kind ->
        val backup = aiStore.getConfig(kind)
        backup.copy(imageEditModel = backupModel ?: backup.imageEditModel)
    }
    var style by remember {
        mutableStateOf(TextReplacementStyle(autoMatchStyle = preferences?.autoMatchStyle ?: true,
            fontFamily = ReplacementFontFamily.entries.firstOrNull { it.label == preferences?.font } ?: ReplacementFontFamily.SANS))
    }
    var hasUserEdited by remember { mutableStateOf(false) }

    var previewBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var isRendering by remember { mutableStateOf(false) }
    var showOriginal by remember { mutableStateOf(false) }
    var zoomToTarget by remember { mutableStateOf(true) }
    var showFullScreen by remember { mutableStateOf(false) }

    // Debounced live rendering ONLY after user actually edits
    LaunchedEffect(newText, style, engineMode, hasUserEdited, sceneOverride) {
        if (!hasUserEdited || engineMode != ImageEditEngineMode.LOCAL) return@LaunchedEffect
        delay(100L)
        isRendering = true
        previewBitmap = runCatching {
            ImageTextEditor.replaceTextLocal(sourceBitmap, block, newText, style, scene = sceneOverride ?: inferredScene)
        }.getOrNull()
        isRendering = false
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("原位改字（实时预览）", fontSize = 17.sp) },
                    navigationIcon = {
                        TextButton(onClick = onDismiss) { Text("取消") }
                    },
                    actions = {
                        Button(
                            onClick = {
                                val chosenConfig = if (engineMode == ImageEditEngineMode.LOCAL && verifyWithAI &&
                                    effectiveProvider != null && effectiveProvider != provider) aiStore.getConfig(effectiveProvider) else config
                                onApply(newText, style, engineMode, analyzeStyle, backupConfig, chosenConfig, verifyWithAI, sceneOverride ?: inferredScene)
                            },
                            enabled = newText.trim().isNotEmpty(),
                            modifier = Modifier.padding(end = 8.dp)
                        ) { Text("预览结果") }
                    }
                )
            }
        ) { innerPadding ->
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .imePadding()
            ) {
                // Top Split Live Preview Canvas
                val activeFull = if (showOriginal) sourceBitmap else (previewBitmap ?: sourceBitmap)
                val displayBmp = remember(activeFull, zoomToTarget) {
                    if (zoomToTarget) cropTargetPreview(activeFull, block) else activeFull
                }

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(230.dp)
                        .background(Color(0xFF141820))
                        .clickable { showFullScreen = true },
                    contentAlignment = Alignment.Center
                ) {
                    Image(
                        bitmap = displayBmp.asImageBitmap(),
                        contentDescription = "Preview",
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(10.dp)
                    )

                    Row(
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .fillMaxWidth()
                            .padding(8.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = if (showOriginal) "原图对比" else if (hasUserEdited) "实时预览（点图全屏）" else "原图（点图全屏）",
                            color = Color.White,
                            fontSize = 11.sp,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(Color.Black.copy(alpha = 0.55f))
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                text = if (zoomToTarget) "看全图" else "局部放大",
                                color = Color.White,
                                fontSize = 11.sp,
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(Color.Black.copy(alpha = 0.55f))
                                    .clickable { zoomToTarget = !zoomToTarget }
                                    .padding(horizontal = 10.dp, vertical = 4.dp)
                            )
                            if (hasUserEdited && engineMode == ImageEditEngineMode.LOCAL) {
                                Text(
                                    text = if (showOriginal) "看改后" else "对比原图",
                                    color = Color.White,
                                    fontSize = 11.sp,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(Color.Black.copy(alpha = 0.55f))
                                        .clickable { showOriginal = !showOriginal }
                                        .padding(horizontal = 10.dp, vertical = 4.dp)
                                )
                            }
                            Icon(
                                imageVector = Icons.Default.Fullscreen,
                                contentDescription = "Full screen",
                                tint = Color.White,
                                modifier = Modifier
                                    .size(24.dp)
                                    .clip(CircleShape)
                                    .background(Color.Black.copy(alpha = 0.55f))
                                    .padding(3.dp)
                            )
                        }
                    }

                    if (isRendering) {
                        CircularProgressIndicator(
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .padding(8.dp)
                                .size(22.dp),
                            strokeWidth = 2.dp
                        )
                    }
                }

                HorizontalDivider()

                // Bottom Controls
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState())
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text("原文字：${block.originalText}", fontSize = 12.sp, color = Color.Gray)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        OutlinedTextField(
                            value = newText,
                            onValueChange = { newText = it; hasUserEdited = true },
                            label = { Text("输入要替换的新文字") },
                            singleLine = true,
                            modifier = Modifier.weight(1f)
                        )
                        val inputFocus = LocalFocusManager.current
                        TextButton(onClick = { inputFocus.clearFocus() }) {
                            Text("确认", fontSize = 12.sp)
                        }
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        ImageEditEngineMode.entries.forEach { mode ->
                            FilterChip(
                                selected = engineMode == mode,
                                onClick = { engineMode = mode },
                                label = { Text(mode.label) }
                            )
                        }
                    }

                    val autoScene = "自动 · " + inferredScene.displayName
                    EditModelMenu("改字场景", sceneOverride?.displayName ?: autoScene,
                        listOf(autoScene) + EvalSceneTag.textScenes.map { it.displayName }) { label ->
                        sceneOverride = EvalSceneTag.textScenes.firstOrNull { it.displayName == label }
                    }

                    if (engineMode == ImageEditEngineMode.AI) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .padding(12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text("当前 AI 服务商：${provider.displayName}", fontWeight = FontWeight.SemiBold)
                            Text(
                                text = when {
                                    !provider.supportsImageEditing -> "请选择支持图像编辑的服务商。"
                                    !hasKey -> "尚未填写 API Key，请先配置。"
                                    else -> "模型：${config.imageEditModel}，用于局部改字。整图修改请从工作台进入「整图 AI 精修」。"
                                },
                                fontSize = 12.sp,
                                color = if (provider.supportsImageEditing && hasKey) Color.Gray else Color(0xFFD97706)
                            )
                            ToggleRow("视觉风格诊断（额外调用模型）", analyzeStyle) { analyzeStyle = it }
                            Text("应用前核对重绘文字，最多调用两次图像模型。", fontSize = 12.sp, color = Color.Gray)
                            EditModelMenu("修图服务商", provider.displayName,
                                AIProviderKind.entries.filter { it.supportsImageEditing }.map { it.displayName }) { label ->
                                provider = AIProviderKind.entries.first { it.displayName == label }
                                chosenLocalModel = null
                            }
                            EditModelMenu("修图模型", config.imageEditModel,
                                recentImageModels(modelOptions, provider, config.imageEditModel, saved.imageEditModel),
                                refresh = if (hasKey) refreshModels else null) { chosenLocalModel = it }
                            EditModelMenu("备用服务商", backupProvider?.displayName ?: "重试原模型",
                                listOf("重试原模型") + configured.map { it.displayName }) { label ->
                                backupProvider = configured.firstOrNull { it.displayName == label }
                                backupModel = null
                            }
                            backupProvider?.let { backup ->
                                val (available, reload) = rememberImageModels(aiStore, backup)
                                val savedBackup = aiStore.getConfig(backup).imageEditModel
                                EditModelMenu("备用模型", backupModel ?: savedBackup,
                                    recentImageModels(available, backup, backupModel ?: savedBackup, savedBackup), refresh = reload) { backupModel = it }
                                Text("首次失败或核验未通过时，局部图会发送到 ${backup.displayName}。", fontSize = 12.sp)
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Button(onClick = onOpenAISettings, modifier = Modifier.weight(1f)) {
                                    Text("配置 / 切换 AI", fontSize = 12.sp)
                                }
                                OutlinedButton(onClick = onOpenGuide, modifier = Modifier.weight(1f)) {
                                    Text("获取教程", fontSize = 12.sp)
                                }
                            }
                        }
                    } else {
                        if (effectiveProvider != null) {
                            ToggleRow("本地核验失败时用 AI 兜底", verifyWithAI) { verifyWithAI = it }
                            if (verifyWithAI) Text("核验失败会把局部图发送给 ${effectiveProvider.displayName}。", fontSize = 12.sp)
                            TextButton(onClick = { engineMode = ImageEditEngineMode.AI }) { Text("用 AI 重做这行") }
                        }
                        ToggleRow("自动匹配原字的粗细、描边与斜度", style.autoMatchStyle) {
                            style = style.copy(autoMatchStyle = it)
                            hasUserEdited = true
                        }
                        Text("艺术字风格", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Row(
                            modifier = Modifier.horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            ReplacementFontFamily.entries.forEach { fam ->
                                FilterChip(
                                    selected = style.fontFamily == fam,
                                    onClick = { style = style.copy(fontFamily = fam); hasUserEdited = true },
                                    label = { Text(fam.label) }
                                )
                            }
                        }

                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            ReplacementTextAlignment.entries.forEach { align ->
                                FilterChip(
                                    selected = style.alignment == align,
                                    onClick = { style = style.copy(alignment = align); hasUserEdited = true },
                                    label = { Text(align.label) }
                                )
                            }
                        }

                        LabeledSlider("字号缩放", "${(style.fontSizeScale * 100).toInt()}%", style.fontSizeScale, 0.6f..1.6f) {
                            style = style.copy(fontSizeScale = it); hasUserEdited = true
                        }
                        LabeledSlider("字间距", "%.1f".format(style.letterSpacing), style.letterSpacing, -2f..10f) {
                            style = style.copy(letterSpacing = it); hasUserEdited = true
                        }
                        LabeledSlider("旋转角度", "%+.0f°".format(style.rotationOffsetDegrees), style.rotationOffsetDegrees, -45f..45f) {
                            style = style.copy(rotationOffsetDegrees = it); hasUserEdited = true
                        }
                        if (!style.autoMatchStyle) {
                            LabeledSlider("艺术斜体", "%+.0f%%".format(style.italicSkew * 100), style.italicSkew, -0.35f..0.35f) {
                                style = style.copy(italicSkew = it); hasUserEdited = true
                            }
                            ToggleRow("粗体加厚", style.isBold) { style = style.copy(isBold = it); hasUserEdited = true }
                            ToggleRow("文字外描边", style.strokeEnabled) { style = style.copy(strokeEnabled = it); hasUserEdited = true }
                        }
                        LabeledSlider("自然柔和度", "${(style.blendSoftness * 100).toInt()}%", style.blendSoftness, 0f..1f) {
                            style = style.copy(blendSoftness = it); hasUserEdited = true
                        }
                        LabeledSlider("水平微调", "%.0f%%".format(style.offsetX * 100), style.offsetX, -0.4f..0.4f) {
                            style = style.copy(offsetX = it); hasUserEdited = true
                        }
                        LabeledSlider("垂直微调", "%.0f%%".format(style.offsetY * 100), style.offsetY, -0.4f..0.4f) {
                            style = style.copy(offsetY = it); hasUserEdited = true
                        }

                        ToggleRow("双色渐变艺术字", style.gradientEnabled) { style = style.copy(gradientEnabled = it); hasUserEdited = true }
                        ToggleRow("立体阴影", style.shadowEnabled) { style = style.copy(shadowEnabled = it); hasUserEdited = true }
                        ToggleRow("霓虹外发光", style.neonGlowEnabled) { style = style.copy(neonGlowEnabled = it); hasUserEdited = true }

                        Text("自定义文字颜色（默认自动取原字色）", fontSize = 13.sp, color = Color.Gray)
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            FilterChip(
                                selected = style.customColor == null,
                                onClick = { style = style.copy(customColor = null); hasUserEdited = true },
                                label = { Text("自动") }
                            )
                            swatchColors.forEach { c ->
                                Box(
                                    modifier = Modifier
                                        .size(28.dp)
                                        .clip(CircleShape)
                                        .background(Color(c))
                                        .border(
                                            width = if (style.customColor == c) 3.dp else 1.dp,
                                            color = if (style.customColor == c) MaterialTheme.colorScheme.primary else Color.Gray,
                                            shape = CircleShape
                                        )
                                        .clickable { style = style.copy(customColor = c); hasUserEdited = true }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    if (showFullScreen) {
        FullScreenZoomDialog(
            originalBitmap = sourceBitmap,
            editedBitmap = previewBitmap ?: sourceBitmap,
            onDismiss = { showFullScreen = false }
        )
    }
}

@Composable
private fun LabeledSlider(
    title: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    onChange: (Float) -> Unit
) {
    Column {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(title, fontSize = 13.sp)
            Text(valueText, fontSize = 12.sp, color = Color.Gray)
        }
        Slider(value = value, onValueChange = onChange, valueRange = range)
    }
}

@Composable
private fun ToggleRow(title: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, fontSize = 14.sp)
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

internal fun cropTargetPreview(bitmap: Bitmap, block: RecognizedTextBlock): Bitmap {
    val rect = block.boundingBox
    val marginX = max(rect.width() * 0.9f, bitmap.width * 0.14f)
    val marginY = max(rect.height() * 2.4f, bitmap.height * 0.12f)
    val left = max(0, (rect.left - marginX).toInt())
    val top = max(0, (rect.top - marginY).toInt())
    val right = min(bitmap.width, (rect.right + marginX).toInt())
    val bottom = min(bitmap.height, (rect.bottom + marginY).toInt())
    val w = right - left
    val h = bottom - top
    return if (w > 10 && h > 10) Bitmap.createBitmap(bitmap, left, top, w, h) else bitmap
}

@Composable
fun FullScreenZoomDialog(
    originalBitmap: Bitmap,
    editedBitmap: Bitmap,
    onDismiss: () -> Unit
) {
    var showOriginal by remember { mutableStateOf(false) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offsetX by remember { mutableFloatStateOf(0f) }
    var offsetY by remember { mutableFloatStateOf(0f) }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black)
                .pointerInput(Unit) {
                    detectTransformGestures { _, pan, zoom, _ ->
                        scale = (scale * zoom).coerceIn(1f, 5f)
                        if (scale > 1f) {
                            offsetX += pan.x
                            offsetY += pan.y
                        } else {
                            offsetX = 0f
                            offsetY = 0f
                        }
                    }
                }
        ) {
            Image(
                bitmap = (if (showOriginal) originalBitmap else editedBitmap).asImageBitmap(),
                contentDescription = "Full screen zoom",
                contentScale = ContentScale.Fit,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer(
                        scaleX = scale,
                        scaleY = scale,
                        translationX = offsetX,
                        translationY = offsetY
                    )
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(16.dp),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                IconButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.2f))
                ) {
                    Icon(Icons.Default.Close, contentDescription = "Close", tint = Color.White)
                }
                OutlinedButton(onClick = { showOriginal = !showOriginal }) {
                    Icon(Icons.Default.Visibility, contentDescription = null, tint = Color.White)
                    Spacer(Modifier.width(6.dp))
                    Text(if (showOriginal) "看改后" else "对比原图", color = Color.White)
                }
            }

            Text(
                text = "双指缩放（最高 5×）· 拖动查看细节",
                color = Color.White.copy(alpha = 0.75f),
                fontSize = 12.sp,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = 24.dp)
            )
        }
    }
}
