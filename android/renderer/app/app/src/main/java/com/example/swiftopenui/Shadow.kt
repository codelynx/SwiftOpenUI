package com.example.swiftopenui

import android.graphics.BlendMode
import android.graphics.BlendModeColorFilter
import android.graphics.RenderEffect
import android.graphics.RenderNode
import android.graphics.Shader
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.draw
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Dp
import kotlin.math.ceil

/**
 * SwiftUI's `.shadow`: of what the view draws, not of its bounds. Android can
 * blur a drawing since version 12 (API 31); before, there is no shadow.
 */
fun Modifier.contentShadow(color: Color, radius: Dp, x: Dp, y: Dp): Modifier =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) blurredShadow(color, radius, x, y) else this

@RequiresApi(Build.VERSION_CODES.S)
private fun Modifier.blurredShadow(color: Color, radius: Dp, x: Dp, y: Dp) = drawWithCache {
    val blur = radius.toPx()
    // The blur reaches out of the view.
    val margin = ceil(blur * 3)
    val shadow = RenderNode("shadow").apply {
        setPosition(0, 0, ceil(size.width + margin * 2).toInt(), ceil(size.height + margin * 2).toInt())
        val tint = BlendModeColorFilter(color.toArgb(), BlendMode.SRC_IN)
        // Android's radius r blurs by 0.577 r + 0.5; SwiftUI's by r.
        val androidBlur = (blur - 0.5f) / 0.57735f
        setRenderEffect(
            if (androidBlur > 0) {
                RenderEffect.createColorFilterEffect(tint, RenderEffect.createBlurEffect(androidBlur, androidBlur, Shader.TileMode.DECAL))
            } else RenderEffect.createColorFilterEffect(tint)
        )
    }
    onDrawWithContent {
        val recording = shadow.beginRecording()
        recording.translate(margin, margin)
        draw(this, layoutDirection, Canvas(recording), size) { this@onDrawWithContent.drawContent() }
        shadow.endRecording()

        val canvas = drawContext.canvas.nativeCanvas
        canvas.save()
        canvas.translate(x.toPx() - margin, y.toPx() - margin)
        canvas.drawRenderNode(shadow)
        canvas.restore()
        drawContent()
    }
}
