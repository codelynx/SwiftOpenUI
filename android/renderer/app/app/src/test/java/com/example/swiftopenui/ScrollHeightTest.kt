package com.example.swiftopenui

import androidx.compose.ui.unit.Constraints
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ScrollHeightTest {
    @Test
    fun aLimitedHeightIsKept() {
        val offered = Constraints(maxWidth = 1080, maxHeight = 500)
        assertEquals(offered, scrollConstraints(offered, fills = false))
    }

    @Test
    fun aListFillsALimitedHeight() {
        val result = scrollConstraints(Constraints(maxWidth = 1080, maxHeight = 500), fills = true)
        assertEquals(500, result.minHeight)
        assertEquals(500, result.maxHeight)
    }

    /** Inside another scroll view: limited, as Compose needs, and not filled. */
    @Test
    fun anUnlimitedHeightGetsALimit() {
        for (fills in listOf(false, true)) {
            for (width in listOf(1080, 8000, Constraints.Infinity)) {
                val result = scrollConstraints(Constraints(minHeight = 40, maxWidth = width), fills)
                assertTrue(result.hasBoundedHeight)
                assertEquals(40, result.minHeight)
                assertEquals(UNLIMITED_SCROLL_HEIGHT, result.maxHeight)
                assertEquals(width, result.maxWidth)
            }
        }
    }
}
