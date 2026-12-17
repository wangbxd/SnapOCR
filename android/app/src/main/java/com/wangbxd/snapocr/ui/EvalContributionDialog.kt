package com.wangbxd.snapocr.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import android.graphics.Canvas
import android.graphics.Paint
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.horizontalScroll
import androidx.compose.material3.LinearProgressIndicator
import com.wangbxd.snapocr.service.LearningHead
import com.wangbxd.snapocr.service.LearningScene
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangbxd.snapocr.service.AdminOverviewData
import com.wangbxd.snapocr.service.AgentPolicyStore
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.EvalSampleOutcome
import com.wangbxd.snapocr.service.EvalSampleRecord
import com.wangbxd.snapocr.service.EvalSampleService
import com.wangbxd.snapocr.service.EvalSceneTag
import com.wangbxd.snapocr.service.EvalSessionStep
import com.wangbxd.snapocr.service.EvalSelectionGrid
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import kotlin.math.min

private data class AndroidRedactionStroke(
    val points: List<Offset>,
    val widthRatio: Float
)

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawSelectionGrid(
    grid: EvalSelectionGrid?, rect: android.graphics.RectF, color: Color
) {
    val cells = grid?.cells() ?: return
    val side = EvalSelectionGrid.SIDE
    val width = rect.width() / side
    val height = rect.height() / side
    for (i in cells.indices) {
        if (cells[i]) drawRect(color, Offset(rect.left + (i % side) * width, rect.top + (i / side) * height),
            androidx.compose.ui.geometry.Size(width, height))
    }
}

@Composable
fun EvalContributionDialog(
    authManager: AuthManager,
    sourceCrop: Bitmap,
    previousCrop: Bitmap? = null,
    resultCrop: Bitmap?,
    originalText: String,
    targetText: String,
    engineUsed: String,
    provider: String,
    model: String,
    defaultScene: EvalSceneTag = EvalSceneTag.DOCUMENT,
    defaultOutcome: EvalSampleOutcome = EvalSampleOutcome.SUCCESS,
    sessionHistory: List<EvalSessionStep> = emptyList(),
    onDismiss: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val focusManager = LocalFocusManager.current
    val inviteStatus by EvalSampleService.inviteStatus.collectAsState()
    var sceneTag by remember { mutableStateOf(defaultScene) }
    var outcome by remember { mutableStateOf(defaultOutcome) }
    var customIssueType by remember { mutableStateOf("") }
    var selectedIssueTags by remember { mutableStateOf(setOf<String>()) }
    var styleNote by remember { mutableStateOf("") }
    var includeResult by remember { mutableStateOf(resultCrop != null) }
    var includeSessionHistory by remember { mutableStateOf(sessionHistory.isNotEmpty()) }
    var includeSelection by remember { mutableStateOf(false) }
    var usePreviousAsBefore by remember { mutableStateOf(false) }
    var previewTarget by remember { mutableStateOf(0) } // 0 = 原图, 1 = 修改后
    val activeSource = if ((usePreviousAsBefore || includeSelection) && previousCrop != null) previousCrop else sourceCrop
    var agreed by remember { mutableStateOf(false) }
    var allowMemoryReuse by remember { mutableStateOf(false) }
    var brushRatio by remember { mutableFloatStateOf(0.045f) }
    val strokes = remember { mutableStateListOf<AndroidRedactionStroke>() }
    var activePoints by remember { mutableStateOf<List<Offset>>(emptyList()) }
    var canvasSize by remember { mutableStateOf(IntSize.Zero) }
    var submitting by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun imageRectInCanvas(): android.graphics.RectF {
        if (canvasSize.width <= 0 || canvasSize.height <= 0) {
            return android.graphics.RectF(0f, 0f, 1f, 1f)
        }
        val display = if (previewTarget == 1 && resultCrop != null) resultCrop else activeSource
        val scale = min(canvasSize.width.toFloat()/display.width, canvasSize.height.toFloat()/display.height)
        val w = display.width * scale
        val h = display.height * scale
        val left = (canvasSize.width - w) / 2f
        val top = (canvasSize.height - h) / 2f
        return android.graphics.RectF(left, top, left + w, top + h)
    }

    fun paintRedactions(bitmap: Bitmap, padding: Float = 0f, minimumWidth: Float = 4f) {
        val canvas = Canvas(bitmap)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = android.graphics.Color.BLACK
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        val minDim = min(bitmap.width, bitmap.height).toFloat()
        for (stroke in strokes) {
            val first = stroke.points.firstOrNull() ?: continue
            paint.strokeWidth = (stroke.widthRatio * minDim).coerceAtLeast(minimumWidth) + padding
            val x = first.x * bitmap.width
            val y = first.y * bitmap.height
            if (stroke.points.all { it == first }) {
                paint.style = Paint.Style.FILL
                canvas.drawCircle(x, y, paint.strokeWidth / 2, paint)
                paint.style = Paint.Style.STROKE
            } else {
                val path = android.graphics.Path()
                path.moveTo(x, y)
                stroke.points.drop(1).forEach { pt -> path.lineTo(pt.x * bitmap.width, pt.y * bitmap.height) }
                canvas.drawPath(path, paint)
            }
        }
    }

    fun bakeRedactions(bitmap: Bitmap): Bitmap {
        if (strokes.isEmpty()) return bitmap
        return bitmap.copy(Bitmap.Config.ARGB_8888, true).also { paintRedactions(it) }
    }

    fun contributionHistory(): List<EvalSessionStep> {
        val entries = if (includeSessionHistory) sessionHistory else sessionHistory.takeLast(1)
        val current = sessionHistory.lastOrNull()
        val redactions = if (includeSelection) {
            val side = EvalSelectionGrid.SIDE
            // Use the source aspect ratio when mapping the brush onto square grid cells.
            val bitmap = Bitmap.createBitmap(activeSource.width, activeSource.height, Bitmap.Config.ARGB_8888)
            paintRedactions(bitmap, padding = 3f * maxOf(bitmap.width, bitmap.height) / side)
            Bitmap.createScaledBitmap(bitmap, side, side, true)
        } else null
        return entries.map { step ->
            val shareArea = step.step == current?.step && redactions != null
            val exported = if (includeSessionHistory) step else EvalSessionStep(step.step, step.operation, "", "", "")
            exported.copy(
                editSelection = if (shareArea) step.editSelection?.removing(checkNotNull(redactions)) else null,
                brushSelection = if (shareArea) step.brushSelection?.removing(checkNotNull(redactions)) else null
            )
        }.filter { includeSessionHistory || it.editSelection != null || it.brushSelection != null }
    }

    AlertDialog(
        onDismissRequest = { if (!submitting) onDismiss() },
        title = { Text("贡献脱敏案例", fontWeight = FontWeight.Bold) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Text(
                    if (defaultScene.isPhoto) "将提交下方画面，可能包含整图。请分别核对修改前后两张图，涂抹同步遮挡相同位置。" else "在局部裁剪图上涂抹遮挡敏感信息，修改前后同步遮挡。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )

                if (sessionHistory.lastOrNull()?.editSelection != null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Switch(checked = includeSelection, onCheckedChange = {
                            includeSelection = it
                            if (it) previewTarget = 0
                        })
                        Text("附带本轮操作选区", Modifier.padding(start = 8.dp), fontSize = 13.sp)
                    }
                    if (includeSelection) Text("粉色是实际修改区，青色是原始笔迹。黑色脱敏区会同时遮住选区。",
                        fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (previousCrop != null && !includeSelection) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(
                            selected = !usePreviousAsBefore,
                            onClick = { usePreviousAsBefore = false },
                            label = { Text("初始原图", fontSize = 12.sp) }
                        )
                        FilterChip(
                            selected = usePreviousAsBefore,
                            onClick = { usePreviousAsBefore = true },
                            label = { Text("上一轮结果", fontSize = 12.sp) }
                        )
                    }
                }

                if (resultCrop != null) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(
                            selected = previewTarget == 0,
                            onClick = { previewTarget = 0 },
                            label = { Text(if (includeSelection) "本轮输入" else if (usePreviousAsBefore) "上一轮" else "初始原图", fontSize = 12.sp) }
                        )
                        FilterChip(
                            selected = previewTarget == 1,
                            onClick = { previewTarget = 1 },
                            label = { Text("修改后", fontSize = 12.sp) }
                        )
                    }
                }

                val activeCanvasBitmap = if (previewTarget == 1 && resultCrop != null) resultCrop else activeSource

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(190.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                        .onSizeChanged { canvasSize = it }
                        .pointerInput(brushRatio, previewTarget, activeCanvasBitmap) {
                            detectDragGestures(
                                onDragStart = { pos ->
                                    val rect = imageRectInCanvas()
                                    val nx = ((pos.x - rect.left) / rect.width().coerceAtLeast(1f)).coerceIn(0f, 1f)
                                    val ny = ((pos.y - rect.top) / rect.height().coerceAtLeast(1f)).coerceIn(0f, 1f)
                                    activePoints = listOf(Offset(nx, ny))
                                },
                                onDrag = { change, _ ->
                                    change.consume()
                                    val rect = imageRectInCanvas()
                                    val pos = change.position
                                    val nx = ((pos.x - rect.left) / rect.width().coerceAtLeast(1f)).coerceIn(0f, 1f)
                                    val ny = ((pos.y - rect.top) / rect.height().coerceAtLeast(1f)).coerceIn(0f, 1f)
                                    activePoints = activePoints + Offset(nx, ny)
                                },
                                onDragEnd = {
                                    if (activePoints.isNotEmpty()) {
                                        strokes.add(AndroidRedactionStroke(activePoints, brushRatio))
                                        activePoints = emptyList()
                                    }
                                },
                                onDragCancel = { activePoints = emptyList() }
                            )
                        }
                ) {
                    Image(
                        bitmap = activeCanvasBitmap.asImageBitmap(),
                        contentDescription = "样本预览",
                        modifier = Modifier.fillMaxSize(),
                        contentScale = ContentScale.Fit
                    )
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        val rect = imageRectInCanvas()
                        val minDim = min(rect.width(), rect.height())
                        if (includeSelection && previewTarget == 0) {
                            val step = sessionHistory.lastOrNull()
                            drawSelectionGrid(step?.editSelection, rect, Color(0xFFEC407A).copy(alpha = .42f))
                            drawSelectionGrid(step?.brushSelection, rect, Color.Cyan.copy(alpha = .65f))
                        }
                        val all = strokes.toList() + if (activePoints.isNotEmpty()) {
                            listOf(AndroidRedactionStroke(activePoints, brushRatio))
                        } else emptyList()
                        for (stroke in all) {
                            if (stroke.points.isEmpty()) continue
                            val path = Path()
                            val first = stroke.points.first()
                            path.moveTo(rect.left + first.x * rect.width(), rect.top + first.y * rect.height())
                            stroke.points.drop(1).forEach { pt ->
                                path.lineTo(rect.left + pt.x * rect.width(), rect.top + pt.y * rect.height())
                            }
                            drawPath(
                                path = path,
                                color = Color.Black,
                                style = Stroke(
                                    width = (stroke.widthRatio * minDim).coerceAtLeast(4f),
                                    cap = StrokeCap.Round,
                                    join = StrokeJoin.Round
                                )
                            )
                        }
                    }
                }

                if (resultCrop != null) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .clickable { previewTarget = 0 },
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Image(
                                bitmap = activeSource.asImageBitmap(),
                                contentDescription = "原图对照",
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(64.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .border(
                                        width = if (previewTarget == 0) 2.dp else 1.dp,
                                        color = if (previewTarget == 0) MaterialTheme.colorScheme.primary else Color.Gray.copy(alpha = 0.35f),
                                        shape = RoundedCornerShape(8.dp)
                                    ),
                                contentScale = ContentScale.Fit
                            )
                            Text(if (includeSelection) "本轮输入" else if (usePreviousAsBefore) "上一轮" else "初始原图", fontSize = 11.sp)
                        }
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .clickable { previewTarget = 1 },
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Image(
                                bitmap = resultCrop.asImageBitmap(),
                                contentDescription = "修改后对照",
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(64.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .border(
                                        width = if (previewTarget == 1) 2.dp else 1.dp,
                                        color = if (previewTarget == 1) MaterialTheme.colorScheme.primary else Color.Gray.copy(alpha = 0.35f),
                                        shape = RoundedCornerShape(8.dp)
                                    ),
                                contentScale = ContentScale.Fit
                            )
                            Text("修改后", fontSize = 11.sp)
                        }
                    }
                }

                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("画笔", fontSize = 12.sp)
                    Slider(
                        value = brushRatio,
                        onValueChange = { brushRatio = it },
                        valueRange = 0.02f..0.09f,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(onClick = { if (strokes.isNotEmpty()) strokes.removeAt(strokes.lastIndex) }, enabled = strokes.isNotEmpty()) {
                        Text("撤销", fontSize = 12.sp)
                    }
                    TextButton(onClick = { strokes.clear() }, enabled = strokes.isNotEmpty()) {
                        Text("清空", fontSize = 12.sp, color = Color.Red)
                    }
                }

                if (resultCrop != null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = includeResult, onCheckedChange = { includeResult = it })
                        Text("同步上传脱敏后的效果图", fontSize = 12.sp)
                    }
                }

                Text("2. 选择场景与结果评价：", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    EvalSceneTag.entries.filter {
                        if (defaultScene.isPhoto || defaultScene == EvalSceneTag.TRANSLATION) it == defaultScene
                        else it in EvalSceneTag.textScenes || it == EvalSceneTag.OCR_POST
                    }.chunked(3).forEach { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            row.forEach { tag ->
                                FilterChip(
                                    selected = sceneTag == tag,
                                    onClick = { sceneTag = tag },
                                    label = { Text(tag.displayName, fontSize = 11.sp) }
                                )
                            }
                        }
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    EvalSampleOutcome.entries.chunked(2).forEach { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            row.forEach { item ->
                                FilterChip(
                                    selected = outcome == item,
                                    onClick = { outcome = item },
                                    label = { Text(item.displayName, fontSize = 11.sp) }
                                )
                            }
                        }
                    }
                }

                OutlinedTextField(
                    value = customIssueType,
                    onValueChange = { customIssueType = it },
                    label = { Text("自定义异常分类（选填，如：多余红线/遮挡变形）", fontSize = 11.sp) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    val quickTags = when (sceneTag) {
                        EvalSceneTag.OCR_POST -> listOf("误删正常字", "行尾多出伪字", "散碎字漏过滤", "场景识别错了")
                        EvalSceneTag.DOC_SCAN -> listOf("切边不准", "增强发灰", "黑白字迹太淡", "清晰度误报", "反光漏报")
                        else -> listOf("多余线条/残影", "误改主体", "背景畸变", "构图变形", "色彩异常")
                    }
                    quickTags.forEach { tag ->
                        val active = tag in selectedIssueTags
                        FilterChip(
                            selected = active,
                            onClick = {
                                selectedIssueTags = if (active) selectedIssueTags - tag else selectedIssueTags + tag
                            },
                            label = { Text(tag, fontSize = 11.sp) }
                        )
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    OutlinedTextField(
                        value = styleNote,
                        onValueChange = { styleNote = it },
                        label = { Text("改进建议（选填）") },
                        singleLine = true,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(onClick = { focusManager.clearFocus() }) {
                        Text("确认", fontSize = 12.sp)
                    }
                }

                if (sessionHistory.isNotEmpty()) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = includeSessionHistory, onCheckedChange = { includeSessionHistory = it })
                        Text("附带本次修改会话历史（共 ${sessionHistory.size} 轮纯文字指令，不含整图）", fontSize = 12.sp)
                    }
                    if (includeSessionHistory) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .padding(8.dp),
                            verticalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            sessionHistory.forEach { step ->
                                Text(
                                    "第 ${step.step} 轮 · ${step.operation} ${step.instruction}".trim(),
                                    fontSize = 11.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }

                Text(
                    (if (defaultScene.isPhoto) "• 上传脱敏画面、操作类型、模型和评价。后台可能将所选内容交给百炼图文复盘或 DeepSeek 文本分析。\n"
                     else "• 仅上传上方局部裁剪图与编排参数，绝不上传整图或 API Key。\n") +
                        "• 仅用于后台评测优化编排策略，可在「我的 → 我的贡献记录」随时撤回删除。\n" +
                        "• 本月剩余配额：${inviteStatus.remainingQuota} / ${inviteStatus.quotaPerMonth}",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )

                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = agreed, onCheckedChange = { agreed = it })
                    Text("我已确认无敏感信息，同意贡献此脱敏案例", fontSize = 12.sp)
                }

                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = allowMemoryReuse, onCheckedChange = { allowMemoryReuse = it })
                    Text("允许提炼脱敏通用经验用于相似场景辅助（默认关闭，不共享原图与会话，随时可停用或撤回）", fontSize = 11.sp)
                }

                errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    submitting = true
                    errorMsg = null
                    scope.launch {
                        val bakedSource = bakeRedactions(activeSource)
                        val bakedResult = if (includeResult && resultCrop != null) bakeRedactions(resultCrop) else null
                        val sceneOverrideTag = if (sceneTag != defaultScene && !defaultScene.isPhoto) {
                            "[scene_override: ${defaultScene.rawValue}->${sceneTag.rawValue}]"
                        } else ""
                        val issueParts = selectedIssueTags.sorted() + listOfNotNull(customIssueType.trim().takeIf { it.isNotEmpty() })
                        val mergedNote = listOfNotNull(
                            sceneOverrideTag.takeIf { it.isNotEmpty() },
                            issueParts.takeIf { it.isNotEmpty() }?.let { "[异常分类：${it.joinToString("、")}]" },
                            styleNote.trim().takeIf { it.isNotEmpty() }
                        ).joinToString(" ")
                        runCatching {
                            EvalSampleService.contributeSample(
                                authManager = authManager,
                                sceneTag = sceneTag,
                                sourceCrop = bakedSource,
                                resultCrop = bakedResult,
                                originalText = originalText,
                                targetText = targetText,
                                engineUsed = engineUsed,
                                provider = provider,
                                model = model,
                                outcome = outcome,
                                styleNote = mergedNote.take(300),
                                sessionHistory = contributionHistory(),
                                allowMemoryReuse = allowMemoryReuse
                            )
                        }.onSuccess {
                            submitting = false
                            onDismiss()
                        }.onFailure {
                            submitting = false
                            errorMsg = it.message ?: "提交失败，请稍后重试。"
                        }
                    }
                },
                enabled = agreed && !submitting
            ) {
                if (submitting) CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                else Text("同意并贡献")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !submitting) { Text("取消") }
        }
    )
}

@Composable
private fun TrialFeedback(auth: AuthManager) {
    val policy by AgentPolicyStore.getInstance(androidx.compose.ui.platform.LocalContext.current).activePolicy.collectAsState()
    val loaded = policy?.version ?: return
    val versions = loaded.split(" / ")
    if (versions.size != 2) return
    val scope = rememberCoroutineScope()
    var votes by remember(loaded) { mutableStateOf(emptyMap<String, Int>()) }
    var busy by remember(loaded) { mutableStateOf(false) }
    var failed by remember(loaded) { mutableStateOf(false) }
    suspend fun submit(agent: String? = null, rating: Int = 0) {
        busy = true
        try {
            votes = EvalSampleService.trialFeedback(auth, loaded, agent, rating)
            failed = false
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            failed = true
        } finally { busy = false }
    }
    LaunchedEffect(loaded) { submit() }
    votes.forEach { (agent, current) ->
        Text(if (agent == "photo") "图片灰度体验 · " + versions[1] else "文字灰度体验 · " + versions[0])
        Row {
            listOf(1, -1).forEach { rating ->
                TextButton(enabled = !busy, onClick = {
                    scope.launch { submit(agent, if (current == rating) 0 else rating) }
                }) { Text((if (current == rating) "✓ " else "") + if (rating == 1) "有改善" else "有退步") }
            }
        }
        Text("再次点击可撤销，仅提交当前版本的评价。", fontSize = 12.sp)
    }
    if (failed) TextButton(onClick = { scope.launch { submit() } }) { Text("灰度反馈不可用，点此刷新") }
}

@Composable
fun MyContributionsDialog(
    authManager: AuthManager,
    onDismiss: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val focusManager = LocalFocusManager.current
    val inviteStatus by EvalSampleService.inviteStatus.collectAsState()
    val samples by EvalSampleService.mySamples.collectAsState()
    var loading by remember { mutableStateOf(true) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var infoMsg by remember { mutableStateOf<String?>(null) }
    var applyReason by remember { mutableStateOf("") }
    var applying by remember { mutableStateOf(false) }
    var withdrawTarget by remember { mutableStateOf<EvalSampleRecord?>(null) }
    var withdrawing by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        loading = true
        EvalSampleService.refreshInviteStatus(authManager)
        runCatching { EvalSampleService.fetchMySamples(authManager) }
            .onFailure { errorMsg = it.message }
        loading = false
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("我的贡献记录", fontWeight = FontWeight.Bold) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (inviteStatus.invited) TrialFeedback(authManager)
                Text(
                    when {
                        inviteStatus.invited -> "受邀状态：已受邀（本月 ${inviteStatus.usedThisMonth} / ${inviteStatus.quotaPerMonth}）"
                        inviteStatus.requestStatus == "pending" -> "受邀状态：申请审核中，等待管理员审批"
                        else -> "受邀状态：当前账号暂未在受邀名单"
                    },
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.primary
                )

                if (!inviteStatus.invited && inviteStatus.requestStatus != "pending") {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        OutlinedTextField(
                            value = applyReason,
                            onValueChange = { applyReason = it },
                            label = { Text("申请理由（选填）") },
                            singleLine = true,
                            modifier = Modifier.weight(1f)
                        )
                        TextButton(onClick = { focusManager.clearFocus() }) { Text("确认", fontSize = 12.sp) }
                    }
                    Button(
                        onClick = {
                            focusManager.clearFocus()
                            applying = true
                            errorMsg = null
                            infoMsg = null
                            scope.launch {
                                runCatching { EvalSampleService.requestContributorInvite(authManager, applyReason) }
                                    .onSuccess {
                                        applyReason = ""
                                        infoMsg = "申请已提交，请等待管理员审批。"
                                    }
                                    .onFailure { errorMsg = it.message }
                                applying = false
                            }
                        },
                        enabled = !applying,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(if (applying) "提交中…" else "申请成为贡献用户")
                    }
                }
                infoMsg?.let { Text(it, fontSize = 12.sp, color = Color(0xFF16A34A)) }

                if (loading) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                        Text("加载记录中…", fontSize = 12.sp)
                    }
                } else if (samples.isEmpty()) {
                    Text(
                        "暂无贡献记录。受邀账号可在改字或译图结果页点击「贡献脱敏案例」参与优化。",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                } else {
                    samples.forEach { item ->
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .padding(10.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text("${item.sceneDisplayName} · ${item.outcomeDisplayName}", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                                Text(item.statusDisplayName, fontSize = 11.sp, color = MaterialTheme.colorScheme.primary)
                            }
                            if (!item.isWithdrawn && (item.originalText.isNotBlank() || item.targetText.isNotBlank())) {
                                Text(
                                    "「${item.originalText.take(24)}」→「${item.targetText.take(24)}」",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(item.createdAt.take(19).replace('T', ' '), fontSize = 11.sp, color = Color.Gray)
                                if (!item.isWithdrawn) {
                                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                        TextButton(
                                            onClick = {
                                                withdrawing = true
                                                errorMsg = null
                                                scope.launch {
                                                    runCatching { EvalSampleService.revokeSampleMemoryReuse(authManager, item.id) }
                                                        .onFailure { errorMsg = it.message }
                                                    withdrawing = false
                                                }
                                            },
                                            enabled = !withdrawing
                                        ) {
                                            Text("停用记忆复用", fontSize = 12.sp)
                                        }
                                        TextButton(
                                            onClick = { withdrawTarget = item },
                                            enabled = !withdrawing
                                        ) {
                                            Text("撤回并删除", fontSize = 12.sp, color = Color.Red)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("完成") }
        }
    )

    withdrawTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { if (!withdrawing) withdrawTarget = null },
            title = { Text("撤回并删除样本？") },
            text = { Text("撤回后将立即删除云端私有存储中的裁剪图、清空文本备注，并排除出后续所有评测批次。") },
            confirmButton = {
                OutlinedButton(
                    onClick = {
                        withdrawing = true
                        errorMsg = null
                        scope.launch {
                            runCatching { EvalSampleService.withdrawSample(authManager, target.id) }
                                .onFailure { errorMsg = it.message }
                            withdrawing = false
                            withdrawTarget = null
                        }
                    },
                    enabled = !withdrawing
                ) {
                    Text("确认撤回", color = Color.Red)
                }
            },
            dismissButton = {
                TextButton(onClick = { withdrawTarget = null }, enabled = !withdrawing) { Text("取消") }
            }
        )
    }
}


@Composable
fun AdminConsoleDialog(
    authManager: AuthManager,
    policyStore: AgentPolicyStore,
    onDismiss: () -> Unit
) {
    val scope = rememberCoroutineScope()
    var selectedTab by remember { mutableStateOf(3) } // 0=审批, 1=日志, 2=策略, 3=学习中心
    var overview by remember { mutableStateOf(AdminOverviewData()) }
    var loading by remember { mutableStateOf(true) }
    var acting by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var infoMsg by remember { mutableStateOf<String?>(null) }
    var expandedLogId by remember { mutableStateOf<String?>(null) }
    var expandedPolicyVer by remember { mutableStateOf<String?>(null) }

    suspend fun reload() {
        loading = true
        errorMsg = null
        runCatching { EvalSampleService.fetchAdminOverview(authManager) }
            .onSuccess { overview = it }
            .onFailure { errorMsg = it.message }
        loading = false
    }

    LaunchedEffect(Unit) { reload() }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("管理员控制台", fontWeight = FontWeight.Bold) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilterChip(selected = selectedTab == 3, onClick = { selectedTab = 3 }, label = { Text("学习中心", fontSize = 11.sp) })
                    FilterChip(selected = selectedTab == 4, onClick = { selectedTab = 4 }, label = { Text("样本查询", fontSize = 11.sp) })
                    FilterChip(selected = selectedTab == 5, onClick = { selectedTab = 5 }, label = { Text("配额管理", fontSize = 11.sp) })
                    FilterChip(selected = selectedTab == 0, onClick = { selectedTab = 0 }, label = { Text("贡献审批", fontSize = 11.sp) })
                    FilterChip(selected = selectedTab == 1, onClick = { selectedTab = 1 }, label = { Text("升级日志", fontSize = 11.sp) })
                    FilterChip(selected = selectedTab == 2, onClick = { selectedTab = 2 }, label = { Text("策略JSON", fontSize = 11.sp) })
                }

                infoMsg?.let { Text(it, fontSize = 12.sp, color = Color(0xFF16A34A)) }
                errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }

                if (loading) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                        Text("加载管理员数据…", fontSize = 12.sp)
                    }
                } else when (selectedTab) {
                    4 -> AdminSampleQueryPanel(authManager)
                    5 -> AdminQuotaConfigPanel(authManager)
                    0 -> {
                        if (overview.requests.isEmpty()) {
                            Text("暂无贡献用户申请。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        } else {
                            overview.requests.forEach { req ->
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(MaterialTheme.colorScheme.surfaceVariant)
                                        .padding(10.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween
                                    ) {
                                        Text(req.applicantDisplay, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                                        Text(req.statusDisplayName, fontSize = 11.sp, color = MaterialTheme.colorScheme.primary)
                                    }
                                    if (req.accountContact.isNotBlank()) {
                                        Text("账号：${req.accountContact}", fontSize = 11.sp, color = Color.Gray)
                                    }
                                    if (req.reason.isNotBlank()) {
                                        Text("理由：${req.reason}", fontSize = 12.sp)
                                    }
                                    if (req.status == "pending") {
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            Button(
                                                enabled = !acting,
                                                onClick = {
                                                    acting = true; infoMsg = null; errorMsg = null
                                                    scope.launch {
                                                        runCatching { EvalSampleService.reviewInviteRequest(authManager, req.id, true) }
                                                            .onSuccess { infoMsg = "已批准该用户成为贡献用户。"; reload() }
                                                            .onFailure { errorMsg = it.message }
                                                        acting = false
                                                    }
                                                }
                                            ) { Text("批准", fontSize = 12.sp) }
                                            OutlinedButton(
                                                enabled = !acting,
                                                onClick = {
                                                    acting = true; infoMsg = null; errorMsg = null
                                                    scope.launch {
                                                        runCatching { EvalSampleService.reviewInviteRequest(authManager, req.id, false) }
                                                            .onSuccess { infoMsg = "已拒绝该申请。"; reload() }
                                                            .onFailure { errorMsg = it.message }
                                                        acting = false
                                                    }
                                                }
                                            ) { Text("拒绝", fontSize = 12.sp, color = Color.Red) }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    3 -> LearningCenter(authManager, overview, !acting) { change ->
                        if (!acting) {
                            acting = true
                            errorMsg = null
                            infoMsg = null
                            scope.launch {
                                runCatching {
                                    EvalSampleService.updateLearning(authManager, change.subject, change.revision, change.action, change.value)
                                    if (change.action !in listOf("threshold", "resume")) {
                                        policyStore.refreshIfNeeded(authManager, force = true)
                                    }
                                }.onSuccess {
                                    infoMsg = "已保存更改"
                                    reload()
                                }.onFailure { errorMsg = it.message }
                                acting = false
                            }
                        }
                    }
                    1 -> {
                        if (overview.upgradeLogs.isEmpty()) {
                            Text("暂无 Agent 升级日志。", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        } else {
                            overview.upgradeLogs.forEach { log ->
                                val expanded = expandedLogId == log.id
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(MaterialTheme.colorScheme.surfaceVariant)
                                        .padding(10.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Text("v${log.candidateVersion} (${log.rolloutStage})", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                                    Text(log.summary, fontSize = 12.sp)
                                    Text(
                                        "${log.triggerSource} · 样本 ${log.sampleCount} 条 · ${log.createdAt.take(19).replace('T', ' ')}",
                                        fontSize = 11.sp,
                                        color = Color.Gray
                                    )
                                    TextButton(onClick = { expandedLogId = if (expanded) null else log.id }) {
                                        Text(if (expanded) "收起候选策略 JSON" else "展开候选策略 JSON", fontSize = 11.sp)
                                    }
                                    if (expanded) {
                                        Text(log.diffPrettyJson, fontSize = 10.sp)
                                    }
                                }
                            }
                        }
                    }

                    else -> {
                        overview.policies.forEach { pol ->
                            val expanded = expandedPolicyVer == pol.version
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text("v${pol.version}", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                                    Text(pol.stageDisplayName, fontSize = 11.sp, color = MaterialTheme.colorScheme.primary)
                                }
                                if (pol.notes.isNotBlank()) Text(pol.notes, fontSize = 12.sp)
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    TextButton(onClick = { expandedPolicyVer = if (expanded) null else pol.version }) {
                                        Text(if (expanded) "收起 JSON" else "查看 JSON", fontSize = 11.sp)
                                    }
                                }
                                if (expanded) {
                                    Text(pol.prettyPolicyJson, fontSize = 10.sp)
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { scope.launch { reload() } }, enabled = !loading) { Text("刷新") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    )
}

private data class LearningChange(val subject: String, val revision: String, val action: String,
                                  val value: String, val prompt: String)

@Composable
private fun LearningCenter(auth: AuthManager, data: AdminOverviewData, enabled: Boolean, save: (LearningChange) -> Unit) {
    var comparisonHead by remember { mutableStateOf<LearningHead?>(null) }
    var memoryAgent by remember { mutableStateOf<String?>(null) }
    var hybridAgent by remember { mutableStateOf<String?>(null) }
    var showBackendAI by remember { mutableStateOf(false) }
    var confirmation by remember { mutableStateOf<LearningChange?>(null) }
    OutlinedButton(enabled = enabled, onClick = { showBackendAI = true }, modifier = Modifier.fillMaxWidth()) {
        Text("后台 AI 模型与 Vault 密钥配置", fontSize = 12.sp)
    }
    if (data.heads.isEmpty()) Text("学习中心尚未连接，请检查后台版本并刷新。")
    data.heads.forEach { head ->
        val title = if (head.agent == "photo") "图片 Agent" else "文字 Agent"
        fun propose(action: String, version: String, label: String) {
            confirmation = LearningChange(head.agent, head.revision, action, version,
                "$title · $label $version？仅影响当前 Agent。")
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, fontWeight = FontWeight.Bold)
            Text("正式版 ${head.live}", fontSize = 12.sp)
            Text("近 7 天处理样本 · UTC+8", fontSize = 12.sp)
            val peak = (head.trend.maxOfOrNull { it.second } ?: 0).coerceAtLeast(1)
            Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.Bottom) {
                head.trend.forEach { (day, total) ->
                    Column(Modifier.weight(1f), horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally) {
                        Text(total.toString(), fontSize = 11.sp)
                        Box(Modifier.size(9.dp, (40f * total / peak).dp).background(MaterialTheme.colorScheme.primary))
                        Text(day, fontSize = 9.sp, maxLines = 1)
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                TextButton(enabled = enabled, onClick = { comparisonHead = head }) { Text("对照实测", fontSize = 12.sp) }
                TextButton(enabled = enabled, onClick = { memoryAgent = head.agent }) { Text("记忆归因", fontSize = 12.sp) }
                TextButton(enabled = enabled, onClick = { hybridAgent = head.agent }) { Text("混合复盘", fontSize = 12.sp) }
            }
            val trial = head.trial
            if (trial != null) {
                Text("受邀灰度 $trial", fontSize = 12.sp)
                Text("有改善 " + head.positive + " · 有退步 " + head.negative, fontSize = 12.sp)
                Row {
                    TextButton(enabled = enabled, onClick = { propose("promote", trial, "转正") }) { Text("转正") }
                    TextButton(enabled = enabled, onClick = { propose("discard", trial, "撤销灰度") }) { Text("撤销灰度") }
                }
            } else {
                head.draft?.let {
                    Text("候选草稿 $it", fontSize = 12.sp)
                    TextButton(enabled = enabled, onClick = { propose("discard_draft", it, "放弃草稿") }) { Text("放弃草稿") }
                }
                head.previous?.let {
                    TextButton(enabled = enabled, onClick = { propose("rollback", it, "回滚至") }) { Text("回滚至 $it") }
                }
            }
            data.learning.filter { it.agent == head.agent }.forEach { item ->
                SceneProgress(item, enabled) { confirmation = it }
            }
        }
    }
    Text("点按场景修改门槛，保存后全端生效。已领取的任务沿用原门槛。刷新可查看最新进度。", fontSize = 12.sp)
    comparisonHead?.let { head ->
        AgentComparisonDialog(auth, head, { comparisonHead = null }) { version ->
            comparisonHead = null
            confirmation = LearningChange(head.agent, head.revision, "trial", version, "确认将 $version 提交受邀灰度？")
        }
    }
    memoryAgent?.let { agent ->
        AdminMemoryCenterDialog(auth = auth, agent = agent, close = { memoryAgent = null })
    }
    hybridAgent?.let { agent ->
        AdminHybridReviewDialog(auth = auth, agent = agent, close = { hybridAgent = null })
    }
    if (showBackendAI) {
        AdminBackendAIConfigDialog(auth = auth, close = { showBackendAI = false })
    }
    confirmation?.let { change ->
        AlertDialog(onDismissRequest = { confirmation = null }, title = { Text("确认更改") },
            text = { Text(change.prompt) },
            confirmButton = { TextButton(onClick = { confirmation = null; save(change) }) { Text("确认") } },
            dismissButton = { TextButton(onClick = { confirmation = null }) { Text("取消") } })
    }
}

@Composable
private fun SceneProgress(row: LearningScene, enabled: Boolean, propose: (LearningChange) -> Unit) {
    var expanded by remember(row.revision) { mutableStateOf(false) }
    var limit by remember(row.revision) { mutableStateOf(row.threshold) }
    val title = EvalSceneTag.fromRaw(row.scene)?.displayName ?: row.scene
    val state = when (row.state) {
        "queued" -> "已排队"
        "running" -> "学习中 · 本批门槛 ${row.lastLimit}"
        "review" -> "需核查"
        else -> "等待样本"
    }
    Column(Modifier.fillMaxWidth().clickable { expanded = !expanded }.padding(vertical = 6.dp)) {
        Text("$title   ${row.pending} / ${row.threshold}", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        LinearProgressIndicator(progress = { (row.pending.toFloat() / row.threshold).coerceIn(0f, 1f) },
            modifier = Modifier.fillMaxWidth().padding(vertical = 5.dp))
        Text("$state · " + if (expanded) "收起" else "设置门槛", fontSize = 11.sp)
    }
    if (expanded) {
        Text("每满 $limit 条学习", fontSize = 13.sp)
        Slider(value = limit.toFloat(), valueRange = 1f..30f, steps = 28,
            onValueChange = { limit = (it + 0.5f).toInt() }, enabled = enabled)
        Button(enabled = enabled && limit != row.threshold, onClick = {
            propose(LearningChange(row.scene, row.revision, "threshold", limit.toString(),
                "$title 改为每满 $limit 条学习？当前待处理 ${row.pending} 条，达标会排队，模型调用可能计费。"))
        }) { Text("保存门槛") }
        if (row.state == "review") {
            TextButton(enabled = enabled, onClick = {
                propose(LearningChange(row.scene, row.revision, "resume", "",
                    "恢复$title 学习？请先核对之前的计费记录，重复调用可能再次计费。"))
            }) { Text("核查后恢复") }
        }
        Text("已处理 ${row.processed} 条 · 附图 ${row.images} 张 · 异常 ${row.failures} 次", fontSize = 12.sp)
        Text(if (row.recent.isEmpty()) "暂无可追溯的学习记录"
            else "近期批量（新→旧） ${row.recent.joinToString(" · ")}\n最近路径 ${row.lastPath}", fontSize = 12.sp)
    }
}

private fun JSONArray?.comparisonRows(): List<JSONObject> =
    if (this == null) emptyList() else List(length()) { getJSONObject(it) }

private fun comparisonStatus(report: JSONObject): String = when (val state = report.getString("status")) {
    "running" -> "实测中"
    "review" -> "待盲评"
    "regression" -> "指标退化"
    "missing" -> "结果缺失"
    "budget" -> "预算不足"
    "uncertain" -> "请求待核账"
    "stopped" -> "实测已停止"
    "approved" -> if (report.optBoolean("ready")) "审核通过" else "授权已失效"
    "rejected" -> "人工审核未通过"
    else -> state
}

private fun comparisonCny(units: Long): String = String.format(Locale.US, "¥%.4f", units / 1_000_000.0)

private fun comparisonDelta(row: JSONObject, field: String): String =
    if (row.isNull(field)) "—" else String.format(Locale.US, "%+.3f", row.getDouble(field))

@Composable
private fun AgentComparisonDialog(auth: AuthManager, head: LearningHead, close: () -> Unit, trial: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    var reports by remember { mutableStateOf<List<JSONObject>?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var infoMsg by remember { mutableStateOf<String?>(null) }
    var selected by remember { mutableStateOf<Pair<String, String>?>(null) }
    var switchEnabled by remember { mutableStateOf(false) }
    var ceilingCnyText by remember { mutableStateOf(if (head.agent == "photo") "12" else "18") }
    var totalCnyText by remember { mutableStateOf(if (head.agent == "photo") "12" else "18") }
    var validDaysText by remember { mutableStateOf("30") }
    var savingConfig by remember { mutableStateOf(false) }

    suspend fun reload() {
        runCatching { EvalSampleService.comparisonReports(auth, head.agent).comparisonRows() }
            .onSuccess { reports = it; problem = null }
            .onFailure { problem = it.message }
        runCatching { EvalSampleService.adminComparisonConfigs(auth).comparisonRows().firstOrNull { it.optString("agent") == head.agent } }
            .onSuccess { cfg ->
                if (cfg != null) {
                    switchEnabled = cfg.optBoolean("enabled", false)
                    ceilingCnyText = String.format(Locale.US, "%.2f", cfg.optLong("ceiling_microcny", 18_000_000L) / 1_000_000.0)
                    totalCnyText = String.format(Locale.US, "%.2f", cfg.optLong("total_microcny", 18_000_000L) / 1_000_000.0)
                }
            }
    }

    LaunchedEffect(head.agent) { reload() }
    if (selected == null) {
        AlertDialog(onDismissRequest = close, title = { Text("对照实测与审核") }, text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                infoMsg?.let { Text(it, fontSize = 12.sp, color = Color(0xFF16A34A)) }
                problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                        .padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Text("实测总开关与预算上限（人民币元）", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = switchEnabled, enabled = !savingConfig, onCheckedChange = { switchEnabled = it })
                        Text("开启百炼生图对照实测", fontSize = 12.sp)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        OutlinedTextField(value = ceilingCnyText, onValueChange = { ceilingCnyText = it }, label = { Text("单批上限(元)") }, singleLine = true, modifier = Modifier.weight(1f))
                        OutlinedTextField(value = totalCnyText, onValueChange = { totalCnyText = it }, label = { Text("总上限(元)") }, singleLine = true, modifier = Modifier.weight(1f))
                    }
                    OutlinedTextField(value = validDaysText, onValueChange = { validDaysText = it }, label = { Text("有效天数(1-365)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    Text("后台自动准备并校验固定测试集。", fontSize = 12.sp)
                    Button(
                        enabled = !savingConfig,
                        onClick = {
                            val ceiling = ceilingCnyText.trim().toDoubleOrNull()
                            val total = totalCnyText.trim().toDoubleOrNull()
                            val days = validDaysText.trim().toIntOrNull() ?: 30
                            if (ceiling == null || total == null || ceiling <= 0 || total < ceiling) {
                                problem = "请输入有效预算（总上限须 ≥ 单批上限且 > 0）。"
                                return@Button
                            }
                            savingConfig = true; infoMsg = null; problem = null
                            scope.launch {
                                runCatching {
                                    EvalSampleService.adminUpsertComparisonConfig(
                                        auth, head.agent, switchEnabled, ceiling, total, days.coerceIn(1, 365)
                                    )
                                }.onSuccess {
                                    infoMsg = if (switchEnabled) "已开启实测并保存预算上限。" else "已关闭实测并保存预算配置。"
                                    reload()
                                }.onFailure { problem = it.message }
                                savingConfig = false
                            }
                        }
                    ) { Text("保存实测开关与预算", fontSize = 12.sp) }
                }
                if (reports == null && problem == null) CircularProgressIndicator()
                if (reports?.isEmpty() == true) Text("暂无实测。授权与预算配置完成后，后台会自动领取草稿。")
                reports.orEmpty().forEach { report ->
                    val candidate = report.getString("candidate")
                    val baseline = report.getString("baseline")
                    Text(comparisonStatus(report), fontWeight = FontWeight.Bold)
                    Text("$baseline → $candidate", fontSize = 12.sp)
                    Text(report.getString("set_name") + " · " + report.getString("model"), fontSize = 12.sp)
                    Text("预算预留 " + comparisonCny(report.getLong("reserved_microcny")) +
                        " / " + comparisonCny(report.getLong("ceiling_microcny")), fontSize = 12.sp)
                    val unpriced = report.getInt("unpriced")
                    if (!report.isNull("estimated_microcny")) {
                        Text("用量估算 " + comparisonCny(report.getLong("estimated_microcny")) + " · $unpriced 次待核账", fontSize = 12.sp)
                    } else if (unpriced > 0) {
                        Text("$unpriced 次待核账", fontSize = 12.sp)
                    }
                    if (report.optBoolean("ready") && head.trial == null && head.draft == candidate && head.live == baseline) {
                        OutlinedButton(onClick = { trial(candidate) }) { Text("提交灰度") }
                    }
                    val cases = report.optJSONArray("cases").comparisonRows()
                    report.optJSONArray("scenes").comparisonRows().forEach { scene ->
                        val code = scene.getString("scene")
                        var expanded by remember(report.getString("id"), code) { mutableStateOf(false) }
                        val label = EvalSceneTag.entries.firstOrNull { it.rawValue == code }?.displayName ?: code
                        TextButton(onClick = { expanded = !expanded }) { Text(label + if (expanded) "  ▴" else "  ▾") }
                        Text("有效配对 ${scene.getInt("paired")}/${scene.getInt("expected")}" +
                            " · 失败 ${scene.getInt("failures")} · 已评 ${scene.getInt("reviewed")}", fontSize = 12.sp)
                        if (expanded) {
                            Text("累计耗时 ${scene.optLong("elapsed_ms") / 1000} 秒 · 预留 " +
                                comparisonCny(scene.optLong("reserved_microcny")), fontSize = 12.sp)
                            Text("新版减旧版 · OCR " + comparisonDelta(scene, "ocr_delta") +
                                " · SSIM " + comparisonDelta(scene, "ssim_delta") +
                                " · 盲评分 " + comparisonDelta(scene, "review_delta"), fontSize = 12.sp)
                            cases.filter { it.getString("scene") == code }.forEach { row ->
                                val sample = row.getString("sample")
                                when (row.getString("status")) {
                                    "complete" -> TextButton(onClick = { selected = report.getString("id") to sample }) {
                                        val suffix = when {
                                            row.optBoolean("reviewed") -> " · 已评"
                                            row.optBoolean("regression") -> " · 退化"
                                            else -> ""
                                        }
                                        Text(sample + suffix)
                                    }
                                    "pending" -> Text("$sample · 未生成", fontSize = 12.sp)
                                    else -> Text("$sample · 缺失", fontSize = 12.sp)
                                }
                            }
                        }
                    }
                    HorizontalDivider()
                }
            }
        }, confirmButton = { TextButton(onClick = close) { Text("关闭") } },
            dismissButton = { TextButton(onClick = { scope.launch { reload() } }) { Text("刷新") } })
    }

    selected?.let { (batch, sample) ->
        AgentComparisonCaseDialog(auth, batch, sample, close = { selected = null }, reviewed = { reload() })
    }
}

private data class AgentComparisonPictures(val details: JSONObject, val images: List<Bitmap>)

@Composable
private fun AgentComparisonCaseDialog(
    auth: AuthManager, batch: String, sample: String, close: () -> Unit, reviewed: suspend () -> Unit
) {
    val scope = rememberCoroutineScope()
    var pictures by remember(batch, sample) { mutableStateOf<AgentComparisonPictures?>(null) }
    var problem by remember(batch, sample) { mutableStateOf<String?>(null) }
    var a by remember(batch, sample) { mutableStateOf(0) }
    var b by remember(batch, sample) { mutableStateOf(0) }
    var protection by remember(batch, sample) { mutableStateOf<Boolean?>(null) }
    var saving by remember(batch, sample) { mutableStateOf(false) }

    suspend fun load() {
        runCatching {
            val details = EvalSampleService.comparisonCase(auth, batch, sample)
            val bitmaps = withContext(Dispatchers.Default) {
                listOf("source", "a", "b").map { field ->
                    val bytes = Base64.decode(details.getString(field), Base64.DEFAULT)
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: error("图片无法打开。")
                }
            }
            AgentComparisonPictures(details, bitmaps)
        }.onSuccess { pictures = it; problem = null }
            .onFailure { pictures = null; problem = it.message }
    }

    LaunchedEffect(batch, sample) {
        load()
        while (true) {
            val remaining = pictures?.details?.optLong("seconds_remaining") ?: break
            delay(remaining.coerceIn(1, 120) * 1_000)
            load()
        }
    }
    AlertDialog(onDismissRequest = close, title = { Text(sample) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (pictures == null && problem == null) CircularProgressIndicator()
            pictures?.let { result ->
                val info = result.details
                val titles = when (info.optString("a_variant")) {
                    "old" -> listOf("原图", "旧版", "新版")
                    "new" -> listOf("原图", "新版", "旧版")
                    else -> listOf("原图", "A", "B")
                }
                Text(info.getString("instruction"))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    result.images.forEachIndexed { index, bitmap ->
                        Column(Modifier.weight(1f)) {
                            Text(titles[index], fontSize = 12.sp)
                            Image(bitmap.asImageBitmap(), titles[index], Modifier.fillMaxWidth().height(100.dp),
                                contentScale = ContentScale.Fit)
                        }
                    }
                }
                if (info.optBoolean("reviewable")) {
                    Text("按完成度、自然度与保留细节分别打分。1 分为失败，3 分为可用，5 分为优秀。", fontSize = 12.sp)
                    ComparisonScore("A", a) { a = it }
                    ComparisonScore("B", b) { b = it }
                    Text("两张图的保护区域均完好")
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(protection == true, { protection = true }, { Text("是") })
                        FilterChip(protection == false, { protection = false }, { Text("否") })
                    }
                }
                listOf("old_metrics" to "旧版", "new_metrics" to "新版").forEach { (key, label) ->
                    info.optJSONObject(key)?.let { metrics ->
                        Text("$label · OCR ${comparisonDelta(metrics, "ocr")}" +
                            " · 保护区 SSIM ${comparisonDelta(metrics, "ssim")}" +
                            " · 像素误差 ${comparisonDelta(metrics, "mae")}", fontSize = 12.sp)
                        val style = mapOf("match" to "匹配", "mismatch" to "存在差异", "undetermined" to "无法判定")
                        style[metrics.optString("style")]?.let { Text("字形样式 · $it", fontSize = 12.sp) }
                    }
                }
            }
        }
    }, confirmButton = {
        if (pictures?.details?.optBoolean("reviewable") == true) {
            TextButton(enabled = !saving && a > 0 && b > 0 && protection != null, onClick = {
                val confirmed = protection ?: return@TextButton
                saving = true
                scope.launch {
                    runCatching { EvalSampleService.rateComparison(auth, batch, sample, a, b, confirmed) }
                        .onSuccess { load(); reviewed() }
                        .onFailure { problem = it.message }
                    saving = false
                }
            }) { Text("提交盲评") }
        }
    }, dismissButton = { TextButton(onClick = close) { Text("返回") } })
}

@Composable
private fun ComparisonScore(label: String, score: Int, update: (Int) -> Unit) {
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text("$label 效果")
        (1..5).forEach { value ->
            FilterChip(score == value, { update(value) }, { Text(value.toString()) })
        }
    }
}

@Composable
private fun AdminMemoryCenterDialog(auth: AuthManager, agent: String, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var overview by remember { mutableStateOf<JSONObject?>(null) }
    var busy by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    val title = if (agent == "photo") "图片 Agent" else "文字 Agent"

    fun reload() {
        scope.launch {
            runCatching { EvalSampleService.adminMemoryOverview(auth) }
                .onSuccess { overview = it; errorMsg = null }
                .onFailure { errorMsg = it.message }
        }
    }

    fun runAction(action: String, target: String, value: String = "") {
        busy = true
        errorMsg = null
        scope.launch {
            runCatching { EvalSampleService.adminMemoryAction(auth, action, target, value) }
                .onSuccess { reload() }
                .onFailure { errorMsg = it.message }
            busy = false
        }
    }

    LaunchedEffect(agent) { reload() }

    AlertDialog(
        onDismissRequest = close,
        title = { Text("$title · 经验记忆与归因") },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 460.dp)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
                val root = overview
                if (root == null) {
                    Text("正在加载记忆库…", fontSize = 12.sp)
                } else {
                    val cfg = root.optJSONArray("configs").comparisonRows().firstOrNull { it.optString("agent") == agent }
                    if (cfg != null) {
                        val isEnabled = cfg.optBoolean("enabled", false)
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("经验记忆检索（纪元 #${cfg.optLong("cache_epoch", 1)}）", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                                Text(
                                    "生效 ${cfg.optInt("active_count")} · 待审 ${cfg.optInt("pending_count")} · 待归因 ${cfg.optInt("uncertain_count")}",
                                    fontSize = 11.sp,
                                    color = Color.Gray
                                )
                            }
                            OutlinedButton(
                                enabled = !busy,
                                onClick = { runAction("toggle_agent", agent, if (isEnabled) "false" else "true") }
                            ) {
                                Text(if (isEnabled) "一键停用" else "开启检索", fontSize = 12.sp)
                            }
                        }
                    }

                    val pendingAttrs = root.optJSONArray("uncertain_attributions").comparisonRows()
                        .filter { it.optString("agent") == agent }
                    Text("待人工核对归因（${pendingAttrs.size}）", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    if (pendingAttrs.isEmpty()) {
                        Text("暂无待核对的不确定多轮归因。", fontSize = 11.sp, color = Color.Gray)
                    } else {
                        pendingAttrs.forEach { item ->
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(8.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                val sceneName = EvalSceneTag.fromRaw(item.optString("scene"))?.displayName ?: item.optString("scene")
                                Text("$sceneName · ${item.optInt("turn_count")} 轮", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                Text(item.optString("summary"), fontSize = 11.sp, color = Color.Gray)
                                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    listOf("纠错" to "correction", "重试" to "retry", "撤销" to "undo", "新需求" to "new_request").forEach { (lbl, code) ->
                                        TextButton(enabled = !busy, onClick = { runAction("resolve_attribution", item.optString("id"), code) }) {
                                            Text(lbl, fontSize = 11.sp)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    val mems = root.optJSONArray("memories").comparisonRows()
                        .filter { it.optString("agent") == agent }
                    Text("脱敏案例记忆库（${mems.size}）", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    if (mems.isEmpty()) {
                        Text("暂无已提炼的脱敏经验记忆。", fontSize = 11.sp, color = Color.Gray)
                    } else {
                        mems.forEach { mem ->
                            val status = mem.optString("status")
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(8.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text("${mem.optString("title")} · $status · 命中 ${mem.optInt("hit_count")}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                Text(mem.optString("lesson"), fontSize = 11.sp)
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    if (status != "active") {
                                        TextButton(enabled = !busy, onClick = { runAction("approve_memory", mem.optString("id")) }) {
                                            Text("审核启用", fontSize = 11.sp)
                                        }
                                    }
                                    if (status == "active") {
                                        TextButton(enabled = !busy, onClick = { runAction("disable_memory", mem.optString("id")) }) {
                                            Text("停用", fontSize = 11.sp)
                                        }
                                    }
                                    TextButton(enabled = !busy, onClick = { runAction("delete_memory", mem.optString("id")) }) {
                                        Text("删除", fontSize = 11.sp, color = Color.Red)
                                    }
                                }
                            }
                        }
                    }

                    val cleanups = root.optJSONArray("recent_cleanups").comparisonRows().take(8)
                    Text("撤回与清理追踪（${cleanups.size}）", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    if (cleanups.isEmpty()) {
                        Text("暂无撤回或注销清理记录。", fontSize = 11.sp, color = Color.Gray)
                    } else {
                        cleanups.forEach { log ->
                            Text(
                                "${log.optString("reason")} · 清理 ${log.optInt("removed_memory_count")} 条 · 纪元 #${log.optLong("new_cache_epoch")}",
                                fontSize = 11.sp,
                                color = Color.Gray
                            )
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = close) { Text("关闭") }
        }
    )
}

@Composable
private fun AdminHybridReviewDialog(auth: AuthManager, agent: String, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var overview by remember { mutableStateOf<JSONObject?>(null) }
    var manualPreview by remember { mutableStateOf<JSONObject?>(null) }
    var busy by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    val title = if (agent == "photo") "图片 Agent" else "文字 Agent"

    fun reload() {
        scope.launch {
            runCatching { EvalSampleService.adminHybridOverview(auth) }
                .onSuccess { overview = it; errorMsg = null }
                .onFailure { errorMsg = it.message }
        }
    }

    fun runAction(action: String, revision: String, payload: JSONObject = JSONObject()) {
        busy = true
        errorMsg = null
        scope.launch {
            runCatching { EvalSampleService.adminHybridAction(auth, action, agent, revision, payload) }
                .onSuccess { reload() }
                .onFailure { errorMsg = it.message }
            busy = false
        }
    }

    LaunchedEffect(agent) { reload() }

    AlertDialog(
        onDismissRequest = close,
        title = { Text("$title · 混合学习与复盘") },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 460.dp)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
                val root = overview
                val cfg = root?.optJSONArray("configs").comparisonRows().firstOrNull { it.optString("agent") == agent }
                if (cfg == null) {
                    Text("正在加载混合学习配置…", fontSize = 12.sp)
                } else {
                    val rev = cfg.optString("revision")
                    val learned = cfg.optInt("learned_since_global", 0)
                    val threshold = cfg.optInt("global_sample_threshold", 100).coerceAtLeast(1)
                    val totalLearned = cfg.optInt("total_learned_samples", 0)
                    val summaryVer = if (cfg.isNull("summary_version")) "冷启动（暂无）" else "v${cfg.optInt("summary_version")}"
                    val needsRegen = if (cfg.optBoolean("summary_needs_regen", false)) " · 待重建" else ""

                    Text("全局复盘进度：$learned / $threshold（历史总计 $totalLearned 条）", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    LinearProgressIndicator(
                        progress = { (learned.toFloat() / threshold.toFloat()).coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Text("核心摘要：$summaryVer$needsRegen · 典型失败库 ${cfg.optInt("active_failure_count")} 条", fontSize = 11.sp, color = Color.Gray)

                    val histOn = cfg.optBoolean("history_retrieval_enabled", true)
                    val specOn = cfg.optBoolean("special_review_enabled", true)
                    val globOn = cfg.optBoolean("global_review_enabled", true)

                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = histOn, enabled = !busy, onCheckedChange = {
                            runAction("update_config", rev, JSONObject().put("history_retrieval_enabled", it))
                        })
                        Text("历史经验检索（成功 ${cfg.optInt("success_ref_limit")} / 失败 ${cfg.optInt("failure_ref_limit")}）", fontSize = 11.sp)
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = specOn, enabled = !busy, onCheckedChange = {
                            runAction("update_config", rev, JSONObject().put("special_review_enabled", it))
                        })
                        Text("专项复盘（${cfg.optInt("special_window_days")} 天内满 ${cfg.optInt("special_repeat_threshold")} 独立案例）", fontSize = 11.sp)
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = globOn, enabled = !busy, onCheckedChange = {
                            runAction("update_config", rev, JSONObject().put("global_review_enabled", it))
                        })
                        Text("全局复盘（满 $threshold 条新样本自动触发）", fontSize = 11.sp)
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            enabled = !busy && globOn,
                            onClick = {
                                busy = true
                                scope.launch {
                                    runCatching { EvalSampleService.adminHybridAction(auth, "preview_manual_global", agent, rev) }
                                        .onSuccess { manualPreview = it; errorMsg = null }
                                        .onFailure { errorMsg = it.message }
                                    busy = false
                                }
                            }
                        ) { Text("手动全局复盘预览", fontSize = 12.sp) }

                        if (!cfg.isNull("summary_version")) {
                            TextButton(enabled = !busy, onClick = { runAction("rollback_summary", rev) }) {
                                Text("回滚摘要", fontSize = 12.sp, color = Color.Red)
                            }
                        }
                    }

                    val runs = root?.optJSONArray("runs").comparisonRows().filter { it.optString("agent") == agent }
                    Text("复盘与混合学习记录（${runs.size}）", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    if (runs.isEmpty()) {
                        Text("暂无复盘任务记录。", fontSize = 11.sp, color = Color.Gray)
                    } else {
                        runs.forEach { run ->
                            val modeLabel = when (run.optString("mode")) {
                                "global" -> "全局复盘"
                                "special" -> "专项复盘"
                                else -> "混合增量"
                            }
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(8.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp)
                            ) {
                                Text("$modeLabel · ${run.optString("status")} · ${comparisonCny(run.optLong("estimated_microcny"))}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                Text("新增 ${run.optInt("new_sample_count")} · 成功引用 ${run.optInt("success_ref_count")} · 失败引用 ${run.optInt("failure_ref_count")}", fontSize = 11.sp, color = Color.Gray)
                                val blockReason = run.optString("block_reason")
                                if (blockReason.isNotBlank()) {
                                    Text("拦截/失败原因：$blockReason", fontSize = 11.sp, color = Color.Red)
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = close) { Text("关闭") }
        }
    )

    manualPreview?.let { preview ->
        val rev = overview?.optJSONArray("configs").comparisonRows()
            .firstOrNull { it.optString("agent") == agent }?.optString("revision").orEmpty()
        AlertDialog(
            onDismissRequest = { manualPreview = null },
            title = { Text("确认发起手动全局复盘？") },
            text = {
                Text("覆盖 ${preview.optJSONArray("scenes")?.length() ?: 0} 个场景，当前累计新样本 ${preview.optInt("learned_since_global")} 条，预计费用约 ${comparisonCny(preview.optLong("estimated_microcny"))}。仅影响$title。")
            },
            confirmButton = {
                TextButton(onClick = {
                    manualPreview = null
                    if (rev.isNotBlank()) runAction("trigger_manual_global", rev)
                }) { Text("确认入队") }
            },
            dismissButton = {
                TextButton(onClick = { manualPreview = null }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun AdminBackendAIConfigDialog(auth: AuthManager, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var cfg by remember { mutableStateOf<JSONObject?>(null) }
    var vlmEnabled by remember { mutableStateOf(true) }
    var vlmModel by remember { mutableStateOf("qwen-vl-max") }
    var vlmBaseUrl by remember { mutableStateOf("https://dashscope.aliyuncs.com/compatible-mode/v1") }
    var textEnabled by remember { mutableStateOf(true) }
    var textModel by remember { mutableStateOf("deepseek-chat") }
    var textBaseUrl by remember { mutableStateOf("https://api.deepseek.com/v1") }
    var comparisonModel by remember { mutableStateOf("wan2.7-image-pro") }
    var newDashscopeKey by remember { mutableStateOf("") }
    var newDeepseekKey by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var infoMsg by remember { mutableStateOf<String?>(null) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun reload() {
        scope.launch {
            runCatching { EvalSampleService.adminBackendAIConfig(auth) }
                .onSuccess { obj ->
                    cfg = obj
                    vlmEnabled = obj.optBoolean("vlm_enabled", true)
                    vlmModel = obj.optString("vlm_model", "qwen-vl-max")
                    vlmBaseUrl = obj.optString("vlm_base_url", "https://dashscope.aliyuncs.com/compatible-mode/v1")
                    textEnabled = obj.optBoolean("text_fallback_enabled", true)
                    textModel = obj.optString("text_model", "deepseek-chat")
                    textBaseUrl = obj.optString("text_base_url", "https://api.deepseek.com/v1")
                    comparisonModel = obj.optString("comparison_model", "wan2.7-image-pro")
                    errorMsg = null
                }
                .onFailure { errorMsg = it.message }
        }
    }

    LaunchedEffect(Unit) { reload() }

    AlertDialog(
        onDismissRequest = close,
        title = { Text("后台 AI 模型与密钥配置") },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 460.dp)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                infoMsg?.let { Text(it, fontSize = 12.sp, color = Color(0xFF16A34A)) }
                errorMsg?.let { Text(it, fontSize = 12.sp, color = Color.Red) }
                val current = cfg
                if (current == null) {
                    Text("正在加载后台 AI 配置…", fontSize = 12.sp)
                } else {
                    val rev = current.optString("revision")
                    val vaultReady = current.optBoolean("vault_available", false)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = vlmEnabled, enabled = !busy, onCheckedChange = { vlmEnabled = it })
                        Text("启用百炼图文复盘（VLM）", fontSize = 12.sp)
                    }
                    OutlinedTextField(value = vlmModel, onValueChange = { vlmModel = it }, label = { Text("VLM 模型名") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = vlmBaseUrl, onValueChange = { vlmBaseUrl = it }, label = { Text("VLM HTTPS 地址") }, singleLine = true, modifier = Modifier.fillMaxWidth())

                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = textEnabled, enabled = !busy, onCheckedChange = { textEnabled = it })
                        Text("启用 DeepSeek 文本回退", fontSize = 12.sp)
                    }
                    OutlinedTextField(value = textModel, onValueChange = { textModel = it }, label = { Text("文本模型名") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = textBaseUrl, onValueChange = { textBaseUrl = it }, label = { Text("文本 HTTPS 地址") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = comparisonModel, onValueChange = { comparisonModel = it }, label = { Text("对照修图模型") }, singleLine = true, modifier = Modifier.fillMaxWidth())

                    Button(
                        enabled = !busy,
                        onClick = {
                            busy = true; infoMsg = null; errorMsg = null
                            scope.launch {
                                val payload = JSONObject()
                                    .put("vlm_enabled", vlmEnabled)
                                    .put("vlm_model", vlmModel.trim())
                                    .put("vlm_base_url", vlmBaseUrl.trim())
                                    .put("text_fallback_enabled", textEnabled)
                                    .put("text_model", textModel.trim())
                                    .put("text_base_url", textBaseUrl.trim())
                                    .put("comparison_model", comparisonModel.trim())
                                runCatching { EvalSampleService.adminUpdateBackendAIConfig(auth, rev, payload) }
                                    .onSuccess { infoMsg = "后台 AI 配置已保存。"; reload() }
                                    .onFailure { errorMsg = it.message }
                                busy = false
                            }
                        }
                    ) { Text("保存模型配置") }

                    val vlmMask = current.optString("vlm_secret_mask")
                    val textMask = current.optString("text_secret_mask")
                    Text("百炼密钥：${if (vlmMask.isBlank()) "使用服务器环境变量" else "Vault $vlmMask"}", fontSize = 11.sp, color = Color.Gray)
                    OutlinedTextField(value = newDashscopeKey, onValueChange = { newDashscopeKey = it }, label = { Text("新百炼 Key（留空清除）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedButton(enabled = !busy && vaultReady, onClick = {
                        busy = true; infoMsg = null; errorMsg = null
                        scope.launch {
                            runCatching { EvalSampleService.adminSetBackendSecret(auth, "dashscope_api_key", newDashscopeKey, rev) }
                                .onSuccess { newDashscopeKey = ""; infoMsg = "百炼密钥状态已更新。"; reload() }
                                .onFailure { errorMsg = it.message }
                            busy = false
                        }
                    }) { Text("更新/清除百炼 Vault 密钥", fontSize = 12.sp) }

                    Text("DeepSeek 密钥：${if (textMask.isBlank()) "使用服务器环境变量" else "Vault $textMask"}", fontSize = 11.sp, color = Color.Gray)
                    OutlinedTextField(value = newDeepseekKey, onValueChange = { newDeepseekKey = it }, label = { Text("新 DeepSeek Key（留空清除）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedButton(enabled = !busy && vaultReady, onClick = {
                        busy = true; infoMsg = null; errorMsg = null
                        scope.launch {
                            runCatching { EvalSampleService.adminSetBackendSecret(auth, "deepseek_api_key", newDeepseekKey, rev) }
                                .onSuccess { newDeepseekKey = ""; infoMsg = "DeepSeek 密钥状态已更新。"; reload() }
                                .onFailure { errorMsg = it.message }
                            busy = false
                        }
                    }) { Text("更新/清除 DeepSeek Vault 密钥", fontSize = 12.sp) }
                }
            }
        },
        confirmButton = { TextButton(onClick = close) { Text("关闭") } }
    )
}

@Composable
private fun AdminSampleQueryPanel(authManager: AuthManager) {
    val scope = rememberCoroutineScope()
    var userQuery by remember { mutableStateOf("") }
    var scene by remember { mutableStateOf("all") }
    var status by remember { mutableStateOf("all") }
    var daysBack by remember { mutableStateOf(0) } // 0=全部, 7=近7天, 30=近30天
    var loading by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var items by remember { mutableStateOf<List<org.json.JSONObject>>(emptyList()) }
    var detailItem by remember { mutableStateOf<org.json.JSONObject?>(null) }

    fun query() {
        loading = true
        errorMsg = null
        scope.launch {
            val fromIso = if (daysBack > 0) {
                val cal = java.util.Calendar.getInstance(java.util.TimeZone.getTimeZone("UTC"))
                cal.add(java.util.Calendar.DAY_OF_YEAR, -daysBack)
                java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US).apply {
                    timeZone = java.util.TimeZone.getTimeZone("UTC")
                }.format(cal.time)
            } else null
            runCatching {
                val arr = EvalSampleService.adminQueryEvalSamples(
                    auth = authManager,
                    scene = scene,
                    userQuery = userQuery,
                    status = status,
                    fromIso = fromIso
                )
                List(arr.length()) { idx -> arr.getJSONObject(idx) }
            }.onSuccess { items = it }
                .onFailure { errorMsg = it.message }
            loading = false
        }
    }

    LaunchedEffect(Unit) { query() }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(
            value = userQuery,
            onValueChange = { userQuery = it },
            label = { Text("用户邮箱 / 昵称 / UUID（留空全查）", fontSize = 11.sp) },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(0 to "全部时间", 7 to "近7天", 30 to "近30天").forEach { (d, label) ->
                FilterChip(selected = daysBack == d, onClick = { daysBack = d }, label = { Text(label, fontSize = 11.sp) })
            }
        }
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("all" to "全场景", "document" to "白底文档", "curved_pack" to "曲面包装", "receipt" to "小票", "ocr_post" to "OCR 后处理", "photo_remove" to "AI消除", "photo_global" to "整图精修", "photo_local" to "本地修图/消除笔", "doc_scan" to "文档/证件扫描").forEach { (k, label) ->
                FilterChip(selected = scene == k, onClick = { scene = k }, label = { Text(label, fontSize = 11.sp) })
            }
        }
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("all" to "全状态", "pending_review" to "待学习队列", "approved" to "已入评测集", "withdrawn" to "已撤回").forEach { (k, label) ->
                FilterChip(selected = status == k, onClick = { status = k }, label = { Text(label, fontSize = 11.sp) })
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(enabled = !loading, onClick = { query() }) { Text("查询（${items.size}）", fontSize = 12.sp) }
            OutlinedButton(enabled = !loading, onClick = {
                userQuery = ""; scene = "all"; status = "all"; daysBack = 0; query()
            }) { Text("重置全查", fontSize = 12.sp) }
        }
        errorMsg?.let { Text(it, fontSize = 11.sp, color = Color.Red) }
        if (loading) CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
        items.forEach { obj ->
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant)
                    .clickable { detailItem = obj }
                    .padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("${obj.optString("scene_tag")} · ${obj.optString("outcome")}", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    Text(
                        when (obj.optString("status")) {
                            "pending_review" -> "待学习队列"
                            "approved" -> "已入评测集"
                            "withdrawn" -> "已撤回"
                            else -> obj.optString("status")
                        },
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.primary
                    )
                }
                Text("${obj.optString("user_nickname")} [${obj.optString("contributor_tier", "L1")}] · ${obj.optString("created_at").take(19)}", fontSize = 11.sp, color = Color.Gray)
                val orig = obj.optString("original_text")
                val tgt = obj.optString("target_text")
                if (orig.isNotBlank() || tgt.isNotBlank()) {
                    Text("「$orig」→「$tgt」", fontSize = 11.sp)
                }
            }
        }
    }

    detailItem?.let { item ->
        var srcBmp by remember(item) { mutableStateOf<Bitmap?>(null) }
        var dstBmp by remember(item) { mutableStateOf<Bitmap?>(null) }
        LaunchedEffect(item) {
            srcBmp = EvalSampleService.adminFetchSampleBitmap(authManager, item.optString("source_crop_path"))
            val resPath = item.optString("result_crop_path")
            if (resPath.isNotBlank()) dstBmp = EvalSampleService.adminFetchSampleBitmap(authManager, resPath)
        }
        AlertDialog(
            onDismissRequest = { detailItem = null },
            title = { Text("贡献样本详情", fontWeight = FontWeight.Bold) },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("用户：${item.optString("user_nickname")} (${item.optString("user_email")})", fontSize = 12.sp)
                    Text("场景：${item.optString("scene_tag")} · 评价：${item.optString("outcome")}", fontSize = 12.sp)
                    if (item.optString("style_note").isNotBlank()) Text("备注：${item.optString("style_note")}", fontSize = 12.sp)
                    srcBmp?.let { source ->
                        Text("修改前（脱敏）", fontSize = 11.sp, color = Color.Gray)
                        val history = item.optJSONArray("session_history")
                        val last = history?.optJSONObject(history.length() - 1)
                        val edit = last?.optJSONObject("edit_selection")?.optString("bits")?.let(::EvalSelectionGrid)
                        val brush = last?.optJSONObject("brush_selection")?.optString("bits")?.let(::EvalSelectionGrid)
                        if (edit != null || brush != null) {
                            Text("粉色：实际修改区 · 青色：原始笔迹", fontSize = 11.sp, color = Color.Gray)
                        }
                        Box(Modifier.fillMaxWidth().height(220.dp)) {
                            Image(source.asImageBitmap(), "修改前", Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
                            Canvas(Modifier.fillMaxSize()) {
                                val scale = min(size.width / source.width, size.height / source.height)
                                val width = source.width * scale
                                val height = source.height * scale
                                val left = (size.width - width) / 2
                                val top = (size.height - height) / 2
                                val rect = android.graphics.RectF(left, top, left + width, top + height)
                                drawSelectionGrid(edit, rect, Color(0xFFEC407A).copy(alpha = .42f))
                                drawSelectionGrid(brush, rect, Color.Cyan.copy(alpha = .65f))
                            }
                        }
                    }
                    dstBmp?.let {
                        Text("修改后（脱敏）", fontSize = 11.sp, color = Color.Gray)
                        Image(it.asImageBitmap(), "修改后", Modifier.fillMaxWidth().height(220.dp), contentScale = ContentScale.Fit)
                    }
                    val hist = item.optJSONArray("session_history")
                    if (hist != null && hist.length() > 0) {
                        Text("多轮会话历史（${hist.length()} 轮）", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                        for (i in 0 until hist.length()) {
                            val s = hist.optJSONObject(i) ?: continue
                            Text("第 ${s.optInt("step", i + 1)} 轮 · ${s.optString("operation")}：${s.optString("instruction")}", fontSize = 11.sp)
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { detailItem = null }) { Text("关闭") } }
        )
    }
}

@Composable
private fun AdminQuotaConfigPanel(authManager: AuthManager) {
    val scope = rememberCoroutineScope()
    var mode by remember { mutableStateOf("global") }
    var globalText by remember { mutableStateOf("200") }
    var l1Text by remember { mutableStateOf("50") }
    var l2Text by remember { mutableStateOf("150") }
    var l3Text by remember { mutableStateOf("300") }
    var contributors by remember { mutableStateOf<List<org.json.JSONObject>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var saving by remember { mutableStateOf(false) }
    var infoMsg by remember { mutableStateOf<String?>(null) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun applyConfig(obj: org.json.JSONObject) {
        mode = obj.optString("allocation_mode", "global")
        globalText = obj.optInt("global_quota", 200).toString()
        val tiers = obj.optJSONObject("tier_quotas")
        l1Text = (tiers?.optInt("L1", 50) ?: 50).toString()
        l2Text = (tiers?.optInt("L2", 150) ?: 150).toString()
        l3Text = (tiers?.optInt("L3", 300) ?: 300).toString()
        val arr = obj.optJSONArray("contributors")
        contributors = if (arr != null) List(arr.length()) { arr.getJSONObject(it) } else emptyList()
    }

    LaunchedEffect(Unit) {
        loading = true
        runCatching { EvalSampleService.adminGetQuotaConfig(authManager) }
            .onSuccess { applyConfig(it) }
            .onFailure { errorMsg = it.message }
        loading = false
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        infoMsg?.let { Text(it, fontSize = 11.sp, color = Color(0xFF16A34A)) }
        errorMsg?.let { Text(it, fontSize = 11.sp, color = Color.Red) }
        if (loading) {
            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
            return
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = mode == "global", onClick = { mode = "global" }, label = { Text("全员统一配额", fontSize = 11.sp) })
            FilterChip(selected = mode == "tiered", onClick = { mode = "tiered" }, label = { Text("按级别分配", fontSize = 11.sp) })
        }
        if (mode == "global") {
            OutlinedTextField(value = globalText, onValueChange = { globalText = it }, label = { Text("全员每月配额（1-10000）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        } else {
            OutlinedTextField(value = l1Text, onValueChange = { l1Text = it }, label = { Text("L1 普通贡献者/月") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(value = l2Text, onValueChange = { l2Text = it }, label = { Text("L2 进阶贡献者/月") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(value = l3Text, onValueChange = { l3Text = it }, label = { Text("L3 核心贡献者/月") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        }
        Button(enabled = !saving, onClick = {
            saving = true; infoMsg = null; errorMsg = null
            scope.launch {
                runCatching {
                    EvalSampleService.adminUpdateQuotaConfig(
                        auth = authManager,
                        mode = mode,
                        globalQuota = (globalText.toIntOrNull() ?: 200).coerceIn(1, 10000),
                        l1 = (l1Text.toIntOrNull() ?: 50).coerceIn(1, 10000),
                        l2 = (l2Text.toIntOrNull() ?: 150).coerceIn(1, 10000),
                        l3 = (l3Text.toIntOrNull() ?: 300).coerceIn(1, 10000)
                    )
                }.onSuccess {
                    applyConfig(it)
                    EvalSampleService.refreshInviteStatus(authManager)
                    infoMsg = "月配额规则已保存并同步生效。"
                }.onFailure { errorMsg = it.message }
                saving = false
            }
        }) { Text("保存并同步全员配额", fontSize = 12.sp) }

        Text("受邀贡献者级别管理（${contributors.size}）", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
        contributors.forEach { member ->
            val uid = member.optString("user_id")
            val tier = member.optString("contributor_tier", "L1")
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant)
                    .padding(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text("${member.optString("nickname")} · ${member.optInt("used_this_month")}/${member.optInt("effective_quota")}", fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf("L1", "L2", "L3").forEach { t ->
                        FilterChip(
                            selected = tier == t,
                            onClick = {
                                saving = true; infoMsg = null; errorMsg = null
                                scope.launch {
                                    runCatching { EvalSampleService.adminSetContributorTier(authManager, uid, t, null) }
                                        .onSuccess { applyConfig(it); infoMsg = "已调整级别为 $t。" }
                                        .onFailure { errorMsg = it.message }
                                    saving = false
                                }
                            },
                            label = { Text(t, fontSize = 11.sp) }
                        )
                    }
                }
            }
        }
    }
}
