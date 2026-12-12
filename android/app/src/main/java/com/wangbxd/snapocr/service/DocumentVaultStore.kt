package com.wangbxd.snapocr.service

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import com.wangbxd.snapocr.model.CloudDocumentRow
import com.wangbxd.snapocr.model.DocumentCategory
import com.wangbxd.snapocr.model.DocumentFilterMode
import com.wangbxd.snapocr.model.IDCardTemplate
import com.wangbxd.snapocr.model.ScannedDocument
import com.wangbxd.snapocr.model.ScannedPage
import com.wangbxd.snapocr.model.WatermarkConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

/**
 * Android 端「我的文档」本机库与可选 Supabase 手动云端备份。
 * 隐私原则：默认仅保存在应用私有目录，绝不静默上传。
 */
class DocumentVaultStore private constructor(private val appContext: Context) {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences("snapocr_documents_prefs", Context.MODE_PRIVATE)

    private val rootDir: File = File(appContext.filesDir, "SnapOCRDocuments").apply { mkdirs() }
    private val indexFile: File = File(rootDir, "documents_index.json")

    private val _documents = MutableStateFlow<List<ScannedDocument>>(emptyList())
    val documents: StateFlow<List<ScannedDocument>> = _documents.asStateFlow()

    private val _cloudDocuments = MutableStateFlow<List<CloudDocumentRow>>(emptyList())
    val cloudDocuments: StateFlow<List<CloudDocumentRow>> = _cloudDocuments.asStateFlow()

    private val _isSyncingCloud = MutableStateFlow(false)
    val isSyncingCloud: StateFlow<Boolean> = _isSyncingCloud.asStateFlow()

    private val _cloudStatus = MutableStateFlow<String?>(null)
    val cloudStatus: StateFlow<String?> = _cloudStatus.asStateFlow()

    private val _isLockEnabled = MutableStateFlow(prefs.getBoolean("id_lock_enabled", false))
    val isLockEnabled: StateFlow<Boolean> = _isLockEnabled.asStateFlow()

    private val _isUnlocked = MutableStateFlow(false)
    val isUnlocked: StateFlow<Boolean> = _isUnlocked.asStateFlow()

    init {
        loadIndex()
        _documents.value.filter { it.isOCRPending }.forEach { scheduleOCR(it.id) }
    }

    fun folderFor(docId: String): File = File(rootDir, docId).apply { mkdirs() }

    fun setLockEnabled(enabled: Boolean) {
        prefs.edit().putBoolean("id_lock_enabled", enabled).apply()
        _isLockEnabled.value = enabled
        _isUnlocked.value = enabled
    }

    fun setUnlocked(unlocked: Boolean) {
        _isUnlocked.value = unlocked
    }

    fun requiresUnlock(): Boolean = _isLockEnabled.value && !_isUnlocked.value

    fun clearCloudStatus() {
        _cloudStatus.value = null
    }

    fun visibleDocuments(accountID: String?): List<ScannedDocument> =
        _documents.value
            .filter { it.ownerUserID == null || it.ownerUserID.equals(accountID, ignoreCase = true) }
            .sortedWith(compareByDescending<ScannedDocument> { it.isPinned }.thenByDescending { it.updatedAtMillis })

    fun filteredDocuments(accountID: String?, category: DocumentCategory?, query: String): List<ScannedDocument> {
        val kw = query.trim().lowercase(Locale.getDefault())
        return visibleDocuments(accountID).filter { doc ->
            if (category != null && doc.category != category) return@filter false
            if (kw.isEmpty()) return@filter true
            doc.title.lowercase(Locale.getDefault()).contains(kw) ||
                doc.fullOCRText.lowercase(Locale.getDefault()).contains(kw)
        }
    }

    fun documentById(id: String): ScannedDocument? = _documents.value.firstOrNull { it.id == id }

    fun coverBitmap(docId: String): Bitmap? {
        val file = File(folderFor(docId), "cover.jpg")
        if (!file.exists()) return null
        return BitmapFactory.decodeFile(file.absolutePath)
    }

    suspend fun createDocument(
        bitmaps: List<Bitmap>,
        title: String,
        category: DocumentCategory,
        template: IDCardTemplate?,
        ownerUserID: String?
    ): ScannedDocument? = withContext(Dispatchers.IO) {
        if (bitmaps.isEmpty()) return@withContext null
        val id = UUID.randomUUID().toString().lowercase(Locale.US)
        val folder = folderFor(id)
        val defaultFilter = if (template == null) DocumentFilterMode.ENHANCE else DocumentFilterMode.ORIGINAL
        val pages = bitmaps.mapNotNull { writePage(it, folder, defaultFilter) }
        if (pages.isEmpty()) {
            folder.deleteRecursively()
            return@withContext null
        }
        val now = System.currentTimeMillis()
        val finalTitle = title.trim().ifEmpty { defaultTitle(category, template) }.take(80)
        val doc = ScannedDocument(
            id = id,
            title = finalTitle,
            category = category,
            template = template,
            watermark = if (template != null) WatermarkConfig.defaultForIDCard() else WatermarkConfig(),
            pages = pages,
            createdAtMillis = now,
            updatedAtMillis = now,
            ownerUserID = ownerUserID
        )
        _documents.value = listOf(doc) + _documents.value
        persistIndex()
        refreshCover(doc)
        scheduleOCR(id)
        doc
    }

    fun defaultTitle(category: DocumentCategory, template: IDCardTemplate?): String {
        val fmt = SimpleDateFormat("MM-dd HH:mm", Locale.CHINA)
        val prefix = template?.title ?: category.title
        return "$prefix ${fmt.format(Date())}"
    }

    private fun writePage(bitmap: Bitmap, folder: File, filter: DocumentFilterMode): ScannedPage? {
        val pageId = UUID.randomUUID().toString().lowercase(Locale.US)
        val filename = "page_$pageId.jpg"
        val prepared = DocumentImageProcessor.downscale(bitmap, DocumentImageProcessor.MAX_STORED_DIMENSION)
        return try {
            FileOutputStream(File(folder, filename)).use { out ->
                prepared.compress(Bitmap.CompressFormat.JPEG, 90, out)
            }
            if (prepared !== bitmap) prepared.recycle()
            ScannedPage(id = pageId, imageFilename = filename, filterMode = filter)
        } catch (_: Exception) {
            null
        }
    }

    private fun mutate(id: String, refreshCover: Boolean = false, transform: (ScannedDocument) -> ScannedDocument) {
        val list = _documents.value.toMutableList()
        val idx = list.indexOfFirst { it.id == id }
        if (idx < 0) return
        val updated = transform(list[idx]).copy(updatedAtMillis = System.currentTimeMillis())
        list[idx] = updated
        _documents.value = list
        persistIndex()
        if (refreshCover) {
            scope.launch { refreshCover(updated) }
        }
    }

    fun rename(id: String, newTitle: String) {
        val trimmed = newTitle.trim()
        if (trimmed.isEmpty()) return
        mutate(id) { it.copy(title = trimmed.take(80)) }
    }

    fun setCategory(id: String, category: DocumentCategory) {
        mutate(id) { it.copy(category = category) }
    }

    fun togglePin(id: String) {
        mutate(id) { it.copy(isPinned = !it.isPinned) }
    }

    fun setFilter(id: String, pageId: String, mode: DocumentFilterMode) {
        mutate(id, refreshCover = true) { doc ->
            doc.copy(pages = doc.pages.map { if (it.id == pageId) it.copy(filterMode = mode) else it })
        }
    }

    fun applyFilterToAll(id: String, mode: DocumentFilterMode) {
        mutate(id, refreshCover = true) { doc ->
            doc.copy(pages = doc.pages.map { it.copy(filterMode = mode) })
        }
    }

    fun rotatePage(id: String, pageId: String) {
        mutate(id, refreshCover = true) { doc ->
            doc.copy(pages = doc.pages.map {
                if (it.id == pageId) it.copy(quarterTurns = (it.quarterTurns + 1) % 4, ocrText = null) else it
            })
        }
        scheduleOCR(id)
    }

    fun movePage(id: String, fromIndex: Int, toIndex: Int) {
        mutate(id, refreshCover = true) { doc ->
            if (fromIndex !in doc.pages.indices || toIndex !in doc.pages.indices) return@mutate doc
            val mutable = doc.pages.toMutableList()
            val item = mutable.removeAt(fromIndex)
            mutable.add(toIndex, item)
            doc.copy(pages = mutable)
        }
    }

    fun deletePage(id: String, pageIndex: Int) {
        val doc = documentById(id) ?: return
        if (doc.pages.size <= 1) {
            deleteLocal(id)
            return
        }
        val target = doc.pages.getOrNull(pageIndex) ?: return
        File(folderFor(id), target.imageFilename).delete()
        mutate(id, refreshCover = true) { d ->
            d.copy(pages = d.pages.filterIndexed { i, _ -> i != pageIndex })
        }
    }

    suspend fun addPages(id: String, bitmaps: List<Bitmap>) = withContext(Dispatchers.IO) {
        val doc = documentById(id) ?: return@withContext
        if (doc.template != null) return@withContext
        val folder = folderFor(id)
        val filter = doc.pages.lastOrNull()?.filterMode ?: DocumentFilterMode.ENHANCE
        val newPages = bitmaps.mapNotNull { writePage(it, folder, filter) }
        if (newPages.isEmpty()) return@withContext
        mutate(id) { it.copy(pages = it.pages + newPages) }
        scheduleOCR(id)
    }

    fun setWatermark(id: String, config: WatermarkConfig) {
        mutate(id, refreshCover = true) { it.copy(watermark = config) }
    }

    fun deleteLocal(id: String) {
        File(rootDir, id).deleteRecursively()
        _documents.value = _documents.value.filterNot { it.id == id }
        persistIndex()
    }

    private fun refreshCover(document: ScannedDocument) {
        val folder = folderFor(document.id)
        val bytes = DocumentImageProcessor.makeCoverJpeg(document, folder) ?: return
        runCatching { File(folder, "cover.jpg").writeBytes(bytes) }
    }

    private fun scheduleOCR(docId: String) {
        scope.launch {
            val doc = documentById(docId) ?: return@launch
            val folder = folderFor(docId)
            for (page in doc.pages) {
                if (page.ocrText != null) continue
                val base = DocumentImageProcessor.loadBase(page, folder) ?: continue
                val upright = DocumentImageProcessor.rotate(base, page.quarterTurns)
                if (upright !== base) base.recycle()
                val text = runCatching { TextRecognizerService.recognize(upright).fullText }.getOrDefault("")
                upright.recycle()
                mutate(docId) { current ->
                    current.copy(pages = current.pages.map {
                        if (it.id == page.id && it.quarterTurns == page.quarterTurns) it.copy(ocrText = text) else it
                    })
                }
            }
        }
    }

    // MARK: - Export

    suspend fun exportPDF(document: ScannedDocument): File = withContext(Dispatchers.IO) {
        val exportDir = File(appContext.cacheDir, "exports").apply { mkdirs() }
        val safeName = document.title.replace(Regex("[/\\\\?%*|\"<>:]"), "_").trim().ifEmpty { "SnapOCR文档" }.take(60)
        val outFile = File(exportDir, "$safeName.pdf")
        DocumentImageProcessor.writePDF(document, folderFor(document.id), outFile)
        outFile
    }

    suspend fun saveToGallery(document: ScannedDocument): Int = withContext(Dispatchers.IO) {
        val folder = folderFor(document.id)
        val count = DocumentImageProcessor.outputPageCount(document)
        var saved = 0
        for (i in 0 until count) {
            val bmp = DocumentImageProcessor.renderOutputImage(document, i, folder) ?: continue
            val ok = insertBitmapToGallery(bmp, "${document.title}_${i + 1}.jpg")
            bmp.recycle()
            if (ok) saved++
        }
        saved
    }

    private fun insertBitmapToGallery(bitmap: Bitmap, displayName: String): Boolean {
        return runCatching {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/SnapOCR")
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
            }
            val resolver = appContext.contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return false
            resolver.openOutputStream(uri)?.use { out ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            }
            true
        }.getOrDefault(false)
    }

    // MARK: - Optional Manual Cloud Backup

    fun handleAccountChange(userID: String?) {
        _cloudDocuments.value = _cloudDocuments.value.filter { it.userId.equals(userID, ignoreCase = true) }
        _cloudStatus.value = null
    }

    fun clearCloudReferences(userID: String) {
        _documents.value = _documents.value.map {
            if (it.ownerUserID.equals(userID, ignoreCase = true)) it.copy(cloudPDFPath = null, cloudCoverPath = null) else it
        }
        _cloudDocuments.value = emptyList()
        persistIndex()
    }

    suspend fun refreshCloudDocuments(auth: AuthManager) {
        performCloudAction(auth) { userID ->
            val (code, body) = auth.authorizedSupabaseRequest(
                path = "/rest/v1/snapocr_user_documents?select=id,user_id,title,category,page_count,has_watermark,pdf_path,cover_path,updated_at&user_id=eq.$userID&order=updated_at.desc&limit=200"
            )
            require(code in 200..299) { "云端请求返回 HTTP $code" }
            val arr = JSONArray(body)
            val rows = buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    add(
                        CloudDocumentRow(
                            id = o.optString("id"),
                            userId = o.optString("user_id"),
                            title = o.optString("title"),
                            category = o.optString("category"),
                            pageCount = o.optInt("page_count", 1),
                            hasWatermark = o.optBoolean("has_watermark", false),
                            pdfPath = o.optString("pdf_path"),
                            coverPath = o.optString("cover_path"),
                            updatedAt = o.optString("updated_at")
                        )
                    )
                }
            }
            _cloudDocuments.value = rows
            val map = rows.associateBy { it.id.lowercase(Locale.US) }
            _documents.value = _documents.value.map { doc ->
                if (doc.ownerUserID.equals(userID, ignoreCase = true)) {
                    val row = map[doc.id.lowercase(Locale.US)]
                    doc.copy(cloudPDFPath = row?.pdfPath, cloudCoverPath = row?.coverPath)
                } else doc
            }
            persistIndex()
            "云端共 ${rows.size} 份文档备份。"
        }
    }

    suspend fun uploadToCloud(id: String, auth: AuthManager) {
        performCloudAction(auth) { userID ->
            val doc = documentById(id) ?: error("本机文档缺失")
            val lowerId = id.lowercase(Locale.US)
            val pdfPath = "docs/$userID/$lowerId.pdf"
            val coverPath = "docs/$userID/${lowerId}_cover.jpg"
            val tmpPdf = exportPDF(doc)
            val pdfBytes = tmpPdf.readBytes()
            require(pdfBytes.size <= 10 * 1024 * 1024) { "PDF 超过 10 MB，请删减页数或改用黑白打印滤镜后重试" }
            val coverFile = File(folderFor(id), "cover.jpg")
            val coverBytes = if (coverFile.exists()) coverFile.readBytes()
            else DocumentImageProcessor.makeCoverJpeg(doc, folderFor(id)) ?: error("无法生成缩略图")

            val (c1, _) = auth.authorizedSupabaseRequest(
                path = "/storage/v1/object/user-documents/$pdfPath",
                method = "POST",
                bodyBytes = pdfBytes,
                contentType = "application/pdf",
                extraHeaders = mapOf("x-upsert" to "true")
            )
            require(c1 in 200..299) { "上传 PDF 失败（HTTP $c1）" }

            val (c2, _) = auth.authorizedSupabaseRequest(
                path = "/storage/v1/object/user-documents/$coverPath",
                method = "POST",
                bodyBytes = coverBytes,
                contentType = "image/jpeg",
                extraHeaders = mapOf("x-upsert" to "true")
            )
            require(c2 in 200..299) { "上传封面失败（HTTP $c2）" }

            val iso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }
            val payload = JSONObject()
                .put("id", lowerId)
                .put("user_id", userID)
                .put("title", doc.title.take(80))
                .put("category", doc.category.raw)
                .put("page_count", maxOf(1, DocumentImageProcessor.outputPageCount(doc)))
                .put("ocr_text", doc.fullOCRText.take(20000))
                .put("has_watermark", doc.watermark.enabled)
                .put("pdf_path", pdfPath)
                .put("cover_path", coverPath)
                .put("created_at", iso.format(Date(doc.createdAtMillis)))
                .put("updated_at", iso.format(Date()))

            val (c3, _) = auth.authorizedSupabaseRequest(
                path = "/rest/v1/snapocr_user_documents",
                method = "POST",
                bodyBytes = payload.toString().toByteArray(Charsets.UTF_8),
                contentType = "application/json",
                extraHeaders = mapOf("Prefer" to "resolution=merge-duplicates,return=minimal")
            )
            require(c3 in 200..299) { "写入云端索引失败（HTTP $c3）" }

            mutate(id) { it.copy(ownerUserID = userID, cloudPDFPath = pdfPath, cloudCoverPath = coverPath) }
            "「${doc.title}」已备份到云端。"
        }
    }

    suspend fun deleteCloudCopy(id: String, pdfPath: String, coverPath: String, auth: AuthManager) {
        performCloudAction(auth) { userID ->
            val prefix = "docs/$userID/"
            require(pdfPath.startsWith(prefix) && coverPath.startsWith(prefix)) { "账号已切换，请重试" }
            val body = JSONObject().put("prefixes", JSONArray(listOf(pdfPath, coverPath))).toString()
            val (c1, _) = auth.authorizedSupabaseRequest(
                path = "/storage/v1/object/user-documents",
                method = "DELETE",
                bodyBytes = body.toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            require(c1 in 200..299) { "删除存储文件失败（HTTP $c1）" }
            val (c2, _) = auth.authorizedSupabaseRequest(
                path = "/rest/v1/snapocr_user_documents?id=eq.${id.lowercase(Locale.US)}&user_id=eq.$userID",
                method = "DELETE"
            )
            require(c2 in 200..299) { "删除索引失败（HTTP $c2）" }
            _cloudDocuments.value = _cloudDocuments.value.filterNot { it.id.equals(id, ignoreCase = true) }
            mutate(id) { it.copy(cloudPDFPath = null, cloudCoverPath = null) }
            "已删除云端副本，本机文档保留。"
        }
    }

    suspend fun downloadCloudPDF(row: CloudDocumentRow, auth: AuthManager): File? {
        var outFile: File? = null
        performCloudAction(auth) { userID ->
            require(row.userId.equals(userID, ignoreCase = true)) { "账号已切换，请重试" }
            val (code, bytes) = auth.authorizedSupabaseDownloadBytes("/storage/v1/object/authenticated/user-documents/${row.pdfPath}")
            require(code in 200..299 && bytes.isNotEmpty()) { "下载失败（HTTP $code）" }
            val exportDir = File(appContext.cacheDir, "exports").apply { mkdirs() }
            val safeName = row.title.replace(Regex("[/\\\\?%*|\"<>:]"), "_").trim().ifEmpty { "SnapOCR文档" }.take(60)
            val file = File(exportDir, "$safeName.pdf")
            file.writeBytes(bytes)
            outFile = file
            "已下载云端 PDF。"
        }
        return outFile
    }

    private suspend fun performCloudAction(auth: AuthManager, block: suspend (String) -> String) {
        if (_isSyncingCloud.value) return
        val user = auth.loadCurrentUser()
        if (user == null || !user.isCloudVerified) {
            _cloudStatus.value = "请先登录云端账号。"
            return
        }
        val userID = user.id.lowercase(Locale.US)
        _isSyncingCloud.value = true
        _cloudStatus.value = null
        try {
            val msg = withContext(Dispatchers.IO) { block(userID) }
            _cloudStatus.value = msg
        } catch (e: Exception) {
            _cloudStatus.value = "操作失败：${e.message}"
        } finally {
            _isSyncingCloud.value = false
        }
    }

    private fun loadIndex() {
        if (!indexFile.exists()) return
        runCatching {
            val arr = JSONArray(indexFile.readText(Charsets.UTF_8))
            _documents.value = buildList {
                for (i in 0 until arr.length()) {
                    arr.optJSONObject(i)?.let { add(ScannedDocument.fromJson(it)) }
                }
            }
        }
    }

    private fun persistIndex() {
        runCatching {
            val arr = JSONArray()
            _documents.value.forEach { arr.put(it.toJson()) }
            val tmp = File(rootDir, "documents_index.tmp")
            tmp.writeText(arr.toString(), Charsets.UTF_8)
            tmp.renameTo(indexFile)
        }
    }

    companion object {
        @Volatile
        private var instance: DocumentVaultStore? = null

        fun getInstance(context: Context): DocumentVaultStore =
            instance ?: synchronized(this) {
                instance ?: DocumentVaultStore(context.applicationContext).also { instance = it }
            }
    }
}
