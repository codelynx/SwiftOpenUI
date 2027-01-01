package com.example.swiftopenui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

// #248: how a row shares out its width when its children don't fit.
class RowWidthsTest {
    private fun text(ideal: Int, min: Int = 40, priority: Double = 0.0) = RowChildSpec(ideal, min, priority)

    @Test
    fun aRowThatFitsKeepsIdealWidths() {
        val children = listOf(text(100), text(120), RowChildSpec(58, 58))
        assertEquals(listOf(100, 120, 58), distributeRowWidths(children, 400))
        assertEquals(listOf(100, 120, 58), distributeRowWidths(children, 278))
    }

    @Test
    fun overflowingTextsShrinkEquallyAndFit() {
        val widths = distributeRowWidths(listOf(text(140), text(135), text(165)), 363)
        assertEquals(listOf(121, 121, 121), widths)
        assertEquals(363, widths.sum())
    }

    @Test
    fun overflowingButtonsShrinkEquallyAndFit() {
        // Four buttons (label estimate + 48 dp padding), min 58 dp each.
        val buttons = listOf(138, 147, 147, 129).map { RowChildSpec(it, 58) }
        val widths = distributeRowWidths(buttons, 355)
        assertEquals(355, widths.sum())
        assertTrue(widths.all { it in 88..89 })
    }

    @Test
    fun aNarrowChildKeepsItsWidthAndTheRestShareWhatIsLeft() {
        // "Name:" fits its share, so the long text gets the rest.
        val widths = distributeRowWidths(listOf(text(45), text(480)), 363)
        assertEquals(listOf(45, 318), widths)
    }

    @Test
    fun aLowerPriorityShrinksFirst() {
        val widths = distributeRowWidths(listOf(text(250, priority = 1.0), text(270)), 363)
        assertEquals(listOf(250, 113), widths)
    }

    @Test
    fun aHigherPriorityLeavesTheOthersTheirMinimum() {
        val widths = distributeRowWidths(listOf(text(500, priority = 1.0), text(270, min = 60)), 363)
        assertEquals(listOf(303, 60), widths)
    }

    @Test
    fun aFixedChildKeepsItsWidth() {
        val widths = distributeRowWidths(listOf(RowChildSpec(230, 40, fixed = true), text(270)), 363)
        assertEquals(listOf(230, 133), widths)
    }

    @Test
    fun aChildNeverGoesBelowItsMinimum() {
        // Too narrow even for the minimums: each keeps its minimum (overflows).
        val widths = distributeRowWidths(listOf(text(200, min = 80), text(200, min = 80)), 100)
        assertEquals(listOf(80, 80), widths)
    }

    /** A view that fills asks for the whole row; a Spacer comes last (#662). */
    @Test
    fun viewsThatFillShareWhatTheOthersLeave() {
        val fills = RowChildSpec(363, 0)
        val spacer = RowChildSpec(363, 0, priority = Double.NEGATIVE_INFINITY)
        assertEquals(listOf(45, 318), distributeRowWidths(listOf(text(45), fills), 363))
        assertEquals(listOf(159, 159, 45), distributeRowWidths(listOf(fills, fills, text(45)), 363))
        assertEquals(listOf(318, 0, 45), distributeRowWidths(listOf(fills, spacer, text(45)), 363))
        assertEquals(listOf(45, 273, 45), distributeRowWidths(listOf(text(45), spacer, text(45)), 363))
        // A long text leaves the Spacer nothing, and the text after it its place.
        assertEquals(listOf(318, 0, 45), distributeRowWidths(listOf(text(900), spacer, text(45)), 363))
    }
}
