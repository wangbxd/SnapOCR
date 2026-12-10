package com.wangbxd.snapocr.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.wangbxd.snapocr.model.AIProviderKind
import com.wangbxd.snapocr.model.AITextAction
import com.wangbxd.snapocr.model.ImageEditEngineMode
import com.wangbxd.snapocr.model.RecognizedTextBlock
import com.wangbxd.snapocr.service.AIProviderStore
import com.wangbxd.snapocr.service.AIServiceClient
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.ImageTextEditor
import com.wangbxd.snapocr.service.TextRecognizerService
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.min

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MainScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val aiStore = remember { AIProviderStore(context) }
    val authManager = remember { AuthManager(context) }

    var currentUser by remember { mutableStateOf(authManager.loadCurrentUser()) }
    var workspaceTab by remember { mutableIntStateOf(0) } // 0 = 图片改字, 1 = 文字提取

    var originalBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var currentBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var editHistory by remember { mutableStateOf<List<Bitmap>>(emptyList()) }
    var textBlocks by remember { mutableStateOf<List<RecognizedTextBlock>>(emptyList()) }
    var recognizedText by remember { mutableStateOf("") }
    var showOverlays by remember { mutableStateOf(true) }

    var isProcessing by remember { mutableStateOf(false) }
    var processingHint by remember { mutableStateOf("正在识别文字...") }

    var editingBlock by remember { mutableStateOf<RecognizedTextBlock?>(null) }
    var showAISettings by remember { mutableStateOf(false) }
    var guideProvider by remember { mutableStateOf<AIProviderKind?>(null) }
    var showUserCenter by remember { mutableStateOf(false) }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }

    fun toast(msg: String) = Toast.makeText(context, msg, Toast.LENGTH_SHORT).show()

    fun processImageUri(uri: Uri) {
        isProcessing = true
        processingHint = "正在离线识别文字与位置..."
        scope.launch {
            runCatching {
                val bmp = TextRecognizerService.loadUprightBitmap(context, uri)
                val ocr = TextRecognizerService.recognize(bmp)
                ocr
            }.onSuccess { result ->
                originalBitmap = result.normalizedBitmap
                currentBitmap = result.normalizedBitmap
                editHistory = emptyList()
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

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("拍照识字", fontWeight = FontWeight.SemiBold, fontSize = 18.sp) },
                navigationIcon = {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .padding(start = 8.dp)
                            .clip(CircleShape)
                            .clickable { showUserCenter = true }
                            .padding(horizontal = 8.dp, vertical = 6.dp)
                    ) {
                        Icon(Icons.Default.Person, contentDescription = "个人中心", modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(currentUser?.nickname ?: "登录", fontSize = 13.sp, maxLines = 1)
                    }
                },
                actions = {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .padding(end = 8.dp)
                            .clip(CircleShape)
                            .clickable { showAISettings = true }
                            .padding(horizontal = 8.dp, vertical = 6.dp)
                    ) {
                        Icon(Icons.Default.AutoAwesome, contentDescription = "AI 配置", modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("AI 配置", fontSize = 13.sp)
                        Spacer(Modifier.width(4.dp))
                        Box(
                            modifier = Modifier
                                .size(7.dp)
                                .clip(CircleShape)
                                .background(if (aiStore.activeApiKey.isNotBlank()) Color(0xFF16A34A) else Color(0xFFF97316))
                        )
                    }
                }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 14.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Mode Switcher
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(
                    selected = workspaceTab == 0,
                    onClick = { workspaceTab = 0 },
                    label = { Text("图片改字") },
                    modifier = Modifier.weight(1f)
                )
                FilterChip(
                    selected = workspaceTab == 1,
                    onClick = { workspaceTab = 1 },
                    label = { Text("文字提取") },
                    modifier = Modifier.weight(1f)
                )
            }

            // Camera & Gallery buttons
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(
                    onClick = {
                        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                            launchCameraNow()
                        } else {
                            cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                        }
                    },
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Default.CameraAlt, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("拍照识别")
                }

                OutlinedButton(
                    onClick = { galleryLauncher.launch("image/*") },
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Default.PhotoLibrary, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("从相册选择")
                }
            }

            if (workspaceTab == 0) {
                // Image Edit Mode
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .clip(RoundedCornerShape(14.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant),
                    contentAlignment = Alignment.Center
                ) {
                    val bmp = currentBitmap
                    if (bmp != null) {
                        InteractiveImageOverlay(
                            bitmap = bmp,
                            blocks = textBlocks,
                            showOverlays = showOverlays,
                            onBlockClick = { editingBlock = it }
                        )
                    } else {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Icon(Icons.Default.AutoAwesome, contentDescription = null, modifier = Modifier.size(44.dp), tint = Color.Gray)
                            Spacer(Modifier.height(8.dp))
                            Text("拍照或选图后，点击图中任意文字即可原位改字", fontSize = 13.sp, color = Color.Gray)
                        }
                    }

                    if (isProcessing) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            modifier = Modifier
                                .clip(RoundedCornerShape(14.dp))
                                .background(Color.Black.copy(alpha = 0.65f))
                                .padding(20.dp)
                        ) {
                            CircularProgressIndicator(color = Color.White)
                            Spacer(Modifier.height(8.dp))
                            Text(processingHint, color = Color.White, fontSize = 13.sp)
                        }
                    }
                }

                if (currentBitmap != null) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = if (textBlocks.isEmpty()) "未检测到可编辑文字" else "共识别 ${textBlocks.size} 处文字，点选框即可修改",
                            fontSize = 12.sp,
                            color = Color.Gray
                        )
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("框显", fontSize = 12.sp, color = Color.Gray)
                            Spacer(Modifier.width(4.dp))
                            Switch(checked = showOverlays, onCheckedChange = { showOverlays = it })
                        }
                    }

                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = {
                                if (editHistory.isNotEmpty()) {
                                    currentBitmap = editHistory.last()
                                    editHistory = editHistory.dropLast(1)
                                    toast("已撤销上一步")
                                }
                            },
                            enabled = editHistory.isNotEmpty(),
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.AutoMirrored.Filled.Undo, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("撤销", fontSize = 13.sp)
                        }

                        OutlinedButton(
                            onClick = {
                                originalBitmap?.let { orig ->
                                    currentBitmap = orig
                                    editHistory = emptyList()
                                    textBlocks = textBlocks.map { it.copy(currentText = it.originalText) }
                                    recognizedText = textBlocks.joinToString("\n") { it.currentText }
                                    toast("已还原为原图")
                                }
                            },
                            enabled = editHistory.isNotEmpty(),
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("还原", fontSize = 13.sp)
                        }

                        IconButton(onClick = {
                            originalBitmap = null
                            currentBitmap = null
                            editHistory = emptyList()
                            textBlocks = emptyList()
                            recognizedText = ""
                        }) {
                            Icon(Icons.Default.Delete, contentDescription = "清空")
                        }

                        Button(
                            onClick = {
                                currentBitmap?.let { bmp ->
                                    scope.launch {
                                        ImageTextEditor.saveBitmapToGallery(context, bmp)
                                            .onSuccess { toast(it) }
                                            .onFailure { toast("保存失败：${it.message}") }
                                    }
                                }
                            },
                            modifier = Modifier.weight(1.3f)
                        ) {
                            Icon(Icons.Default.Download, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("保存相册", fontSize = 13.sp)
                        }
                    }
                }
            } else {
                // Text Extract & AI Assistant Mode
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("识别结果", fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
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

                // AI Text Assistant Bar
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
                                    }.onFailure {
                                        toast(it.message ?: "AI 调用失败")
                                    }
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
                    placeholder = { Text("识别出的文字将显示在这里，支持直接编辑与 AI 处理") },
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                )
            }
        }
    }

    // Dialogs
    editingBlock?.let { block ->
        currentBitmap?.let { bmp ->
            TextEditDialog(
                sourceBitmap = bmp,
                block = block,
                aiStore = aiStore,
                onDismiss = { editingBlock = null },
                onOpenAISettings = { showAISettings = true },
                onOpenGuide = { guideProvider = aiStore.selectedProvider },
                onApply = { newText, style, mode ->
                    editingBlock = null
                    isProcessing = true
                    processingHint = if (mode == ImageEditEngineMode.LOCAL) "正在本地原位修图..." else "正在调用 AI 无痕精修..."
                    scope.launch {
                        runCatching {
                            if (mode == ImageEditEngineMode.LOCAL) {
                                ImageTextEditor.replaceTextLocal(bmp, block, newText, style)
                            } else {
                                AIServiceClient.editImage(bmp, block, newText, aiStore.activeConfig, aiStore.activeApiKey)
                            }
                        }.onSuccess { edited ->
                            editHistory = editHistory + bmp
                            currentBitmap = edited
                            textBlocks = textBlocks.map {
                                if (it.id == block.id) it.copy(currentText = newText) else it
                            }
                            recognizedText = textBlocks.joinToString("\n") { it.currentText }
                            toast("已替换为「$newText」")
                        }.onFailure { err ->
                            toast("修图失败：${err.message}")
                        }
                        isProcessing = false
                    }
                }
            )
        }
    }

    if (showAISettings) {
        AISettingsDialog(
            store = aiStore,
            onDismiss = { showAISettings = false },
            onOpenGuide = { guideProvider = it }
        )
    }

    guideProvider?.let { p ->
        APIKeyGuideDialog(initialProvider = p, onDismiss = { guideProvider = null })
    }

    if (showUserCenter) {
        UserCenterDialog(
            authManager = authManager,
            currentUser = currentUser,
            onUserChanged = { currentUser = it },
            onDismiss = { showUserCenter = false }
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
                val color = if (isMod) Color(0xFF16A34A) else Color(0xFF2563EB)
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
