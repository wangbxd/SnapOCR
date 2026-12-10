package com.wangbxd.snapocr.service

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import com.wangbxd.snapocr.model.RecognizedTextBlock
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

internal class AIImageTextEditor(source: Bitmap, target: RecognizedTextBlock, newText: String) {
    private val side = 1024
    private val bounds = RectF(0f, 0f, source.width.toFloat(), source.height.toFloat())
    private val line = RectF(target.boundingBox).apply {
        require(intersect(bounds)) { "无法定位要编辑的文字" }
    }
    private val crop = RectF(line).apply {
        inset(-max(width() * 0.4f, height()), -max(height() * 0.6f, 8f))
        intersect(bounds)
        set(floor(left), floor(top), ceil(right), ceil(bottom))
    }
    private val scale = side / max(crop.width(), crop.height())
    private val viewport = RectF().apply {
        val w = crop.width() * scale
        val h = crop.height() * scale
        set((side - w) / 2, (side - h) / 2, (side + w) / 2, (side + h) / 2)
    }
    private val targets: List<RectF>
    private val protectedRects: List<RectF>
    val prompt: String

    init {
        val before = target.currentText
        val boxes = target.charBoxes
        var changed = emptyList<RectF>()
        var locked = emptyList<RectF>()
        var instruction = "把原文「${before.take(160)}」改为「${newText.take(160)}」。"
        if (before == target.originalText && boxes.size == before.length) {
            if (before.length == newText.length) {
                val indices = before.indices.filter { before[it] != newText[it] }
                val edits = indices.mapNotNull { boxes[it] }
                if (indices.size == edits.size) {
                    changed = edits.distinct()
                    locked = before.indices.filter { before[it] == newText[it] }
                        .mapNotNull { boxes[it] }.filterNot(changed::contains)
                }
            } else {
                val prefix = before.commonPrefixWith(newText).length
                val suffix = before.drop(prefix).commonSuffixWith(newText.drop(prefix)).length
                val oldRange = prefix until (before.length - suffix)
                val edits = oldRange.mapNotNull { boxes[it] }
                // An insertion without an OCR extent falls back to the full line.
                if (edits.isNotEmpty() && edits.size == oldRange.count()) {
                    changed = listOf(RectF(edits.first()).apply { edits.drop(1).forEach { union(it) } })
                    locked = before.indices.filterNot(oldRange::contains).mapNotNull { boxes[it] }
                    val replacement = newText.substring(prefix, newText.length - suffix).take(160)
                    instruction += if (replacement.isEmpty()) "移除目标位置的原字。" else "仅在指定区域写入「$replacement」。"
                }
            }
        }
        targets = changed.ifEmpty { listOf(line) }
        protectedRects = locked
        val centers = targets.take(20).joinToString("、") {
            val rect = map(it)
            "(${rect.centerX().toInt()},${rect.centerY().toInt()})"
        }
        prompt = "$instruction 目标中心坐标（以左上为原点、1024×1024）：$centers。" +
            "只编辑目标位置，逐字模仿相邻原字的字形、字重、斜切、描边、阴影、材质、曲面和反光。" +
            "严格保持画布尺寸比例、原始构图、位置和周边背景，不移动其他文字。"
    }

    fun reference(source: Bitmap): Bitmap = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888).apply {
        val canvas = Canvas(this)
        canvas.drawColor(Color.BLACK)
        canvas.clipRect(viewport)
        canvas.drawBitmap(source, null, map(bounds), Paint(Paint.FILTER_BITMAP_FLAG))
    }

    fun requestMask(forWanx: Boolean): Bitmap = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888).apply {
        val canvas = Canvas(this)
        val background = if (forWanx) Color.BLACK else Color.WHITE
        canvas.drawColor(background)
        canvas.clipRect(viewport)
        val paint = Paint().apply {
            color = Color.WHITE
            if (!forWanx) xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR)
        }
        targets.forEach { canvas.drawRect(map(expand(it)), paint) }
        paint.xfermode = null
        paint.color = background
        protectedRects.forEach { canvas.drawRect(map(it), paint) }
    }

    fun verificationImage(source: Bitmap): Bitmap {
        val rect = RectF(line).apply {
            inset(-max(2f, height() * 0.15f), -max(2f, height() * 0.12f))
            intersect(bounds)
        }
        val pixels = pixelBounds(rect, source.width, source.height)
        val scale = (48f / pixels.height()).coerceIn(1f, 3f)
        val w = ceil(pixels.width() * scale).toInt().coerceAtLeast(32)
        val h = ceil(pixels.height() * scale).toInt().coerceAtLeast(32)
        return Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).apply {
            val canvas = Canvas(this)
            canvas.drawColor(Color.WHITE)
            canvas.drawBitmap(source, pixels, RectF(0f, 0f, pixels.width() * scale, pixels.height() * scale),
                Paint(Paint.FILTER_BITMAP_FLAG))
        }
    }

    fun composite(source: Bitmap, result: Bitmap): Bitmap {
        require(abs(result.width - result.height) <= 2) { "模型返回的画布比例已改变，无法对齐原图" }
        val w = crop.width().toInt()
        val h = crop.height().toInt()
        val generated = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val outputSide = side / scale
        val left = -viewport.left / scale
        val top = -viewport.top / scale
        Canvas(generated).drawBitmap(result, null, RectF(left, top, left + outputSide, top + outputSide),
            Paint(Paint.FILTER_BITMAP_FLAG))
        val alpha = ByteArray(w * h)
        for (rect in targets) {
            val area = expand(rect).apply { offset(-crop.left, -crop.top) }
            val feather = max(1f, rect.height() * 0.10f)
            val pixels = pixelBounds(area, w, h)
            for (y in pixels.top until pixels.bottom) for (x in pixels.left until pixels.right) {
                val px = x + 0.5f
                val py = y + 0.5f
                val depth = min(min(px - area.left, area.right - px), min(py - area.top, area.bottom - py))
                val t = (depth / feather).coerceIn(0f, 1f)
                val i = y * w + x
                alpha[i] = max(alpha[i].toInt() and 255, (255 * t * t * (3 - 2 * t)).toInt()).toByte()
            }
        }
        for (rect in protectedRects) {
            val pixels = pixelBounds(RectF(rect).apply { offset(-crop.left, -crop.top) }, w, h)
            for (y in pixels.top until pixels.bottom) {
                alpha.fill(0, y * w + pixels.left, y * w + pixels.right)
            }
        }
        val original = IntArray(w * h)
        val edited = IntArray(w * h)
        source.getPixels(original, 0, w, crop.left.toInt(), crop.top.toInt(), w, h)
        generated.getPixels(edited, 0, w, 0, 0, w, h)
        generated.recycle()
        val shifts = intArrayOf(16, 8, 0)
        val delta = IntArray(shifts.size)
        var count = 0
        for (i in alpha.indices) {
            if ((alpha[i].toInt() and 255) !in 11..59) continue
            if (Color.alpha(original[i]) != 255 || Color.alpha(edited[i]) != 255) continue
            shifts.forEachIndexed { channel, shift ->
                delta[channel] += (component(original[i], shift) - component(edited[i], shift)).coerceIn(-18, 18)
            }
            count++
        }
        val composed = source.copy(Bitmap.Config.ARGB_8888, true) ?: error("无法复制原图")
        for (y in 0 until h) {
            // Write only spans selected by the feathered mask.
            var start = -1
            for (x in 0..w) {
                val i = y * w + x
                val a = if (x < w) alpha[i].toInt() and 255 else 0
                if (a == 0) {
                    if (start >= 0) {
                        composed.setPixels(original, y * w + start, w, crop.left.toInt() + start,
                            crop.top.toInt() + y, x - start, 1)
                        start = -1
                    }
                    continue
                }
                if (start < 0) start = x
                var pixel = ((Color.alpha(edited[i]) * a + Color.alpha(original[i]) * (255 - a) + 127) / 255) shl 24
                shifts.forEachIndexed { channel, shift ->
                    val value = (component(edited[i], shift) + delta[channel] / max(1, count)).coerceIn(0, 255)
                    pixel = pixel or (((value * a + component(original[i], shift) * (255 - a) + 127) / 255) shl shift)
                }
                original[i] = pixel
            }
        }
        return composed
    }

    private fun component(color: Int, shift: Int) = (color ushr shift) and 255

    private fun pixelBounds(area: RectF, width: Int, height: Int) = Rect(
        floor(area.left).toInt().coerceIn(0, width), floor(area.top).toInt().coerceIn(0, height),
        ceil(area.right).toInt().coerceIn(0, width), ceil(area.bottom).toInt().coerceIn(0, height)
    )

    private fun map(rect: RectF) = RectF(
        viewport.left + (rect.left - crop.left) * scale, viewport.top + (rect.top - crop.top) * scale,
        viewport.left + (rect.right - crop.left) * scale, viewport.top + (rect.bottom - crop.top) * scale
    )

    private fun expand(rect: RectF) = RectF(rect).apply {
        val padding = max(1f, height() * 0.11f)
        inset(-padding, -padding)
    }
}
