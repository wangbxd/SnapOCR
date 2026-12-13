package com.wangbxd.snapocr.ui

import android.Manifest
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.graphics.PointF
import android.os.Build
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.service.*
import kotlinx.coroutines.*
import java.io.File
import java.util.UUID
import kotlin.math.min

internal class PhotoSession(cache: File, initial: Bitmap?) {
    var source by mutableStateOf(initial)
    var candidate by mutableStateOf<Bitmap?>(null)
    private val dir = File(cache, "photo-" + UUID.randomUUID())
    private val undo = mutableStateListOf<File>()
    private val redo = mutableStateListOf<File>()
    val canUndo get() = undo.isNotEmpty()
    val canRedo get() = redo.isNotEmpty()

    suspend fun change(next: Bitmap? = null, forward: Boolean = false) {
        val current = source ?: return
        val from = if (forward) redo else undo
        val destination = if (next != null || forward) undo else redo
        val previous = if (next == null) from.last() else null
        val saved = File(dir, UUID.randomUUID().toString() + ".png")
        val image = withContext(Dispatchers.IO) {
            dir.mkdirs()
            val restored = next ?: BitmapFactory.decodeFile(previous!!.path) ?: error("无法读取历史图片")
            saved.outputStream().use { check(current.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            restored
        }
        if (previous != null) from.removeAt(from.lastIndex).delete()
        if (next != null) {
            redo.forEach { it.delete() }
            redo.clear()
        }
        destination.add(saved)
        if (undo.size > 6) undo.removeAt(1).delete()
        source = image
        candidate = null
    }

    fun close() { dir.deleteRecursively() }
}

@Composable
internal fun PhotoStudioScreen(
    session: PhotoSession, store: AIProviderStore, configuring: Boolean, padding: PaddingValues,
    recent: Bitmap?, onCamera: () -> Unit, onGallery: () -> Unit, onSettings: () -> Unit,
    onText: (Bitmap) -> Unit, onExit: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val image = session.source
    var exit by remember { mutableStateOf(false) }
    var crop by remember { mutableStateOf(false) }
    var job by remember { mutableStateOf<Job?>(null) }
    var generating by remember { mutableStateOf(false) }
    var warning by remember(image) { mutableStateOf("") }
    var tool by remember { mutableStateOf(PhotoTool.ADJUST) }
    var brightness by remember(image) { mutableFloatStateOf(0f) }
    var contrast by remember(image) { mutableFloatStateOf(1f) }
    var saturation by remember(image) { mutableFloatStateOf(1f) }
    val dirty = brightness != 0f || contrast != 1f || saturation != 1f
    var pen by remember(tool) { mutableIntStateOf(0) }
    var width by remember { mutableFloatStateOf(.06f) }
    var strokes by remember(tool, image) { mutableStateOf(emptyList<PhotoStroke>()) }
    var selection by remember(tool, image) { mutableStateOf<PhotoSelection?>(null) }
    var drawing by remember(tool, image) { mutableStateOf(false) }
    var detail by remember(tool, image) { mutableStateOf("") }
    var suggestions by remember(image) { mutableStateOf(emptyList<String>()) }
    var protect by remember { mutableStateOf(true) }
    var provider by remember(configuring) { mutableStateOf(store.selectedProvider) }
    val models = PhotoEditAgent.models(provider)
    var model by remember(provider) { mutableStateOf(models.firstOrNull().orEmpty()) }
    val config = store.getConfig(provider).let { if (tool.masked) it.copy(imageEditModel = model) else it }
    var menu by remember { mutableStateOf(false) }
    var confirmation by remember { mutableStateOf<AIProviderConfig?>(null) }
    var advice by remember { mutableStateOf(false) }
    val candidate = session.candidate
    val busy = job != null || candidate != null || dirty || drawing

    fun toast(message: String) = Toast.makeText(context, message, Toast.LENGTH_LONG).show()
    fun launchWork(network: Boolean = false, action: suspend () -> Unit) {
        if (job != null) return
        generating = network
        val work = scope.launch(start = CoroutineStart.LAZY) {
            try { action() }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (failure: Exception) { if (isActive) toast(failure.message ?: "处理失败") }
            finally { if (job == coroutineContext[Job]) job = null }
        }
        job = work
        work.start()
    }
    fun save() {
        if (image != null) launchWork { toast(ImageTextEditor.saveBitmapToGallery(context, image).getOrThrow()) }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (it) save() else toast("保存副本需要相册写入权限")
    }
    fun request(ask: Boolean) {
        focus.clearFocus()
        when {
            !config.provider.supportsImageEditing || config.imageEditModel.isBlank() ->
                toast("局部编辑请选择 OpenAI 或通义万相蒙版模型，整图请选择修图服务商")
            store.getApiKey(provider).isBlank() -> { store.selectedProvider = provider; onSettings() }
            tool.masked && selection == null -> toast("请先涂选部分画面")
            !ask && tool != PhotoTool.REMOVE && detail.isBlank() -> toast("请填写修改要求")
            else -> { advice = ask; confirmation = config }
        }
    }

    BackHandler { if (crop) crop = false else if (image == null) onExit() else exit = true }
    if (exit) {
        AlertDialog(onDismissRequest = { exit = false }, title = { Text("退出并清除编辑历史？") },
            confirmButton = { TextButton(onClick = { job?.cancel(); onExit() }) { Text("退出") } },
            dismissButton = { TextButton(onClick = { exit = false }) { Text("继续编辑") } })
    }
    if (image == null) {
        Column(Modifier.fillMaxSize().padding(padding), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center) {
            Text("图片编辑", fontSize = 22.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Button(onClick = onCamera) { Text("拍照") }
                Button(onClick = onGallery) { Text("相册选图") }
            }
            if (recent != null) TextButton(onClick = { session.source = recent }) { Text("使用最近的工作台图片") }
            TextButton(onClick = onExit) { Text("返回") }
        }
        return
    }
    if (crop) {
        DocumentQuadCropScreen(listOf(image), "调整裁剪边缘", onComplete = {
            session.candidate = it.firstOrNull()
            crop = false
        }, onCancel = { crop = false })
        return
    }

    LaunchedEffect(strokes, image, tool) {
        drawing = true
        selection = withContext(Dispatchers.Default) {
            PhotoEditAgent.selection(image, strokes, tool == PhotoTool.BACKGROUND)
        }
        drawing = false
    }

    confirmation?.let { chosen ->
        val area = selection?.area
        val range = when {
            advice || !tool.masked -> "整图"
            area != null && area.width() == image.width && area.height() == image.height -> "整图与蒙版"
            else -> "选区、周边画面与蒙版"
        }
        AlertDialog(onDismissRequest = { confirmation = null }, title = { Text("确认发送" + range + "？") },
            text = { Text(chosen.provider.displayName + " · " + (if (advice) chosen.visionModel else chosen.imageEditModel) +
                "\n调用可能计费，取消后服务商仍可能计费。") },
            dismissButton = { TextButton(onClick = { confirmation = null }) { Text("取消") } },
            confirmButton = {
                Button(onClick = {
                    confirmation = null
                    val key = store.getApiKey(chosen.provider)
                    val instruction = (if (protect) "保留非目标区域的文字、字形和标识。" else "") + detail
                    launchWork(true) {
                        if (advice) {
                            val items = AIServiceClient.suggestImageEdits(image, chosen, key)
                            currentCoroutineContext().ensureActive()
                            suggestions = items
                            detail = items.firstOrNull() ?: detail
                            if (items.isEmpty()) toast("没有可用建议")
                        } else {
                            val result = PhotoEditAgent.edit(image, tool, selection, instruction, chosen, key)
                            currentCoroutineContext().ensureActive()
                            val check = if (protect) verifyPhotoText(image, result) else ""
                            currentCoroutineContext().ensureActive()
                            if (session.source === image) {
                                warning = check
                                session.candidate = result
                            }
                        }
                    }
                }) { Text("确认发送") }
            })
    }

    val colors = PhotoEditAgent.colors(brightness, contrast, saturation)
    Column(Modifier.fillMaxSize().padding(padding).imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
            TextButton(onClick = { exit = true }, enabled = job == null || generating) { Text("退出") }
            TextButton(enabled = session.canUndo && !busy, onClick = { launchWork { session.change() } }) { Text("撤销") }
            TextButton(enabled = session.canRedo && !busy, onClick = { launchWork { session.change(forward = true) } }) { Text("重做") }
            TextButton(enabled = !busy, onClick = { onText(image) }) { Text("原位改字") }
            TextButton(enabled = !busy, onClick = {
                if (Build.VERSION.SDK_INT < 29) permission.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE) else save()
            }) { Text("保存") }
        }
        Box(Modifier.fillMaxWidth().weight(1f).background(Color.Black).clipToBounds(), contentAlignment = Alignment.Center) {
            if (candidate != null) {
                var split by remember(candidate) { mutableFloatStateOf(.5f) }
                Image(image.asImageBitmap(), "本轮输入", Modifier.fillMaxSize())
                Image(candidate.asImageBitmap(), "修改预览", Modifier.fillMaxSize().drawWithContent {
                    clipRect(right = size.width*split) { this@drawWithContent.drawContent() }
                    drawLine(Color.White, Offset(size.width*split, 0f), Offset(size.width*split, size.height), 3f)
                })
                Slider(split, { split = it }, Modifier.align(Alignment.BottomCenter).padding(horizontal = 14.dp))
            } else if (tool.masked) {
                key(image, tool) {
                    PhotoBrush(image, selection, width, pen, job == null) {
                        selection = null
                        drawing = true
                        strokes = strokes + it
                    }
                }
            } else {
                var original by remember { mutableStateOf(false) }
                Image(image.asImageBitmap(), "长按对比", Modifier.fillMaxSize().pointerInput(Unit) {
                    detectTapGestures(onPress = { original = true; tryAwaitRelease(); original = false })
                }, colorFilter = if (original) null else ColorFilter.colorMatrix(ColorMatrix(colors.array)))
            }
        }
        Column(Modifier.fillMaxWidth().heightIn(max = 320.dp).verticalScroll(rememberScrollState()).padding(horizontal = 12.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (job != null) {
                LinearProgressIndicator(Modifier.fillMaxWidth())
                Text("正在处理…")
                if (generating) TextButton(onClick = { job?.cancel(); job = null }) { Text("取消") }
            } else if (candidate != null) {
                Text(warning.ifEmpty { "拖动滑块核对结果" })
                Row {
                    TextButton(onClick = { session.candidate = null; warning = "" }) { Text("放弃") }
                    if (tool != PhotoTool.ADJUST) TextButton(onClick = { request(false) }) { Text("重新生成") }
                    Button(onClick = { launchWork { session.change(candidate) } }) { Text("应用") }
                }
            } else {
                Row(Modifier.horizontalScroll(rememberScrollState())) {
                    PhotoTool.entries.forEach { item ->
                        FilterChip(tool == item, { tool = item }, { Text(item.label) }, enabled = !dirty)
                    }
                }
                if (tool == PhotoTool.ADJUST) {
                    PhotoSlider("亮度", brightness, -0.5f..0.5f) { brightness = it }
                    PhotoSlider("对比度", contrast, 0f..2f) { contrast = it }
                    PhotoSlider("饱和度", saturation, 0f..2f) { saturation = it }
                    Row {
                        TextButton(enabled = !dirty, onClick = { crop = true }) { Text("裁剪") }
                        TextButton(enabled = !dirty, onClick = {
                            session.candidate = Bitmap.createBitmap(image, 0, 0, image.width, image.height,
                                Matrix().apply { postRotate(90f) }, true)
                        }) { Text("旋转") }
                        TextButton(onClick = { brightness = 0f; contrast = 1f; saturation = 1f }) { Text("重置") }
                        Button(enabled = dirty, onClick = {
                            launchWork { session.change(withContext(Dispatchers.Default) { PhotoEditAgent.adjust(image, colors) }) }
                        }) { Text("应用") }
                    }
                } else {
                    if (tool.masked) {
                        Text(if (tool == PhotoTool.BACKGROUND) "涂出要保留的主体，粉色背景将替换" else "涂选修改位置，双指缩放移动", fontSize = 12.sp)
                        Row(Modifier.horizontalScroll(rememberScrollState())) {
                            listOf("画笔", "橡皮", "套索").forEachIndexed { index, title ->
                                FilterChip(pen == index, { pen = index }, { Text(title) })
                            }
                            TextButton(onClick = { strokes = strokes.dropLast(1) }, enabled = strokes.isNotEmpty()) { Text("退一笔") }
                            TextButton(onClick = { strokes = emptyList() }) { Text("清空") }
                        }
                        if (pen != 2) Slider(width, { width = it }, valueRange = 0.005f..0.35f)
                    }
                    OutlinedTextField(detail, { detail = it }, Modifier.fillMaxWidth(), singleLine = true,
                        placeholder = { Text(if (tool == PhotoTool.REMOVE) "补充要求（选填）" else "描述想要的效果") })
                    if (tool == PhotoTool.GLOBAL) {
                        Row(Modifier.horizontalScroll(rememberScrollState())) {
                            TextButton(onClick = { request(true) }) { Text("看图建议") }
                            suggestions.forEach { item -> TextButton(onClick = { detail = item }) { Text(item) } }
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f)) {
                            TextButton(onClick = { menu = true }) { Text(config.imageEditModel.ifBlank { "选择蒙版模型" }, maxLines = 2) }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                AIProviderKind.entries.filter { it.supportsImageEditing }.forEach { item ->
                                    DropdownMenuItem({ Text(item.displayName) }, { provider = item; menu = false })
                                }
                                models.forEach { item -> DropdownMenuItem({ Text(item) }, { model = item; menu = false }) }
                                DropdownMenuItem({ Text("AI 配置") }, { store.selectedProvider = provider; menu = false; onSettings() })
                            }
                        }
                        Checkbox(protect, { protect = it })
                        Text("护字", fontSize = 12.sp)
                        Button(onClick = { request(false) }, enabled = !drawing) { Text("生成预览") }
                    }
                }
            }
        }
    }
}

private suspend fun verifyPhotoText(input: Bitmap, result: Bitmap): String {
    return try {
        val original = TextRecognizerService.recognize(input).fullText
        val after = TextRecognizerService.recognize(result).fullText
        when {
            original.isBlank() -> "无法核对文字，请检查预览"
            original != after -> "检测到文字差异，请对比确认"
            else -> ""
        }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) { "无法核对文字，请检查预览" }
}

@Composable
private fun PhotoSlider(label: String, value: Float, range: ClosedFloatingPointRange<Float>, update: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.width(54.dp), fontSize = 13.sp)
        Slider(value, update, Modifier.weight(1f), valueRange = range)
        Text("%.2f".format(value), fontSize = 12.sp)
    }
}

@Composable
private fun PhotoBrush(image: Bitmap, selection: PhotoSelection?, width: Float, pen: Int,
                       enabled: Boolean, finish: (PhotoStroke) -> Unit) {
    var zoom by remember { mutableFloatStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }
    var points by remember { mutableStateOf(emptyList<PointF>()) }
    val complete by rememberUpdatedState(finish)
    Box(Modifier.fillMaxSize().pointerInput(width, pen, enabled) {
        if (!enabled) return@pointerInput
        awaitEachGesture {
            val down = awaitFirstDown()
            val ratio = min(size.width.toFloat()/image.width, size.height.toFloat()/image.height)
            val center = Offset(size.width/2f, size.height/2f)
            fun normalized(point: Offset): PointF {
                val relative = (point-center-pan)/(ratio*zoom)
                return PointF(.5f + relative.x/image.width, .5f + relative.y/image.height)
            }
            val first = normalized(down.position)
            var moving = false
            points = if (first.x in 0f..1f && first.y in 0f..1f) listOf(first) else emptyList()
            do {
                val event = awaitPointerEvent()
                if (event.changes.size > 1) {
                    moving = true
                    points = emptyList()
                    val next = (zoom * event.calculateZoom()).coerceIn(1f, 8f)
                    val offset = pan + event.calculatePan()
                    pan = Offset(offset.x.coerceIn(-center.x*(next-1), center.x*(next-1)),
                        offset.y.coerceIn(-center.y*(next-1), center.y*(next-1)))
                    zoom = next
                } else if (!moving && points.isNotEmpty()) {
                    val point = normalized(event.changes.first().position)
                    points = points + PointF(point.x.coerceIn(0f, 1f), point.y.coerceIn(0f, 1f))
                }
                event.changes.forEach { it.consume() }
            } while (event.changes.any { it.pressed })
            if (points.isNotEmpty()) complete(PhotoStroke(points, width, pen))
            points = emptyList()
        }
    }.graphicsLayer {
        scaleX = zoom
        scaleY = zoom
        translationX = pan.x
        translationY = pan.y
    }, contentAlignment = Alignment.Center) {
        Image(image.asImageBitmap(), "编辑图片", Modifier.fillMaxSize())
        selection?.let { Image(it.tint.asImageBitmap(), "将修改的区域", Modifier.fillMaxSize(), alpha = .48f) }
        Canvas(Modifier.fillMaxSize()) {
            val scale = min(size.width/image.width, size.height/image.height)
            val color = if (pen == 1) Color.White else Color(0xAAFF2362)
            fun locate(point: PointF) = center + Offset((point.x-.5f)*image.width*scale, (point.y-.5f)*image.height*scale)
            val diameter = if (pen == 2) 3f else min(image.width, image.height)*scale*width
            points.zipWithNext { a, b -> drawLine(color, locate(a), locate(b), diameter, StrokeCap.Round) }
        }
    }
}
