package com.wangbxd.snapocr.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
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
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.AIServiceClient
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
    onAISettings: () -> Unit, cloudConfigured: Boolean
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
    val working = busy || recognizing
    val canTranslate = !working && image != null && blocks.isNotEmpty()

    fun direction(chinese: Boolean) {
        if (toChinese == chinese) return
        toChinese = chinese
        result = null
        translations = emptyList()
        message = null
    }

    fun translate(cloud: Boolean) {
        val original = image ?: return
        if (working || blocks.isEmpty()) return
        val input = blocks.map { it.originalText }
        val chinese = toChinese
        val config = aiStore.activeConfig
        val apiKey = aiStore.activeApiKey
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

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = onCamera, enabled = !working) { Text("拍照") }
            OutlinedButton(onClick = onGallery, enabled = !working) { Text("相册选图") }
        }
        val display = if (showOriginal) image else result ?: image
        display?.let {
            Image(it.asImageBitmap(), if (showOriginal || result == null) "原图" else "译文覆盖图",
                Modifier.fillMaxWidth().aspectRatio(it.width.toFloat() / it.height), contentScale = androidx.compose.ui.layout.ContentScale.FillWidth)
        }
        if (result != null && !showOriginal && usedOfflineModel) {
            GoogleTranslationAttribution { showTranslationNotice = true }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(toChinese, { direction(true) }, { Text("英语 → 中文") }, enabled = !working)
            FilterChip(!toChinese, { direction(false) }, { Text("中文 → 英语") }, enabled = !working)
        }
        Text("首次需联网下载语言包，下载后可离线翻译。", style = MaterialTheme.typography.bodySmall)
        if (recognizing) Text("正在识别全图文字…")
        else if (image != null && blocks.isEmpty()) Text("未识别到文字，可以重拍或换图。")
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button({ translate(false) }, enabled = canTranslate) { Text("使用 Google 离线翻译") }
            OutlinedButton(
                onClick = { if (cloudConfigured) confirmCloud = true else onAISettings() },
                enabled = !working && (!cloudConfigured || canTranslate)
            ) { Text(if (cloudConfigured) "AI 翻译" else "配置 AI 翻译") }
        }
        if (cloudConfigured) {
            Text("AI 翻译服务商：${aiStore.selectedProvider.displayName}", style = MaterialTheme.typography.bodySmall)
        }
        result?.let { exported ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ showOriginal = !showOriginal }) { Text(if (showOriginal) "查看译图" else "查看原图") }
                OutlinedButton(enabled = !working, onClick = {
                    busy = true
                    scope.launch {
                        try {
                            message = ImageTextEditor.saveBitmapToGallery(context, exported).fold(
                                { "译图副本已保存。" }, { it.localizedMessage ?: "保存失败。" }
                            )
                        } finally { busy = false }
                    }
                }) { Text("保存译图副本") }
            }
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
                Text("${index + 1}. ${block.originalText}", color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(translation)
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
        title = { Text("将识别文字发送给${aiStore.selectedProvider.displayName}？") },
        text = { Text("只发送识别文字和段落编号，图片留在手机上。文字较多时会分批提交，费用由所选服务商计算。") },
        confirmButton = { TextButton({ confirmCloud = false; translate(true) }) { Text("发送并翻译") } },
        dismissButton = { TextButton({ confirmCloud = false }) { Text("取消") } }
    )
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
            if (!rect.intersect(0f, 0f, image.width.toFloat(), image.height.toFloat())) continue
            text.textSize = (rect.height() * 0.58f).coerceAtLeast(minFont).coerceAtMost(minFont * 7)
            val layout = StaticLayout.Builder.obtain(translation, 0, translation.length, text, (rect.width() - 4).toInt().coerceAtLeast(1))
                .setAlignment(Layout.Alignment.ALIGN_NORMAL).setIncludePad(false).build()
            if (rect.width() > 4 && layout.height <= rect.height() - 2 &&
                abs(block.rotationDegrees) < 10f && occupied.none { RectF.intersects(it, rect) }) {
                canvas.drawRoundRect(rect, 3f, 3f, background)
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
                canvas.drawRoundRect(badge, 3f, 3f, background)
                canvas.drawText(marker, left + 3, top + 2 - text.ascent(), text)
                occupied.add(badge)
            }
        }
        output
    }
