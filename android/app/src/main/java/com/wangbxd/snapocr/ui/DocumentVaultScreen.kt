package com.wangbxd.snapocr.ui

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Badge
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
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
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.wangbxd.snapocr.model.DocumentCategory
import com.wangbxd.snapocr.model.IDCardTemplate
import com.wangbxd.snapocr.model.ScannedDocument
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.DocumentVaultStore
import com.wangbxd.snapocr.service.TextRecognizerService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Android 端「我的文档与证件扫描」主页面。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentVaultScreen(
    authManager: AuthManager,
    onClose: () -> Unit,
    onForwardToEdit: (Bitmap) -> Unit,
    onForwardToTranslate: (Bitmap) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val store = remember { DocumentVaultStore.getInstance(context) }

    val allDocs by store.documents.collectAsState()
    val cloudDocs by store.cloudDocuments.collectAsState()
    val isSyncingCloud by store.isSyncingCloud.collectAsState()
    val cloudStatus by store.cloudStatus.collectAsState()
    val isLockEnabled by store.isLockEnabled.collectAsState()
    val isUnlocked by store.isUnlocked.collectAsState()

    val currentUser = authManager.loadCurrentUser()
    val accountID = currentUser?.id
    val isCloudLoggedIn = currentUser?.isCloudVerified == true

    var selectedCategory by remember { mutableStateOf<DocumentCategory?>(null) }
    var searchQuery by remember { mutableStateOf("") }
    var activeDocumentId by remember { mutableStateOf<String?>(null) }
    var showTemplatePicker by remember { mutableStateOf(false) }
    var captureTemplate by remember { mutableStateOf<IDCardTemplate?>(null) }
    var showCaptureFlow by remember { mutableStateOf(false) }
    var showCloudDialog by remember { mutableStateOf(false) }

    // Keyguard 回退验证器（Android 7~10 兼容）
    var pendingAuthAction by remember { mutableStateOf<(() -> Unit)?>(null) }
    val keyguardLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
        if (res.resultCode == Activity.RESULT_OK) {
            pendingAuthAction?.invoke()
        } else {
            Toast.makeText(context, "已取消身份验证", Toast.LENGTH_SHORT).show()
        }
        pendingAuthAction = null
    }

    fun authenticateUser(title: String, onSuccess: () -> Unit) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bm = context.getSystemService(Context.BIOMETRIC_SERVICE) as? BiometricManager
            val authenticators = BiometricManager.Authenticators.BIOMETRIC_WEAK or BiometricManager.Authenticators.DEVICE_CREDENTIAL
            if (bm?.canAuthenticate(authenticators) == BiometricManager.BIOMETRIC_SUCCESS) {
                val prompt = BiometricPrompt.Builder(context)
                    .setTitle(title)
                    .setAllowedAuthenticators(authenticators)
                    .build()
                prompt.authenticate(
                    CancellationSignal(),
                    ContextCompat.getMainExecutor(context),
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                            onSuccess()
                        }
                    }
                )
                return
            }
        }
        val km = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        @Suppress("DEPRECATION")
        val intent = km?.createConfirmDeviceCredentialIntent(title, "验证设备锁屏以保护证件隐私")
        if (intent != null) {
            pendingAuthAction = onSuccess
            keyguardLauncher.launch(intent)
        } else {
            Toast.makeText(context, "设备未设置锁屏密码，无法启用隐私锁", Toast.LENGTH_SHORT).show()
        }
    }

    // 详情页子路由
    if (activeDocumentId != null) {
        DocumentDetailScreen(
            documentId = activeDocumentId!!,
            store = store,
            authManager = authManager,
            onBack = { activeDocumentId = null },
            onForwardToEdit = onForwardToEdit,
            onForwardToTranslate = onForwardToTranslate
        )
        return
    }

    // 新建文档/证件采集向导
    if (showCaptureFlow) {
        DocumentCaptureFlowScreen(
            template = captureTemplate,
            store = store,
            ownerUserID = accountID,
            onSaved = { newId ->
                showCaptureFlow = false
                captureTemplate = null
                activeDocumentId = newId
            },
            onCancel = {
                showCaptureFlow = false
                captureTemplate = null
            }
        )
        return
    }

    val filtered = remember(allDocs, accountID, selectedCategory, searchQuery) {
        store.filteredDocuments(accountID, selectedCategory, searchQuery)
    }
    val requiresUnlock = isLockEnabled && !isUnlocked
    val idCategoryLocked = selectedCategory == DocumentCategory.ID_CARD && requiresUnlock

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("我的文档", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = onClose) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                actions = {
                    if (isCloudLoggedIn) {
                        IconButton(onClick = { showCloudDialog = true }) {
                            Icon(Icons.Default.Cloud, contentDescription = "云端文档")
                        }
                    }
                    IconButton(onClick = {
                        val next = !isLockEnabled
                        authenticateUser(if (next) "开启证件隐私锁" else "关闭证件隐私锁") {
                            store.setLockEnabled(next)
                            Toast.makeText(context, if (next) "已开启证件隐私锁" else "已关闭证件隐私锁", Toast.LENGTH_SHORT).show()
                        }
                    }) {
                        Icon(
                            if (isLockEnabled) Icons.Default.Lock else Icons.Default.LockOpen,
                            contentDescription = "证件隐私锁",
                            tint = if (isLockEnabled) Color(0xFFF97316) else MaterialTheme.colorScheme.onSurface
                        )
                    }
                }
            )
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item {
                // 快捷扫描入口
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    QuickScanCard(
                        title = "扫描文档",
                        subtitle = "四角矫正 · 多页 PDF",
                        colors = listOf(Color(0xFFF28529), Color(0xFFFAAD3D)),
                        modifier = Modifier.weight(1f),
                        onClick = { captureTemplate = null; showCaptureFlow = true }
                    )
                    QuickScanCard(
                        title = "证件 1:1 扫描",
                        subtitle = "A4 拼版 · 防盗水印",
                        colors = listOf(Color(0xFF3D6BEB), Color(0xFF5C94FA)),
                        modifier = Modifier.weight(1f),
                        onClick = { showTemplatePicker = true }
                    )
                }
            }

            item {
                OutlinedTextField(
                    value = searchQuery,
                    onValueChange = { searchQuery = it },
                    placeholder = { Text("搜索标题或文档内 OCR 文字", fontSize = 13.sp) },
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(12.dp)
                )
            }

            item {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FilterChip(
                        selected = selectedCategory == null,
                        onClick = { selectedCategory = null },
                        label = { Text("全部", fontSize = 12.sp) }
                    )
                    DocumentCategory.entries.forEach { cat ->
                        FilterChip(
                            selected = selectedCategory == cat,
                            onClick = { selectedCategory = cat },
                            label = { Text(cat.title, fontSize = 12.sp) }
                        )
                    }
                }
            }

            item {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Shield, contentDescription = null, tint = Color(0xFF0D9488), modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("所有文档与证件默认仅保存在本机沙盒，绝不自动上传云端。", fontSize = 11.sp, color = Color.Gray)
                }
            }

            if (cloudStatus != null) {
                item {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(cloudStatus ?: "", fontSize = 12.sp, color = MaterialTheme.colorScheme.primary)
                        TextButton(onClick = { store.clearCloudStatus() }) { Text("关闭", fontSize = 11.sp) }
                    }
                }
            }

            if (idCategoryLocked) {
                item {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(vertical = 40.dp, horizontal = 20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(Icons.Default.Lock, contentDescription = null, tint = Color(0xFFF97316), modifier = Modifier.size(36.dp))
                        Text("证件分类已上锁", fontWeight = FontWeight.Bold)
                        Text("通过设备指纹/人脸或锁屏密码验证后即可查看", fontSize = 12.sp, color = Color.Gray)
                        Button(
                            onClick = {
                                authenticateUser("解锁查看证件") { store.setUnlocked(true) }
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFF97316))
                        ) { Text("解锁查看证件") }
                    }
                }
            } else if (filtered.isEmpty()) {
                item {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(vertical = 40.dp, horizontal = 20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(Icons.Default.Description, contentDescription = null, tint = Color.Gray, modifier = Modifier.size(38.dp))
                        Text(if (searchQuery.isBlank()) "还没有扫描文档" else "未找到匹配文档", fontWeight = FontWeight.SemiBold)
                        Text("点击上方「扫描文档」或「证件 1:1 扫描」开始整理。", fontSize = 12.sp, color = Color.Gray)
                    }
                }
            } else {
                items(filtered, key = { it.id }) { doc ->
                    val locked = doc.isIDDocument && requiresUnlock
                    DocumentRowCard(
                        document = doc,
                        store = store,
                        locked = locked,
                        onClick = {
                            if (locked) {
                                authenticateUser("验证身份以查看证件") {
                                    store.setUnlocked(true)
                                    activeDocumentId = doc.id
                                }
                            } else {
                                activeDocumentId = doc.id
                            }
                        }
                    )
                }
            }

            item { Spacer(Modifier.height(16.dp)) }
        }
    }

    if (showTemplatePicker) {
        AlertDialog(
            onDismissRequest = { showTemplatePicker = false },
            title = { Text("选择证件 1:1 拼版模板") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    IDCardTemplate.entries.forEach { tpl ->
                        val sizeText = if (tpl.widthMM != null && tpl.heightMM != null)
                            "${tpl.widthMM}×${tpl.heightMM} mm" else "整页自适应 A4"
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .clickable {
                                    showTemplatePicker = false
                                    captureTemplate = tpl
                                    showCaptureFlow = true
                                }
                                .padding(12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Default.Badge, contentDescription = null, tint = Color(0xFF3D6BEB))
                            Spacer(Modifier.width(10.dp))
                            Column {
                                Text(tpl.title, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                                Text("${tpl.sideTitles.joinToString(" + ")} · $sizeText", fontSize = 11.sp, color = Color.Gray)
                            }
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { showTemplatePicker = false }) { Text("取消") } }
        )
    }

    if (showCloudDialog) {
        LaunchedEffect(Unit) { store.refreshCloudDocuments(authManager) }
        AlertDialog(
            onDismissRequest = { showCloudDialog = false },
            title = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
                    Text("云端文档备份（${cloudDocs.size}）", fontSize = 16.sp, fontWeight = FontWeight.Bold)
                    IconButton(onClick = { scope.launch { store.refreshCloudDocuments(authManager) } }, enabled = !isSyncingCloud) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新")
                    }
                }
            },
            text = {
                if (cloudDocs.isEmpty()) {
                    Text("暂无云端备份。请在文档详情页右上角菜单手动选择「备份到云端」。", fontSize = 13.sp, color = Color.Gray)
                } else {
                    LazyColumn(modifier = Modifier.height(260.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        items(cloudDocs, key = { it.id }) { row ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(10.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(row.title, fontWeight = FontWeight.SemiBold, fontSize = 13.sp, maxLines = 1)
                                    Text("${row.pageCount} 页${if (row.hasWatermark) " · 含水印" else ""}", fontSize = 11.sp, color = Color.Gray)
                                }
                                IconButton(
                                    onClick = {
                                        scope.launch {
                                            val file = store.downloadCloudPDF(row, authManager) ?: return@launch
                                            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                                            val intent = Intent(Intent.ACTION_SEND).apply {
                                                type = "application/pdf"
                                                putExtra(Intent.EXTRA_STREAM, uri)
                                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                            }
                                            context.startActivity(Intent.createChooser(intent, "打开/分享云端 PDF"))
                                        }
                                    },
                                    enabled = !isSyncingCloud
                                ) { Icon(Icons.Default.Download, contentDescription = "下载") }
                                IconButton(
                                    onClick = {
                                        scope.launch { store.deleteCloudCopy(row.id, row.pdfPath, row.coverPath, authManager) }
                                    },
                                    enabled = !isSyncingCloud
                                ) { Icon(Icons.Default.Delete, contentDescription = "删除", tint = Color(0xFFDC2626)) }
                            }
                        }
                    }
                }
            },
            confirmButton = { Button(onClick = { showCloudDialog = false }) { Text("完成") } }
        )
    }
}

@Composable
private fun QuickScanCard(
    title: String,
    subtitle: String,
    colors: List<Color>,
    modifier: Modifier,
    onClick: () -> Unit
) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(16.dp))
            .background(Brush.linearGradient(colors))
            .clickable(onClick = onClick)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Text(title, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 15.sp)
        Text(subtitle, color = Color.White.copy(alpha = 0.88f), fontSize = 11.sp)
    }
}

@Composable
private fun DocumentRowCard(
    document: ScannedDocument,
    store: DocumentVaultStore,
    locked: Boolean,
    onClick: () -> Unit
) {
    val cover = remember(document.id, document.updatedAtMillis, locked) {
        if (locked) null else store.coverBitmap(document.id)
    }
    val dateText = remember(document.updatedAtMillis) {
        SimpleDateFormat("MM-dd HH:mm", Locale.CHINA).format(Date(document.updatedAtMillis))
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .clickable(onClick = onClick)
            .padding(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(width = 54.dp, height = 70.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(Color(0xFFE2E8F0)),
            contentAlignment = Alignment.Center
        ) {
            if (locked) {
                Icon(Icons.Default.Lock, contentDescription = null, tint = Color(0xFFF97316))
            } else if (cover != null) {
                Image(bitmap = cover.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            } else {
                Icon(Icons.Default.Description, contentDescription = null, tint = Color.Gray)
            }
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (document.isPinned) {
                    Icon(Icons.Default.PushPin, contentDescription = null, tint = Color(0xFFF97316), modifier = Modifier.size(14.dp))
                }
                Text(document.title, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(document.category.title, fontSize = 11.sp, color = Color(0xFFF97316), fontWeight = FontWeight.Medium)
                Text(if (document.template != null) "A4 1:1 拼版" else "${document.pages.size} 页", fontSize = 11.sp, color = Color.Gray)
                if (document.watermark.enabled) Text("含水印", fontSize = 11.sp, color = Color(0xFF0D9488))
                if (document.isSyncedToCloud) Text("已备份", fontSize = 11.sp, color = Color(0xFF4F46E5))
            }
            Text(if (locked) "已上锁 · 点击验证查看" else dateText, fontSize = 11.sp, color = Color.Gray)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DocumentCaptureFlowScreen(
    template: IDCardTemplate?,
    store: DocumentVaultStore,
    ownerUserID: String?,
    onSaved: (String) -> Unit,
    onCancel: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var collected by remember { mutableStateOf<List<Bitmap>>(emptyList()) }
    var cropQueue by remember { mutableStateOf<List<Bitmap>>(emptyList()) }
    var title by remember { mutableStateOf("") }
    var category by remember { mutableStateOf(if (template != null) DocumentCategory.ID_CARD else DocumentCategory.CONTRACT) }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }

    val requiredSides = template?.sideTitles?.size ?: 0
    val isReadyToSave = if (template == null) collected.isNotEmpty() else collected.size >= requiredSides
    val canCaptureMore = template == null || collected.size < requiredSides
    val currentSideTitle = template?.sideTitles?.getOrNull(collected.size)

    val cameraLauncher = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val uri = pendingCameraUri
        pendingCameraUri = null
        if (ok && uri != null) {
            scope.launch {
                val bmp = withContext(Dispatchers.IO) {
                    runCatching { TextRecognizerService.loadUprightBitmap(context, uri) }.getOrNull()
                }
                if (bmp != null) cropQueue = listOf(bmp)
            }
        }
    }

    val galleryMultiLauncher = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris ->
        if (uris.isNotEmpty()) {
            val limited = if (template != null) uris.take(1) else uris
            scope.launch {
                val loaded = withContext(Dispatchers.IO) {
                    limited.mapNotNull { runCatching { TextRecognizerService.loadUprightBitmap(context, it) }.getOrNull() }
                }
                if (loaded.isNotEmpty()) cropQueue = loaded
            }
        }
    }

    fun launchCamera() {
        val dir = File(context.cacheDir, "camera").apply { mkdirs() }
        val file = File(dir, "doc_${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        pendingCameraUri = uri
        cameraLauncher.launch(uri)
    }

    if (cropQueue.isNotEmpty()) {
        DocumentQuadCropScreen(
            bitmaps = cropQueue,
            title = currentSideTitle?.let { "调整${it}边缘" } ?: "调整文档边缘",
            onComplete = { corrected ->
                cropQueue = emptyList()
                collected = if (template != null) {
                    val remaining = (requiredSides - collected.size).coerceAtLeast(0)
                    collected + corrected.take(remaining)
                } else {
                    collected + corrected
                }
            },
            onCancel = { cropQueue = emptyList() }
        )
        return
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(template?.let { "扫描${it.title}" } ?: "新建文档扫描", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = onCancel) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "取消")
                    }
                }
            )
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            if (template != null) {
                items(template.sideTitles.size) { idx ->
                    val sideTitle = template.sideTitles[idx]
                    val done = idx < collected.size
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("第 ${idx + 1}/${template.sideTitles.size} 步：$sideTitle", modifier = Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
                        Text(if (done) "已采集" else "待采集", fontSize = 12.sp, color = if (done) Color(0xFF16A34A) else Color.Gray)
                        if (done && idx == collected.lastIndex) {
                            TextButton(onClick = { collected = collected.dropLast(1) }) { Text("重拍", fontSize = 12.sp) }
                        }
                    }
                }
            } else if (collected.isNotEmpty()) {
                item {
                    Text("已采集 ${collected.size} 页", fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(8.dp))
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        collected.forEachIndexed { idx, bmp ->
                            Box(
                                modifier = Modifier
                                    .size(width = 78.dp, height = 104.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .clickable { collected = collected.filterIndexed { i, _ -> i != idx } }
                            ) {
                                Image(bitmap = bmp.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                            }
                        }
                    }
                    Text("提示：点击缩略图可移除该页", fontSize = 11.sp, color = Color.Gray)
                }
            }

            if (canCaptureMore) {
                item {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (currentSideTitle != null) {
                            Text("请采集：$currentSideTitle", color = Color(0xFFF97316), fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                        }
                        Button(
                            onClick = { launchCamera() },
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFF97316)),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(Icons.Default.CameraAlt, contentDescription = null)
                            Spacer(Modifier.width(8.dp))
                            Text("拍照并四角矫正")
                        }
                        OutlinedButton(
                            onClick = { galleryMultiLauncher.launch("image/*") },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(Icons.Default.PhotoLibrary, contentDescription = null)
                            Spacer(Modifier.width(8.dp))
                            Text("从相册导入")
                        }
                    }
                }
            }

            if (isReadyToSave) {
                item {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text("保存到我的文档", fontWeight = FontWeight.Bold)
                        OutlinedTextField(
                            value = title,
                            onValueChange = { title = it },
                            placeholder = { Text(store.defaultTitle(category, template)) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )
                        if (template == null) {
                            Row(
                                modifier = Modifier.horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                DocumentCategory.entries.forEach { cat ->
                                    FilterChip(selected = category == cat, onClick = { category = cat }, label = { Text(cat.title, fontSize = 12.sp) })
                                }
                            }
                        }
                        Button(
                            onClick = {
                                scope.launch {
                                    val doc = store.createDocument(
                                        bitmaps = collected,
                                        title = title,
                                        category = if (template != null) DocumentCategory.ID_CARD else category,
                                        template = template,
                                        ownerUserID = ownerUserID
                                    )
                                    if (doc != null) onSaved(doc.id)
                                }
                            },
                            modifier = Modifier.fillMaxWidth()
                        ) { Text("保存文档", fontWeight = FontWeight.Bold) }
                    }
                }
            }
        }
    }
}
