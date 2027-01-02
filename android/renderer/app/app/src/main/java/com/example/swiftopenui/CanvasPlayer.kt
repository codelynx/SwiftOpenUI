package com.example.swiftopenui

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.SweepGradient

/**
 * Plays back what a SwiftUI `Canvas` drew: the numbers of `androidEncode`
 * (AndroidCanvas.swift), read in the order they are written there.
 */
class CanvasPlayer(private val numbers: DoubleArray) {
    private var at = 0
    private fun next(): Float = numbers[at++].toFloat()
    private fun nextInt(): Int = numbers[at++].toInt()

    /** Draws on `canvas`, whose unit is a logical point. */
    fun play(canvas: Canvas) {
        at = 0
        val saves = canvas.save()
        while (at < numbers.size) {
            when (val command = nextInt()) {
                1 -> {
                    val paint = nextPaint()
                    canvas.drawPath(nextPath(), paint)
                }
                2 -> {
                    val paint = nextPaint()
                    nextStroke(paint)
                    canvas.drawPath(nextPath(), paint)
                }
                3 -> canvas.drawPaint(nextPaint())
                4 -> canvas.save()
                5 -> canvas.restore()
                6 -> canvas.scale(next(), next())
                else -> error("Unknown canvas command $command")
            }
        }
        canvas.restoreToCount(saves)
    }

    private fun nextColor(): Int {
        fun level() = (next() * 255).let { Math.round(it).coerceIn(0, 255) }
        val red = level(); val green = level(); val blue = level()
        return Color.argb(level(), red, green, blue)
    }

    private fun nextPaint(): Paint {
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
        when (nextInt()) {
            0 -> paint.color = nextColor()
            1 -> {
                val x0 = next(); val y0 = next(); val x1 = next(); val y1 = next()
                val (colors, locations) = nextStops()
                paint.shader = LinearGradient(x0, y0, x1, y1, colors, locations, Shader.TileMode.CLAMP)
            }
            else -> {
                val x = next(); val y = next(); val start = next()
                val (colors, locations) = nextStops()
                paint.shader = SweepGradient(x, y, colors, locations)
                    .apply { setLocalMatrix(Matrix().apply { setRotate(start, x, y) }) }
            }
        }
        return paint
    }

    private fun nextStops(): Pair<IntArray, FloatArray> {
        val count = nextInt()
        val colors = IntArray(count)
        val locations = FloatArray(count)
        for (i in 0 until count) {
            locations[i] = next()
            colors[i] = nextColor()
        }
        return colors to locations
    }

    private fun nextStroke(paint: Paint) {
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = next()
        paint.strokeCap = arrayOf(Paint.Cap.BUTT, Paint.Cap.ROUND, Paint.Cap.SQUARE)[nextInt()]
        paint.strokeJoin = arrayOf(Paint.Join.MITER, Paint.Join.ROUND, Paint.Join.BEVEL)[nextInt()]
        paint.strokeMiter = 10f
        val phase = next()
        val dash = FloatArray(nextInt()) { next() }
        // An odd number of lengths goes around twice; Android wants pairs.
        val pairs = if (dash.size % 2 == 0) dash else dash + dash
        if (pairs.any { it > 0 }) paint.pathEffect = DashPathEffect(pairs, phase)
    }

    private fun nextPath(): Path {
        val path = Path()
        repeat(nextInt()) {
            when (nextInt()) {
                0 -> path.moveTo(next(), next())
                1 -> path.lineTo(next(), next())
                2 -> path.cubicTo(next(), next(), next(), next(), next(), next())
                3 -> {
                    val x = next(); val y = next(); val radius = next()
                    val circle = RectF(x - radius, y - radius, x + radius, y + radius)
                    val start = next(); val sweep = next()
                    // In halves: a full turn would count as none.
                    path.arcTo(circle, start, sweep / 2, false)
                    path.arcTo(circle, start + sweep / 2, sweep / 2, false)
                }
                4 -> {
                    val x = next(); val y = next(); val rx = next(); val ry = next()
                    if (rx > 0 && ry > 0) path.addOval(RectF(x - rx, y - ry, x + rx, y + ry), Path.Direction.CW)
                }
                else -> path.close()
            }
        }
        return path
    }
}
