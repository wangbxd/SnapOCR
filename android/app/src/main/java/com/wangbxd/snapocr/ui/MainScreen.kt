package com.wangbxd.snapocr.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.SystemClock
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Translate
import androidx.compose.material.icons.filled.Assessment
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material3.Button
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.wangbxd.snapocr.R
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AITextAction
import com.wangbxd.snapocr.model.ImageEditEngineMode
import com.wangbxd.snapocr.model.RecognizedTextBlock
import com.wangbxd.snapocr.model.TextReplacementStyle
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.AIServiceClient
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.EvalSceneTag
import com.wangbxd.snapocr.service.EvalSampleService
import com.wangbxd.snapocr.service.EvalSessionStep
import com.wangbxd.snapocr.service.EvalSampleOutcome
import com.wangbxd.snapocr.service.AIImageTextEditor
import com.wangbxd.snapocr.service.EditFeedback
import com.wangbxd.snapocr.service.EditFeedbackLog
import com.wangbxd.snapocr.service.EditFeedbackOutcome
import com.wangbxd.snapocr.service.EditNeedsTextReview
import com.wangbxd.snapocr.service.EditTextMismatch
import com.wangbxd.snapocr.service.ImageTextEditor
import com.wangbxd.snapocr.service.TextRecognizerService
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.min

private data class WorkspaceEdit(
    val block: RecognizedTextBlock,
    val newText: String,
    val style: TextReplacementStyle,
    val mode: ImageEditEngineMode,
    val analyzeStyle: Boolean,
    val backupConfig: AIProviderConfig?,
    val aiConfig: AIProviderConfig,
    val useAIFallback: Boolean,
    val scene: EvalSceneTag
)

private data class WorkspaceEditReview(
    val source: Bitmap,
    val candidate: Bitmap,
    val request: WorkspaceEdit,
    val feedback: EditFeedback,
    val notice: String? = null
)

private data class WorkspaceEditHistory(
    val image: Bitmap,
    val blocks: List<RecognizedTextBlock>,
    val feedback: EditFeedback
)
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MainScreen(
    oauthCallbackUri: Uri? = null,
    onOAuthHandled: () -> Unit = {}
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val aiStore = remember { AIProviderStore(context) }
    val feedbackLog = remember { EditFeedbackLog(context) }
    val authManager = remember { AuthManager(context) }

    var currentUser by remember { mutableStateOf(authManager.loadCurrentUser()) }
    LaunchedEffect(currentUser?.id) {
        com.wangbxd.snapocr.service.AgentPolicyStore.getInstance(context).refreshIfNeeded(authManager)
    }
    val preferenceUpdates by authManager.preferenceUpdates.collectAsState()
    val editPreferences = remember(currentUser?.id, preferenceUpdates) {
        currentUser?.id?.let(authManager::availableEditPreferences)
    }

    LaunchedEffect(currentUser?.id) {
        val user = currentUser?.takeIf { it.isCloudVerified } ?: return@LaunchedEffect
        try {
            authManager.syncEditPreferences(user.id)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Keep the local snapshot available while offline.
        }
    }

    LaunchedEffect(oauthCallbackUri) {
        val uri = oauthCallbackUri ?: return@LaunchedEffect
        onOAuthHandled()
        runCatching { authManager.completeOAuthCallback(uri) }
            .onSuccess { user ->
                currentUser = user
                Toast.makeText(context, "Google 账号登录成功，欢迎 ${user.nickname}", Toast.LENGTH_SHORT).show()
            }
            .onFailure { err ->
                Toast.makeText(context, err.message ?: "Google 登录失败", Toast.LENGTH_LONG).show()
            }
    }
    var bottomTab by remember { mutableIntStateOf(0) } // 0 = 工作台, 1 = AI中心, 2 = 我的
    var activeStudioMode by remember { mutableStateOf<Int?>(null) } // null = 工作台首页, 0 = 图片改字, 2 = 全图翻译

    var lastPhoto by remember(currentUser?.id) { mutableStateOf<Bitmap?>(null) }
    var studio by remember { mutableStateOf<PhotoSession?>(null) }
    var returningToStudio by remember { mutableStateOf(false) }
    fun openStudio(image: Bitmap? = null) {
        studio = PhotoSession(context.cacheDir, image)
        activeStudioMode = 3
    }

    var originalBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var currentBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var sessionVersions by remember { mutableStateOf<List<ImageEditVersion>>(emptyList()) }
    var showTextExtraction by remember { mutableStateOf(false) }
    var showImageHistory by remember { mutableStateOf(false) }
    var editHistory by remember { mutableStateOf<List<WorkspaceEditHistory>>(emptyList()) }
    var editReview by remember { mutableStateOf<WorkspaceEditReview?>(null) }
    var feedbackSummary by remember { mutableStateOf<String?>(null) }
    var originalBlocks by remember { mutableStateOf<List<RecognizedTextBlock>>(emptyList()) }
    var textBlocks by remember { mutableStateOf<List<RecognizedTextBlock>>(emptyList()) }
    var recognizedText by remember { mutableStateOf("") }
    var showOverlays by remember { mutableStateOf(true) }

    var isProcessing by remember { mutableStateOf(false) }
    var processingHint by remember { mutableStateOf("正在激光扫描文字...") }

    var wholeImageSource by remember { mutableStateOf<Bitmap?>(null) }
    var editingBlock by remember { mutableStateOf<RecognizedTextBlock?>(null) }
    var retryScene by remember { mutableStateOf<EvalSceneTag?>(null) }
    var retryAI by remember { mutableStateOf(false) }
    var initialEditText by remember { mutableStateOf<String?>(null) }
    var showAISettings by remember { mutableStateOf(false) }
    var selectedAIModule by remember { mutableStateOf<AISettingsModule?>(null) }
    var guideProvider by remember { mutableStateOf<AIProviderKind?>(null) }
    var showUserCenter by remember { mutableStateOf(false) }
    var showDocumentVault by remember { mutableStateOf(false) }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }

    fun toast(msg: String) = Toast.makeText(context, msg, Toast.LENGTH_SHORT).show()

    fun runEdit(source: Bitmap, edit: WorkspaceEdit, styleInstruction: String = "") {
        val local = edit.mode == ImageEditEngineMode.LOCAL
        if (isProcessing || currentBitmap !== source || (!local && edit.newText == edit.block.currentText)) return
        isProcessing = true
        processingHint = if (local) "正在融合文字与背景…" else "正在调用 AI 无痕精修..."
        val start = SystemClock.elapsedRealtime()
        scope.launch {
            var feedback = EditFeedback(engine = if (local) "本地" else "AI")
            fun finish(result: Bitmap, ocr: String, notice: String? = null) {
                if (currentBitmap === source) {
                    val entry = feedback.copy(milliseconds = SystemClock.elapsedRealtime() - start, ocr = ocr)
                    sessionVersions = sessionVersions + ImageEditVersion(result, edit.newText, entry)
                    editReview = WorkspaceEditReview(source, result, edit, entry, notice)
                }
            }
            suspend fun renderAI(): Bitmap {
                val config = edit.aiConfig
                feedback = feedback.copy(engine = "AI", provider = config.provider.displayName, model = config.imageEditModel)
                val backup = edit.backupConfig?.let { candidate ->
                    val key = aiStore.getApiKey(candidate.provider)
                    if (key.isBlank() || candidate == config) null else candidate to key
                }
                return AIServiceClient.editImage(source, edit.block, edit.newText, config, aiStore.getApiKey(config.provider),
                    edit.analyzeStyle, backup, styleInstruction, scene = edit.scene,
                    onModelUsed = { used ->
                        feedback = feedback.copy(provider = used.provider.displayName, model = used.imageEditModel)
                    }
                ) { processingHint = it }
            }

            try {
                val result = if (local) {
                    try {
                        val rendered = ImageTextEditor.replaceTextLocal(source, edit.block, edit.newText, edit.style, scene = edit.scene)
                        if (edit.useAIFallback && edit.newText != edit.block.currentText) {
                            val preview = cropTargetPreview(rendered, edit.block)
                            val verified = try {
                                val ocr = TextRecognizerService.recognize(preview)
                                ocr.fullText.filterNot(Char::isWhitespace) == edit.newText.filterNot(Char::isWhitespace) &&
                                    !AIServiceClient.hasAbnormalWordGap(ocr.blocks, edit.newText)
                            } finally {
                                if (preview !== rendered) preview.recycle()
                            }
                            if (!verified) {
                                rendered.recycle()
                                error("本地文字核验未通过")
                            }
                        }
                        rendered
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (failure: Exception) {
                        if (!edit.useAIFallback || edit.newText == edit.block.currentText) throw failure
                        renderAI()
                    }
                } else renderAI()
                finish(result, if (feedback.engine == "本地") "not_applicable" else "matched")
            } catch (review: EditNeedsTextReview) {
                finish(review.candidate, "unreadable", review.message)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                if (currentBitmap === source) {
                    val mismatch = error is EditTextMismatch
                    val entry = feedback.copy(milliseconds = SystemClock.elapsedRealtime() - start,
                        ocr = if (mismatch) "mismatch" else feedback.ocr)
                    feedbackLog.record(entry, if (mismatch) EditFeedbackOutcome.WRONG_TEXT else EditFeedbackOutcome.FAILED)
                    toast("修图失败：${error.message}")
                    if (feedback.engine == "AI") {
                        initialEditText = edit.newText
                        retryScene = edit.scene
                        retryAI = true
                        editingBlock = edit.block
                    }
                }
            } finally {
                isProcessing = false
            }
        }
    }

    fun processBitmap(bmp: Bitmap, targetMode: Int) {
        activeStudioMode = targetMode
        isProcessing = true
        processingHint = "正在激光扫描文字与位置..."
        scope.launch {
            runCatching {
                TextRecognizerService.recognize(bmp)
            }.onSuccess { result ->
                originalBitmap = result.normalizedBitmap
                currentBitmap = result.normalizedBitmap
                editHistory = emptyList()
                sessionVersions = emptyList()
                originalBlocks = result.blocks
                textBlocks = result.blocks
                recognizedText = result.fullText
                if (result.blocks.isEmpty()) toast("未在图片中识别到文字")
            }.onFailure { err ->
                toast("识别失败：${err.message}")
            }
            isProcessing = false
        }
    }

    fun processImageUri(uri: Uri) {
        if (activeStudioMode == 3) {
            val session = studio ?: return
            scope.launch {
                runCatching { TextRecognizerService.loadUprightBitmap(context, uri) }
                    .onSuccess { if (studio === session) session.source = it }
                    .onFailure { toast("读取图片失败") }
            }
            return
        }
        isProcessing = true
        processingHint = "正在激光扫描文字与位置..."
        scope.launch {
            runCatching {
                val bmp = TextRecognizerService.loadUprightBitmap(context, uri)
                TextRecognizerService.recognize(bmp)
            }.onSuccess { result ->
                originalBitmap = result.normalizedBitmap
                currentBitmap = result.normalizedBitmap
                editHistory = emptyList()
                sessionVersions = emptyList()
                originalBlocks = result.blocks
                textBlocks = result.blocks
                recognizedText = result.fullText
                if (result.blocks.isEmpty()) toast("未在图片中识别到文字")
            }.onFailure { err ->
                toast("识别失败：${err.message}")
            }
            isProcessing = false
        }
    }

    val galleryLauncher = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) processImageUri(uri)
    }
    val cameraLauncher = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { success ->
        val uri = pendingCameraUri
        if (success && uri != null) processImageUri(uri)
    }

    fun launchCameraNow() {
        val dir = File(context.cacheDir, "camera").apply { mkdirs() }
        val file = File(dir, "capture_${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        pendingCameraUri = uri
        cameraLauncher.launch(uri)
    }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) launchCameraNow() else toast("需要相机权限才能拍照识字")
    }

    fun triggerCamera() {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            launchCameraNow()
        } else {
            cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    androidx.activity.compose.BackHandler(enabled = returningToStudio) {
        activeStudioMode = 3
        returningToStudio = false
    }
    Scaffold(
        topBar = {
            if (activeStudioMode != null && activeStudioMode != 3) {
                TopAppBar(
                    title = { Text(if (activeStudioMode == 2) "拍照全图翻译" else "图片改字", fontSize = 17.sp) },
                    navigationIcon = {
                        IconButton(onClick = {
                            activeStudioMode = if (returningToStudio) 3 else null
                            returningToStudio = false
                        }) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                        }
                    },
                    actions = {
                        if (activeStudioMode == 0) {
                            currentBitmap?.let { image ->
                                TextButton(enabled = !isProcessing, onClick = {
                                    if (returningToStudio) {
                                        studio?.candidate = image
                                        activeStudioMode = 3
                                        returningToStudio = false
                                    } else openStudio(image)
                                }) { Text(if (returningToStudio) "带回" else "图片编辑") }
                            }
                            IconButton(onClick = { feedbackSummary = feedbackLog.summary() }) {
                                Icon(Icons.Default.Assessment, contentDescription = "改字反馈统计")
                            }
                        }
                        IconButton(onClick = { showAISettings = true }) {
                            Icon(Icons.Default.AutoAwesome, contentDescription = "AI 配置")
                        }
                    }
                )
            }
        },
        bottomBar = {
            if (activeStudioMode == null) {
                NavigationBar {
                    NavigationBarItem(
                        selected = bottomTab == 0,
                        onClick = { bottomTab = 0 },
                        icon = { Icon(Icons.Default.GridView, contentDescription = "工作台") },
                        label = { Text("工作台") }
                    )
                    NavigationBarItem(
                        selected = bottomTab == 1,
                        onClick = { bottomTab = 1 },
                        icon = { Icon(Icons.Default.AutoAwesome, contentDescription = "AI 中心") },
                        label = { Text("AI 中心") }
                    )
                    NavigationBarItem(
                        selected = bottomTab == 2,
                        onClick = { bottomTab = 2; showUserCenter = true },
                        icon = { Icon(Icons.Default.Person, contentDescription = "我的") },
                        label = { Text("我的") }
                    )
                }
            }
        }
    ) { innerPadding ->
        val mode = activeStudioMode
        if (mode == null && bottomTab == 1) {
            AICenterPanel(
                store = aiStore,
                modifier = Modifier.padding(innerPadding),
                open = { module ->
                    selectedAIModule = module
                    showAISettings = true
                },
                onOpenGuide = { guideProvider = it }
            )
        } else if (mode == null) {
            // Categorized 3-Tab Home Dashboard
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .verticalScroll(rememberScrollState())
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                // Brand Header
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Image(
                            painter = painterResource(id = R.drawable.brand_logo),
                            contentDescription = "SnapOCR",
                            modifier = Modifier
                                .size(40.dp)
                                .clip(RoundedCornerShape(10.dp))
                        )
                        Spacer(Modifier.width(10.dp))
                        Column {
                            Text("SnapOCR", fontSize = 19.sp, fontWeight = FontWeight.Bold)
                            Text("AI 视觉与智能工具箱", fontSize = 11.sp, color = Color.Gray)
                        }
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .clickable { showUserCenter = true }
                            .padding(horizontal = 12.dp, vertical = 6.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(7.dp)
                                .clip(CircleShape)
                                .background(if (currentUser != null) Color(0xFF16A34A) else Color(0xFFF97316))
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(currentUser?.nickname ?: "登录账号", fontSize = 12.sp, fontWeight = FontWeight.Medium)
                    }
                }

                // Hero Card
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(20.dp))
                        .background(
                            Brush.linearGradient(listOf(Color(0xFF142458), Color(0xFF384DCC), Color(0xFF2494E0)))
                        )
                        .clickable { activeStudioMode = 0 }
                        .padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        "图片工作台",
                        color = Color.White,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.22f))
                            .padding(horizontal = 10.dp, vertical = 3.dp)
                    )
                    Text("一拍即识，原位无痕改字", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    Text("识别图中文字 · 艺术字融合 · 云端 AI 精修", color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp)
                }

                Text("视觉与图像工具", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    HubToolCard(
                        title = "图片原位改字",
                        subtitle = "原位改字、整图精修\n文字提取与 AI 助手",
                        badge = "热门",
                        icon = Icons.Default.AutoAwesome,
                        colors = listOf(Color(0xFF6B4CF2), Color(0xFF9E61FA)),
                        modifier = Modifier.weight(1f),
                        onClick = { activeStudioMode = 0 }
                    )
                    HubToolCard(
                        title = "文档与证件扫描",
                        subtitle = "四角矫正 · 多页 PDF\n1:1 拼版与防盗水印",
                        badge = "新功能",
                        icon = Icons.Default.Description,
                        colors = listOf(Color(0xFFF28529), Color(0xFFFAAD3D)),
                        modifier = Modifier.weight(1f),
                        onClick = { showDocumentVault = true }
                    )
                }

                HubToolCard(
                    title = "图片编辑",
                    subtitle = "本地调色、AI 消除、局部替换与换背景",
                    badge = "AI",
                    icon = Icons.Default.PhotoLibrary,
                    colors = listOf(Color(0xFF3049B0), Color(0xFF00877C)),
                    modifier = Modifier.fillMaxWidth(),
                    onClick = { openStudio() }
                )
                Text("AI 与效率扩展", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    HubToolCard(
                        title = "多模型 AI 配置",
                        subtitle = "DeepSeek / 豆包 / GPT\n内置图文视频教程",
                        badge = if (aiStore.activeApiKey.isNotBlank()) "已就绪" else "待配置",
                        icon = Icons.Default.AutoAwesome,
                        colors = listOf(Color(0xFF0DA699), Color(0xFF26C7AD)),
                        modifier = Modifier.weight(1f),
                        onClick = { showAISettings = true }
                    )
                    HubToolCard(
                        title = "拍照全图翻译",
                        subtitle = "支持本地与 AI 翻译",
                        badge = "离线 / AI",
                        icon = Icons.Default.Translate,
                        colors = listOf(Color(0xFFE04073), Color(0xFFF56B8C)),
                        modifier = Modifier.weight(1f),
                        onClick = { activeStudioMode = 2 }
                    )
                }
            }
        } else if (mode == 3) {
            studio?.let { session ->
                PhotoStudioScreen(session, aiStore, showAISettings, innerPadding, lastPhoto ?: currentBitmap,
                    onSaved = { lastPhoto = it },
                    onCamera = { triggerCamera() }, onGallery = { galleryLauncher.launch("image/*") },
                    onSettings = { showAISettings = true },
                    onText = {
                        returningToStudio = true
                        currentBitmap = null
                        processBitmap(it, 0)
                    },
                    onExit = {
                        session.close()
                        studio = null
                        activeStudioMode = null
                    })
            }
        } else {
            // Dedicated Darkroom Studio / OCR Extract Workspace
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (mode == 2) {
                    PhotoTranslationPanel(originalBitmap, originalBlocks, isProcessing, aiStore,
                        onCamera = { triggerCamera() }, onGallery = { galleryLauncher.launch("image/*") },
                        onAISettings = { showAISettings = true },
                        configuring = showAISettings)
                } else {
                    // Immersive Darkroom Canvas
                    val noiseCount = textBlocks.count { it.isFragmentNoise }
                    var includeFragmentText by remember { mutableStateOf(false) }
                    val visibleBlocks = if (includeFragmentText) textBlocks else {
                        val main = textBlocks.filterNot { it.isFragmentNoise }
                        main.ifEmpty { textBlocks }
                    }
                    var showWholeEvalDialog by remember { mutableStateOf(false) }
                    val evalInviteMain by EvalSampleService.inviteStatus.collectAsState()

                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .clip(RoundedCornerShape(20.dp))
                            .background(Color(0xFF0D1017)),
                        contentAlignment = Alignment.Center
                    ) {
                        val bmp = currentBitmap
                        if (bmp != null) {
                            InteractiveImageOverlay(
                                bitmap = bmp,
                                blocks = visibleBlocks,
                                showOverlays = showOverlays,
                                onBlockClick = { editingBlock = it }
                            )
                        } else {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(14.dp),
                                modifier = Modifier.padding(24.dp)
                            ) {
                                Icon(Icons.Default.AutoAwesome, contentDescription = null, tint = Color.Cyan, modifier = Modifier.size(46.dp))
                                Text("拍照或选图，直接修改图片文字", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    Button(onClick = { triggerCamera() }) {
                                        Icon(Icons.Default.CameraAlt, contentDescription = null, modifier = Modifier.size(18.dp))
                                        Spacer(Modifier.width(6.dp))
                                        Text("拍照识别")
                                    }
                                    OutlinedButton(onClick = { galleryLauncher.launch("image/*") }) {
                                        Icon(Icons.Default.PhotoLibrary, contentDescription = null, modifier = Modifier.size(18.dp), tint = Color.White)
                                        Spacer(Modifier.width(6.dp))
                                        Text("相册选图", color = Color.White)
                                    }
                                }
                            }
                        }

                        if (isProcessing) {
                            LaserScanOverlay(statusText = processingHint)
                        }
                    }

                    if (currentBitmap != null) {
                        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(onClick = { wholeImageSource = currentBitmap }, enabled = !isProcessing) {
                                Text("整图 AI 精修")
                            }
                            OutlinedButton(onClick = { showTextExtraction = true }, enabled = !isProcessing) {
                                Text("提取文字")
                            }
                            OutlinedButton(onClick = { showImageHistory = true }, enabled = !isProcessing && sessionVersions.isNotEmpty()) {
                                Text("修改历史")
                            }
                            if (noiseCount > 0) {
                                OutlinedButton(onClick = { includeFragmentText = !includeFragmentText }, enabled = !isProcessing) {
                                    Text(if (includeFragmentText) "隐藏散碎字($noiseCount)" else "含散碎字(+$noiseCount)")
                                }
                            }
                            if (evalInviteMain.invited && sessionVersions.isNotEmpty() && originalBitmap != null && currentBitmap != null) {
                                Button(onClick = { showWholeEvalDialog = true }, enabled = !isProcessing) {
                                    Text("贡献案例")
                                }
                            }
                        }
                        if (showWholeEvalDialog && originalBitmap != null && currentBitmap != null) {
                            val steps = sessionVersions.mapIndexed { idx, v ->
                                EvalSessionStep(
                                    step = idx + 1,
                                    operation = v.feedback.engine,
                                    provider = v.feedback.provider ?: "",
                                    model = v.feedback.model ?: "",
                                    instruction = v.description
                                )
                            }
                            EvalContributionDialog(
                                authManager = authManager,
                                sourceCrop = originalBitmap!!,
                                previousCrop = if (sessionVersions.size > 1) sessionVersions[sessionVersions.size - 2].image else null,
                                resultCrop = currentBitmap!!,
                                originalText = "",
                                targetText = "",
                                engineUsed = "ai",
                                provider = aiStore.selectedProvider.key,
                                model = aiStore.getConfig(aiStore.selectedProvider).imageEditModel,
                                defaultScene = EvalSceneTag.PHOTO_GLOBAL,
                                sessionHistory = steps,
                                onDismiss = { showWholeEvalDialog = false }
                            )
                        }
                    }

                    if (currentBitmap != null) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(18.dp))
                                .background(Color(0xFF151924))
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                            horizontalArrangement = Arrangement.SpaceEvenly
                        ) {
                            DarkBarAction(Icons.Default.PhotoLibrary, "换图", true) { galleryLauncher.launch("image/*") }
                            DarkBarAction(Icons.AutoMirrored.Filled.Undo, "撤销", !isProcessing && editHistory.isNotEmpty()) {
                                if (editHistory.isNotEmpty()) {
                                    val (image, blocks, feedback) = editHistory.last()
                                    feedbackLog.record(feedback, EditFeedbackOutcome.UNDONE)
                                    currentBitmap = image
                                    textBlocks = blocks
                                    recognizedText = blocks.joinToString("\n") { it.currentText }
                                    editHistory = editHistory.dropLast(1)
                                }
                            }
                            DarkBarAction(Icons.Default.Visibility, "框显", true, highlight = showOverlays) { showOverlays = !showOverlays }
                            DarkBarAction(Icons.Default.Refresh, "还原", !isProcessing && editHistory.isNotEmpty()) {
                                originalBitmap?.let { orig ->
                                    currentBitmap = orig
                                    editHistory.forEach { feedbackLog.record(it.feedback, EditFeedbackOutcome.UNDONE) }
                                    editHistory = emptyList()
                                    textBlocks = originalBlocks
                                    recognizedText = textBlocks.joinToString("\n") { it.currentText }
                                    toast("已还原为原图")
                                }
                            }
                            DarkBarAction(Icons.Default.Download, "保存", true, accent = true) {
                                currentBitmap?.let { bmp ->
                                    scope.launch {
                                        ImageTextEditor.saveBitmapToGallery(context, bmp)
                                            .onSuccess { toast(it) }
                                            .onFailure { toast("保存失败：${it.message}") }
                                    }
                                }
                            }
                        }
                    }

                }
            }
        }
    }

    if (showTextExtraction) {
        AlertDialog(
            onDismissRequest = { showTextExtraction = false },
            title = { Text("文字提取") },
            confirmButton = { TextButton(onClick = { showTextExtraction = false }) { Text("完成") } },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("识别结果", fontWeight = FontWeight.SemiBold)
                        Row {
                            IconButton(
                                onClick = {
                                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                        putExtra(Intent.EXTRA_TEXT, recognizedText)
                                        type = "text/plain"
                                    }
                                    context.startActivity(Intent.createChooser(sendIntent, "分享识别文字"))
                                },
                                enabled = recognizedText.isNotBlank()
                            ) { Icon(Icons.Default.Share, contentDescription = "分享") }

                            IconButton(
                                onClick = {
                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                                    cm.setPrimaryClip(ClipData.newPlainText("SnapOCR", recognizedText))
                                    toast("已复制到剪贴板")
                                },
                                enabled = recognizedText.isNotBlank()
                            ) { Icon(Icons.Default.ContentCopy, contentDescription = "复制") }
                        }
                    }

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("AI(${aiStore.selectedProvider.displayName})", fontSize = 12.sp, color = Color.Gray)
                        AITextAction.entries.forEach { action ->
                            OutlinedButton(
                                onClick = {
                                    isProcessing = true
                                    processingHint = "正在使用 ${aiStore.selectedProvider.displayName} ${action.label}..."
                                    scope.launch {
                                        runCatching {
                                            AIServiceClient.runTextAction(action, recognizedText, aiStore.activeConfig, aiStore.activeApiKey)
                                        }.onSuccess {
                                            recognizedText = it
                                            toast("已完成${action.label}")
                                        }.onFailure { toast(it.message ?: "AI 调用失败") }
                                        isProcessing = false
                                    }
                                },
                                enabled = !isProcessing && recognizedText.isNotBlank()
                            ) { Text(action.label, fontSize = 12.sp) }
                        }
                    }

                    OutlinedTextField(
                        value = recognizedText,
                        onValueChange = { recognizedText = it },
                        placeholder = { Text("识别出的文字将显示在这里") },
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 180.dp)
                    )
                    if (isProcessing) Text(processingHint)
                }
            }
        )
    }

    if (showImageHistory) {
        val canvas = currentBitmap
        val original = originalBitmap
        if (canvas != null && original != null) {
            var selected by remember { mutableIntStateOf(-2) }
            val version = sessionVersions.getOrNull(selected)
            val preview = version?.image ?: if (selected == -1) original else canvas
            AlertDialog(
                onDismissRequest = { showImageHistory = false },
                title = { Text("图片修改历史") },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Image(preview.asImageBitmap(), contentDescription = "历史图片",
                            modifier = Modifier.fillMaxWidth().height(190.dp), contentScale = ContentScale.Fit)
                        ImageVersionStrip(original, canvas, sessionVersions, selected) { selected = it }
                        version?.let { Text(it.description) }
                    }
                },
                confirmButton = {
                    TextButton(onClick = { showImageHistory = false; wholeImageSource = preview }) {
                        Text("用此版继续精修")
                    }
                },
                dismissButton = { TextButton(onClick = { showImageHistory = false }) { Text("关闭") } }
            )
        }
    }

    wholeImageSource?.let { source ->
        val canvas = currentBitmap ?: source
        WholeImageEditDialog(
            source = source,
            original = originalBitmap ?: source,
            versions = sessionVersions,
            onGenerated = { sessionVersions = sessionVersions + it },
            store = aiStore,
            configuring = showAISettings,
            onDismiss = { wholeImageSource = null },
            onConfigure = { showAISettings = true },
            onApply = { image, feedback ->
                wholeImageSource = null
                if (currentBitmap === canvas) {
                    feedbackLog.record(feedback, EditFeedbackOutcome.CONFIRMED)
                    editHistory = editHistory + WorkspaceEditHistory(canvas, textBlocks, feedback)
                    currentBitmap = image
                    textBlocks = emptyList()
                    recognizedText = ""
                    isProcessing = true
                    processingHint = "正在识别精修结果中的文字…"
                    scope.launch {
                        try {
                            val result = TextRecognizerService.recognize(image)
                            if (currentBitmap === image) {
                                textBlocks = result.blocks
                                recognizedText = result.fullText
                            }
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            if (currentBitmap === image) toast("已应用精修，未能识别图中文字")
                        } finally {
                            if (currentBitmap === image) isProcessing = false
                        }
                    }
                }
            }
        )
    }

    // Dialogs
    editingBlock?.let { block ->
        currentBitmap?.let { bmp ->
            TextEditDialog(
                sourceBitmap = bmp,
                block = block,
                aiStore = aiStore,
                onDismiss = { editingBlock = null; initialEditText = null; retryAI = false; retryScene = null },
                onOpenAISettings = { showAISettings = true },
                onOpenGuide = { guideProvider = aiStore.selectedProvider },
                initialText = initialEditText,
                preferences = editPreferences,
                startInAI = retryAI,
                inferredScene = remember(textBlocks) {
                    EvalSceneTag.inferTextScene(textBlocks.joinToString("\n") { it.currentText })
                },
                initialScene = retryScene,
                onApply = { newText, style, editMode, analyzeStyle, backupConfig, config, useAIFallback, scene ->
                    retryScene = null
                    editingBlock = null
                    initialEditText = null
                    retryAI = false
                    runEdit(bmp, WorkspaceEdit(block, newText, style, editMode, analyzeStyle, backupConfig, config, useAIFallback, scene))
                }
            )
        }
    }

    editReview?.let { review ->
        EditReviewDialog(review, authManager, onContinue = { wholeImageSource = review.candidate }, onRetryModel = {
            editReview = null
            initialEditText = review.request.newText
            retryAI = true
            retryScene = review.request.scene
            editingBlock = review.request.block
        }) { outcome, instruction ->
            editReview = null
            feedbackLog.record(review.feedback, outcome)
            if (currentBitmap === review.source) {
                if (outcome == EditFeedbackOutcome.CONFIRMED &&
                    textBlocks.any { it.id == review.request.block.id }) {
                    editHistory = editHistory + WorkspaceEditHistory(review.source, textBlocks, review.feedback)
                    currentBitmap = review.candidate
                    textBlocks = textBlocks.map {
                        if (it.id == review.request.block.id) it.copy(currentText = review.request.newText) else it
                    }
                    recognizedText = textBlocks.joinToString("\n") { it.currentText }
                    toast("已替换为「${review.request.newText}」")
                } else if (outcome == EditFeedbackOutcome.MANUAL_ADJUSTMENT) {
                    initialEditText = review.request.newText
                    retryScene = review.request.scene
                    editingBlock = review.request.block
                } else if (outcome == EditFeedbackOutcome.STYLE_MISMATCH && instruction.isNotBlank()) {
                    runEdit(review.source, review.request, instruction)
                }
            }
        }
    }

    feedbackSummary?.let { summary ->
        AlertDialog(
            onDismissRequest = { feedbackSummary = null },
            title = { Text("改字反馈统计") },
            text = { Text(summary, modifier = Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = { TextButton(onClick = { feedbackSummary = null }) { Text("完成") } }
        )
    }

    if (showAISettings) {
        if (selectedAIModule != null) {
            AISettingsDialog(
                store = aiStore,
                module = selectedAIModule,
                onDismiss = { showAISettings = false; selectedAIModule = null },
                onOpenGuide = { guideProvider = it }
            )
        } else {
            AICenterDialog(
                store = aiStore,
                onDismiss = { showAISettings = false },
                onOpenGuide = { guideProvider = it }
            )
        }
    }

    guideProvider?.let { p ->
        APIKeyGuideDialog(initialProvider = p, onDismiss = { guideProvider = null })
    }

    if (showUserCenter) {
        UserCenterDialog(
            authManager = authManager,
            currentUser = currentUser,
            onUserChanged = { currentUser = it },
            onOpenDocuments = {
                showUserCenter = false
                if (bottomTab == 2) bottomTab = 0
                showDocumentVault = true
            },
            onDismiss = { showUserCenter = false; if (bottomTab == 2) bottomTab = 0 }
        )
    }

    if (showDocumentVault) {
        DocumentVaultScreen(
            authManager = authManager,
            onClose = { showDocumentVault = false },
            onForwardToEdit = { bmp ->
                showDocumentVault = false
                processBitmap(bmp, targetMode = 0)
            },
            onForwardToTranslate = { bmp ->
                showDocumentVault = false
                processBitmap(bmp, targetMode = 2)
            }
        )
    }
}

@Composable
private fun EditReviewDialog(
    review: WorkspaceEditReview,
    authManager: AuthManager,
    onContinue: () -> Unit,
    onRetryModel: () -> Unit,
    onComplete: (EditFeedbackOutcome, String) -> Unit
) {
    val invite by EvalSampleService.inviteStatus.collectAsState()
    var contributing by remember(review.feedback.id) { mutableStateOf(false) }
    val request = review.request
    if (contributing && invite.invited) {
        EvalContributionDialog(
            authManager = authManager,
            sourceCrop = remember(review.feedback.id) { AIImageTextEditor.minimalCrop(review.source, request.block) },
            resultCrop = remember(review.feedback.id) { AIImageTextEditor.minimalCrop(review.candidate, request.block) },
            originalText = request.block.currentText,
            targetText = request.newText,
            engineUsed = if (review.feedback.engine == "AI") "ai" else "local",
            provider = review.feedback.provider.orEmpty(),
            model = review.feedback.model.orEmpty(),
            defaultScene = request.scene,
            defaultOutcome = if (review.feedback.ocr == "unreadable") EvalSampleOutcome.WRONG_TEXT else EvalSampleOutcome.SUCCESS,
            onDismiss = { contributing = false }
        )
        return
    }
    var showOriginal by remember(review.feedback.id) { mutableStateOf(false) }
    var adjustingStyle by remember(review.feedback.id) { mutableStateOf(false) }
    var instruction by remember(review.feedback.id) { mutableStateOf("") }
    val bitmap = remember(review.feedback.id, showOriginal) {
        cropTargetPreview(if (showOriginal) review.source else review.candidate, review.request.block)
    }
    val discard = {
        onComplete(if (adjustingStyle) EditFeedbackOutcome.STYLE_MISMATCH else EditFeedbackOutcome.DISCARDED, "")
    }
    AlertDialog(
        onDismissRequest = discard,
        title = { Text("核对改字效果") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.verticalScroll(rememberScrollState())) {
                Image(bitmap.asImageBitmap(), contentDescription = if (showOriginal) "原图文字" else "改后文字",
                    modifier = Modifier.fillMaxWidth().height(145.dp), contentScale = ContentScale.Fit)
                TextButton(onClick = { showOriginal = !showOriginal }) {
                    Text(if (showOriginal) "查看改后" else "对比原图")
                }
                Text("目标文字：${review.request.newText}")
                if (invite.invited) {
                    TextButton(onClick = { contributing = true }) {
                        Text("贡献脱敏案例 · ${request.scene.displayName}")
                    }
                }
                TextButton(onClick = {
                    onComplete(EditFeedbackOutcome.CONFIRMED, "")
                    onContinue()
                }) { Text("应用并继续整图精修") }
                if (review.feedback.ocr == "unreadable") {
                    Text(review.notice ?: "设备 OCR 未核验通过，请核对图片后再应用。")
                }
                TextButton(onClick = { onComplete(EditFeedbackOutcome.MANUAL_ADJUSTMENT, "") }) { Text("手动调整") }
                TextButton(onClick = onRetryModel) { Text("换模型重试") }
                if (review.request.mode == ImageEditEngineMode.AI) {
                    if (adjustingStyle) {
                        OutlinedTextField(value = instruction, onValueChange = { instruction = it },
                            label = { Text("希望怎样调整字体、描边或光影") })
                        TextButton(
                            onClick = { onComplete(EditFeedbackOutcome.STYLE_MISMATCH, instruction.trim()) },
                            enabled = instruction.isNotBlank()
                        ) { Text("按样式要求再试") }
                    } else {
                        TextButton(onClick = { adjustingStyle = true }) { Text("样式不匹配") }
                    }
                } else {
                    TextButton(onClick = { onComplete(EditFeedbackOutcome.STYLE_MISMATCH, "") }) {
                        Text("样式不匹配，放弃")
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onComplete(EditFeedbackOutcome.CONFIRMED, "") }) { Text("确认应用") }
        },
        dismissButton = { TextButton(onClick = discard) { Text("放弃") } }
    )
}

@Composable
private fun HubToolCard(
    title: String,
    subtitle: String,
    badge: String,
    icon: ImageVector,
    colors: List<Color>,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .clickable(onClick = onClick)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Box(
                modifier = Modifier
                    .size(40.dp)
                    .clip(RoundedCornerShape(11.dp))
                    .background(Brush.linearGradient(colors)),
                contentAlignment = Alignment.Center
            ) {
                Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(22.dp))
            }
            Text(
                text = badge,
                fontSize = 10.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.first(),
                modifier = Modifier
                    .clip(CircleShape)
                    .background(colors.first().copy(alpha = 0.14f))
                    .padding(horizontal = 8.dp, vertical = 3.dp)
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(title, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Text(subtitle, fontSize = 11.sp, color = Color.Gray, lineHeight = 15.sp)
        }
    }
}

@Composable
private fun DarkBarAction(
    icon: ImageVector,
    label: String,
    enabled: Boolean,
    highlight: Boolean = false,
    accent: Boolean = false,
    onClick: () -> Unit
) {
    val tint = when {
        !enabled -> Color.White.copy(alpha = 0.30f)
        accent -> Color.Cyan
        highlight -> Color(0xFFFACC15)
        else -> Color.White
    }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .clip(RoundedCornerShape(10.dp))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 4.dp)
    ) {
        Icon(icon, contentDescription = label, tint = tint, modifier = Modifier.size(20.dp))
        Spacer(Modifier.height(2.dp))
        Text(label, color = tint, fontSize = 10.sp)
    }
}

@Composable
private fun LaserScanOverlay(statusText: String) {
    val infiniteTransition = rememberInfiniteTransition(label = "laser")
    val ratio by infiniteTransition.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 1350, easing = LinearEasing),
            repeatMode = RepeatMode.Reverse
        ),
        label = "scanY"
    )

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.28f))
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val y = size.height * ratio
            drawRect(
                brush = Brush.verticalGradient(
                    colors = listOf(Color.Transparent, Color.Cyan.copy(alpha = 0.38f)),
                    startY = (y - 120f).coerceAtLeast(0f),
                    endY = y
                ),
                topLeft = Offset(0f, (y - 120f).coerceAtLeast(0f)),
                size = Size(size.width, 120f.coerceAtMost(y))
            )
            drawLine(
                color = Color.Cyan,
                start = Offset(0f, y),
                end = Offset(size.width, y),
                strokeWidth = 6f
            )
        }
        Text(
            text = statusText,
            color = Color.White,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(bottom = 24.dp)
                .clip(CircleShape)
                .background(Color.Black.copy(alpha = 0.72f))
                .padding(horizontal = 16.dp, vertical = 8.dp)
        )
    }
}

@Composable
private fun InteractiveImageOverlay(
    bitmap: Bitmap,
    blocks: List<RecognizedTextBlock>,
    showOverlays: Boolean,
    onBlockClick: (RecognizedTextBlock) -> Unit
) {
    var containerSize by remember { mutableStateOf(Size.Zero) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .pointerInput(blocks, bitmap) {
                detectTapGestures { tapOffset ->
                    if (containerSize.width <= 0f || containerSize.height <= 0f) return@detectTapGestures
                    val scale = min(containerSize.width / bitmap.width, containerSize.height / bitmap.height)
                    val offsetX = (containerSize.width - bitmap.width * scale) * 0.5f
                    val offsetY = (containerSize.height - bitmap.height * scale) * 0.5f
                    val imgX = (tapOffset.x - offsetX) / scale
                    val imgY = (tapOffset.y - offsetY) / scale

                    val hit = blocks.firstOrNull { block ->
                        val pad = maxOf(14f / scale, 8f)
                        imgX in (block.boundingBox.left - pad)..(block.boundingBox.right + pad) &&
                            imgY in (block.boundingBox.top - pad)..(block.boundingBox.bottom + pad)
                    }
                    if (hit != null) onBlockClick(hit)
                }
            }
    ) {
        Image(
            bitmap = bitmap.asImageBitmap(),
            contentDescription = "Editable Image",
            contentScale = ContentScale.Fit,
            modifier = Modifier.fillMaxSize()
        )

        Canvas(modifier = Modifier.fillMaxSize()) {
            containerSize = size
            if (!showOverlays) return@Canvas
            val scale = min(size.width / bitmap.width, size.height / bitmap.height)
            val offsetX = (size.width - bitmap.width * scale) * 0.5f
            val offsetY = (size.height - bitmap.height * scale) * 0.5f
            val dashEffect = PathEffect.dashPathEffect(floatArrayOf(10f, 6f), 0f)

            blocks.forEach { block ->
                val isMod = block.currentText != block.originalText
                val color = if (isMod) Color(0xFF16A34A) else Color(0xFF38BDF8)
                val topLeft = Offset(
                    offsetX + block.boundingBox.left * scale,
                    offsetY + block.boundingBox.top * scale
                )
                val rectSize = Size(
                    block.boundingBox.width() * scale,
                    block.boundingBox.height() * scale
                )
                drawRect(color = color.copy(alpha = 0.14f), topLeft = topLeft, size = rectSize)
                drawRect(
                    color = color,
                    topLeft = topLeft,
                    size = rectSize,
                    style = Stroke(width = 3f, pathEffect = if (isMod) null else dashEffect)
                )
            }
        }
    }
}
