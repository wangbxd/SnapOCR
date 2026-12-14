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
    HEAL("消除笔"), REMOVE("AI 消除", true), TEXT("一键消字"), CLONE("克隆"),
    CAPTION("文字"), FILTERS("滤镜"), INK("涂鸦笔"), MOSAIC("马赛克"), FRAME("画布"),
    ADJUST("调整"), REPLACE("替换", true), BACKGROUND("换背景", true), GLOBAL("整图精修");

    val eraserGroup get() = this == HEAL || this == REMOVE || this == TEXT || this == CLONE
    val localBrush get() = (eraserGroup && this != REMOVE) || this == INK || this == MOSAIC
}

internal data class PhotoStroke(val points: List<PointF>, val width: Float, val pen: Int)
internal data class PhotoSelection(val tint: Bitmap, val area: Rect)

internal object PhotoEditAgent {
    fun models(provider: AIProviderKind, configuredModel: String = ""): List<String> {
        val presets = when (provider) {
            AIProviderKind.DOUBAO -> listOf("doubao-seedream-5-0-pro-260628", "doubao-seedream-4-5-251128", "doubao-seedream-4-0-250828")
            AIProviderKind.OPENAI -> listOf("gpt-image-1.5", "gpt-image-1")
            AIProviderKind.WANX -> listOf("wanx2.1-imageedit", "wan2.7-image", "qwen-image-3.0-pro")
            AIProviderKind.CUSTOM -> listOf("gpt-image-1")
            AIProviderKind.DEEPSEEK -> emptyList()
        }
        val trimmed = configuredModel.trim()
        if (trimmed.isEmpty() || !provider.supportsImageEditing) return presets
        return (listOf(trimmed) + presets).distinct()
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

    fun decorate(source: Bitmap, frame: Boolean, color: Int, text: String, position: PointF,
                 amount: Float, ratio: Float, preview: Boolean): Bitmap {
        val edge = max(source.width, source.height)
        val side = if (preview) min(900, edge) else edge
        val scale = side.toFloat()/edge
        val w = max(1, (if (frame) side*min(1f, ratio) else source.width*scale).toInt())
        val h = max(1, (if (frame) side/max(1f, ratio) else source.height*scale).toInt())
        val output = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        if (frame) {
            canvas.drawColor(color)
            val fit = min(w.toFloat()/source.width, h.toFloat()/source.height)*(1-amount)
            val left = (w-source.width*fit)/2
            val top = (h-source.height*fit)/2
            canvas.drawBitmap(source, null, RectF(left, top, w-left, h-top), paint)
        } else {
            canvas.drawBitmap(source, null, Rect(0, 0, w, h), paint)
            paint.color = color
            paint.typeface = Typeface.DEFAULT_BOLD
            paint.textSize = min(w,h)*amount
            paint.textSize *= min(1f, w*.98f/max(1f, paint.measureText(text)))
            val width = paint.measureText(text)
            val height = paint.descent()-paint.ascent()
            val x = (position.x*w-width/2).coerceIn(0f, max(0f,w-width))
            val y = (position.y*h-height/2).coerceIn(0f, max(0f,h-height))
            canvas.drawText(text, x, y-paint.ascent(), paint)
        }
        return output
    }

    suspend fun paint(source: Bitmap, tool: PhotoTool, stroke: PhotoStroke, anchor: PointF?,
                      color: Int, block: Int): Bitmap = withContext(Dispatchers.Default) {
        val w = source.width
        val h = source.height
        val first = stroke.points.first()
        val x = first.x*w
        val y = first.y*h
        val mask = if (tool == PhotoTool.TEXT) {
            val box = TextRecognizerService.recognize(source).blocks.map { it.boundingBox }
                .filter { x in it.left-3f..it.right+3f && y in it.top-3f..it.bottom+3f }
                .minByOrNull { it.width()*it.height() } ?: error("没有点中文字，请放大后重试或用消除笔")
            Bitmap.createBitmap(w,h,Bitmap.Config.ARGB_8888).also {
                Canvas(it).drawRect(RectF(box).apply { inset(-2f,-2f) }, Paint())
            }
        } else selection(source, listOf(stroke), false)?.tint ?: error("请涂选部分画面")
        ensureActive()
        if (tool == PhotoTool.HEAL || tool == PhotoTool.TEXT) return@withContext repair(source, mask)
        val output = source.copy(Bitmap.Config.ARGB_8888, true)
        val layer = Canvas(mask)
        val brush = Paint().apply {
            xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
            this.color = color
        }
        val bounds = Rect(0,0,w,h)
        when (tool) {
            PhotoTool.CLONE -> {
                requireNotNull(anchor)
                brush.shader = BitmapShader(source, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                    setLocalMatrix(Matrix().apply { setTranslate(x-anchor.x*w,y-anchor.y*h) })
                }
                layer.drawRect(bounds, brush)
            }
            PhotoTool.MOSAIC -> {
                val tiles = Bitmap.createScaledBitmap(source, max(1,w/block), max(1,h/block), true)
                brush.isFilterBitmap = false
                layer.drawBitmap(tiles, null, bounds, brush)
            }
            else -> layer.drawRect(bounds, brush)
        }
        Canvas(output).drawBitmap(mask, bounds, bounds, null)
        output
    }

    private fun repair(source: Bitmap, mask: Bitmap): Bitmap {
        val w = source.width
        val h = source.height
        val pixels = IntArray(w*h)
        source.getPixels(pixels,0,w,0,0,w,h)
        val selected = IntArray(w*h)
        mask.getPixels(selected,0,w,0,0,w,h)
        // Store the horizontal span inside the mask after the first pass.
        for (vertical in listOf(false, true)) {
            val length = if (vertical) h else w
            val stride = if (vertical) w else 1
            val rows = if (vertical) w else h
            for (row in 0 until rows) {
                val base = if (vertical) row else row*w
                var x = 0
                while (x < length) {
                    if (selected[base+x*stride] == 0) {
                        x++
                        continue
                    }
                    val first = x
                    while (x < length && selected[base+x*stride] != 0) x++
                    if (first == 0 && x == length) continue
                    val a = pixels[base+(if (first == 0) x else first-1)*stride]
                    val b = if (x == length) a else pixels[base+x*stride]
                    val span = x-first+1
                    for (j in first until x) {
                        val p = base+j*stride
                        val weight = if (vertical && selected[p] in 1..w+1) selected[p] else 0
                        var value = 0
                        for (shift in 0..24 step 8) {
                            val sample = (((a ushr shift) and 255)*(x-j) + ((b ushr shift) and 255)*(j-first+1))/span
                            val channel = if (weight == 0) sample else
                                (((pixels[p] ushr shift) and 255)*span + sample*weight)/(span+weight)
                            value = value or (channel shl shift)
                        }
                        pixels[p] = value
                        selected[p] = span
                    }
                }
            }
        }
        return Bitmap.createBitmap(pixels,w,h,Bitmap.Config.ARGB_8888)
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
        val requestPrompt = if (config.provider == AIProviderKind.DOUBAO) {
            "仅修改画面中心待编辑区域，保持四周黑色留白边距、构图比例及非目标区域文字和背景纹理完全一致，输出 1:1 方形画幅。" + task + instruction
        } else {
            task + "保持方形画幅。" + instruction
        }
        val result = AIServiceClient.editMaskedPhoto(image, mask, requestPrompt, config, key)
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
