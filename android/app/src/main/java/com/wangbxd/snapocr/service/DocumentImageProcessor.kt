package com.wangbxd.snapocr.service

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import com.wangbxd.snapocr.model.DocumentFilterMode
import com.wangbxd.snapocr.model.IDCardTemplate
import com.wangbxd.snapocr.model.NormalizedQuad
import com.wangbxd.snapocr.model.ScannedDocument
import com.wangbxd.snapocr.model.ScannedPage
import com.wangbxd.snapocr.model.WatermarkConfig
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 纯本地离线文档扫描图像管线（零 GMS 依赖）：
 * 四点透视矫正、4 种非破坏性滤镜、证件 A4 1:1 拼版、斜向平铺水印、标准 A4 多页 PDF。
 */
object DocumentImageProcessor {
    const val MAX_STORED_DIMENSION = 2480
    private const val ID_SHEET_DPI = 200f
    private const val A4_WIDTH_MM = 210f
    private const val A4_HEIGHT_MM = 297f
    private const val A4_WIDTH_PT = 595
    private const val A4_HEIGHT_PT = 842

    /** 四点透视矫正为标准正矩形，输出长边限制在 [MAX_STORED_DIMENSION] 以内。 */
    fun perspectiveCorrect(source: Bitmap, quad: NormalizedQuad): Bitmap {
        if (quad == NormalizedQuad.FULL) {
            return downscale(source, MAX_STORED_DIMENSION)
        }
        val w = source.width.toFloat()
        val h = source.height.toFloat()
        val tlx = quad.topLeftX * w
        val tly = quad.topLeftY * h
        val trx = quad.topRightX * w
        val tryY = quad.topRightY * h
        val brx = quad.bottomRightX * w
        val bry = quad.bottomRightY * h
        val blx = quad.bottomLeftX * w
        val bly = quad.bottomLeftY * h

        val topW = hypot((trx - tlx).toDouble(), (tryY - tly).toDouble()).toFloat()
        val bottomW = hypot((brx - blx).toDouble(), (bry - bly).toDouble()).toFloat()
        val leftH = hypot((blx - tlx).toDouble(), (bly - tly).toDouble()).toFloat()
        val rightH = hypot((brx - trx).toDouble(), (bry - tryY).toDouble()).toFloat()

        var outW = max(topW, bottomW).roundToInt().coerceAtLeast(64)
        var outH = max(leftH, rightH).roundToInt().coerceAtLeast(64)
        val maxSide = max(outW, outH)
        if (maxSide > MAX_STORED_DIMENSION) {
            val scale = MAX_STORED_DIMENSION.toFloat() / maxSide
            outW = (outW * scale).roundToInt().coerceAtLeast(64)
            outH = (outH * scale).roundToInt().coerceAtLeast(64)
        }

        val src = floatArrayOf(tlx, tly, trx, tryY, brx, bry, blx, bly)
        val dst = floatArrayOf(0f, 0f, outW.toFloat(), 0f, outW.toFloat(), outH.toFloat(), 0f, outH.toFloat())
        val matrix = Matrix()
        if (!matrix.setPolyToPoly(src, 0, dst, 0, 4)) {
            return downscale(source, MAX_STORED_DIMENSION)
        }

        val output = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        canvas.drawColor(Color.WHITE)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        canvas.drawBitmap(source, matrix, paint)
        return output
    }

    fun downscale(bitmap: Bitmap, maxDimension: Int): Bitmap {
        val maxSide = max(bitmap.width, bitmap.height)
        if (maxSide <= maxDimension) return bitmap
        val ratio = maxDimension.toFloat() / maxSide
        val newW = (bitmap.width * ratio).roundToInt().coerceAtLeast(1)
        val newH = (bitmap.height * ratio).roundToInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(bitmap, newW, newH, true)
    }

    fun rotate(bitmap: Bitmap, quarterTurns: Int): Bitmap {
        val turns = ((quarterTurns % 4) + 4) % 4
        if (turns == 0) return bitmap
        val matrix = Matrix().apply { postRotate(turns * 90f) }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    fun applyFilter(mode: DocumentFilterMode, source: Bitmap): Bitmap {
        if (mode == DocumentFilterMode.ORIGINAL) return source
        val docParams = AgentPolicyStore.latestDocParams()
        val output = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        val cm = ColorMatrix()
        when (mode) {
            DocumentFilterMode.ORIGINAL -> return source
            DocumentFilterMode.ENHANCE -> {
                val contrast = (docParams.enhanceContrast.toFloat() * 1.05f).coerceIn(1.0f, 1.6f)
                val brightness = (docParams.enhanceEv.toFloat() * 72f).coerceIn(-12f, 45f)
                val translate = (-0.5f * contrast + 0.5f) * 255f + brightness
                cm.set(
                    floatArrayOf(
                        contrast, 0f, 0f, 0f, translate,
                        0f, contrast, 0f, 0f, translate,
                        0f, 0f, contrast, 0f, translate,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
            }
            DocumentFilterMode.BLACK_AND_WHITE -> {
                val gray = ColorMatrix().apply { setSaturation(0f) }
                val contrast = docParams.bwContrast.toFloat().coerceIn(1.4f, 2.8f)
                val brightness = (docParams.bwBrightness.toFloat() * 240f).coerceIn(-25f, 75f)
                val translate = (-0.5f * contrast + 0.5f) * 255f + brightness
                val highContrast = ColorMatrix(
                    floatArrayOf(
                        contrast, 0f, 0f, 0f, translate,
                        0f, contrast, 0f, 0f, translate,
                        0f, 0f, contrast, 0f, translate,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
                cm.setConcat(highContrast, gray)
            }
            DocumentFilterMode.GRAYSCALE -> {
                val gray = ColorMatrix().apply { setSaturation(0f) }
                val contrast = 1.10f
                val translate = (-0.5f * contrast + 0.5f) * 255f + 8f
                val mild = ColorMatrix(
                    floatArrayOf(
                        contrast, 0f, 0f, 0f, translate,
                        0f, contrast, 0f, 0f, translate,
                        0f, 0f, contrast, 0f, translate,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
                cm.setConcat(mild, gray)
            }
        }
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
            colorFilter = ColorMatrixColorFilter(cm)
        }
        canvas.drawBitmap(source, 0f, 0f, paint)
        return output
    }

    /** V0.8.4: 本机离线文档画质校验（拉普拉斯模糊方差 + 暗度 + 过曝比例），阈值由 DocScanPolicyParams 驱动。 */
    fun assessQuality(bitmap: Bitmap, params: DocScanPolicyParams = AgentPolicyStore.latestDocParams()): String? {
        val sample = downscale(bitmap, 240)
        val w = sample.width
        val h = sample.height
        if (w < 4 || h < 4) return null
        val px = IntArray(w * h)
        sample.getPixels(px, 0, w, 0, 0, w, h)
        if (sample !== bitmap) sample.recycle()

        val gray = DoubleArray(w * h)
        var sum = 0.0
        var brightCount = 0
        var darkCount = 0
        for (i in px.indices) {
            val c = px[i]
            val v = 0.299 * ((c ushr 16) and 255) + 0.587 * ((c ushr 8) and 255) + 0.114 * (c and 255)
            gray[i] = v
            sum += v
            if (v > 246.0) brightCount++
            if (v < 25.0) darkCount++
        }
        var lapSum = 0.0
        var lapSqSum = 0.0
        for (y in 1 until h - 1) {
            val row = y * w
            for (x in 1 until w - 1) {
                val lap = 4.0 * gray[row + x] - gray[row + x - 1] - gray[row + x + 1] -
                    gray[(y - 1) * w + x] - gray[(y + 1) * w + x]
                lapSum += lap
                lapSqSum += lap * lap
            }
        }
        val inner = ((w - 2) * (h - 2)).coerceAtLeast(1).toDouble()
        val meanLap = lapSum / inner
        val lapVar = (lapSqSum / inner - meanLap * meanLap).coerceAtLeast(0.0)
        val total = (w * h).coerceAtLeast(1).toDouble()
        val meanBright = sum / total
        val overRatio = brightCount / total
        val underRatio = darkCount / total

        val issues = mutableListOf<String>()
        if (lapVar < params.blurLaplacianThreshold) issues.add("画面偏模糊/可能失焦")
        if (overRatio > params.overexposedRatioThreshold && meanBright > 215.0) issues.add("存在明显反光/过曝")
        if (underRatio > 0.55 || meanBright < params.darkLumaThreshold) issues.add("光线偏暗")
        return if (issues.isEmpty()) null else issues.joinToString("、")
    }

    fun renderPage(base: Bitmap, page: ScannedPage): Bitmap {
        val rotated = rotate(base, page.quarterTurns)
        val filtered = applyFilter(page.filterMode, rotated)
        if (rotated !== base && rotated !== filtered) rotated.recycle()
        return filtered
    }

    fun drawWatermark(canvas: Canvas, width: Float, height: Float, config: WatermarkConfig) {
        if (!config.enabled || width <= 0f || height <= 0f) return
        val text = config.renderedText()
        val fontSize = max(14f, width * config.size.widthRatio)
        val (r, g, b) = config.color.rgb
        val alpha = (config.opacity.coerceIn(0.05f, 0.6f) * 255f).roundToInt()
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(alpha, r, g, b)
            textSize = fontSize
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val textWidth = paint.measureText(text)
        val stepX = textWidth + fontSize * 2.5f
        val stepY = fontSize * 4.2f
        val half = hypot(width.toDouble(), height.toDouble()).toFloat() / 2f

        canvas.save()
        canvas.clipRect(0f, 0f, width, height)
        canvas.translate(width / 2f, height / 2f)
        canvas.rotate(config.angleDegrees)
        var row = 0
        var y = -half
        while (y < half) {
            var x = -half - if (row % 2 == 0) 0f else stepX / 2f
            while (x < half) {
                canvas.drawText(text, x, y, paint)
                x += stepX
            }
            y += stepY
            row++
        }
        canvas.restore()
    }

    fun applyWatermark(source: Bitmap, config: WatermarkConfig): Bitmap {
        if (!config.enabled) return source
        val copy = source.copy(Bitmap.Config.ARGB_8888, true)
        drawWatermark(Canvas(copy), copy.width.toFloat(), copy.height.toFloat(), config)
        return copy
    }

    /** 严格按真实毫米尺寸将证件 1:1 拼合到标准 A4 画布。 */
    fun composeIDSheet(sides: List<Bitmap>, template: IDCardTemplate, watermark: WatermarkConfig): Bitmap {
        val pxPerMM = ID_SHEET_DPI / 25.4f
        val canvasW = (A4_WIDTH_MM * pxPerMM).roundToInt()
        val canvasH = (A4_HEIGHT_MM * pxPerMM).roundToInt()
        val sheet = Bitmap.createBitmap(canvasW, canvasH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(sheet)
        canvas.drawColor(Color.WHITE)

        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = Color.rgb(210, 210, 210)
            strokeWidth = max(1f, pxPerMM * 0.15f)
        }

        val wMM = template.widthMM
        val hMM = template.heightMM
        if (wMM == null || hMM == null) {
            val margin = 15f * pxPerMM
            val target = RectF(margin, margin, canvasW - margin, canvasH - margin)
            sides.firstOrNull()?.let { side ->
                canvas.drawBitmap(side, null, aspectFit(side.width.toFloat(), side.height.toFloat(), target), paint)
            }
        } else {
            val cardW = wMM * pxPerMM
            val cardH = hMM * pxPerMM
            val gap = 20f * pxPerMM
            val count = max(sides.size, 1)
            val totalH = count * cardH + (count - 1) * gap
            val startTop = (canvasH - totalH) / 2f
            val left = (canvasW - cardW) / 2f
            val radius = template.cornerRadiusMM * pxPerMM

            sides.forEachIndexed { index, rawSide ->
                val top = startTop + index * (cardH + gap)
                val slot = RectF(left, top, left + cardW, top + cardH)
                val needsRotate = (slot.width() > slot.height()) != (rawSide.width > rawSide.height)
                val card = if (needsRotate) rotate(rawSide, 1) else rawSide
                val clipPath = Path().apply { addRoundRect(slot, radius, radius, Path.Direction.CW) }
                canvas.save()
                canvas.clipPath(clipPath)
                canvas.drawBitmap(card, null, aspectFill(card.width.toFloat(), card.height.toFloat(), slot), paint)
                canvas.restore()
                canvas.drawPath(clipPath, borderPaint)
                if (card !== rawSide) card.recycle()
            }
        }

        drawWatermark(canvas, canvasW.toFloat(), canvasH.toFloat(), watermark)
        return sheet
    }

    fun outputPageCount(document: ScannedDocument): Int =
        if (document.template == null) document.pages.size else if (document.pages.isEmpty()) 0 else 1

    fun loadBase(page: ScannedPage, folder: File): Bitmap? {
        val file = File(folder, page.imageFilename)
        if (!file.exists()) return null
        return BitmapFactory.decodeFile(file.absolutePath)
    }

    fun renderOutputImage(document: ScannedDocument, index: Int, folder: File): Bitmap? {
        val template = document.template
        if (template != null) {
            val sides = document.pages.mapNotNull { page ->
                val base = loadBase(page, folder) ?: return@mapNotNull null
                val rendered = renderPage(base, page)
                if (rendered !== base) base.recycle()
                rendered
            }
            if (sides.isEmpty()) return null
            val sheet = composeIDSheet(sides, template, document.watermark)
            sides.forEach { it.recycle() }
            return sheet
        }
        val page = document.pages.getOrNull(index) ?: return null
        val base = loadBase(page, folder) ?: return null
        val rendered = renderPage(base, page)
        if (rendered !== base) base.recycle()
        val withWatermark = applyWatermark(rendered, document.watermark)
        if (withWatermark !== rendered) rendered.recycle()
        return withWatermark
    }

    /** 逐页生成标准 A4 PDF，并立即回收每页 Bitmap 防 OOM。 */
    fun writePDF(document: ScannedDocument, folder: File, targetFile: File) {
        val pdf = PdfDocument()
        val isSheet = document.template != null
        val count = outputPageCount(document)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        try {
            for (i in 0 until count) {
                val bmp = renderOutputImage(document, i, folder) ?: continue
                val pageInfo = PdfDocument.PageInfo.Builder(A4_WIDTH_PT, A4_HEIGHT_PT, i + 1).create()
                val pdfPage = pdf.startPage(pageInfo)
                val target = if (isSheet) {
                    RectF(0f, 0f, A4_WIDTH_PT.toFloat(), A4_HEIGHT_PT.toFloat())
                } else {
                    RectF(18f, 18f, A4_WIDTH_PT - 18f, A4_HEIGHT_PT - 18f)
                }
                val fitted = aspectFit(bmp.width.toFloat(), bmp.height.toFloat(), target)
                // 适度缩放控制 PDF 体积，避免超 10 MB 限制。
                val compact = downscale(bmp, 1654)
                pdfPage.canvas.drawColor(Color.WHITE)
                pdfPage.canvas.drawBitmap(compact, Rect(0, 0, compact.width, compact.height), fitted, paint)
                pdf.finishPage(pdfPage)
                if (compact !== bmp) compact.recycle()
                bmp.recycle()
            }
            targetFile.parentFile?.mkdirs()
            FileOutputStream(targetFile).use { pdf.writeTo(it) }
        } finally {
            pdf.close()
        }
    }

    fun makeCoverJpeg(document: ScannedDocument, folder: File): ByteArray? {
        val bmp = renderOutputImage(document, 0, folder) ?: return null
        val thumb = downscale(bmp, 480)
        val out = ByteArrayOutputStream()
        thumb.compress(Bitmap.CompressFormat.JPEG, 80, out)
        if (thumb !== bmp) thumb.recycle()
        bmp.recycle()
        return out.toByteArray()
    }

    private fun aspectFit(srcW: Float, srcH: Float, dst: RectF): RectF {
        if (srcW <= 0f || srcH <= 0f) return dst
        val scale = min(dst.width() / srcW, dst.height() / srcH)
        val w = srcW * scale
        val h = srcH * scale
        val left = dst.centerX() - w / 2f
        val top = dst.centerY() - h / 2f
        return RectF(left, top, left + w, top + h)
    }

    private fun aspectFill(srcW: Float, srcH: Float, dst: RectF): RectF {
        if (srcW <= 0f || srcH <= 0f) return dst
        val scale = max(dst.width() / srcW, dst.height() / srcH)
        val w = srcW * scale
        val h = srcH * scale
        val left = dst.centerX() - w / 2f
        val top = dst.centerY() - h / 2f
        return RectF(left, top, left + w, top + h)
    }
}
