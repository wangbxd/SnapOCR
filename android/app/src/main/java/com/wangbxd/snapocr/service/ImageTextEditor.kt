package com.wangbxd.snapocr.service

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import com.wangbxd.snapocr.model.RecognizedTextBlock
import com.wangbxd.snapocr.model.ReplacementTextAlignment
import com.wangbxd.snapocr.model.TextReplacementStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt
import kotlin.math.tan

object ImageTextEditor {

    private data class RGB(val r: Float, val g: Float, val b: Float) {
        val luminance: Float get() = 0.299f * r + 0.587f * g + 0.114f * b
        fun toIntColor(): Int = Color.rgb(clampByte(r), clampByte(g), clampByte(b))
        fun distSq(other: RGB): Float {
            val dr = r - other.r
            val dg = g - other.g
            val db = b - other.b
            return dr * dr + dg * dg + db * db
        }

        companion object {
            fun fromInt(c: Int) = RGB(Color.red(c).toFloat(), Color.green(c).toFloat(), Color.blue(c).toFloat())
            fun lerp(a: RGB, b: RGB, t: Float): RGB {
                val c = t.coerceIn(0f, 1f)
                return RGB(a.r + (b.r - a.r) * c, a.g + (b.g - a.g) * c, a.b + (b.b - a.b) * c)
            }
        }
    }

    suspend fun replaceTextLocal(
        source: Bitmap,
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle
    ): Bitmap = withContext(Dispatchers.Default) {
        val width = source.width
        val height = source.height
        val mutable = source.copy(Bitmap.Config.ARGB_8888, true)
        val pixels = IntArray(width * height)
        mutable.getPixels(pixels, 0, width, 0, 0, width, height)

        val rawRect = RectF(target.boundingBox)
        val padX = max(4f, rawRect.height() * 0.14f)
        val padY = max(3f, rawRect.height() * 0.16f)
        val eraseRect = RectF(
            max(0f, rawRect.left - padX),
            max(0f, rawRect.top - padY),
            min((width - 1).toFloat(), rawRect.right + padX),
            min((height - 1).toFloat(), rawRect.bottom + padY)
        )

        val minX = max(0, floor(eraseRect.left).toInt())
        val maxX = min(width - 1, ceil(eraseRect.right).toInt())
        val minY = max(0, floor(eraseRect.top).toInt())
        val maxY = min(height - 1, ceil(eraseRect.bottom).toInt())

        if (maxX <= minX || maxY <= minY) return@withContext mutable

        val patchW = maxX - minX + 1
        val patchH = maxY - minY + 1

        val topY = max(0, minY - 3)
        val bottomY = min(height - 1, maxY + 3)
        val leftX = max(0, minX - 3)
        val rightX = min(width - 1, maxX + 3)

        var topStrip = Array(patchW) { i -> sampleVerticalBand(pixels, width, height, minX + i, topY, 2) }
        var bottomStrip = Array(patchW) { i -> sampleVerticalBand(pixels, width, height, minX + i, bottomY, 2) }
        var leftStrip = Array(patchH) { j -> sampleHorizontalBand(pixels, width, height, leftX, minY + j, 2) }
        var rightStrip = Array(patchH) { j -> sampleHorizontalBand(pixels, width, height, rightX, minY + j, 2) }

        topStrip = smoothStrip(topStrip, 3)
        bottomStrip = smoothStrip(bottomStrip, 3)
        leftStrip = smoothStrip(leftStrip, 2)
        rightStrip = smoothStrip(rightStrip, 2)

        val avgBg = averageColor(topStrip.toList() + bottomStrip.toList())
        val noiseSigma = estimateNoiseSigma(pixels, width, minX, maxX, topY, bottomY, topStrip, bottomStrip)

        val detectedFg = sampleForegroundColor(pixels, width, height, rawRect, avgBg)
        val estimate = if (style.autoMatchStyle) {
            val glyphs = target.charBoxes.filterNotNull().distinct().filter { RectF.intersects(it, rawRect) }
            estimateStyle(pixels, width, height, glyphs.ifEmpty { listOf(rawRect) }, avgBg, detectedFg,
                target.rotationDegrees)
        } else null
        val finalTextColor = style.customColor ?: (estimate?.stroke?.fill ?: detectedFg).toIntColor()

        // Column-wise bilinear background synthesis + grain matching + cosine feathered edges
        val featherX = max(4f, min(patchW * 0.18f, rawRect.height() * 0.25f))
        val featherY = max(3f, min(patchH * 0.25f, rawRect.height() * 0.22f))

        for (j in 0 until patchH) {
            val y = minY + j
            val ty = j.toFloat() / max(1, patchH - 1)
            val distY = min(j, patchH - 1 - j).toFloat()
            val alphaY = cosineRamp(distY / featherY)

            for (i in 0 until patchW) {
                val x = minX + i
                val tx = i.toFloat() / max(1, patchW - 1)
                val distX = min(i, patchW - 1 - i).toFloat()
                val alphaX = cosineRamp(distX / featherX)
                val blendAlpha = alphaX * alphaY

                val vert = RGB.lerp(topStrip[i], bottomStrip[i], ty)
                val horiz = RGB.lerp(leftStrip[j], rightStrip[j], tx)
                val edgeProximity = max(0f, 1f - min(distX, rawRect.height()) / max(1f, rawRect.height()))
                var synth = RGB.lerp(vert, horiz, 0.55f * edgeProximity)

                if (noiseSigma > 0.4f) {
                    val grain = deterministicNoise(x, y) * noiseSigma * 0.75f
                    synth = RGB(synth.r + grain, synth.g + grain, synth.b + grain)
                }

                val idx = y * width + x
                val orig = RGB.fromInt(pixels[idx])
                val outR = orig.r * (1f - blendAlpha) + synth.r * blendAlpha
                val outG = orig.g * (1f - blendAlpha) + synth.g * blendAlpha
                val outB = orig.b * (1f - blendAlpha) + synth.b * blendAlpha
                pixels[idx] = Color.rgb(clampByte(outR), clampByte(outG), clampByte(outB))
            }
        }

        mutable.setPixels(pixels, 0, width, 0, 0, width, height)

        // Draw replacement text with artistic fonts, gradient, stroke, shadow, tilt & softness
        val trimmed = newText.replace("\n", " ").trim()
        if (trimmed.isNotEmpty()) {
            val canvas = Canvas(mutable)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                typeface = style.fontFamily.toTypeface(estimate?.weight ?: if (style.isBold) 700 else 400)
                textSkewX = -(estimate?.skew ?: style.italicSkew)
                letterSpacing = style.letterSpacing * 0.04f
                alpha = (style.textOpacity.coerceIn(0.6f, 1.0f) * 255).toInt()
            }

            var textSize = max(12f, rawRect.height() * 0.84f) * style.fontSizeScale
            paint.textSize = textSize
            val maxAllowedW = max(rawRect.width() * 1.18f, eraseRect.width())
            val measuredW = paint.measureText(trimmed)
            if (measuredW > maxAllowedW && measuredW > 0f) {
                textSize = max(10f, textSize * (maxAllowedW / measuredW))
                paint.textSize = textSize
            }

            val finalW = paint.measureText(trimmed)
            val fm = paint.fontMetrics
            val textHeight = fm.descent - fm.ascent

            val anchorX = when (style.alignment) {
                ReplacementTextAlignment.LEFT -> rawRect.left + finalW * 0.5f + style.offsetX * rawRect.width()
                ReplacementTextAlignment.CENTER -> rawRect.centerX() + style.offsetX * rawRect.width()
                ReplacementTextAlignment.RIGHT -> rawRect.right - finalW * 0.5f + style.offsetX * rawRect.width()
            }
            val anchorY = rawRect.centerY() + style.offsetY * rawRect.height()

            if (style.blendSoftness > 0.08f) {
                val blurRadius = (style.blendSoftness * max(0.5f, min(2.0f, rawRect.height() * 0.02f)))
                paint.maskFilter = BlurMaskFilter(blurRadius, BlurMaskFilter.Blur.NORMAL)
            }

            canvas.save()
            canvas.translate(anchorX, anchorY)
            val totalAngle = target.rotationDegrees + style.rotationOffsetDegrees
            if (abs(totalAngle) > 0.2f) {
                canvas.rotate(totalAngle)
            }

            val drawX = -finalW * 0.5f
            val baselineY = textHeight * 0.5f - fm.descent

            if (style.strokeEnabled || estimate?.stroke != null) {
                val automaticStroke = estimate?.stroke
                val strokePaint = Paint(paint).apply {
                    this.style = Paint.Style.STROKE
                    strokeWidth = automaticStroke?.width?.times(2f) ?: max(2f, style.strokeWidth * (textSize / 20f))
                    strokeJoin = Paint.Join.ROUND
                    color = automaticStroke?.edge?.toIntColor() ?: style.strokeColor
                }
                canvas.drawText(trimmed, drawX, baselineY, strokePaint)
            }

            paint.style = Paint.Style.FILL
            if (style.gradientEnabled) {
                paint.shader = LinearGradient(
                    0f, -textHeight * 0.5f, 0f, textHeight * 0.5f,
                    finalTextColor, style.gradientEndColor, Shader.TileMode.CLAMP
                )
            } else {
                paint.color = finalTextColor
            }

            if (style.neonGlowEnabled) {
                paint.setShadowLayer(max(6f, textSize * 0.28f), 0f, 0f, finalTextColor)
            } else if (style.shadowEnabled) {
                paint.setShadowLayer(
                    max(2f, textSize * 0.10f),
                    max(1f, textSize * 0.04f),
                    max(1f, textSize * 0.05f),
                    Color.argb(140, 0, 0, 0)
                )
            }

            canvas.drawText(trimmed, drawX, baselineY, paint)
            canvas.restore()
        }

        mutable
    }

    suspend fun saveBitmapToGallery(context: Context, bitmap: Bitmap): Result<String> =
        withContext(Dispatchers.IO) {
            runCatching {
                val filename = "SnapOCR_" + System.currentTimeMillis() + ".png"
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, filename)
                    put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/SnapOCR")
                        put(MediaStore.Images.Media.IS_PENDING, 1)
                    }
                }
                val resolver = context.contentResolver
                val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                    ?: error("无法创建相册文件")
                var saved = false
                try {
                    val written = resolver.openOutputStream(uri)?.use { out ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                    } ?: false
                    check(written) { "无法写入图片数据" }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        values.clear()
                        values.put(MediaStore.Images.Media.IS_PENDING, 0)
                        check(resolver.update(uri, values, null, null) > 0) { "无法将图片发布到相册" }
                    }
                    saved = true
                } finally {
                    if (!saved) runCatching { resolver.delete(uri, null, null) }
                }
                "已保存到系统相册（Pictures/SnapOCR）"
            }
        }

    // MARK: - Pixel Sampling Helpers

    private fun clampByte(v: Float): Int = v.toInt().coerceIn(0, 255)

    private fun cosineRamp(t: Float): Float {
        val c = t.coerceIn(0f, 1f)
        return (0.5 - 0.5 * cos(c * PI)).toFloat()
    }

    private fun deterministicNoise(x: Int, y: Int): Float {
        var n = (x * 374761393 + y * 668265263).toLong()
        n = (n xor (n ushr 13)) * 1274126177L
        val v1 = ((n xor (n ushr 16)) and 0xFFFFL) / 65535.0
        n = (n xor (n ushr 11)) * 2654435761L
        val v2 = ((n xor (n ushr 15)) and 0xFFFFL) / 65535.0
        return ((v1 + v2) - 1.0).toFloat() * 1.6f
    }

    private fun sampleVerticalBand(pixels: IntArray, w: Int, h: Int, x: Int, cy: Int, r: Int): RGB {
        val cx = x.coerceIn(0, w - 1)
        val y0 = max(0, cy - r)
        val y1 = min(h - 1, cy + r)
        var sr = 0f; var sg = 0f; var sb = 0f; var cnt = 0f
        for (y in y0..y1) {
            val c = pixels[y * w + cx]
            sr += Color.red(c); sg += Color.green(c); sb += Color.blue(c); cnt += 1f
        }
        return if (cnt > 0f) RGB(sr / cnt, sg / cnt, sb / cnt) else RGB(255f, 255f, 255f)
    }

    private fun sampleHorizontalBand(pixels: IntArray, w: Int, h: Int, cx: Int, y: Int, r: Int): RGB {
        val cy = y.coerceIn(0, h - 1)
        val x0 = max(0, cx - r)
        val x1 = min(w - 1, cx + r)
        var sr = 0f; var sg = 0f; var sb = 0f; var cnt = 0f
        for (x in x0..x1) {
            val c = pixels[cy * w + x]
            sr += Color.red(c); sg += Color.green(c); sb += Color.blue(c); cnt += 1f
        }
        return if (cnt > 0f) RGB(sr / cnt, sg / cnt, sb / cnt) else RGB(255f, 255f, 255f)
    }

    private fun smoothStrip(strip: Array<RGB>, radius: Int): Array<RGB> {
        if (strip.size <= 2) return strip
        return Array(strip.size) { i ->
            val lo = max(0, i - radius)
            val hi = min(strip.size - 1, i + radius)
            var sr = 0f; var sg = 0f; var sb = 0f
            val cnt = (hi - lo + 1).toFloat()
            for (k in lo..hi) {
                sr += strip[k].r; sg += strip[k].g; sb += strip[k].b
            }
            RGB(sr / cnt, sg / cnt, sb / cnt)
        }
    }

    private fun averageColor(list: List<RGB>): RGB {
        if (list.isEmpty()) return RGB(255f, 255f, 255f)
        var sr = 0f; var sg = 0f; var sb = 0f
        for (c in list) { sr += c.r; sg += c.g; sb += c.b }
        val n = list.size.toFloat()
        return RGB(sr / n, sg / n, sb / n)
    }

    private fun estimateNoiseSigma(
        pixels: IntArray, w: Int, minX: Int, maxX: Int,
        topY: Int, bottomY: Int, topStrip: Array<RGB>, bottomStrip: Array<RGB>
    ): Float {
        var sumSq = 0f; var cnt = 0f
        val step = max(1, (maxX - minX) / 40)
        var x = minX
        while (x <= maxX) {
            val idx = x - minX
            for ((y, sc) in listOf(topY to topStrip[idx], bottomY to bottomStrip[idx])) {
                val c = RGB.fromInt(pixels[y * w + x])
                val d = c.luminance - sc.luminance
                sumSq += d * d; cnt += 1f
            }
            x += step
        }
        return if (cnt > 0f) min(12f, sqrt(sumSq / cnt)) else 0f
    }

    private fun sampleForegroundColor(pixels: IntArray, w: Int, h: Int, rect: RectF, bg: RGB): RGB {
        val x0 = max(0, rect.left.toInt())
        val x1 = min(w - 1, rect.right.toInt())
        val y0 = max(0, rect.top.toInt())
        val y1 = min(h - 1, rect.bottom.toInt())
        if (x1 <= x0 || y1 <= y0) return contrastFallback(bg)

        val stepX = max(1, (x1 - x0) / 28)
        val stepY = max(1, (y1 - y0) / 18)
        val candidates = mutableListOf<Pair<RGB, Float>>()
        var y = y0
        while (y <= y1) {
            var x = x0
            while (x <= x1) {
                val c = RGB.fromInt(pixels[y * w + x])
                val d = c.distSq(bg)
                if (d > 900f) candidates.add(c to d)
                x += stepX
            }
            y += stepY
        }
        if (candidates.isEmpty()) return contrastFallback(bg)
        candidates.sortByDescending { it.second }
        val topCount = max(1, (candidates.size * 0.25).toInt())
        var sr = 0f; var sg = 0f; var sb = 0f
        for (i in 0 until topCount) {
            sr += candidates[i].first.r; sg += candidates[i].first.g; sb += candidates[i].first.b
        }
        return RGB(sr / topCount, sg / topCount, sb / topCount)
    }

    private data class StrokeSample(val fill: RGB, val edge: RGB, var count: Int = 0,
                                    var totalWidth: Int = 0, val directions: MutableSet<Int> = mutableSetOf()) {
        val width: Float get() = totalWidth.toFloat() / count
    }

    private data class DetectedStyle(val weight: Int?, val skew: Float, val stroke: StrokeSample?)

    private fun estimateStyle(
        pixels: IntArray, width: Int, height: Int, glyphs: List<RectF>, background: RGB,
        foreground: RGB, rotationDegrees: Float
    ): DetectedStyle {
        val directions = listOf(1 to 0, 0 to 1, -1 to 0, 0 to -1)
        val rings = mutableMapOf<Int, StrokeSample>()
        val slants = mutableListOf<Float>()
        var sampleCount = 0
        var inkCount = 0
        fun color(x: Int, y: Int): RGB =
            RGB.fromInt(pixels[y.coerceIn(0, height - 1) * width + x.coerceIn(0, width - 1)])
        for (glyph in glyphs.take(24)) {
            val left = floor(glyph.left).toInt().coerceIn(0, width)
            val right = ceil(glyph.right).toInt().coerceIn(0, width)
            val top = floor(glyph.top).toInt().coerceIn(0, height)
            val bottom = ceil(glyph.bottom).toInt().coerceIn(0, height)
            val glyphHeight = bottom - top
            if (right - left < 4 || glyphHeight < 6) continue
            val step = max(1, max(right - left, glyphHeight) / 70)
            var topX = 0f
            var topY = 0f
            var bottomX = 0f
            var bottomY = 0f
            var topCount = 0
            var bottomCount = 0
            for (y in top until bottom step step) for (x in left until right step step) {
                sampleCount++
                val fill = color(x, y)
                if (fill.distSq(background) <= 1500f) continue
                if (fill.distSq(foreground) < 2304f) {
                    inkCount++
                    if (y < top + glyphHeight * 0.32f) {
                        topX += x
                        topY += y
                        topCount++
                    }
                    if (y > bottom - glyphHeight * 0.32f) {
                        bottomX += x
                        bottomY += y
                        bottomCount++
                    }
                }
                for ((direction, vector) in directions.withIndex()) {
                    val (dx, dy) = vector
                    if (color(x - dx, y - dy).distSq(fill) >= 1600f) continue
                    val edge = color(x + dx, y + dy)
                    if (edge.distSq(fill) <= 2304f || edge.distSq(background) <= 2304f) continue
                    if (listOf(0.25f, 0.5f, 0.75f).any { edge.distSq(RGB.lerp(background, fill, it)) < 1600f }) continue
                    var run = 1
                    while (run < 5 && edge.distSq(color(x + dx * (run + 1), y + dy * (run + 1))) < 1600f) run++
                    if (run < 2 || color(x + dx * (run + 1), y + dy * (run + 1)).distSq(background) >= 2500f) continue
                    val key = edge.r.toInt() / 32 * 64 + edge.g.toInt() / 32 * 8 + edge.b.toInt() / 32
                    val group = rings.getOrPut(key) { StrokeSample(fill, edge) }
                    group.count++
                    group.totalWidth += run
                    group.directions.add(direction)
                }
            }
            if (topCount >= 4 && bottomCount >= 4 && right - left < glyphHeight * 1.8f) {
                val vertical = bottomY / bottomCount - topY / topCount
                if (vertical > 0f) {
                    slants += (topX / topCount - bottomX / bottomCount) / vertical -
                        tan(Math.toRadians(rotationDegrees.toDouble())).toFloat()
                }
            }
        }
        val density = inkCount.toFloat() / max(1, sampleCount)
        val weight = when {
            inkCount < 12 -> null
            density > 0.58f -> 900
            density > 0.43f -> 800
            density > 0.27f -> 600
            else -> 400
        }
        slants.sort()
        val median = if (slants.isEmpty()) 0f else slants[slants.size / 2]
        val consistent = slants.size >= 2 && slants.count { abs(it - median) < 0.09f } * 3 >= slants.size * 2
        val skew = if (consistent && abs(median) in 0.10f..0.42f) median.coerceIn(-0.35f, 0.35f) else 0f
        val stroke = rings.values.filter { it.count >= max(8, inkCount / 30) && it.directions.size >= 3 }
            .maxByOrNull { it.count }
        return DetectedStyle(weight, skew, stroke)
    }

    private fun contrastFallback(bg: RGB): RGB =
        if (bg.luminance > 128f) RGB(22f, 22f, 22f) else RGB(242f, 242f, 242f)
}
