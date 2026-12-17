package com.wangbxd.snapocr.service

import android.graphics.*
import com.wangbxd.snapocr.model.AIProviderConfig
import com.wangbxd.snapocr.model.AIProviderKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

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

    suspend fun suggestedEraseStroke(source: Bitmap, line: PhotoStroke): PhotoStroke? = withContext(Dispatchers.Default) {
        val points = line.points.map { PointF(it.x * source.width, it.y * source.height) }
        val brush = line.width * min(source.width, source.height)
        val firstPoint = points.firstOrNull() ?: return@withContext null
        if (points.none { hypot(it.x - firstPoint.x, it.y - firstPoint.y) >= max(3f, brush * .35f) }) {
            return@withContext null
        }
        val boxes = try {
            TextRecognizerService.recognize(source).blocks.map { it.boundingBox }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            emptyList()
        }
        val crossed = boxes.filter { box ->
            val width = box.width()
            val height = box.height()
            if (width <= 0 || height <= 0 || height > source.height * .25f ||
                max(width, height) < brush || width * height >= source.width * source.height * .18f) return@filter false
            val samples = points.filter { box.contains(it.x.toInt(), it.y.toInt()) }
            val first = samples.firstOrNull() ?: return@filter false
            val last = samples.last()
            val travel = if (width >= height) abs(last.x - first.x) else abs(last.y - first.y)
            travel >= min(brush * .6f, max(width, height) * .3f)
        }
        if (crossed.size > 1) return@withContext null
        val box = crossed.firstOrNull()?.let { RectF(it) }
            ?: contrastRegion(source, points, brush) ?: return@withContext null
        val margin = (min(box.width(), box.height()) * .08f).coerceIn(2f, 6f)
        val left = (box.left - margin).coerceAtLeast(0f) / source.width
        val top = (box.top - margin).coerceAtLeast(0f) / source.height
        val right = (box.right + margin).coerceAtMost(source.width.toFloat()) / source.width
        val bottom = (box.bottom + margin).coerceAtMost(source.height.toFloat()) / source.height
        PhotoStroke(listOf(PointF(left, top), PointF(right, top), PointF(right, bottom), PointF(left, bottom)),
            line.width, 2)
    }

    // Use a bounded, connected foreground only when the local border is a consistent background.
    private fun contrastRegion(source: Bitmap, points: List<PointF>, brush: Float): RectF? {
        val padding = max(brush * 1.5f, min(source.width, source.height) * .05f)
        val region = Rect(
            floor(points.minOf { it.x } - padding).toInt().coerceAtLeast(0),
            floor(points.minOf { it.y } - padding).toInt().coerceAtLeast(0),
            ceil(points.maxOf { it.x } + padding).toInt().coerceAtMost(source.width),
            ceil(points.maxOf { it.y } + padding).toInt().coerceAtMost(source.height)
        )
        if (region.width() * region.height() > source.width * source.height * .45f) return null
        val scale = min(1f, 256f / max(region.width(), region.height()))
        val width = (region.width() * scale).toInt()
        val height = (region.height() * scale).toInt()
        if (width <= 4 || height <= 4) return null
        val sample = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        Canvas(sample).drawBitmap(source, region, Rect(0, 0, width, height), Paint(Paint.FILTER_BITMAP_FLAG))
        val pixels = IntArray(width * height)
        sample.getPixels(pixels, 0, width, 0, 0, width, height)
        val corners = listOf(0, width - 1, (height - 1) * width, width * height - 1)
        val red = corners.sumOf { Color.red(pixels[it]) } / 4
        val green = corners.sumOf { Color.green(pixels[it]) } / 4
        val blue = corners.sumOf { Color.blue(pixels[it]) } / 4
        fun difference(index: Int): Int {
            val pixel = pixels[index]
            return maxOf(abs(Color.red(pixel) - red), abs(Color.green(pixel) - green), abs(Color.blue(pixel) - blue))
        }
        if (corners.any { difference(it) > 24 }) return null
        val seeds = points.map {
            val x = ((it.x - region.left) * width / region.width()).toInt().coerceIn(0, width - 1)
            val y = ((it.y - region.top) * height / region.height()).toInt().coerceIn(0, height - 1)
            y * width + x
        }.filter { difference(it) >= 48 }
        val seed = seeds.maxByOrNull(::difference) ?: return null
        val visited = BooleanArray(pixels.size)
        val queue = IntArray(pixels.size)
        queue[0] = seed
        visited[seed] = true
        var head = 0
        var count = 1
        var left = width
        var right = 0
        var top = height
        var bottom = 0
        while (head < count) {
            val index = queue[head++]
            val x = index % width
            val y = index / width
            if (x == 0 || y == 0 || x == width - 1 || y == height - 1) return null
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
            for (neighbor in intArrayOf(index - 1, index + 1, index - width, index + width)) {
                if (visited[neighbor] || difference(neighbor) < 40) continue
                visited[neighbor] = true
                queue[count++] = neighbor
            }
        }
        val dx = region.width().toFloat() / width
        val dy = region.height().toFloat() / height
        if (count < 20 || count >= pixels.size / 3 || seeds.count { visited[it] } * 2 < seeds.size ||
            max((right - left + 1) * dx, (bottom - top + 1) * dy) <= brush * 1.25f) return null
        return RectF(region.left + left * dx, region.top + top * dy,
            region.left + (right + 1) * dx, region.top + (bottom + 1) * dy)
    }

    suspend fun paint(source: Bitmap, tool: PhotoTool, stroke: PhotoStroke, anchor: PointF?,
                      color: Int, block: Int): Pair<Bitmap, Bitmap> = withContext(Dispatchers.Default) {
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
        if (tool == PhotoTool.HEAL || tool == PhotoTool.TEXT) {
            val localParams = AgentPolicyStore.latestLocalParams(EvalSceneTag.PHOTO_LOCAL)
            return@withContext repair(source, mask, localParams) to mask
        }
        if (tool == PhotoTool.CLONE) {
            requireNotNull(anchor)
            val localParams = AgentPolicyStore.latestLocalParams(EvalSceneTag.PHOTO_LOCAL)
            val dx = (x - anchor.x * w).roundToInt()
            val dy = (y - anchor.y * h).roundToInt()
            return@withContext softClone(source, mask, dx, dy, localParams) to mask
        }
        val output = source.copy(Bitmap.Config.ARGB_8888, true)
        val decoration = mask.copy(Bitmap.Config.ARGB_8888, true)
        val layer = Canvas(decoration)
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
        Canvas(output).drawBitmap(decoration, bounds, bounds, null)
        output to mask
    }

    // ROI Masked PatchMatch texture synthesis with span-interpolation seed, cosine feathering and grain matching.
    suspend fun repair(
        source: Bitmap,
        mask: Bitmap,
        params: LocalRenderParams = LocalRenderParams.defaultFor(EvalSceneTag.PHOTO_LOCAL)
    ): Bitmap {
        val clampedParams = params.clamped()
        val w = source.width
        val h = source.height
        val pixels = IntArray(w * h)
        source.getPixels(pixels, 0, w, 0, 0, w, h)
        val selected = IntArray(w * h)
        mask.getPixels(selected, 0, w, 0, 0, w, h)

        val fullMask = BooleanArray(w * h)
        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        var maskPixelCount = 0
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                if ((selected[row + x] ushr 24) > 0) {
                    fullMask[row + x] = true
                    maskPixelCount++
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                }
            }
        }
        if (maxX < minX || maxY < minY) {
            return source.copy(Bitmap.Config.ARGB_8888, true)
        }

        // V0.8.5: Policy-driven routing to on-demand LaMa-Dilated when installed & eligible
        val ringPad = clampedParams.bgSampleMarginPx.coerceIn(4, 12)
        val rMinX = (minX - ringPad).coerceAtLeast(0)
        val rMaxX = (maxX + ringPad).coerceAtMost(w - 1)
        val rMinY = (minY - ringPad).coerceAtLeast(0)
        val rMaxY = (maxY + ringPad).coerceAtMost(h - 1)
        var lumSum = 0.0
        var lumSqSum = 0.0
        var ringCnt = 0.0
        var gy = rMinY
        while (gy <= rMaxY) {
            var gx = rMinX
            while (gx <= rMaxX) {
                if (!fullMask[gy * w + gx]) {
                    val p = pixels[gy * w + gx]
                    val l = 0.299 * ((p ushr 16) and 255) + 0.587 * ((p ushr 8) and 255) + 0.114 * (p and 255)
                    lumSum += l
                    lumSqSum += l * l
                    ringCnt += 1.0
                }
                gx += 2
            }
            gy += 2
        }
        val meanLum = if (ringCnt > 0.0) lumSum / ringCnt else 0.0
        val borderStdDev = if (ringCnt > 1.0) sqrt((lumSqSum / ringCnt - meanLum * meanLum).coerceAtLeast(0.0)) else 0.0
        OfflineNeuralEngine.inpaintIfEligible(source, fullMask, maskPixelCount, borderStdDev, clampedParams)?.let {
            return it
        }

        repairMaskedPixels(pixels, w, h, fullMask, minX, minY, maxX, maxY, clampedParams)
        return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
    }

    /** V0.8.4: Exposure-Matched Soft Clone with distance-field cosine feathering & perimeter brightness matching. */
    suspend fun softClone(
        source: Bitmap,
        mask: Bitmap,
        offsetX: Int,
        offsetY: Int,
        params: LocalRenderParams = LocalRenderParams.defaultFor(EvalSceneTag.PHOTO_LOCAL)
    ): Bitmap {
        val clampedParams = params.clamped()
        val w = source.width
        val h = source.height
        val orig = IntArray(w * h)
        val alpha = IntArray(w * h)
        source.getPixels(orig, 0, w, 0, 0, w, h)
        mask.getPixels(alpha, 0, w, 0, 0, w, h)

        val fullMask = BooleanArray(w * h)
        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        for (y in 0 until h) {
            val rowOff = y * w
            for (x in 0 until w) {
                if ((alpha[rowOff + x] ushr 24) > 0) {
                    fullMask[rowOff + x] = true
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                }
            }
        }
        val output = source.copy(Bitmap.Config.ARGB_8888, true)
        if (maxX < minX || maxY < minY) return output

        val bw = maxX - minX + 1
        val bh = maxY - minY + 1
        val distField = IntArray(bw * bh)
        val inf = bw + bh + 10
        for (ly in 0 until bh) {
            val gy = minY + ly
            for (lx in 0 until bw) {
                val gx = minX + lx
                val idx = ly * bw + lx
                if (!fullMask[gy * w + gx]) {
                    distField[idx] = 0
                } else {
                    val up = if (ly > 0) distField[(ly - 1) * bw + lx] + 1 else 1
                    val left = if (lx > 0) distField[ly * bw + (lx - 1)] + 1 else 1
                    distField[idx] = min(inf, min(up, left))
                }
            }
        }
        for (ly in bh - 1 downTo 0) {
            val gy = minY + ly
            for (lx in bw - 1 downTo 0) {
                val gx = minX + lx
                val idx = ly * bw + lx
                if (!fullMask[gy * w + gx]) continue
                val down = if (ly + 1 < bh) distField[(ly + 1) * bw + lx] + 1 else 1
                val right = if (lx + 1 < bw) distField[ly * bw + (lx + 1)] + 1 else 1
                distField[idx] = min(distField[idx], min(down, right))
            }
        }

        val ringPad = clampedParams.bgSampleMarginPx.coerceIn(4, 14)
        val rMinX = (minX - ringPad).coerceAtLeast(0)
        val rMaxX = (maxX + ringPad).coerceAtMost(w - 1)
        val rMinY = (minY - ringPad).coerceAtLeast(0)
        val rMaxY = (maxY + ringPad).coerceAtMost(h - 1)
        var dstLumSum = 0.0
        var srcLumSum = 0.0
        var ringCount = 0.0
        for (gy in rMinY..rMaxY) {
            for (gx in rMinX..rMaxX) {
                if (fullMask[gy * w + gx]) continue
                val sx = (gx - offsetX).coerceIn(0, w - 1)
                val sy = (gy - offsetY).coerceIn(0, h - 1)
                val dp = orig[gy * w + gx]
                val sp = orig[sy * w + sx]
                dstLumSum += 0.299 * ((dp ushr 16) and 255) + 0.587 * ((dp ushr 8) and 255) + 0.114 * (dp and 255)
                srcLumSum += 0.299 * ((sp ushr 16) and 255) + 0.587 * ((sp ushr 8) and 255) + 0.114 * (sp and 255)
                ringCount += 1.0
            }
        }
        val rawGain = if (ringCount > 4.0) {
            ((dstLumSum / ringCount) / (srcLumSum / ringCount).coerceAtLeast(1.0)).coerceIn(0.78, 1.25)
        } else 1.0
        val lightStrength = if (clampedParams.lightingBlendStrength > 0.01) clampedParams.lightingBlendStrength else 0.45
        val gain = 1.0 + (rawGain - 1.0) * lightStrength

        val out = orig.copyOf()
        val maskSpan = min(bw, bh).coerceAtLeast(1)
        val featherPx = (maskSpan.toDouble() * clampedParams.featherRatio.coerceAtLeast(0.06) * 0.55).coerceAtLeast(2.0)
        for (ly in 0 until bh) {
            if (ly % 32 == 0) currentCoroutineContext().ensureActive()
            val gy = minY + ly
            for (lx in 0 until bw) {
                val gx = minX + lx
                if (!fullMask[gy * w + gx]) continue
                val t = (distField[ly * bw + lx].toDouble() / featherPx).coerceIn(0.0, 1.0)
                val blendAlpha = 0.5 - 0.5 * cos(t * PI)
                val sx = (gx - offsetX).coerceIn(0, w - 1)
                val sy = (gy - offsetY).coerceIn(0, h - 1)
                val dp = orig[gy * w + gx]
                val sp = orig[sy * w + sx]
                val r = (((dp ushr 16) and 255) * (1.0 - blendAlpha) + ((sp ushr 16) and 255) * gain * blendAlpha).roundToInt().coerceIn(0, 255)
                val g = (((dp ushr 8) and 255) * (1.0 - blendAlpha) + ((sp ushr 8) and 255) * gain * blendAlpha).roundToInt().coerceIn(0, 255)
                val b = ((dp and 255) * (1.0 - blendAlpha) + (sp and 255) * gain * blendAlpha).roundToInt().coerceIn(0, 255)
                out[gy * w + gx] = (dp and (0xFF shl 24)) or (r shl 16) or (g shl 8) or b
            }
        }
        output.setPixels(out, 0, w, 0, 0, w, h)
        return output
    }

    suspend fun repairRectInPixels(
        pixels: IntArray,
        width: Int,
        height: Int,
        minX: Int,
        minY: Int,
        maxX: Int,
        maxY: Int,
        params: LocalRenderParams
    ) {
        val cMinX = minX.coerceIn(0, width - 1)
        val cMaxX = maxX.coerceIn(cMinX, width - 1)
        val cMinY = minY.coerceIn(0, height - 1)
        val cMaxY = maxY.coerceIn(cMinY, height - 1)
        val mask = BooleanArray(width * height)
        for (y in cMinY..cMaxY) {
            val row = y * width
            for (x in cMinX..cMaxX) {
                mask[row + x] = true
            }
        }
        repairMaskedPixels(pixels, width, height, mask, cMinX, cMinY, cMaxX, cMaxY, params.clamped())
    }

    private suspend fun repairMaskedPixels(
        pixels: IntArray,
        width: Int,
        height: Int,
        mask: BooleanArray,
        maskMinX: Int,
        maskMinY: Int,
        maskMaxX: Int,
        maskMaxY: Int,
        params: LocalRenderParams
    ) {
        val pad = max(params.patchSearchRadiusPx, params.patchSizePx * 2)
        val roiMinX = max(0, maskMinX - pad)
        val roiMaxX = min(width - 1, maskMaxX + pad)
        val roiMinY = max(0, maskMinY - pad)
        val roiMaxY = min(height - 1, maskMaxY + pad)
        val roiW = roiMaxX - roiMinX + 1
        val roiH = roiMaxY - roiMinY + 1
        if (roiW <= 0 || roiH <= 0) return

        val maxWorkEdge = 768
        val longest = max(roiW, roiH)
        val scale = if (longest > maxWorkEdge) maxWorkEdge.toDouble() / longest.toDouble() else 1.0
        val workW = if (scale < 1.0) max(16, (roiW * scale).roundToInt()) else roiW
        val workH = if (scale < 1.0) max(16, (roiH * scale).roundToInt()) else roiH

        val origWork = IntArray(workW * workH)
        val workMask = BooleanArray(workW * workH)

        if (scale >= 1.0) {
            for (wy in 0 until workH) {
                val sy = roiMinY + wy
                val srcRow = sy * width
                val dstRow = wy * workW
                for (wx in 0 until workW) {
                    val sx = roiMinX + wx
                    origWork[dstRow + wx] = pixels[srcRow + sx]
                    workMask[dstRow + wx] = mask[srcRow + sx]
                }
            }
        } else {
            val invScaleX = roiW.toDouble() / workW.toDouble()
            val invScaleY = roiH.toDouble() / workH.toDouble()
            for (wy in 0 until workH) {
                val fy = wy * invScaleY
                val sy0 = min(roiH - 1, fy.toInt())
                val sy1 = min(roiH - 1, sy0 + 1)
                val dy = fy - sy0
                val gy0 = roiMinY + sy0
                val gy1 = roiMinY + sy1
                val dstRow = wy * workW
                for (wx in 0 until workW) {
                    val fx = wx * invScaleX
                    val sx0 = min(roiW - 1, fx.toInt())
                    val sx1 = min(roiW - 1, sx0 + 1)
                    val dx = fx - sx0
                    val gx0 = roiMinX + sx0
                    val gx1 = roiMinX + sx1
                    val p00 = pixels[gy0 * width + gx0]
                    val p10 = pixels[gy0 * width + gx1]
                    val p01 = pixels[gy1 * width + gx0]
                    val p11 = pixels[gy1 * width + gx1]
                    val w00 = (1.0 - dx) * (1.0 - dy)
                    val w10 = dx * (1.0 - dy)
                    val w01 = (1.0 - dx) * dy
                    val w11 = dx * dy
                    val r = (Color.red(p00) * w00 + Color.red(p10) * w10 + Color.red(p01) * w01 + Color.red(p11) * w11).roundToInt().coerceIn(0, 255)
                    val g = (Color.green(p00) * w00 + Color.green(p10) * w10 + Color.green(p01) * w01 + Color.green(p11) * w11).roundToInt().coerceIn(0, 255)
                    val b = (Color.blue(p00) * w00 + Color.blue(p10) * w10 + Color.blue(p01) * w01 + Color.blue(p11) * w11).roundToInt().coerceIn(0, 255)
                    origWork[dstRow + wx] = Color.argb(255, r, g, b)
                    workMask[dstRow + wx] = mask[gy0 * width + gx0] || mask[gy0 * width + gx1] ||
                        mask[gy1 * width + gx0] || mask[gy1 * width + gx1]
                }
            }
        }

        // 1. Seed initialization via fast span interpolation
        val canvas = origWork.copyOf()
        spanInterpolate(canvas, workMask, workW, workH)

        // 2. Build validSourceMap using 2D prefix sum of workMask
        val patchSize = params.patchSizePx
        val half = patchSize / 2
        val prefix = IntArray((workW + 1) * (workH + 1))
        for (y in 0 until workH) {
            var rowSum = 0
            val pRow = (y + 1) * (workW + 1)
            val prevRow = y * (workW + 1)
            val mRow = y * workW
            for (x in 0 until workW) {
                if (workMask[mRow + x]) rowSum++
                prefix[pRow + x + 1] = prefix[prevRow + x + 1] + rowSum
            }
        }

        val validSourceMap = BooleanArray(workW * workH)
        val validSources = IntArray(workW * workH)
        var validCount = 0
        if (workW > patchSize && workH > patchSize) {
            for (y in half until (workH - half)) {
                val y0 = y - half
                val y1 = y + half + 1
                val r0 = y0 * (workW + 1)
                val r1 = y1 * (workW + 1)
                val rowOff = y * workW
                for (x in half until (workW - half)) {
                    val x0 = x - half
                    val x1 = x + half + 1
                    val maskedCount = prefix[r1 + x1] - prefix[r0 + x1] - prefix[r1 + x0] + prefix[r0 + x0]
                    if (maskedCount == 0) {
                        val idx = rowOff + x
                        validSourceMap[idx] = true
                        validSources[validCount++] = idx
                    }
                }
            }
        }

        var wMinX = workW
        var wMaxX = -1
        var wMinY = workH
        var wMaxY = -1
        for (y in 0 until workH) {
            val row = y * workW
            for (x in 0 until workW) {
                if (workMask[row + x]) {
                    if (x < wMinX) wMinX = x
                    if (x > wMaxX) wMaxX = x
                    if (y < wMinY) wMinY = y
                    if (y > wMaxY) wMaxY = y
                }
            }
        }

        // 3. PatchMatch propagation + random search
        if (validCount > 0 && wMaxX >= wMinX && wMaxY >= wMinY) {
            val patchStep = if (patchSize >= 9) 2 else 1
            val scaledSearchRadius = max(4, (params.patchSearchRadiusPx * scale).roundToInt())
            val nnfX = IntArray(workW * workH) { -1 }
            val nnfY = IntArray(workW * workH) { -1 }
            val nnfCost = IntArray(workW * workH) { Int.MAX_VALUE }

            var rngState = -7046029254386353131L xor (workW.toLong() * 131L + workH.toLong() * 977L)
            fun nextRand(): Long {
                rngState = rngState xor (rngState shl 13)
                rngState = rngState xor (rngState ushr 7)
                rngState = rngState xor (rngState shl 17)
                return rngState and Long.MAX_VALUE
            }

            fun patchSSD(tx: Int, ty: Int, sx: Int, sy: Int, bestLimit: Int): Int {
                var sum = 0
                var dy = -half
                while (dy <= half) {
                    val ay = ty + dy
                    val by = sy + dy
                    if (ay in 0 until workH) {
                        val aRow = ay * workW
                        val bRow = by * workW
                        var dx = -half
                        while (dx <= half) {
                            val ax = tx + dx
                            if (ax in 0 until workW) {
                                val ap = canvas[aRow + ax]
                                val bp = origWork[bRow + sx + dx]
                                val dr = ((ap ushr 16) and 255) - ((bp ushr 16) and 255)
                                val dg = ((ap ushr 8) and 255) - ((bp ushr 8) and 255)
                                val db = (ap and 255) - (bp and 255)
                                sum += dr * dr + dg * dg + db * db
                                if (sum >= bestLimit) return sum
                            }
                            dx += patchStep
                        }
                    }
                    dy += patchStep
                }
                return sum
            }

            for (y in wMinY..wMaxY) {
                val row = y * workW
                for (x in wMinX..wMaxX) {
                    val idx = row + x
                    if (!workMask[idx]) continue
                    val pick = validSources[(nextRand() % validCount.toLong()).toInt()]
                    val sx = pick % workW
                    val sy = pick / workW
                    nnfX[idx] = sx
                    nnfY[idx] = sy
                    nnfCost[idx] = patchSSD(x, y, sx, sy, Int.MAX_VALUE)
                }
            }

            val nextCanvas = IntArray(workW * workH)
            for (iter in 0 until params.patchIterations) {
                currentCoroutineContext().ensureActive()
                val reverse = (iter % 2 == 1)
                val stepDir = if (reverse) 1 else -1
                val yRange = if (reverse) (wMaxY downTo wMinY) else (wMinY..wMaxY)
                val xRange = if (reverse) (wMaxX downTo wMinX) else (wMinX..wMaxX)

                var rowCounter = 0
                for (y in yRange) {
                    rowCounter++
                    if (rowCounter % 24 == 0) currentCoroutineContext().ensureActive()
                    val row = y * workW
                    for (x in xRange) {
                        val idx = row + x
                        if (!workMask[idx]) continue
                        var bestX = nnfX[idx]
                        var bestY = nnfY[idx]
                        var bestCost = nnfCost[idx]

                        val nx = x + stepDir
                        if (nx in wMinX..wMaxX) {
                            val nIdx = row + nx
                            if (workMask[nIdx] && nnfX[nIdx] >= 0) {
                                val cx = nnfX[nIdx] - stepDir
                                val cy = nnfY[nIdx]
                                if (cx in half until (workW - half) && cy in half until (workH - half) && validSourceMap[cy * workW + cx]) {
                                    val c = patchSSD(x, y, cx, cy, bestCost)
                                    if (c < bestCost) {
                                        bestCost = c; bestX = cx; bestY = cy
                                    }
                                }
                            }
                        }

                        val ny = y + stepDir
                        if (ny in wMinY..wMaxY) {
                            val nIdx = ny * workW + x
                            if (workMask[nIdx] && nnfX[nIdx] >= 0) {
                                val cx = nnfX[nIdx]
                                val cy = nnfY[nIdx] - stepDir
                                if (cx in half until (workW - half) && cy in half until (workH - half) && validSourceMap[cy * workW + cx]) {
                                    val c = patchSSD(x, y, cx, cy, bestCost)
                                    if (c < bestCost) {
                                        bestCost = c; bestX = cx; bestY = cy
                                    }
                                }
                            }
                        }

                        var r = scaledSearchRadius
                        while (r >= 2) {
                            val span = (r * 2 + 1).toLong()
                            val dx = (nextRand() % span).toInt() - r
                            val dy = (nextRand() % span).toInt() - r
                            val cx = (bestX + dx).coerceIn(half, workW - 1 - half)
                            val cy = (bestY + dy).coerceIn(half, workH - 1 - half)
                            if (validSourceMap[cy * workW + cx]) {
                                val c = patchSSD(x, y, cx, cy, bestCost)
                                if (c < bestCost) {
                                    bestCost = c; bestX = cx; bestY = cy
                                }
                            }
                            r /= 2
                        }

                        nnfX[idx] = bestX
                        nnfY[idx] = bestY
                        nnfCost[idx] = bestCost
                    }
                }

                // Pixel voting reconstruction
                System.arraycopy(canvas, 0, nextCanvas, 0, canvas.size)
                for (y in wMinY..wMaxY) {
                    val row = y * workW
                    for (x in wMinX..wMaxX) {
                        val idx = row + x
                        if (!workMask[idx]) continue
                        var sumR = 0
                        var sumG = 0
                        var sumB = 0
                        var count = 0
                        for (dy in -1..1) {
                            val ny = y + dy
                            if (ny < wMinY || ny > wMaxY) continue
                            val nRow = ny * workW
                            for (dx in -1..1) {
                                val nx = x + dx
                                if (nx < wMinX || nx > wMaxX) continue
                                val nIdx = nRow + nx
                                if (workMask[nIdx] && nnfX[nIdx] >= 0) {
                                    val sx = nnfX[nIdx] - dx
                                    val sy = nnfY[nIdx] - dy
                                    if (sx in 0 until workW && sy in 0 until workH) {
                                        val p = origWork[sy * workW + sx]
                                        sumR += (p ushr 16) and 255
                                        sumG += (p ushr 8) and 255
                                        sumB += p and 255
                                        count++
                                    }
                                }
                            }
                        }
                        if (count > 0) {
                            nextCanvas[idx] = (0xFF shl 24) or ((sumR / count) shl 16) or ((sumG / count) shl 8) or (sumB / count)
                        }
                    }
                }
                System.arraycopy(nextCanvas, 0, canvas, 0, canvas.size)
            }
        }

        // 4. Distance-field cosine edge feathering + subtle grain matching
        val distField = IntArray(workW * workH)
        val inf = workW + workH + 10
        for (y in 0 until workH) {
            val row = y * workW
            for (x in 0 until workW) {
                val idx = row + x
                if (!workMask[idx]) {
                    distField[idx] = 0
                } else {
                    val up = if (y > 0) distField[(y - 1) * workW + x] + 1 else 1
                    val left = if (x > 0) distField[row + x - 1] + 1 else 1
                    distField[idx] = min(inf, min(up, left))
                }
            }
        }
        for (y in (workH - 1) downTo 0) {
            val row = y * workW
            for (x in (workW - 1) downTo 0) {
                val idx = row + x
                if (!workMask[idx]) continue
                val down = if (y + 1 < workH) distField[(y + 1) * workW + x] + 1 else 1
                val right = if (x + 1 < workW) distField[row + x + 1] + 1 else 1
                distField[idx] = min(distField[idx], min(down, right))
            }
        }

        var noiseSigma = 0.0
        if (params.noiseMatchStrength > 0.01 && validCount > 0) {
            val sampleStep = max(1, validCount / 120)
            var sum = 0.0
            var sumSq = 0.0
            var cnt = 0.0
            var i = 0
            while (i < validCount) {
                val p = origWork[validSources[i]]
                val lum = 0.299 * ((p ushr 16) and 255) + 0.587 * ((p ushr 8) and 255) + 0.114 * (p and 255)
                sum += lum
                sumSq += lum * lum
                cnt += 1.0
                i += sampleStep
            }
            if (cnt > 1.0) {
                val mean = sum / cnt
                noiseSigma = min(10.0, sqrt(max(0.0, sumSq / cnt - mean * mean)) * 0.25)
            }
        }

        val maskSpan = max(1, min(wMaxX - wMinX + 1, wMaxY - wMinY + 1))
        val featherPx = max(2.0, maskSpan * params.featherRatio * 0.5)
        for (y in 0 until workH) {
            val row = y * workW
            for (x in 0 until workW) {
                val idx = row + x
                if (!workMask[idx]) continue
                val t = (distField[idx].toDouble() / featherPx).coerceIn(0.0, 1.0)
                val blendAlpha = 0.5 - 0.5 * cos(t * PI)
                var grain = 0.0
                if (noiseSigma > 0.3 && params.noiseMatchStrength > 0.01) {
                    var n = (x * 374761393 + y * 668265263).toLong()
                    n = (n xor (n ushr 13)) * 1274126177L
                    val v1 = ((n xor (n ushr 16)) and 0xFFFFL) / 65535.0
                    n = (n xor (n ushr 11)) * 2654435761L
                    val v2 = ((n xor (n ushr 15)) and 0xFFFFL) / 65535.0
                    grain = ((v1 + v2) - 1.0) * noiseSigma * params.noiseMatchStrength
                }
                val op = origWork[idx]
                val sp = canvas[idx]
                val r = (((op ushr 16) and 255) * (1.0 - blendAlpha) + (((sp ushr 16) and 255) + grain) * blendAlpha).roundToInt().coerceIn(0, 255)
                val g = (((op ushr 8) and 255) * (1.0 - blendAlpha) + (((sp ushr 8) and 255) + grain) * blendAlpha).roundToInt().coerceIn(0, 255)
                val b = ((op and 255) * (1.0 - blendAlpha) + ((sp and 255) + grain) * blendAlpha).roundToInt().coerceIn(0, 255)
                canvas[idx] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
            }
        }

        // 5. Paste back ONLY inside mask (outside pixels stay 100% lossless)
        if (scale >= 1.0) {
            for (wy in 0 until workH) {
                val gy = roiMinY + wy
                val mRow = gy * width
                val wRow = wy * workW
                for (wx in 0 until workW) {
                    val gx = roiMinX + wx
                    if (mask[mRow + gx]) {
                        pixels[mRow + gx] = canvas[wRow + wx]
                    }
                }
            }
        } else {
            val scaleX = (workW - 1).toDouble() / max(1, roiW - 1).toDouble()
            val scaleY = (workH - 1).toDouble() / max(1, roiH - 1).toDouble()
            for (gy in maskMinY..maskMaxY) {
                val fy = (gy - roiMinY) * scaleY
                val wy0 = fy.toInt().coerceIn(0, workH - 1)
                val wy1 = min(workH - 1, wy0 + 1)
                val dy = fy - wy0
                val mRow = gy * width
                for (gx in maskMinX..maskMaxX) {
                    if (!mask[mRow + gx]) continue
                    val fx = (gx - roiMinX) * scaleX
                    val wx0 = fx.toInt().coerceIn(0, workW - 1)
                    val wx1 = min(workW - 1, wx0 + 1)
                    val dx = fx - wx0
                    val p00 = canvas[wy0 * workW + wx0]
                    val p10 = canvas[wy0 * workW + wx1]
                    val p01 = canvas[wy1 * workW + wx0]
                    val p11 = canvas[wy1 * workW + wx1]
                    val w00 = (1.0 - dx) * (1.0 - dy)
                    val w10 = dx * (1.0 - dy)
                    val w01 = (1.0 - dx) * dy
                    val w11 = dx * dy
                    val r = (Color.red(p00) * w00 + Color.red(p10) * w10 + Color.red(p01) * w01 + Color.red(p11) * w11).roundToInt().coerceIn(0, 255)
                    val g = (Color.green(p00) * w00 + Color.green(p10) * w10 + Color.green(p01) * w01 + Color.green(p11) * w11).roundToInt().coerceIn(0, 255)
                    val b = (Color.blue(p00) * w00 + Color.blue(p10) * w10 + Color.blue(p01) * w01 + Color.blue(p11) * w11).roundToInt().coerceIn(0, 255)
                    pixels[mRow + gx] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                }
            }
        }
    }

    private suspend fun spanInterpolate(pixels: IntArray, mask: BooleanArray, w: Int, h: Int) {
        val spans = IntArray(w * h)
        for (vertical in listOf(false, true)) {
            val length = if (vertical) h else w
            val stride = if (vertical) w else 1
            val rows = if (vertical) w else h
            for (row in 0 until rows) {
                if (row % 32 == 0) currentCoroutineContext().ensureActive()
                val base = if (vertical) row else row * w
                var x = 0
                while (x < length) {
                    if (!mask[base + x * stride]) {
                        x++
                        continue
                    }
                    val first = x
                    while (x < length && mask[base + x * stride]) x++
                    if (first == 0 && x == length) continue
                    val a = pixels[base + (if (first == 0) x else first - 1) * stride]
                    val b = if (x == length) a else pixels[base + x * stride]
                    val span = x - first + 1
                    for (j in first until x) {
                        val p = base + j * stride
                        val weight = spans[p]
                        var value = 0
                        for (shift in 0..24 step 8) {
                            val sample = (((a ushr shift) and 255) * (x - j) + ((b ushr shift) and 255) * (j - first + 1)) / span
                            val channel = if (weight == 0) sample else
                                (((pixels[p] ushr shift) and 255) * span + sample * weight) / (span + weight)
                            value = value or (channel shl shift)
                        }
                        pixels[p] = value
                        spans[p] = span
                    }
                }
            }
        }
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
