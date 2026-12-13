package com.wangbxd.snapocr.service

import android.graphics.*
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

internal enum class PhotoTool(val label: String, val masked: Boolean = false) {
    ADJUST("调整"), REMOVE("消除", true), REPLACE("替换", true),
    BACKGROUND("换背景", true), GLOBAL("整图精修")
}

internal data class PhotoStroke(val points: List<PointF>, val width: Float, val pen: Int)
internal data class PhotoSelection(val tint: Bitmap, val area: Rect)

internal object PhotoEditAgent {
    fun models(provider: AIProviderKind): List<String> = when (provider) {
        AIProviderKind.OPENAI -> listOf("gpt-image-1.5", "gpt-image-1")
        AIProviderKind.WANX -> listOf("wanx2.1-imageedit")
        else -> emptyList()
    }

    fun colors(brightness: Float, contrast: Float, saturation: Float): ColorMatrix {
        val shift = (1f - contrast) * 127.5f + brightness * 255
        val matrix = ColorMatrix().apply { setSaturation(saturation) }
        matrix.postConcat(ColorMatrix(floatArrayOf(
            contrast, 0f, 0f, 0f, shift,
            0f, contrast, 0f, 0f, shift,
            0f, 0f, contrast, 0f, shift,
            0f, 0f, 0f, 1f, 0f
        )))
        return matrix
    }

    fun adjust(source: Bitmap, matrix: ColorMatrix): Bitmap {
        val output = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        Canvas(output).drawBitmap(source, 0f, 0f, Paint().apply { colorFilter = ColorMatrixColorFilter(matrix) })
        return output
    }

    fun selection(source: Bitmap, strokes: List<PhotoStroke>, inverse: Boolean): PhotoSelection? {
        if (strokes.isEmpty()) return null
        val w = source.width
        val h = source.height
        val mask = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(mask)
        val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(255, 35, 98)
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        if (inverse) canvas.drawColor(brush.color)
        for (stroke in strokes) {
            val first = stroke.points.first()
            val lasso = stroke.pen == 2 && stroke.points.size >= 3
            brush.xfermode = if ((stroke.pen == 1) != inverse) PorterDuffXfermode(PorterDuff.Mode.CLEAR) else null
            brush.strokeWidth = min(w, h) * stroke.width
            if (stroke.points.all { it == first }) {
                brush.style = Paint.Style.FILL
                canvas.drawCircle(first.x*w, first.y*h, brush.strokeWidth/2, brush)
            } else {
                brush.style = if (lasso) Paint.Style.FILL else Paint.Style.STROKE
                val path = Path()
                path.moveTo(first.x*w, first.y*h)
                stroke.points.drop(1).forEach { path.lineTo(it.x*w, it.y*h) }
                if (lasso) path.close()
                canvas.drawPath(path, brush)
            }
        }
        val bounds = Rect()
        val row = IntArray(w)
        var count = 0
        for (y in 0 until h) {
            mask.getPixels(row, 0, w, 0, y, w, 1)
            for (x in row.indices) if (row[x] ushr 24 != 0) {
                bounds.union(x, y, x+1, y+1)
                count++
            }
        }
        if (count == 0 || count == w*h) return null
        val padding = max(32, max(bounds.width(), bounds.height())/3)
        bounds.inset(-padding, -padding)
        bounds.intersect(0, 0, w, h)
        if (inverse) bounds.set(0, 0, w, h)
        return PhotoSelection(mask, bounds)
    }

    suspend fun edit(
        source: Bitmap, tool: PhotoTool, selection: PhotoSelection?, instruction: String,
        config: AIProviderConfig, key: String
    ): Bitmap = withContext(Dispatchers.Default) {
        if (tool == PhotoTool.GLOBAL) return@withContext AIServiceClient.editWholeImage(source, instruction, config, key)
        require(tool.masked && selection != null) { "请先涂选部分画面" }
        val task = when (tool) {
            PhotoTool.REMOVE -> "移除选区内物体和残影，按周围纹理与光线自然补全。"
            PhotoTool.REPLACE -> "仅替换选区内物体，保持透视和光影一致。"
            else -> "保护前景主体和轮廓，仅替换背景。"
        }
        val area = selection.area
        val edge = max(512, max(area.width(), area.height()))
        val left = (edge-area.width())/2
        val top = (edge-area.height())/2
        val target = Rect(left, top, left+area.width(), top+area.height())
        val image = Bitmap.createBitmap(edge, edge, Bitmap.Config.ARGB_8888)
        image.eraseColor(Color.BLACK)
        Canvas(image).drawBitmap(source, area, target, null)
        val mask = Bitmap.createBitmap(edge, edge, Bitmap.Config.ARGB_8888)
        val legacy = config.provider == AIProviderKind.WANX
        mask.eraseColor(if (legacy) Color.BLACK else Color.WHITE)
        val brush = Paint().apply {
            if (legacy) colorFilter = PorterDuffColorFilter(Color.WHITE, PorterDuff.Mode.SRC_IN)
            else xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OUT)
        }
        Canvas(mask).drawBitmap(selection.tint, area, target, brush)
        ensureActive()
        val result = AIServiceClient.editMaskedPhoto(image, mask, task + "保持方形画幅。" + instruction, config, key)
        ensureActive()
        require(abs(result.width.toFloat()/result.height-1f) < 0.01f) { "返回比例异常，请更换模型" }
        // Clip to the actual user stroke even when the provider edits outside its mask.
        val patch = Bitmap.createBitmap(area.width(), area.height(), Bitmap.Config.ARGB_8888)
        val local = Rect(0, 0, area.width(), area.height())
        Canvas(patch).apply {
            drawBitmap(result, null, Rect(-left, -top, edge-left, edge-top), Paint(Paint.FILTER_BITMAP_FLAG))
            drawBitmap(selection.tint, area, local, Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN) })
        }
        val output = source.copy(Bitmap.Config.ARGB_8888, true)
        Canvas(output).drawBitmap(patch, local, area, null)
        output
    }
}
