package com.wangbxd.snapocr.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Region
import android.graphics.Paint
import android.graphics.RectF
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import com.wangbxd.snapocr.R
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.TranslatorOptions
import com.wangbxd.snapocr.model.RecognizedTextBlock
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.recentImageModels
import com.wangbxd.snapocr.service.AgentPolicyStore
import com.wangbxd.snapocr.service.AIImageTextEditor
import com.wangbxd.snapocr.service.AIServiceClient
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.EvalSampleOutcome
import com.wangbxd.snapocr.service.EvalSampleService
import com.wangbxd.snapocr.service.EvalSceneTag
import com.wangbxd.snapocr.service.EvalSessionStep
import com.wangbxd.snapocr.service.FetchedModelCatalog
import com.wangbxd.snapocr.service.EditFeedback
import com.wangbxd.snapocr.service.ImageTextEditor
import com.wangbxd.snapocr.service.CloudPhotoTranslationError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.min

@Composable
internal fun PhotoTranslationPanel(
    image: Bitmap?, blocks: List<RecognizedTextBlock>, recognizing: Boolean,
    aiStore: AIProviderStore, onCamera: () -> Unit, onGallery: () -> Unit,
    onAISettings: () -> Unit, configuring: Boolean
) = key(image) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var toChinese by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    var showOriginal by remember { mutableStateOf(false) }
    var confirmCloud by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var result by remember { mutableStateOf<Bitmap?>(null) }
    var translations by remember { mutableStateOf(emptyList<String>()) }
    var usedOfflineModel by remember { mutableStateOf(false) }
    var showTranslationNotice by remember { mutableStateOf(false) }
    var providerOverride by remember { mutableStateOf<AIProviderKind?>(null) }
    val provider = providerOverride ?: aiStore.selectedProvider
    val key = aiStore.getApiKey(provider)
    val cloudConfigured = key.isNotBlank() && !configuring
    var textModels by remember { mutableStateOf<Map<AIProviderKind, String>>(emptyMap()) }
    var imageModels by remember { mutableStateOf<Map<AIProviderKind, String>>(emptyMap()) }
    var catalogs by remember { mutableStateOf<Map<AIProviderKind, FetchedModelCatalog>>(emptyMap()) }
    var refreshModels by remember { mutableIntStateOf(0) }
    val savedConfig = aiStore.getConfig(provider)
    val config = savedConfig.copy(chatModel = textModels[provider] ?: savedConfig.chatModel,
        imageEditModel = imageModels[provider] ?: savedConfig.imageEditModel)
    var replaceAll by remember { mutableStateOf(true) }
    var selectedSegments by remember { mutableStateOf(emptySet<Int>()) }
    var versions by remember { mutableStateOf(emptyList<ImageEditVersion>()) }
    var versionIndex by remember { mutableIntStateOf(-2) }
    var showHistory by remember { mutableStateOf(false) }
    var generateConfirmation by remember { mutableStateOf(false) }
    var editSource by remember { mutableStateOf<Bitmap?>(null) }
    val usableSegments = blocks.zip(translations).mapIndexedNotNull { index, (block, text) ->
        index.takeIf { text.isNotBlank() && text.trim() != block.originalText.trim() }
    }.toSet()
    val included = if (replaceAll) usableSegments else selectedSegments.intersect(usableSegments)
    val working = busy || recognizing
    val canEditWithAI = cloudConfigured && provider.supportsImageEditing

    LaunchedEffect(provider, cloudConfigured, refreshModels) {
        if (cloudConfigured) {
            try {
                catalogs = catalogs + (provider to AIServiceClient.fetchAvailableModels(savedConfig, key))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Saved models remain selectable if the catalog endpoint is unavailable.
            }
        }
    }
    val canTranslate = !working && image != null && blocks.isNotEmpty()

    fun direction(chinese: Boolean) {
        if (toChinese == chinese) return
        toChinese = chinese
        result = null
        translations = emptyList()
        selectedSegments = emptySet()
        replaceAll = true
        versionIndex = -2
        message = null
    }

    fun translate(cloud: Boolean) {
        val original = image ?: return
        if (working || blocks.isEmpty()) return
        val input = blocks.map { it.originalText }
        val chinese = toChinese
        val apiKey = key
        busy = true
        message = if (cloud) null else "正在准备本地语言包，首次下载需要 Wi-Fi。"
        scope.launch {
            try {
                val output = if (cloud) AIServiceClient.translatePhoto(
                    input, if (chinese) "简体中文" else "英语", config, apiKey
                ) else translateLocally(input, chinese)
                val rendered = render(original, blocks, output)
                result = rendered
                translations = output
                replaceAll = true
                selectedSegments = emptySet()
                versions = versions + ImageEditVersion(rendered, "本地译图 · 全部段落", EditFeedback("译图"))
                versionIndex = versions.lastIndex
                usedOfflineModel = !cloud
                showOriginal = false
                message = if (cloud) "AI 翻译完成。标有编号的位置可在下方查看。"
                    else "标有编号的位置可在下方查看完整译文。"
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: CloudPhotoTranslationError) {
                message = error.message
            } catch (_: Exception) {
                message = if (cloud) "云端翻译失败，请检查 AI 配置后重试。" else
                    "离线翻译失败。若语言包尚未下载，请连接 Wi-Fi 后重试。"
            } finally {
                busy = false
            }
        }
    }

    fun generate(useAI: Boolean) {
        val original = image ?: return
        if (working || included.isEmpty()) return
        val scopeIndices = included
        val partial = !replaceAll
        busy = true
        message = if (useAI) "正在生成 AI 译图…" else "正在写入选中的译文…"
        scope.launch {
            try {
                val imageResult = if (useAI) {
                    val instructions = scopeIndices.sorted().joinToString("\n") { index ->
                        "把「${blocks[index].originalText}」替换为「${translations[index]}」"
                    }
                    val translationPolicy = AgentPolicyStore.getInstance(context).policy(EvalSceneTag.TRANSLATION)
                    val generated = AIServiceClient.editWholeImage(
                        original,
                        "${translationPolicy.promptTemplate}\n把指定原文换成对应译文，保留其余文字和构图。译文太长时缩小字号或在原位置换行。\n$instructions",
                        config, key
                    )
                    if (partial) {
                        try { compositeSegments(generated, original, blocks, scopeIndices) }
                        finally { generated.recycle() }
                    } else generated
                } else render(original, blocks, translations.mapIndexed { index, text ->
                    if (index in scopeIndices) text else blocks[index].originalText
                })
                val feedback = if (useAI) EditFeedback("译图", provider = provider.displayName, model = config.imageEditModel)
                               else EditFeedback("译图")
                val description = if (useAI) "AI 译图" else "本地译图"
                versions = versions + ImageEditVersion(imageResult, "$description · ${scopeIndices.size} 段", feedback)
                result = imageResult
                versionIndex = versions.lastIndex
                showOriginal = false
                message = "译图已生成。"
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                message = failure.message ?: "生成译图失败。"
            } finally { busy = false }
        }
    }

    fun saveImage(pair: Boolean) {
        val original = image ?: return
        val exported = result ?: return
        busy = true
        scope.launch {
            try {
                val output = if (pair) comparisonBitmap(original, exported) else exported
                message = ImageTextEditor.saveBitmapToGallery(context, output).fold(
                    { if (pair) "原图和译图对照已保存。" else "译图已保存。" },
                    { it.localizedMessage ?: "保存失败。" }
                )
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                message = failure.message ?: "保存失败。"
            } finally { busy = false }
        }
    }

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        val display = if (showOriginal) image else result ?: image
        if (display != null) {
            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
            ) {
                Column(Modifier.fillMaxWidth().padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = onCamera, enabled = !working) { Text("拍照") }
                        OutlinedButton(onClick = onGallery, enabled = !working) { Text("相册选图") }
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(Color(0xFF141821))
                            .padding(8.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Image(
                            display.asImageBitmap(),
                            if (showOriginal || result == null) "原图" else "译文覆盖图",
                            Modifier.fillMaxWidth().aspectRatio(display.width.toFloat() / display.height),
                            contentScale = androidx.compose.ui.layout.ContentScale.FillWidth
                        )
                    }
                }
            }
        } else {
            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f))
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text("拍照或选图，全图智能翻译", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "支持离线双语对照与 AI 无痕译图写回原图",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                        Button(onClick = onCamera, enabled = !working, modifier = Modifier.weight(1f)) { Text("拍照译图") }
                        OutlinedButton(onClick = onGallery, enabled = !working, modifier = Modifier.weight(1f)) { Text("相册选图") }
                    }
                }
            }
        }
        if (result != null && !showOriginal && usedOfflineModel) {
            GoogleTranslationAttribution { showTranslationNotice = true }
        }
        Card(
            modifier = Modifier.fillMaxWidth(),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f))
        ) {
            Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(toChinese, { direction(true) }, { Text("英语 → 中文") }, enabled = !working)
                    FilterChip(!toChinese, { direction(false) }, { Text("中文 → 英语") }, enabled = !working)
                }
                Text("首次需联网下载语言包，下载后可离线翻译。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (recognizing) Text("正在识别全图文字…")
        else if (image != null && blocks.isEmpty()) Text("未识别到文字，可以重拍或换图。")
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button({ translate(false) }, enabled = canTranslate) { Text("使用 Google 离线翻译") }
            OutlinedButton(
                onClick = { if (cloudConfigured) confirmCloud = true else onAISettings() },
                enabled = !working && (!cloudConfigured || canTranslate)
            ) { Text(if (cloudConfigured) "AI 翻译" else "配置 AI 翻译") }
        }
        TranslationChoice("AI 服务商", provider.displayName, AIProviderKind.entries.map { it.displayName },
            enabled = !working) { name -> providerOverride = AIProviderKind.entries.first { it.displayName == name } }
        TranslationChoice("翻译模型", config.chatModel, listOf(savedConfig.chatModel) + catalogs[provider]?.chatModels.orEmpty(),
            enabled = !working, refresh = if (cloudConfigured) ({ refreshModels++ }) else null) {
            textModels = textModels + (provider to it)
        }
        if (provider.supportsImageEditing) {
            TranslationChoice("译图模型", config.imageEditModel, recentImageModels(catalogs[provider]?.imageModels.orEmpty(), provider, config.imageEditModel, savedConfig.imageEditModel),
                enabled = !working, refresh = if (cloudConfigured) ({ refreshModels++ }) else null) {
                imageModels = imageModels + (provider to it)
            }
        }
        if (translations.isNotEmpty()) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(replaceAll, { replaceAll = true }, { Text("全部替换") }, enabled = !working)
                FilterChip(!replaceAll, { replaceAll = false }, { Text("分段替换") }, enabled = !working)
            }
            if (!replaceAll) {
                Text("在下方勾选段落（已选 ${included.size} 段）")
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ generate(false) }, enabled = !working && included.isNotEmpty()) { Text("生成本地译图") }
                OutlinedButton({ generateConfirmation = true }, enabled = !working && canEditWithAI && included.isNotEmpty()) {
                    Text("AI 无痕译图")
                }
            }
        }
        if (versions.isNotEmpty()) {
            TextButton(onClick = { showHistory = true }, enabled = !working) { Text("译图历史 · ${versions.size} 版") }
        }
        val inviteStatus by EvalSampleService.inviteStatus.collectAsState()
        var showEvalContribution by remember { mutableStateOf(false) }
        result?.let { exported ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ showOriginal = !showOriginal }, enabled = !working) {
                    Text(if (showOriginal) "查看译图" else "查看原图")
                }
                OutlinedButton({ editSource = exported }, enabled = !working && canEditWithAI) { Text("继续修改这版") }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton({ saveImage(false) }, enabled = !working) { Text("保存译图") }
                TextButton({ saveImage(true) }, enabled = !working) { Text("原图与译图合成一张") }
            }
            if (inviteStatus.invited && image != null && blocks.isNotEmpty()) {
                OutlinedButton(
                    onClick = { showEvalContribution = true },
                    enabled = !working
                ) {
                    Text("贡献本次译图脱敏案例（仅局部裁剪）")
                }
            }
        }
        if (showEvalContribution && image != null && blocks.isNotEmpty()) {
            val firstIdx = included.firstOrNull() ?: 0
            val targetBlock = blocks.getOrNull(firstIdx) ?: blocks.first()
            val srcCrop = remember(image, targetBlock) { AIImageTextEditor.minimalCrop(image, targetBlock) }
            val resCrop = remember(result, targetBlock) { result?.let { AIImageTextEditor.minimalCrop(it, targetBlock) } }
            val authManager = remember(context) { AuthManager(context) }
            val historySteps = versions.mapIndexed { idx, ver ->
                EvalSessionStep(
                    step = idx + 1,
                    operation = ver.feedback.engine,
                    provider = ver.feedback.provider.orEmpty(),
                    model = ver.feedback.model.orEmpty(),
                    instruction = ver.description
                )
            }
            EvalContributionDialog(
                authManager = authManager,
                sourceCrop = srcCrop,
                resultCrop = resCrop,
                originalText = targetBlock.originalText,
                targetText = translations.getOrNull(firstIdx).orEmpty(),
                engineUsed = "ai_translation",
                provider = provider.name.lowercase(),
                model = config.imageEditModel,
                defaultScene = EvalSceneTag.TRANSLATION,
                defaultOutcome = EvalSampleOutcome.SUCCESS,
                sessionHistory = historySteps,
                onDismiss = { showEvalContribution = false }
            )
        }
        message?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
        if (translations.isNotEmpty()) {
            if (usedOfflineModel) GoogleTranslationAttribution { showTranslationNotice = true }
            TextButton(onClick = {
                val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                clipboard.setPrimaryClip(ClipData.newPlainText("整页译文", translations.joinToString("\n")))
                message = "已复制整页译文。"
            }) { Text("复制整页译文") }
            blocks.zip(translations).forEachIndexed { index, (block, translation) ->
                Row {
                    if (!replaceAll && index in usableSegments) {
                        Checkbox(index in selectedSegments, { checked ->
                            selectedSegments = if (checked) selectedSegments + index else selectedSegments - index
                        }, enabled = !working)
                    }
                    Column {
                        Text("${index + 1}. ${block.originalText}", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(translation)
                    }
                }
                HorizontalDivider()
            }
        }
    }
    if (showTranslationNotice) AlertDialog(
        onDismissRequest = { showTranslationNotice = false },
        title = { Text("自动翻译说明") },
        text = { Text("本功能的离线译文由 Google 提供。Google 不对译文的准确性、可靠性、适销性、特定用途适用性和不侵权作任何明示或默示保证。") },
        confirmButton = { TextButton({ showTranslationNotice = false }) { Text("确定") } }
    )
    if (confirmCloud) AlertDialog(
        onDismissRequest = { confirmCloud = false },
        title = { Text("将识别文字发送给${provider.displayName}？") },
        text = { Text("只发送识别文字和段落编号，图片留在手机上。文字较多时会分批提交，费用由所选服务商计算。") },
        confirmButton = { TextButton({ confirmCloud = false; translate(true) }) { Text("发送并翻译") } },
        dismissButton = { TextButton({ confirmCloud = false }) { Text("取消") } }
    )
    if (generateConfirmation) AlertDialog(
        onDismissRequest = { generateConfirmation = false },
        title = { Text("用 ${config.imageEditModel} 生成译图？") },
        text = { Text("会把整张原图和所选 ${included.size} 段译文发送给 ${provider.displayName}。") },
        confirmButton = { TextButton({ generateConfirmation = false; generate(true) }) { Text("生成译图") } },
        dismissButton = { TextButton({ generateConfirmation = false }) { Text("取消") } }
    )
    if (showHistory && image != null) {
        var previewIndex by remember { mutableIntStateOf(versionIndex) }
        val canvas = result ?: image
        val preview = versions.getOrNull(previewIndex)?.image ?: if (previewIndex == -1) image else canvas
        AlertDialog(
            onDismissRequest = { showHistory = false },
            title = { Text("译图历史") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Image(preview.asImageBitmap(), contentDescription = "预览历史译图",
                        modifier = Modifier.fillMaxWidth().height(180.dp))
                    ImageVersionStrip(image, canvas, versions, previewIndex) { previewIndex = it }
                    versions.getOrNull(previewIndex)?.let { Text(it.description) }
                }
            },
            confirmButton = { TextButton({
                versions.getOrNull(previewIndex)?.let { result = it.image; versionIndex = previewIndex }
                showOriginal = previewIndex == -1
                showHistory = false
            }) { Text("查看此版本") } }
        )
    }
    editSource?.let { source ->
        WholeImageEditDialog(
            source = source, original = image ?: source, versions = versions, store = aiStore, configuring = configuring,
            preferredConfig = config, onGenerated = { versions = versions + it },
            onDismiss = { editSource = null }, onConfigure = onAISettings,
            onApply = { edited, _ ->
                result = edited
                versionIndex = versions.indexOfLast { it.image === edited }
                showOriginal = false
                editSource = null
            }
        )
    }
}

@Composable
private fun TranslationChoice(
    title: String, selected: String, options: List<String>, enabled: Boolean,
    refresh: (() -> Unit)? = null, onSelect: (String) -> Unit
) {
    var open by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { open = true }, enabled = enabled) { Text("$title · $selected") }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            (listOf(selected) + options).filter { it.isNotBlank() }.distinct().forEach { model ->
                DropdownMenuItem(text = { Text(model) }, onClick = { onSelect(model); open = false })
            }
            if (refresh != null) {
                DropdownMenuItem(text = { Text("刷新模型列表") }, onClick = { open = false; refresh() })
            }
        }
    }
}

@Suppress("DEPRECATION")
private suspend fun compositeSegments(
    edited: Bitmap, original: Bitmap, blocks: List<RecognizedTextBlock>, selected: Set<Int>
): Bitmap = withContext(Dispatchers.Default) {
    val ratio = edited.width.toDouble() * original.height / (edited.height.toDouble() * original.width)
    require(abs(ratio - 1) < 0.05) { "模型返回的比例与原图不同，无法对齐选中段落。请选择其他模型。" }
    val output = original.copy(Bitmap.Config.ARGB_8888, true) ?: error("无法创建译图副本。")
    val canvas = Canvas(output)
    val bounds = RectF(0f, 0f, original.width.toFloat(), original.height.toFloat())
    val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    selected.forEach { index ->
        val rect = RectF(blocks[index].boundingBox)
        rect.inset(-rect.height() * 0.45f, -rect.height() * 0.24f)
        if (!rect.intersect(bounds)) return@forEach
        canvas.save()
        canvas.clipRect(rect)
        blocks.forEachIndexed { otherIndex, block ->
            if (otherIndex !in selected && RectF.intersects(rect, block.boundingBox)) {
                canvas.clipRect(block.boundingBox, Region.Op.DIFFERENCE)
            }
        }
        canvas.drawBitmap(edited, null, bounds, paint)
        canvas.restore()
    }
    output
}

private suspend fun comparisonBitmap(original: Bitmap, result: Bitmap): Bitmap = withContext(Dispatchers.Default) {
    val images = listOf("原图" to original, "译图" to result)
    val ratios = images.map { (_, bitmap) -> bitmap.height.toDouble() / bitmap.width }
    val width = minOf(maxOf(original.width, result.width), 2200, (6000 / ratios.sum()).toInt()).coerceAtLeast(1)
    val heights = ratios.map { (width * it).toInt().coerceAtLeast(1) }
    val header = (width * 0.036f).toInt().coerceAtLeast(28)
    val output = Bitmap.createBitmap(width, heights.sum() + header * 2, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(output)
    canvas.drawColor(android.graphics.Color.WHITE)
    val label = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = header * 0.57f; color = android.graphics.Color.BLACK }
    val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    var top = 0f
    images.forEachIndexed { index, (title, bitmap) ->
        canvas.drawText(title, header * 0.32f, top + header * 0.72f, label)
        val imageTop = top + header
        top = imageTop + heights[index]
        canvas.drawBitmap(bitmap, null, RectF(0f, imageTop, width.toFloat(), top), paint)
    }
    output
}

@Composable
private fun GoogleTranslationAttribution(onNotice: () -> Unit) {
    TextButton(onClick = onNotice) {
        Image(
            painterResource(R.drawable.google_translate_attribution),
            contentDescription = "由 Google 翻译提供，查看自动翻译说明",
            modifier = Modifier.background(Color.White).padding(4.dp).width(176.dp).height(16.dp)
        )
    }
}

private suspend fun translateLocally(texts: List<String>, toChinese: Boolean): List<String> {
    val source = if (toChinese) TranslateLanguage.ENGLISH else TranslateLanguage.CHINESE
    val target = if (toChinese) TranslateLanguage.CHINESE else TranslateLanguage.ENGLISH
    val translator = Translation.getClient(TranslatorOptions.Builder().setSourceLanguage(source).setTargetLanguage(target).build())
    val pattern = Regex(if (toChinese) "[A-Za-z]" else "[㐀-鿿]")
    try {
        translator.downloadModelIfNeeded(DownloadConditions.Builder().requireWifi().build()).await()
        return texts.map { text ->
            if (pattern.containsMatchIn(text)) translator.translate(text).await().also {
                require(it.isNotBlank()) { "模型未返回译文。" }
            } else text
        }
    } finally {
        translator.close()
    }
}

private suspend fun render(image: Bitmap, blocks: List<RecognizedTextBlock>, translations: List<String>): Bitmap =
    withContext(Dispatchers.Default) {
        val localParams = AgentPolicyStore.latestLocalParams(EvalSceneTag.TRANSLATION)
        val padPx = (localParams.bgSampleMarginPx * 0.4f).coerceIn(1f, 8f)
        val cornerRadius = (3f + (localParams.featherRatio * 24f).toFloat()).coerceIn(2f, 10f)
        val fontBias = localParams.fontScaleBias.toFloat()

        val output = image.copy(Bitmap.Config.ARGB_8888, true) ?: error("无法创建译图副本。")
        val canvas = android.graphics.Canvas(output)
        val background = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = android.graphics.Color.BLACK }
        val text = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = android.graphics.Color.WHITE }
        val occupied = mutableListOf<RectF>()
        val minFont = (min(image.width, image.height) * 0.012f).coerceAtLeast(5f)
        for ((index, pair) in blocks.zip(translations).withIndex()) {
            ensureActive()
            val (block, translation) = pair
            if (translation.trim() == block.originalText.trim()) continue
            val rect = RectF(block.boundingBox)
            rect.inset(-padPx * 0.5f, -padPx * 0.3f)
            if (!rect.intersect(0f, 0f, image.width.toFloat(), image.height.toFloat())) continue
            text.textSize = (rect.height() * 0.58f * fontBias).coerceAtLeast(minFont).coerceAtMost(minFont * 7)
            val layout = StaticLayout.Builder.obtain(translation, 0, translation.length, text, (rect.width() - 4).toInt().coerceAtLeast(1))
                .setAlignment(Layout.Alignment.ALIGN_NORMAL).setIncludePad(false).build()
            if (rect.width() > 4 && layout.height <= rect.height() - 2 &&
                abs(block.rotationDegrees) < 10f && occupied.none { RectF.intersects(it, rect) }) {
                canvas.drawRoundRect(rect, cornerRadius, cornerRadius, background)
                canvas.save()
                canvas.translate(rect.left + 2, rect.top + 1)
                layout.draw(canvas)
                canvas.restore()
                occupied.add(rect)
            } else {
                val marker = (index + 1).toString()
                val width = text.measureText(marker) + 6
                val height = text.descent() - text.ascent() + 4
                val left = rect.left.coerceAtMost((image.width - width).coerceAtLeast(0f))
                val top = rect.top.coerceAtMost((image.height - height).coerceAtLeast(0f))
                val badge = RectF(left, top, left + width, top + height)
                canvas.drawRoundRect(badge, cornerRadius, cornerRadius, background)
                canvas.drawText(marker, left + 3, top + 2 - text.ascent(), text)
                occupied.add(badge)
            }
        }
        output
    }
