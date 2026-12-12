package com.wangbxd.snapocr.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangbxd.snapocr.model.NormalizedQuad
import com.wangbxd.snapocr.service.DocumentImageProcessor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.hypot
import kotlin.math.min

/**
 * Android 纯离线四角拖拽透视矫正页：兼容所有无 GMS 国产机型。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentQuadCropScreen(
    bitmaps: List<Bitmap>,
    title: String = "调整文档边缘",
    onComplete: (List<Bitmap>) -> Unit,
    onCancel: () -> Unit
) {
    var index by remember { mutableIntStateOf(0) }
    var quad by remember(index) { mutableStateOf(NormalizedQuad.INSET) }
    var containerSize by remember { mutableStateOf(IntSize.Zero) }
    var activeCorner by remember { mutableIntStateOf(-1) }
    var isProcessing by remember { mutableStateOf(false) }
    val results = remember { mutableListOf<Bitmap>() }
    val scope = rememberCoroutineScope()

    val current = bitmaps.getOrNull(index)

    Scaffold(
        containerColor = Color.Black,
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(title, color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                        if (bitmaps.size > 1) {
                            Text("第 ${index + 1} / ${bitmaps.size} 张", color = Color.LightGray, fontSize = 11.sp)
                        }
                    }
                },
                navigationIcon = {
                    IconButton(onClick = onCancel) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "取消", tint = Color.White)
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color(0xFF111318))
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .onSizeChanged { containerSize = it },
                contentAlignment = Alignment.Center
            ) {
                if (current != null) {
                    val imgBitmap = remember(current) { current.asImageBitmap() }
                    val fitRect = remember(containerSize, current) {
                        if (containerSize.width <= 0 || containerSize.height <= 0) {
                            FloatArray(4)
                        } else {
                            val pad = 24f
                            val availW = (containerSize.width - pad * 2).coerceAtLeast(1f)
                            val availH = (containerSize.height - pad * 2).coerceAtLeast(1f)
                            val scale = min(availW / current.width, availH / current.height)
                            val w = current.width * scale
                            val h = current.height * scale
                            val left = (containerSize.width - w) / 2f
                            val top = (containerSize.height - h) / 2f
                            floatArrayOf(left, top, w, h)
                        }
                    }

                    Image(
                        bitmap = imgBitmap,
                        contentDescription = null,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(12.dp)
                    )

                    Canvas(
                        modifier = Modifier
                            .fillMaxSize()
                            .pointerInput(fitRect, index) {
                                detectDragGestures(
                                    onDragStart = { start ->
                                        val left = fitRect[0]; val top = fitRect[1]
                                        val w = fitRect[2].coerceAtLeast(1f); val h = fitRect[3].coerceAtLeast(1f)
                                        val pts = quad.points().map { (nx, ny) -> Offset(left + nx * w, top + ny * h) }
                                        var bestIdx = -1
                                        var bestDist = 110f
                                        pts.forEachIndexed { i, pt ->
                                            val d = hypot((pt.x - start.x).toDouble(), (pt.y - start.y).toDouble()).toFloat()
                                            if (d < bestDist) {
                                                bestDist = d
                                                bestIdx = i
                                            }
                                        }
                                        activeCorner = bestIdx
                                    },
                                    onDragEnd = { activeCorner = -1 },
                                    onDragCancel = { activeCorner = -1 },
                                    onDrag = { change, _ ->
                                        if (activeCorner in 0..3) {
                                            change.consume()
                                            val left = fitRect[0]; val top = fitRect[1]
                                            val w = fitRect[2].coerceAtLeast(1f); val h = fitRect[3].coerceAtLeast(1f)
                                            val nx = (change.position.x - left) / w
                                            val ny = (change.position.y - top) / h
                                            quad = quad.withCorner(activeCorner, nx, ny)
                                        }
                                    }
                                )
                            }
                    ) {
                        val left = fitRect[0]; val top = fitRect[1]
                        val w = fitRect[2]; val h = fitRect[3]
                        if (w > 1f && h > 1f) {
                            val pts = quad.points().map { (nx, ny) -> Offset(left + nx * w, top + ny * h) }
                            val path = Path().apply {
                                moveTo(pts[0].x, pts[0].y)
                                lineTo(pts[1].x, pts[1].y)
                                lineTo(pts[2].x, pts[2].y)
                                lineTo(pts[3].x, pts[3].y)
                                close()
                            }
                            drawPath(path, color = Color(0x2AF97316))
                            drawPath(path, color = Color(0xFFF97316), style = Stroke(width = 5f))
                            pts.forEachIndexed { idx, pt ->
                                val r = if (idx == activeCorner) 28f else 22f
                                drawCircle(color = Color.White, radius = r, center = pt)
                                drawCircle(color = Color(0xFFF97316), radius = r, center = pt, style = Stroke(width = 6f))
                            }
                        }
                    }
                }

                if (isProcessing) {
                    Box(
                        modifier = Modifier
                            .background(Color(0xAA000000))
                            .padding(20.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        CircularProgressIndicator(color = Color(0xFFF97316))
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.Center
            ) {
                OutlinedButton(
                    onClick = { quad = NormalizedQuad.FULL },
                    enabled = !isProcessing
                ) {
                    Text("全图", color = Color.White)
                }
                Spacer(Modifier.width(12.dp))
                OutlinedButton(
                    onClick = { quad = NormalizedQuad.INSET },
                    enabled = !isProcessing
                ) {
                    Text("重置四边", color = Color.White)
                }
            }

            Button(
                onClick = {
                    val bmp = current ?: return@Button
                    isProcessing = true
                    val selected = quad
                    scope.launch {
                        val corrected = withContext(Dispatchers.Default) {
                            DocumentImageProcessor.perspectiveCorrect(bmp, selected)
                        }
                        results.add(corrected)
                        isProcessing = false
                        if (index + 1 < bitmaps.size) {
                            index += 1
                        } else {
                            onComplete(results.toList())
                        }
                    }
                },
                enabled = !isProcessing && current != null,
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFF97316)),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    if (index + 1 < bitmaps.size) "确认并处理下一张" else "完成矫正",
                    fontWeight = FontWeight.Bold
                )
            }
        }
    }
}
