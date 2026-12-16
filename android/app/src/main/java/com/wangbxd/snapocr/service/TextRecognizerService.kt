package com.wangbxd.snapocr.service

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.graphics.RectF
import android.net.Uri
import androidx.exifinterface.media.ExifInterface
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.wangbxd.snapocr.model.RecognizedTextBlock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withContext
import kotlin.math.abs

data class OCRResult(
    val normalizedBitmap: Bitmap,
    val blocks: List<RecognizedTextBlock>
) {
    val fullText: String
        get() = blocks.joinToString("\n") { it.currentText }
}

object TextRecognizerService {
    private val recognizer by lazy {
        TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    }

    suspend fun loadUprightBitmap(context: Context, uri: Uri, maxEdge: Int = 2400): Bitmap =
        withContext(Dispatchers.IO) {
            val boundsOptions = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(uri)?.use {
                BitmapFactory.decodeStream(it, null, boundsOptions)
            }
            var sampleSize = 1
            while (boundsOptions.outWidth / sampleSize > maxEdge ||
                boundsOptions.outHeight / sampleSize > maxEdge
            ) {
                sampleSize *= 2
            }

            val decodeOptions = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val rawBitmap = context.contentResolver.openInputStream(uri)?.use {
                BitmapFactory.decodeStream(it, null, decodeOptions)
            } ?: throw IllegalStateException("无法读取所选图片")

            val orientation = context.contentResolver.openInputStream(uri)?.use {
                ExifInterface(it).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            } ?: ExifInterface.ORIENTATION_NORMAL

            rotateBitmapIfNeeded(rawBitmap, orientation)
        }

    suspend fun recognize(bitmap: Bitmap): OCRResult = withContext(Dispatchers.Default) {
        val ocrParams = AgentPolicyStore.latestOcrParams()
        val tiltDegThreshold = Math.toDegrees(ocrParams.fragmentTiltRad).toFloat()
        val shortLatinHeightThreshold = ocrParams.fragmentShortLatinHeight.toFloat()
        val inputImage = InputImage.fromBitmap(bitmap, 0)
        val visionText = recognizer.process(inputImage).await()
        val blocks = mutableListOf<RecognizedTextBlock>()

        for (block in visionText.textBlocks) {
            for (line in block.lines) {
                val trimmed = line.text.trim()
                val box = line.boundingBox ?: continue
                if (trimmed.isEmpty()) continue
                val angle = if (abs(line.angle) < 1.2f) 0f else line.angle
                // ML Kit reports symbol boxes in the upright bitmap and line text uses UTF-16 indices.
                val boxes = MutableList<RectF?>(line.text.length) { null }
                var nextIndex = 0
                for (element in line.elements) {
                    val start = line.text.indexOf(element.text, nextIndex)
                    if (start < 0) continue
                    nextIndex = start + element.text.length
                    var symbolIndex = start
                    for (symbol in element.symbols) {
                        val index = line.text.indexOf(symbol.text, symbolIndex)
                        if (index < 0 || index + symbol.text.length > nextIndex) break
                        val rect = symbol.boundingBox
                        symbolIndex = index + symbol.text.length
                        if (rect != null) for (i in index until symbolIndex) boxes[i] = RectF(rect)
                    }
                    if (element.text.codePointCount(0, element.text.length) == 1) {
                        val rect = element.boundingBox
                        if (rect != null) for (i in start until nextIndex) {
                            if (boxes[i] == null) boxes[i] = RectF(rect)
                        }
                    }
                }
                val trimStart = line.text.indexOf(trimmed)
                var cleanText = trimmed
                var finalCharBoxes = boxes.subList(trimStart, trimStart + trimmed.length).toList()
                var adjustedBox = RectF(box)

                // Trim isolated trailing crease/shadow artifact glyph driven by OCRPolicyParams
                if (cleanText.length >= 4 && finalCharBoxes.size == cleanText.length) {
                    val last = finalCharBoxes.last()
                    val prev = finalCharBoxes[finalCharBoxes.size - 2]
                    if (last != null && prev != null) {
                        val prevWidths = finalCharBoxes.dropLast(1).mapNotNull { it?.width() }.filter { it > 0f }
                        val avgWidth = if (prevWidths.isNotEmpty()) prevWidths.sum() / prevWidths.size else 0f
                        val gap = last.left - prev.right
                        val weirdGap = avgWidth > 0f && gap > avgWidth * ocrParams.trailingGapRatio.toFloat()
                        val weirdShape = last.width() > 0f && last.height() > 0f &&
                            (last.height() / last.width() > ocrParams.trailingAspectRatio.toFloat() ||
                                last.width() < avgWidth * ocrParams.trailingNarrowRatio.toFloat())
                        val lineConf = line.confidence ?: 1.0f
                        if ((weirdGap || weirdShape) && lineConf < ocrParams.trailingMaxConfidence.toFloat()) {
                            cleanText = cleanText.dropLast(1)
                            finalCharBoxes = finalCharBoxes.dropLast(1)
                            val union = RectF()
                            var initialized = false
                            for (b in finalCharBoxes) {
                                if (b != null) {
                                    if (!initialized) {
                                        union.set(b)
                                        initialized = true
                                    } else {
                                        union.union(b)
                                    }
                                }
                            }
                            if (initialized && !union.isEmpty) adjustedBox = union
                        }
                    }
                }

                val asciiLettersOnly = cleanText.all { it in 'A'..'Z' || it in 'a'..'z' }
                val symbolsOnly = cleanText.all { !it.isLetterOrDigit() }
                val isTiltedDecorative = abs(angle) > tiltDegThreshold
                val relHeight = adjustedBox.height() / bitmap.height.coerceAtLeast(1)
                val lineConf = line.confidence ?: 1.0f
                val isShortLatinFragment = asciiLettersOnly && cleanText.length <= 3 &&
                    (relHeight < shortLatinHeightThreshold || lineConf < ocrParams.trailingMaxConfidence.toFloat())
                val isSymbolFragment = lineConf < ocrParams.fragmentMinConfidence.toFloat() || (symbolsOnly && cleanText.length <= 2)
                blocks.add(
                    RecognizedTextBlock(
                        originalText = cleanText,
                        boundingBox = adjustedBox,
                        rotationDegrees = angle,
                        charBoxes = finalCharBoxes,
                        isFragmentNoise = isTiltedDecorative || isShortLatinFragment || isSymbolFragment
                    )
                )
            }
        }
        OCRResult(normalizedBitmap = bitmap, blocks = blocks)
    }

    private fun rotateBitmapIfNeeded(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
            else -> return bitmap
        }
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (rotated != bitmap) bitmap.recycle()
        return rotated
    }
}
