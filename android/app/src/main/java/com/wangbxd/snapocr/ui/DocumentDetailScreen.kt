package com.wangbxd.snapocr.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PictureAsPdf
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.RotateRight
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material.icons.filled.Translate
import androidx.compose.material3.AlertDialog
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.wangbxd.snapocr.model.DocumentCategory
import com.wangbxd.snapocr.model.DocumentFilterMode
import com.wangbxd.snapocr.model.ScannedDocument
import com.wangbxd.snapocr.model.WatermarkColor
import com.wangbxd.snapocr.model.WatermarkConfig
import com.wangbxd.snapocr.model.WatermarkSize
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.DocumentImageProcessor
import com.wangbxd.snapocr.service.DocumentVaultStore
import com.wangbxd.snapocr.service.TextRecognizerService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentDetailScreen(
    documentId: String,
    store: DocumentVaultStore,
    authManager: AuthManager,
    onBack: () -> Unit,
    onForwardToEdit: (Bitmap) -> Unit,
    onForwardToTranslate: (Bitmap) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val documents by store.documents.collectAsState()
    val isSyncingCloud by store.isSyncingCloud.collectAsState()
    val cloudStatus by store.cloudStatus.collectAsState()
    val document = documents.firstOrNull { it.id == documentId }

    if (document == null) {
        LaunchedEffect(Unit) { onBack() }
        return
    }

    var selectedPageIndex by remember { mutableIntStateOf(0) }
    val safePageIndex = selectedPageIndex.coerceIn(0, (document.pages.size - 1).coerceAtLeast(0))
    val activePage = document.pages.getOrNull(safePageIndex)

    var showIDSheetPreview by remember { mutableStateOf(document.template != null) }
    var previewBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var isRendering by remember { mutableStateOf(false) }
    var isExporting by remember { mutableStateOf(false) }

    var showMenu by remember { mutableStateOf(false) }
    var showRenameDialog by remember { mutableStateOf(false) }
    var showWatermarkDialog by remember { mutableStateOf(false) }
    var showPageManagerDialog by remember { mutableStateOf(false) }
    var showOCRDialog by remember { mutableStateOf(false) }
    var showUnwatermarkedUploadDialog by remember { mutableStateOf(false) }
    var showDeleteCloudDialog by remember { mutableStateOf(false) }
    var showDeleteLocalDialog by remember { mutableStateOf(false) }
    var cropQueue by remember { mutableStateOf<List<Bitmap>>(emptyList()) }

    val addPagesGalleryLauncher = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris: List<Uri> ->
        if (uris.isNotEmpty()) {
            scope.launch {
                val loaded = withContext(Dispatchers.IO) {
                    uris.mapNotNull { runCatching { TextRecognizerService.loadUprightBitmap(context, it) }.getOrNull() }
                }
                if (loaded.isNotEmpty()) cropQueue = loaded
            }
        }
    }

    if (cropQueue.isNotEmpty()) {
        DocumentQuadCropScreen(
            bitmaps = cropQueue,
            title = "调整补页边缘",
            onComplete = { corrected ->
                cropQueue = emptyList()
                scope.launch {
                    store.addPages(document.id, corrected)
                    Toast.makeText(context, "已补充 ${corrected.size} 页", Toast.LENGTH_SHORT).show()
                }
            },
            onCancel = { cropQueue = emptyList() }
        )
        return
    }

    LaunchedEffect(
        document.id, document.updatedAtMillis, safePageIndex, showIDSheetPreview,
        activePage?.filterMode, activePage?.quarterTurns, document.watermark
    ) {
        isRendering = true
        val folder = store.folderFor(document.id)
        val bmp = withContext(Dispatchers.Default) {
            if (document.template != null && showIDSheetPreview) {
                DocumentImageProcessor.renderOutputImage(document, 0, folder)
            } else if (activePage != null) {
                val base = DocumentImageProcessor.loadBase(activePage, folder) ?: return@withContext null
                val rendered = DocumentImageProcessor.renderPage(base, activePage)
                if (rendered !== base) base.recycle()
                val out = DocumentImageProcessor.applyWatermark(rendered, document.watermark)
                if (out !== rendered) rendered.recycle()
                out
            } else null
        }
        previewBitmap = bmp
        isRendering = false
    }

    fun sharePDF() {
        isExporting = true
        scope.launch {
            runCatching { store.exportPDF(document) }
                .onSuccess { file ->
                    isExporting = false
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                    val intent = Intent(Intent.ACTION_SEND).apply {
                        type = "application/pdf"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    context.startActivity(Intent.createChooser(intent, "分享 PDF 文档"))
                }
                .onFailure {
                    isExporting = false
                    Toast.makeText(context, "导出 PDF 失败：${it.message}", Toast.LENGTH_SHORT).show()
                }
        }
    }

    fun forwardCurrentPage(forTranslation: Boolean) {
        val page = activePage ?: return
        scope.launch {
            val bmp = withContext(Dispatchers.Default) {
                val base = DocumentImageProcessor.loadBase(page, store.folderFor(document.id)) ?: return@withContext null
                val rendered = DocumentImageProcessor.renderPage(base, page)
                if (rendered !== base) base.recycle()
                rendered
            }
            if (bmp == null) {
                Toast.makeText(context, "无法读取当前页面图像", Toast.LENGTH_SHORT).show()
            } else if (forTranslation) {
                onForwardToTranslate(bmp)
            } else {
                onForwardToEdit(bmp)
            }
        }
    }

    val isCloudLoggedIn = authManager.loadCurrentUser()?.isCloudVerified == true

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(document.title, maxLines = 1, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                actions = {
                    IconButton(onClick = { sharePDF() }, enabled = !isExporting) {
                        Icon(Icons.Default.Share, contentDescription = "分享 PDF")
                    }
                    Box {
                        IconButton(onClick = { showMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "更多")
                        }
                        DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                            DropdownMenuItem(
                                text = { Text("重命名") },
                                leadingIcon = { Icon(Icons.Default.Edit, null) },
                                onClick = { showMenu = false; showRenameDialog = true }
                            )
                            DropdownMenuItem(
                                text = { Text(if (document.isPinned) "取消置顶" else "置顶文档") },
                                leadingIcon = { Icon(Icons.Default.PushPin, null) },
                                onClick = { showMenu = false; store.togglePin(document.id) }
                            )
                            if (document.template == null) {
                                DropdownMenuItem(
                                    text = { Text("页面排序与管理") },
                                    onClick = { showMenu = false; showPageManagerDialog = true }
                                )
                            }
                            if (isCloudLoggedIn) {
                                if (document.isSyncedToCloud) {
                                    DropdownMenuItem(
                                        text = { Text("删除云端副本（保留本机）") },
                                        leadingIcon = { Icon(Icons.Default.CloudOff, null) },
                                        onClick = { showMenu = false; showDeleteCloudDialog = true }
                                    )
                                } else {
                                    DropdownMenuItem(
                                        text = { Text("手动备份到云端") },
                                        leadingIcon = { Icon(Icons.Default.CloudUpload, null) },
                                        onClick = {
                                            showMenu = false
                                            if (document.isIDDocument && !document.watermark.enabled) {
                                                showUnwatermarkedUploadDialog = true
                                            } else {
                                                scope.launch { store.uploadToCloud(document.id, authManager) }
                                            }
                                        }
                                    )
                                }
                            }
                            DropdownMenuItem(
                                text = { Text("删除本机文档", color = Color(0xFFDC2626)) },
                                leadingIcon = { Icon(Icons.Default.Delete, null, tint = Color(0xFFDC2626)) },
                                onClick = { showMenu = false; showDeleteLocalDialog = true }
                            )
                        }
                    }
                }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
        ) {
            if (document.template != null) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FilterChip(
                        selected = showIDSheetPreview,
                        onClick = { showIDSheetPreview = true },
                        label = { Text("A4 1:1 拼版") },
                        modifier = Modifier.weight(1f)
                    )
                    FilterChip(
                        selected = !showIDSheetPreview,
                        onClick = { showIDSheetPreview = false },
                        label = { Text("单面原件") },
                        modifier = Modifier.weight(1f)
                    )
                }
            }

            if (cloudStatus != null) {
                Text(
                    cloudStatus ?: "",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                )
            }

            // 预览画布
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .background(Color(0xFFF1F5F9))
                    .padding(14.dp),
                contentAlignment = Alignment.Center
            ) {
                val bmp = previewBitmap
                if (bmp != null) {
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = null,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize()
                    )
                }
                if (isRendering || isExporting || isSyncingCloud) {
                    CircularProgressIndicator(color = Color(0xFFF97316))
                }
            }

            // 多页切换条
            if (document.pages.size > 1 && !(document.template != null && showIDSheetPreview)) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    document.pages.forEachIndexed { idx, _ ->
                        val label = document.template?.sideTitles?.getOrNull(idx) ?: "第 ${idx + 1} 页"
                        FilterChip(
                            selected = idx == safePageIndex,
                            onClick = { selectedPageIndex = idx },
                            label = { Text(label, fontSize = 12.sp) }
                        )
                    }
                    if (document.template == null) {
                        OutlinedButton(onClick = { addPagesGalleryLauncher.launch("image/*") }) {
                            Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("补页", fontSize = 12.sp)
                        }
                    }
                }
            }

            // 滤镜条
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                DocumentFilterMode.entries.forEach { mode ->
                    FilterChip(
                        selected = activePage?.filterMode == mode,
                        onClick = {
                            val page = activePage ?: return@FilterChip
                            if (document.template != null && showIDSheetPreview) {
                                store.applyFilterToAll(document.id, mode)
                            } else {
                                store.setFilter(document.id, page.id, mode)
                            }
                        },
                        label = { Text(mode.title, fontSize = 12.sp) }
                    )
                }
                if (document.pages.size > 1 && activePage != null) {
                    TextButton(onClick = {
                        store.applyFilterToAll(document.id, activePage.filterMode)
                        Toast.makeText(context, "已应用到全部 ${document.pages.size} 页", Toast.LENGTH_SHORT).show()
                    }) {
                        Text("应用全部页", fontSize = 12.sp)
                    }
                }
            }

            HorizontalDivider()

            // 底部主操作栏
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                if (activePage != null) {
                    DetailActionButton("旋转90°", Icons.Default.RotateRight) {
                        store.rotatePage(document.id, activePage.id)
                    }
                }
                DetailActionButton(
                    if (document.watermark.enabled) "水印已开" else "防盗水印",
                    Icons.Default.Shield,
                    tint = if (document.watermark.enabled) Color(0xFFF97316) else MaterialTheme.colorScheme.onSurface
                ) { showWatermarkDialog = true }
                DetailActionButton("提取文字", Icons.Default.TextFields) { showOCRDialog = true }
                DetailActionButton("导出PDF", Icons.Default.PictureAsPdf, tint = Color(0xFF4F46E5)) { sharePDF() }
                DetailActionButton("存相册", Icons.Default.Download) {
                    scope.launch {
                        val saved = store.saveToGallery(document)
                        Toast.makeText(context, "已保存 $saved 张图片到系统相册", Toast.LENGTH_SHORT).show()
                    }
                }
                DetailActionButton("原位改字", Icons.Default.AutoAwesome, tint = Color(0xFF7C3AED)) {
                    forwardCurrentPage(false)
                }
                DetailActionButton("全图翻译", Icons.Default.Translate, tint = Color(0xFFDB2777)) {
                    forwardCurrentPage(true)
                }
            }
        }
    }

    if (showRenameDialog) {
        var draft by remember { mutableStateOf(document.title) }
        var cat by remember { mutableStateOf(document.category) }
        AlertDialog(
            onDismissRequest = { showRenameDialog = false },
            title = { Text("编辑文档信息") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        value = draft,
                        onValueChange = { draft = it },
                        label = { Text("文档名称") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        DocumentCategory.entries.forEach { c ->
                            FilterChip(selected = cat == c, onClick = { cat = c }, label = { Text(c.title, fontSize = 12.sp) })
                        }
                    }
                }
            },
            confirmButton = {
                Button(onClick = {
                    store.rename(document.id, draft)
                    store.setCategory(document.id, cat)
                    showRenameDialog = false
                }) { Text("保存") }
            },
            dismissButton = { TextButton(onClick = { showRenameDialog = false }) { Text("取消") } }
        )
    }

    if (showWatermarkDialog) {
        WatermarkEditorDialog(
            initial = document.watermark,
            onDismiss = { showWatermarkDialog = false },
            onApply = { updated ->
                store.setWatermark(document.id, updated)
                showWatermarkDialog = false
            }
        )
    }

    if (showPageManagerDialog) {
        AlertDialog(
            onDismissRequest = { showPageManagerDialog = false },
            title = { Text("页面排序与管理（共 ${document.pages.size} 页）") },
            text = {
                LazyColumn(modifier = Modifier.height(300.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    itemsIndexed(document.pages) { idx, page ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("第 ${idx + 1} 页 · ${page.filterMode.title}", modifier = Modifier.weight(1f), fontSize = 13.sp)
                            IconButton(onClick = { store.movePage(document.id, idx, idx - 1) }, enabled = idx > 0) {
                                Icon(Icons.Default.KeyboardArrowUp, contentDescription = "上移")
                            }
                            IconButton(onClick = { store.movePage(document.id, idx, idx + 1) }, enabled = idx < document.pages.lastIndex) {
                                Icon(Icons.Default.KeyboardArrowDown, contentDescription = "下移")
                            }
                            IconButton(onClick = { store.deletePage(document.id, idx) }) {
                                Icon(Icons.Default.Delete, contentDescription = "删除", tint = Color(0xFFDC2626))
                            }
                        }
                    }
                }
            },
            confirmButton = { Button(onClick = { showPageManagerDialog = false }) { Text("完成") } }
        )
    }

    if (showOCRDialog) {
        val idNumbers = remember(document.fullOCRText) { document.detectedIDNumbers() }
        AlertDialog(
            onDismissRequest = { showOCRDialog = false },
            title = { Text("文字与证件信息") },
            text = {
                Column(
                    modifier = Modifier.verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    if (idNumbers.isNotEmpty()) {
                        Text("识别到的证件号", fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                        idNumbers.forEach { num ->
                            val masked = if (num.length == 18) "${num.take(6)}********${num.takeLast(4)}" else num
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(horizontal = 10.dp, vertical = 6.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(masked, modifier = Modifier.weight(1f), fontSize = 13.sp)
                                TextButton(onClick = {
                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                                    cm.setPrimaryClip(ClipData.newPlainText("id", num))
                                    Toast.makeText(context, "已复制完整证件号", Toast.LENGTH_SHORT).show()
                                }) { Text("复制原号", fontSize = 12.sp) }
                            }
                        }
                    }
                    Text("OCR 全文", fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                    Text(
                        when {
                            document.isOCRPending && document.fullOCRText.isBlank() -> "正在后台离线识别文字..."
                            document.fullOCRText.isBlank() -> "未识别到文字。"
                            else -> document.fullOCRText
                        },
                        fontSize = 13.sp
                    )
                }
            },
            confirmButton = {
                if (document.fullOCRText.isNotBlank()) {
                    Button(onClick = {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        cm.setPrimaryClip(ClipData.newPlainText("ocr", document.fullOCRText))
                        Toast.makeText(context, "已复制全部文字", Toast.LENGTH_SHORT).show()
                    }) { Text("复制全文") }
                }
            },
            dismissButton = { TextButton(onClick = { showOCRDialog = false }) { Text("关闭") } }
        )
    }

    if (showUnwatermarkedUploadDialog) {
        AlertDialog(
            onDismissRequest = { showUnwatermarkedUploadDialog = false },
            title = { Text("敏感证件云端备份提醒") },
            text = { Text("该文档属于证件分类且未开启防盗用水印。建议仅保留在本机沙盒，或先添加斜向水印后再备份至云端。") },
            confirmButton = {
                Button(onClick = {
                    showUnwatermarkedUploadDialog = false
                    showWatermarkDialog = true
                }) { Text("先去加水印") }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = {
                        showUnwatermarkedUploadDialog = false
                        scope.launch { store.uploadToCloud(document.id, authManager) }
                    }) { Text("仍然上传", color = Color(0xFFDC2626)) }
                    TextButton(onClick = { showUnwatermarkedUploadDialog = false }) { Text("取消") }
                }
            }
        )
    }

    if (showDeleteCloudDialog) {
        AlertDialog(
            onDismissRequest = { showDeleteCloudDialog = false },
            title = { Text("删除云端副本？") },
            text = { Text("仅删除云端 PDF 与封面，本机原件保留。") },
            confirmButton = {
                Button(onClick = {
                    showDeleteCloudDialog = false
                    val pdf = document.cloudPDFPath; val cover = document.cloudCoverPath
                    if (!pdf.isNullOrBlank() && !cover.isNullOrBlank()) {
                        scope.launch { store.deleteCloudCopy(document.id, pdf, cover, authManager) }
                    }
                }) { Text("删除云端副本") }
            },
            dismissButton = { TextButton(onClick = { showDeleteCloudDialog = false }) { Text("取消") } }
        )
    }

    if (showDeleteLocalDialog) {
        AlertDialog(
            onDismissRequest = { showDeleteLocalDialog = false },
            title = { Text("删除本机文档？") },
            text = { Text("删除后本机扫描原件无法恢复。") },
            confirmButton = {
                Button(onClick = {
                    showDeleteLocalDialog = false
                    store.deleteLocal(document.id)
                    onBack()
                }) { Text("删除") }
            },
            dismissButton = { TextButton(onClick = { showDeleteLocalDialog = false }) { Text("取消") } }
        )
    }
}

@Composable
private fun DetailActionButton(
    label: String,
    icon: ImageVector,
    tint: Color = MaterialTheme.colorScheme.onSurface,
    onClick: () -> Unit
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 6.dp, vertical = 4.dp)
    ) {
        Icon(icon, contentDescription = label, tint = tint, modifier = Modifier.size(22.dp))
        Spacer(Modifier.height(3.dp))
        Text(label, fontSize = 11.sp, color = tint)
    }
}

@Composable
private fun WatermarkEditorDialog(
    initial: WatermarkConfig,
    onDismiss: () -> Unit,
    onApply: (WatermarkConfig) -> Unit
) {
    var config by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("防盗用安全水印") },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("开启斜向平铺水印", fontSize = 14.sp)
                    Switch(checked = config.enabled, onCheckedChange = { config = config.copy(enabled = it) })
                }
                if (config.enabled) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("自动附带当日日期", fontSize = 13.sp)
                        Switch(checked = config.appendDate, onCheckedChange = { config = config.copy(appendDate = it) })
                    }
                    OutlinedTextField(
                        value = config.text,
                        onValueChange = { config = config.copy(text = it) },
                        label = { Text("水印用途文案") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    WatermarkConfig.PRESETS.forEach { preset ->
                        Text(
                            preset,
                            fontSize = 12.sp,
                            color = if (config.text == preset) Color(0xFFF97316) else MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(6.dp))
                                .clickable { config = config.copy(text = preset) }
                                .padding(vertical = 4.dp)
                        )
                    }
                    Text("透明度：${(config.opacity * 100).toInt()}%", fontSize = 12.sp)
                    Slider(value = config.opacity, onValueChange = { config = config.copy(opacity = it) }, valueRange = 0.12f..0.45f)

                    Text("倾斜角度：${config.angleDegrees.toInt()}°", fontSize = 12.sp)
                    Slider(value = config.angleDegrees, onValueChange = { config = config.copy(angleDegrees = it) }, valueRange = -60f..60f)

                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        WatermarkSize.entries.forEach { size ->
                            FilterChip(selected = config.size == size, onClick = { config = config.copy(size = size) }, label = { Text(size.title, fontSize = 12.sp) })
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        WatermarkColor.entries.forEach { c ->
                            FilterChip(selected = config.color == c, onClick = { config = config.copy(color = c) }, label = { Text(c.title, fontSize = 12.sp) })
                        }
                    }
                }
            }
        },
        confirmButton = { Button(onClick = { onApply(config) }) { Text("应用") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}
