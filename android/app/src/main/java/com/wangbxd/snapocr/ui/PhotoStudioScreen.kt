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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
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
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.service.*
import kotlinx.coroutines.*
import java.io.File
import java.util.UUID
import kotlin.math.exp
import kotlin.math.min

private data class EraseProposal(val original: PhotoStroke, val suggested: PhotoStroke, val selection: PhotoSelection)

internal data class PhotoRound(val scene: EvalSceneTag, val step: EvalSessionStep, val area: android.graphics.Rect? = null)

private data class PhotoContribution(
    val before: Bitmap,
    val previousBefore: Bitmap?,
    val after: Bitmap,
    val round: PhotoRound,
    val history: List<EvalSessionStep>
)

private val PhotoTool.scene: EvalSceneTag get() = when (this) {
    PhotoTool.REMOVE -> EvalSceneTag.PHOTO_REMOVE
    PhotoTool.REPLACE -> EvalSceneTag.PHOTO_REPLACE
    PhotoTool.BACKGROUND -> EvalSceneTag.PHOTO_BACKGROUND
    PhotoTool.GLOBAL -> EvalSceneTag.PHOTO_GLOBAL
    else -> EvalSceneTag.PHOTO_LOCAL
}

internal class PhotoSession(cache: File, initial: Bitmap?) {
    var source by mutableStateOf(initial)
    var candidate by mutableStateOf<Bitmap?>(null)
    var pending by mutableStateOf<PhotoRound?>(null)
    private val dir = File(File(cache, "SnapOCRPhotoVersions"), UUID.randomUUID().toString())
    private val versions = mutableStateListOf<File>()
    val rounds = mutableStateListOf<PhotoRound>()
    var index by mutableIntStateOf(0)
        private set
    val canUndo get() = index > 0
    val canRedo get() = index < rounds.size
    val number get() = (rounds.getOrNull(index-1)?.step?.step ?: 0)+1
    val currentRound get() = if (candidate != null) pending else rounds.getOrNull(index-1)?.takeIf {
        index > 1 || it.step.step == 1
    }

    suspend fun read(position: Int, thumbnail: Boolean = false): Bitmap = withContext(Dispatchers.IO) {
        val options = BitmapFactory.Options().apply { if (thumbnail) inSampleSize = 6 }
        BitmapFactory.decodeFile(versions[position].path, options) ?: error("无法读取历史图片")
    }

    suspend fun move(position: Int) {
        source = read(position)
        index = position
        pending = null
        candidate = null
    }

    private suspend fun write(bitmap: Bitmap) = withContext(Dispatchers.IO) {
        dir.mkdirs()
        val file = File(dir, UUID.randomUUID().toString() + ".png")
        file.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        file
    }

    suspend fun change(next: Bitmap, operation: String = "本地调整", localRound: PhotoRound? = null) {
        val current = source ?: return
        if (versions.isEmpty()) versions.add(write(current))
        val saved = write(next)
        val round = pending ?: localRound ?: PhotoRound(EvalSceneTag.PHOTO_LOCAL, EvalSessionStep(number, operation, "local", "", ""))
        while (rounds.size > index) {
            rounds.removeAt(rounds.lastIndex)
            versions.removeAt(versions.lastIndex).delete()
        }
        versions.add(saved)
        rounds.add(round)
        if (rounds.size > 12) {
            versions.removeAt(1).delete()
            rounds.removeAt(0)
        }
        index = rounds.size
        source = next
        candidate = null
        pending = null
    }

    fun close() { dir.deleteRecursively() }
}

@Composable
internal fun PhotoStudioScreen(
    session: PhotoSession, store: AIProviderStore, configuring: Boolean, padding: PaddingValues,
    recent: Bitmap?, onCamera: () -> Unit, onGallery: () -> Unit, onSettings: () -> Unit,
    onText: (Bitmap) -> Unit, onSaved: (Bitmap) -> Unit, onExit: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val image = session.source
    var exit by remember { mutableStateOf(false) }
    var crop by remember { mutableStateOf(false) }
    var job by remember { mutableStateOf<Job?>(null) }
    var jobTitle by remember { mutableStateOf("正在使用 AI 处理图片…") }
    var generating by remember { mutableStateOf(false) }
    var showChatHistory by remember { mutableStateOf(false) }
    var historyUsesNextInstruction by remember { mutableStateOf(false) }
    val generated = session.pending != null
    val warning = session.pending?.step?.notice.orEmpty()
    var tool by remember { mutableStateOf(PhotoTool.HEAL) }
    var eraseProposal by remember(image, tool) { mutableStateOf<EraseProposal?>(null) }
    var ink by remember { mutableStateOf(Color(0xFFFF405B)) }
    var anchor by remember(tool) { mutableStateOf<PointF?>(null) }
    var block by remember { mutableFloatStateOf(28f) }
    var ratio by remember { mutableFloatStateOf(1f) }
    var amount by remember { mutableFloatStateOf(.08f) }
    var position by remember(tool, image) { mutableStateOf(PointF(.5f,.5f)) }
    var export by remember { mutableStateOf(false) }
    var compact by remember { mutableStateOf(false) }
    var detail by remember(tool) { mutableStateOf("") }
    var nextInstruction by remember(session.candidate) { mutableStateOf("") }
    var brightness by remember(image) { mutableFloatStateOf(0f) }
    var contrast by remember(image) { mutableFloatStateOf(1f) }
    var saturation by remember(image) { mutableFloatStateOf(1f) }
    val dirty = (tool == PhotoTool.CAPTION && detail.isNotEmpty()) || brightness != 0f || contrast != 1f || saturation != 1f
    var pen by remember(tool) { mutableIntStateOf(0) }
    var width by remember { mutableFloatStateOf(.06f) }
    var strokes by remember(tool, image) { mutableStateOf(emptyList<PhotoStroke>()) }
    var selection by remember(tool, image) { mutableStateOf<PhotoSelection?>(null) }
    var drawing by remember(tool, image) { mutableStateOf(false) }
    var suggestions by remember(image) { mutableStateOf(emptyList<String>()) }
    var protect by remember { mutableStateOf(true) }
    var provider by remember(configuring) { mutableStateOf(store.selectedProvider) }
    val providerConfig = store.getConfig(provider)
    val models = PhotoEditAgent.models(provider, providerConfig.imageEditModel)
    var model by remember(provider, providerConfig.imageEditModel) { mutableStateOf(models.firstOrNull().orEmpty()) }
    val config = providerConfig.let {
        if (tool.masked) it.copy(imageEditModel = model.ifBlank { models.firstOrNull().orEmpty() }) else it
    }
    fun shortProvider(kind: AIProviderKind) = when (kind) {
        AIProviderKind.DEEPSEEK -> "DeepSeek"
        AIProviderKind.DOUBAO -> "豆包"
        AIProviderKind.OPENAI -> "OpenAI"
        AIProviderKind.WANX -> "通义万相"
        AIProviderKind.CUSTOM -> "自定义"
    }
    var menu by remember { mutableStateOf(false) }
    val auth = remember { AuthManager(context) }
    val invite by EvalSampleService.inviteStatus.collectAsState()
    var contribution by remember { mutableStateOf<PhotoContribution?>(null) }
    var showVersions by remember { mutableStateOf(false) }
    var showParticipation by remember { mutableStateOf(false) }
    val canShare = invite.invited && invite.remainingQuota > 0 && session.currentRound != null
    LaunchedEffect(auth) { EvalSampleService.refreshInviteStatus(auth) }
    val account = remember(auth) { auth.loadCurrentUser()?.id ?: "guest" }
    val gallery = remember(account) { File(context.noBackupFilesDir, "PhotoGallery/" + UUID.nameUUIDFromBytes(account.toByteArray())) }
    val works = remember(gallery) { gallery.listFiles()?.filter { it.extension == "png" }?.sortedByDescending { it.lastModified() }.orEmpty().toMutableStateList() }
    val candidate = session.candidate
    val busy = tool == PhotoTool.FRAME || job != null || candidate != null || dirty || drawing || eraseProposal != null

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
    suspend fun saveWork(photo: Bitmap) {
        val file = withContext(Dispatchers.IO) {
            gallery.mkdirs()
            val result = File(gallery, UUID.randomUUID().toString()+".png")
            val tmp = File(gallery, result.name+".tmp")
            try {
                tmp.outputStream().use { check(photo.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                check(tmp.renameTo(result))
            } finally { tmp.delete() }
            result
        }
        works.add(0,file)
        while (works.size > 24) works.removeAt(works.lastIndex).delete()
    }
    fun save() {
        if (image != null) launchWork {
            val output = withContext(Dispatchers.Default) {
                val scale = 1080f/maxOf(image.width,image.height)
                if (compact && scale < 1) Bitmap.createScaledBitmap(image, maxOf(1,(image.width*scale).toInt()),
                    maxOf(1,(image.height*scale).toInt()), true) else image
            }
            toast(ImageTextEditor.saveBitmapToGallery(context, output).getOrThrow())
            onSaved(image)
            saveWork(image)
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (it) save() else toast("保存副本需要相册写入权限")
    }
    BackHandler {
        if (crop) crop = false
        else if (image == null) onExit()
        else if (job == null || generating) exit = true
    }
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
            Text("本机作品画廊", Modifier.padding(top = 16.dp))
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                works.forEach { file ->
                    key(file) {
                        val thumb by produceState<Bitmap?>(null, file) {
                            value = withContext(Dispatchers.IO) {
                                BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = 6 })
                            }
                        }
                        Column {
                            thumb?.let {
                                Image(it.asImageBitmap(), "打开作品", Modifier.size(96.dp).clickable {
                                    launchWork { session.source = withContext(Dispatchers.IO) { BitmapFactory.decodeFile(file.path) } }
                                })
                            }
                            TextButton(onClick = { if (file.delete()) works.remove(file) }) { Text("删除") }
                        }
                    }
                }
            }
            if (recent != null) TextButton(onClick = { session.source = recent }) { Text("使用最近的工作台图片") }
            TextButton(onClick = onExit) { Text("返回") }
        }
        return
    }
    if (export) {
        fun choose(small: Boolean) {
            compact = small
            export = false
            if (Build.VERSION.SDK_INT < 29) permission.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE) else save()
        }
        AlertDialog(onDismissRequest = { export = false }, title = { Text("导出副本") },
            text = { Text("当前尺寸 " + image.width + " × " + image.height) },
            confirmButton = { Button(onClick = { choose(false) }) { Text("当前尺寸") } },
            dismissButton = {
                if (maxOf(image.width,image.height) > 1080)
                    TextButton(onClick = { choose(true) }) { Text("轻量 · 长边 1080") }
            })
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

    val area = selection?.area
    val range = when {
        !tool.masked -> "整图"
        area != null && area.width() == image.width && area.height() == image.height -> "整图与蒙版"
        else -> "选区、周边画面与蒙版"
    }

    fun request(ask: Boolean, continueWith: Bitmap? = null) {
        focus.clearFocus()
        val chosen = config
        val key = store.getApiKey(chosen.provider)
        val input = if (continueWith == null) detail else nextInstruction
        val mask = selection
        val task = tool
        when {
            !chosen.provider.supportsImageEditing || chosen.imageEditModel.isBlank() ->
                return toast("请先选择支持修图的服务商和模型（支持豆包、通义万相、OpenAI 及自定义接口）")
            key.isBlank() -> { store.selectedProvider = provider; onSettings(); return }
            task.masked && mask == null -> return toast("请先涂选部分画面")
            !ask && task == PhotoTool.GLOBAL && listOf("只改这里", "只修改这里", "只改选区").any { input.contains(it) } ->
                return toast("请切换到消除或替换，涂选想改的位置")
            !ask && task != PhotoTool.REMOVE && input.isBlank() -> return toast("请填写修改要求")
        }
        jobTitle = if (ask) {
            "正在使用 ${chosen.provider.displayName} 分析图片并生成建议…"
        } else {
            "正在使用 ${chosen.provider.displayName}（${chosen.imageEditModel}）执行${task.label}…"
        }
        launchWork(true) {
            if (ask) {
                val items = AIServiceClient.suggestImageEdits(image, chosen, key)
                currentCoroutineContext().ensureActive()
                suggestions = items
                detail = items.firstOrNull() ?: input
                if (items.isEmpty()) toast("没有可用建议")
            } else {
                if (continueWith != null) {
                    session.change(continueWith)
                    detail = input
                }
                val base = continueWith ?: image
                val policy = AgentPolicyStore.latestPolicy(task.scene)
                val memories = AgentPolicyStore.retrieveLatestMemories(task.scene, input)
                val baseInstruction = policy.promptTemplate + "\n用户本轮要求：" + input +
                    if (protect) "。保留非目标区域的文字、字形和标识。" else ""
                val instruction = AgentPolicyStore.composePromptWithMemories(baseInstruction, input, memories)
                val result = PhotoEditAgent.edit(base, task, mask, instruction, chosen, key)
                currentCoroutineContext().ensureActive()
                val check = if (protect) verifyPhotoText(base, result) else ""
                currentCoroutineContext().ensureActive()
                if (session.source === base) {
                    session.pending = PhotoRound(task.scene, EvalSessionStep(session.number, task.label,
                        chosen.provider.key, chosen.imageEditModel, input, check,
                        editSelection = mask?.let { EvalSelectionGrid.fromMask(it.tint, it.area) }), mask?.area)
                    session.candidate = result
                }
            }
        }
    }

    fun shareRound() {
        val round = session.currentRound ?: return
        launchWork {
            val prevImage = if (candidate == null) session.read(session.index - 1) else image
            val initialImage = runCatching { session.read(0) }.getOrNull()
                ?.takeIf { it.width == prevImage.width && it.height == prevImage.height } ?: prevImage
            val hasMultipleRounds = if (candidate != null) session.index > 0 else session.index > 1
            val history = session.rounds.take(session.index).map { it.step } + listOfNotNull(session.pending?.step)
            fun cropSample(bitmap: Bitmap): Bitmap {
                val rect = round.area ?: return bitmap
                return Bitmap.createBitmap(bitmap, rect.left, rect.top, rect.width(), rect.height())
            }
            contribution = PhotoContribution(
                before = cropSample(initialImage),
                previousBefore = if (hasMultipleRounds) cropSample(prevImage) else null,
                after = cropSample(candidate ?: image),
                round = round,
                history = history.takeLast(12)
            )
        }
    }

    fun paint(stroke: PhotoStroke, original: PhotoStroke? = null, suggest: Boolean = false) {
        val activeTool = tool
        launchWork {
            if (suggest) {
                val suggestion = try {
                    PhotoEditAgent.suggestedEraseStroke(image, stroke)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                val mask = suggestion?.let { PhotoEditAgent.selection(image, listOf(it), false) }
                if (suggestion != null && mask != null) {
                    eraseProposal = EraseProposal(stroke, suggestion, mask)
                    return@launchWork
                }
            }
            val (edited, mask) = PhotoEditAgent.paint(image, activeTool, stroke, anchor, ink.toArgb(), block.toInt())
            val brush = original?.let { PhotoEditAgent.selection(image, listOf(it), false) }
            val round = PhotoRound(activeTool.scene, EvalSessionStep(session.number, activeTool.label, "local", "", "",
                editSelection = EvalSelectionGrid.fromMask(mask),
                brushSelection = brush?.let { EvalSelectionGrid.fromMask(it.tint) }))
            session.change(edited, localRound = round)
        }
    }

    val conversationSteps = session.rounds.take(session.index).map { it.step } + listOfNotNull(session.pending?.step)
    if (showChatHistory) {
        PhotoAIHistoryDialog(conversationSteps, session.pending?.step?.step, { showChatHistory = false }) {
            if (historyUsesNextInstruction) nextInstruction = it else detail = it
            showChatHistory = false
        }
    }
    if (showParticipation) MyContributionsDialog(auth) { showParticipation = false }
    contribution?.let { sample ->
        EvalContributionDialog(authManager = auth, sourceCrop = sample.before, previousCrop = sample.previousBefore,
            resultCrop = sample.after, originalText = "", targetText = "",
            engineUsed = if (sample.round.scene == EvalSceneTag.PHOTO_LOCAL) "local" else "ai",
            provider = sample.round.step.provider, model = sample.round.step.model, defaultScene = sample.round.scene,
            sessionHistory = sample.history, onDismiss = { contribution = null })
    }

    if (showVersions) {
        AlertDialog(onDismissRequest = { showVersions = false }, title = { Text("本次修改画廊") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text("保留原图与最近 12 轮。回到早期版本后应用新修改，会替换后续版本。")
                    if (session.rounds.isNotEmpty()) for (i in 0..session.rounds.size) {
                        val thumb by produceState<Bitmap?>(null, i) { value = runCatching { session.read(i,true) }.getOrNull() }
                        Row(Modifier.fillMaxWidth().clickable {
                            showVersions = false
                            launchWork { session.move(i) }
                        }.padding(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            thumb?.let { Image(it.asImageBitmap(), null, Modifier.size(84.dp)) }
                            val step = session.rounds.getOrNull(i-1)?.step
                            Text((step?.let { "第 " + it.step + " 轮 · " + it.operation } ?: "原图") +
                                if (i == session.index) " · 当前" else " · 继续改", fontSize = 13.sp)
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = {
                showVersions = false
                launchWork { saveWork(image); toast("已存入本机作品画廊") }
            }) { Text("保存当前图到作品") } },
            dismissButton = { TextButton(onClick = { showVersions = false }) { Text("关闭") } })
    }

    val colors = PhotoEditAgent.colors(brightness, contrast, saturation)
    MaterialTheme(colorScheme = darkColorScheme(primary = Color(0xFF67E6C6), onPrimary = Color(0xFF00382C))) {
        Surface(color = Color(0xFF13171B)) {
            Column(Modifier.fillMaxSize().padding(padding).imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
                    TextButton(onClick = { exit = true }, enabled = job == null || generating) { Text("退出") }
                    TextButton(enabled = session.canUndo && !busy, onClick = { launchWork { session.move(session.index-1) } }) { Text("撤销") }
                    TextButton(enabled = session.canRedo && !busy, onClick = { launchWork { session.move(session.index+1) } }) { Text("重做") }
                    IconButton(enabled = !busy, onClick = { showVersions = true }) { Icon(Icons.Default.Collections, "修改画廊") }
                    Button(enabled = !busy, onClick = { export = true }) { Text("导出") }
                    if (canShare && !busy) TextButton(onClick = { shareRound() }) { Text("贡献本轮") }
                    else if (!busy && account != "guest") TextButton(onClick = { showParticipation = true }) {
                        Text(if (invite.invited) "贡献记录" else "申请贡献")
                    }
                    TextButton(enabled = !busy, onClick = { onText(image) }) { Text("原位改字") }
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
                    } else if (tool == PhotoTool.CAPTION || tool == PhotoTool.FRAME) {
                        val preview = remember(image, tool, ink, detail, position, amount, ratio) {
                            PhotoEditAgent.decorate(image, tool == PhotoTool.FRAME, ink.toArgb(), detail, position, amount, ratio, true)
                        }
                        Image(preview.asImageBitmap(), "画布预览", Modifier.fillMaxSize().pointerInput(image, tool) {
                            if (tool != PhotoTool.CAPTION) return@pointerInput
                            awaitEachGesture {
                                val down = awaitFirstDown()
                                val scale = min(size.width.toFloat()/image.width, size.height.toFloat()/image.height)
                                fun place(point: Offset) {
                                    position = PointF((.5f+(point.x-size.width/2f)/(image.width*scale)).coerceIn(0f,1f),
                                        (.5f+(point.y-size.height/2f)/(image.height*scale)).coerceIn(0f,1f))
                                }
                                place(down.position)
                                do {
                                    val event = awaitPointerEvent()
                                    place(event.changes.first().position)
                                    event.changes.forEach { it.consume() }
                                } while (event.changes.any { it.pressed })
                            }
                        })
                    } else if (tool.localBrush) {
                        key(image.width, image.height, tool) {
                            PhotoBrush(image, eraseProposal?.selection, width, 0, job == null && eraseProposal == null,
                                anchor, if (tool == PhotoTool.INK) ink else Color.Cyan) { stroke ->
                                if (tool == PhotoTool.CLONE && anchor == null) anchor = stroke.points.first()
                                else paint(stroke, suggest = tool == PhotoTool.HEAL)
                            }
                        }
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
                    if (job != null && !tool.localBrush) {
                        PhotoAIProgressBar(
                            title = jobTitle,
                            cancellable = generating,
                            onCancel = { job?.cancel(); job = null }
                        )
                    } else if (candidate != null) {
                        if (generated) {
                            TextButton(onClick = {
                                historyUsesNextInstruction = tool == PhotoTool.GLOBAL
                                showChatHistory = true
                            }) { Text("AI 对话历史（共 ${conversationSteps.size} 轮）") }
                            Text(config.provider.displayName + " · 发送" + range + " · 每次生成可能计费", fontSize = 12.sp)
                            Row(Modifier.horizontalScroll(rememberScrollState())) {
                                TextButton(onClick = {
                                    launchWork {
                                        session.change(candidate)
                                        detail = ""
                                        showVersions = true
                                    }
                                }) { Text("应用并查看画廊") }
                                if (canShare) {
                                    TextButton(onClick = { shareRound() }) { Text("贡献本轮脱敏案例") }
                                } else if (account != "guest") {
                                    TextButton(onClick = { showParticipation = true }) {
                                        Text(if (invite.invited) "查看贡献配额与记录" else "申请贡献资格或查看进度")
                                    }
                                }
                            }
                        }
                        if (generated && tool == PhotoTool.GLOBAL) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                OutlinedTextField(nextInstruction, { nextInstruction = it }, Modifier.weight(1f),
                                    singleLine = true, placeholder = { Text("在这张结果上继续修改…") })
                                TextButton(enabled = nextInstruction.isNotBlank(), onClick = { request(false, candidate) }) {
                                    Text("继续生成")
                                }
                            }
                        }
                        Text(warning.ifEmpty { "拖动滑块核对结果" })
                        Row {
                            TextButton(onClick = { session.candidate = null; session.pending = null }) { Text("放弃") }
                            if (generated) TextButton(onClick = { request(false) }) { Text("重试原指令") }
                            Button(onClick = { launchWork { session.change(candidate); detail = "" } }) { Text(if (generated && tool != PhotoTool.GLOBAL) "应用并继续改" else "应用") }
                        }
                    } else {
                        val proposal = eraseProposal
                        if (proposal != null) {
                            Text("要消除高亮的整个区域吗？", fontSize = 14.sp)
                            Row {
                                TextButton(onClick = { eraseProposal = null }) { Text("取消") }
                                TextButton(onClick = {
                                    eraseProposal = null
                                    paint(proposal.original)
                                }) { Text("只按笔迹") }
                                Button(onClick = {
                                    eraseProposal = null
                                    paint(proposal.suggested, proposal.original)
                                }) { Text("消除高亮区域") }
                            }
                        } else if (tool.localBrush) {
                            if (job != null) LinearProgressIndicator(Modifier.fillMaxWidth())
                            when (tool) {
                                PhotoTool.HEAL -> Text("涂抹消除 · 双指缩放移动", fontSize = 13.sp)
                                PhotoTool.TEXT -> Text("轻点一行文字，用周围背景覆盖整行", fontSize = 13.sp)
                                PhotoTool.CLONE -> Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(if (anchor == null) "先轻点取样，再涂抹目标" else "从圆点取样，涂抹目标", fontSize = 13.sp)
                                    TextButton(onClick = { anchor = null }) { Text("重新取样") }
                                }
                                PhotoTool.INK -> ColorSwatches(ink) { ink = it }
                                PhotoTool.MOSAIC -> PhotoSlider("色块", block, 6f..96f) { block = it }
                                else -> Unit
                            }
                            if (tool != PhotoTool.TEXT) PhotoSlider("笔径", width, 0.005f..0.35f) { width = it }
                        } else if (tool == PhotoTool.CAPTION || tool == PhotoTool.FRAME) {
                            val frame = tool == PhotoTool.FRAME
                            if (frame) {
                                Row(Modifier.horizontalScroll(rememberScrollState())) {
                                    for ((name, value) in listOf("方形" to 1f, "3:4" to .75f, "9:16" to 9f/16, "16:9" to 16f/9)) {
                                        FilterChip(ratio == value, { ratio = value }, { Text(name) })
                                    }
                                }
                            } else {
                                OutlinedTextField(detail, { detail = it }, Modifier.fillMaxWidth(), singleLine = true,
                                    placeholder = { Text("输入文字，在图上拖动定位") })
                            }
                            ColorSwatches(ink) { ink = it }
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(Modifier.weight(1f)) {
                                    PhotoSlider(if (frame) "留白" else "字号", amount, 0.02f..0.32f) { amount = it }
                                }
                                if (!frame) TextButton(onClick = { detail = "" }) { Text("清空") }
                                Button(enabled = frame || detail.isNotBlank(), onClick = {
                                    focus.clearFocus()
                                    launchWork {
                                        session.change(withContext(Dispatchers.Default) {
                                            PhotoEditAgent.decorate(image, frame, ink.toArgb(), detail, position, amount, ratio, false)
                                        }, tool.label)
                                        detail = ""
                                        if (frame) tool = PhotoTool.ADJUST
                                    }
                                }) { Text("应用") }
                            }
                        } else if (tool == PhotoTool.FILTERS) {
                            Row(Modifier.horizontalScroll(rememberScrollState())) {
                                TextButton(onClick = { brightness = 0f; contrast = 1f; saturation = 1f }) { Text("原图") }
                                TextButton(onClick = { brightness = 0f; contrast = 1.2f; saturation = 0f }) { Text("黑白") }
                                TextButton(onClick = { brightness = .03f; contrast = 1.15f; saturation = 1.5f }) { Text("鲜明") }
                                TextButton(onClick = { brightness = .09f; contrast = .85f; saturation = .8f }) { Text("柔光") }
                                Button(enabled = dirty, onClick = {
                                    launchWork { session.change(withContext(Dispatchers.Default) { PhotoEditAgent.adjust(image, colors) }) }
                                }) { Text("应用") }
                            }
                            PhotoSlider("饱和度", saturation, 0f..2f) { saturation = it }
                        } else if (tool == PhotoTool.ADJUST) {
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
                            Text(config.provider.displayName + " · 发送" + range + " · 可能计费", fontSize = 12.sp)
                            if (session.index > 0) {
                                TextButton(onClick = { showVersions = true }) {
                                    Text("第 " + session.number + " 轮 · 查看修改画廊")
                                }
                                TextButton(onClick = { historyUsesNextInstruction = false; showChatHistory = true }) {
                                    Text("AI 对话历史（共 ${conversationSteps.size} 轮）")
                                }
                            }
                            if (tool.masked) {
                                Text(if (tool == PhotoTool.BACKGROUND) "涂出要保留的主体，粉色背景将替换" else "涂选修改位置，双指缩放移动", fontSize = 12.sp)
                                Row(Modifier.horizontalScroll(rememberScrollState())) {
                                    listOf("画笔", "橡皮", "套索").forEachIndexed { index, title ->
                                        val enabledChip = index != 1 || strokes.isNotEmpty()
                                        FilterChip(
                                            selected = pen == index,
                                            enabled = enabledChip,
                                            onClick = { pen = index },
                                            label = { Text(title) }
                                        )
                                    }
                                    TextButton(onClick = {
                                        strokes = strokes.dropLast(1)
                                        if (strokes.isEmpty() && pen == 1) pen = 0
                                    }, enabled = strokes.isNotEmpty()) { Text("退一笔") }
                                    TextButton(onClick = {
                                        strokes = emptyList()
                                        if (pen == 1) pen = 0
                                    }) { Text("清空") }
                                }
                                if (pen != 2) Slider(width, { width = it }, valueRange = 0.005f..0.35f)
                            }
                            OutlinedTextField(detail, { detail = it }, Modifier.fillMaxWidth(), singleLine = true,
                                placeholder = { Text(if (tool == PhotoTool.REMOVE) "补充要求（选填）" else if (session.index > 0) "基于当前图继续修改…" else "描述想要的效果") })
                            if (tool == PhotoTool.GLOBAL) {
                                Row(Modifier.horizontalScroll(rememberScrollState())) {
                                    TextButton(onClick = { request(true) }) { Text("发送整图获取建议 · 可能计费") }
                                    suggestions.forEach { item -> TextButton(onClick = { detail = item }) { Text(item) } }
                                }
                            }
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(Modifier.weight(1f)) {
                                    TextButton(onClick = { menu = true }) {
                                        Text("${shortProvider(config.provider)} · ${config.imageEditModel.ifBlank { "选择模型" }}", maxLines = 1)
                                    }
                                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                        DropdownMenuItem(
                                            text = { Text("切换服务商", fontSize = 11.sp, color = MaterialTheme.colorScheme.primary) },
                                            onClick = {},
                                            enabled = false
                                        )
                                        AIProviderKind.entries.filter { it.supportsImageEditing }.forEach { item ->
                                            DropdownMenuItem(
                                                text = { Text((if (provider == item) "✓ " else "") + item.displayName) },
                                                onClick = {
                                                    provider = item
                                                    store.selectedProvider = item
                                                    menu = false
                                                }
                                            )
                                        }
                                        if (models.isNotEmpty()) {
                                            HorizontalDivider()
                                            DropdownMenuItem(
                                                text = { Text("修图模型（${shortProvider(provider)}）", fontSize = 11.sp, color = MaterialTheme.colorScheme.primary) },
                                                onClick = {},
                                                enabled = false
                                            )
                                            models.forEach { item ->
                                                DropdownMenuItem(
                                                    text = { Text((if (config.imageEditModel == item) "✓ " else "") + item) },
                                                    onClick = {
                                                        model = item
                                                        if (!tool.masked) {
                                                            store.saveConfig(store.getConfig(provider).copy(imageEditModel = item))
                                                        }
                                                        menu = false
                                                    }
                                                )
                                            }
                                        }
                                        HorizontalDivider()
                                        DropdownMenuItem({ Text("AI 中心配置") }, { store.selectedProvider = provider; menu = false; onSettings() })
                                    }
                                }
                                Checkbox(protect, { protect = it })
                                Text("护字", fontSize = 12.sp)
                                Button(onClick = { request(false) }, enabled = !drawing) { Text("生成预览") }
                            }
                        }
                        if (tool.eraserGroup) StudioTools(tool, false, job == null && !dirty && eraseProposal == null) { tool = it }
                    }
                }
                if (candidate == null && (job == null || tool.localBrush)) StudioTools(tool, true, job == null && !dirty && eraseProposal == null) { tool = it }
            }
        }
    }
}

@Composable
private fun ColorSwatches(ink: Color, choose: (Color) -> Unit) {
    val palette = listOf(Color(0xFFFF405B), Color(0xFFFFB638), Color.Yellow, Color(0xFF40DCAD),
        Color(0xFF4984FF), Color(0xFFBB77FF), Color.White, Color.Black)
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        palette.forEach { color ->
            Box(Modifier.size(40.dp).clip(CircleShape).clickable { choose(color) }
                .semantics { contentDescription = "颜色 " + color.toArgb().toUInt().toString(16) }
                .border(if (color == ink) 2.dp else 0.dp, if (color == ink) Color.White else Color.Transparent, CircleShape)
                .padding(6.dp).background(color, CircleShape))
        }
    }
}

@Composable
private fun StudioTools(current: PhotoTool, categories: Boolean, enabled: Boolean, change: (PhotoTool) -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        for (item in PhotoTool.entries) {
            if (categories && item.eraserGroup && item != PhotoTool.HEAL) continue
            if (!categories && !item.eraserGroup) continue
            val group = categories && item == PhotoTool.HEAL
            val selected = if (group) current.eraserGroup else current == item
            val tint = if (selected) MaterialTheme.colorScheme.primary else Color.White
            val icon = when (item) {
                PhotoTool.HEAL -> Icons.Default.Healing
                PhotoTool.REMOVE -> Icons.Default.AutoAwesome
                PhotoTool.TEXT -> Icons.Default.TextFields
                PhotoTool.CLONE -> Icons.Default.ContentCopy
                PhotoTool.CAPTION -> Icons.Default.Title
                PhotoTool.FILTERS -> Icons.Default.FilterVintage
                PhotoTool.INK -> Icons.Default.Brush
                PhotoTool.MOSAIC -> Icons.Default.GridOn
                PhotoTool.FRAME -> Icons.Default.AspectRatio
                PhotoTool.ADJUST -> Icons.Default.Tune
                PhotoTool.REPLACE -> Icons.Default.SwapHoriz
                PhotoTool.BACKGROUND -> Icons.Default.Wallpaper
                PhotoTool.GLOBAL -> Icons.Default.AutoFixHigh
            }
            Column(Modifier.widthIn(min = if (categories) 62.dp else 78.dp)
                .clickable(enabled = enabled && !selected) { change(item) }.padding(5.dp),
                horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(icon, null, tint = tint)
                Text(if (group) "消除" else item.label, color = tint, fontSize = 13.sp)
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
                       enabled: Boolean, anchor: PointF? = null, trace: Color = Color(0xAAFF2362), finish: (PhotoStroke) -> Unit) {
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
            if (pen == 1 && selection == null) return@awaitEachGesture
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
            val color = if (pen == 1) Color.White else trace
            fun locate(point: PointF) = center + Offset((point.x-.5f)*image.width*scale, (point.y-.5f)*image.height*scale)
            anchor?.let {
                drawCircle(Color.White, 9.dp.toPx()/zoom, locate(it))
                drawCircle(Color(0xFF17BC9A), 7.dp.toPx()/zoom, locate(it))
            }
            val diameter = if (pen == 2) 3f else min(image.width, image.height)*scale*width
            points.zipWithNext { a, b -> drawLine(color, locate(a), locate(b), diameter, StrokeCap.Round) }
        }
    }
}

@Composable
private fun PhotoAIProgressBar(
    title: String,
    cancellable: Boolean,
    onCancel: () -> Unit,
    estimatedSeconds: Double = 18.0
) {
    var elapsed by remember(title) { mutableStateOf(0.0) }
    LaunchedEffect(title) {
        elapsed = 0.0
        while (true) {
            delay(250)
            elapsed += 0.25
        }
    }
    val k = (estimatedSeconds.coerceAtLeast(4.0)) / 2.2
    val progress = (1.0 - exp(-elapsed / k)).coerceIn(0.05, 0.94).toFloat()

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 6.dp),
        shape = RoundedCornerShape(12.dp),
        color = Color.White.copy(alpha = 0.08f)
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    title,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                    maxLines = 2,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    "${(progress * 100).toInt()}% · ${elapsed.toInt()}s",
                    fontSize = 11.sp,
                    color = Color.White.copy(alpha = 0.8f)
                )
            }
            LinearProgressIndicator(
                progress = { progress },
                modifier = Modifier.fillMaxWidth()
            )
            if (cancellable) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.Center
                ) {
                    TextButton(onClick = onCancel) {
                        Text("取消", color = Color(0xFFFF6B6B), fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

@Composable
private fun PhotoAIHistoryDialog(
    steps: List<EvalSessionStep>,
    pendingStepId: Int?,
    onDismiss: () -> Unit,
    onSelectInstruction: (String) -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("AI 对话历史（共 ${steps.size} 轮）") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                steps.asReversed().forEach { step ->
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text("第 ${step.step} 轮 · ${step.operation}", fontWeight = FontWeight.SemiBold)
                        Text(if (step.step == pendingStepId) "待确认" else "已应用", fontSize = 12.sp)
                        if (step.model.isNotBlank()) Text(step.model, fontSize = 12.sp)
                        if (step.instruction.isNotBlank()) {
                            Text(step.instruction)
                            TextButton(onClick = { onSelectInstruction(step.instruction) }) { Text("使用这条指令") }
                        } else {
                            Text(if (step.provider == "local") "本地操作" else "未填写补充要求", fontSize = 12.sp)
                        }
                        if (step.notice.isNotBlank()) Text(step.notice, fontSize = 12.sp)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("完成") } }
    )
}
