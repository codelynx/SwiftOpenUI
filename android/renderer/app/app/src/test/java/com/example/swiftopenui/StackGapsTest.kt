package com.example.swiftopenui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// #414: a VStack with default spacing carries a gap per pair of neighbors.
class StackGapsTest {
    @Test
    fun parsesOneGapPerPair() {
        assertEquals(listOf(0, 8, 0), stackGaps("0,8,0", 4))
        assertEquals(emptyList<Int>(), stackGaps("", 1))
        assertEquals(emptyList<Int>(), stackGaps("", 0))
    }

    @Test
    fun missingOrMismatchedGapsKeepTheUniformSpacing() {
        assertNull(stackGaps(null, 3))
        assertNull(stackGaps("0,8", 4))
        assertNull(stackGaps("0,x", 3))
    }

    @Test
    fun modalsAndEmptyViewsAreNotLaidOut() {
        assertFalse(isLaidOutType("sheet"))
        assertFalse(isLaidOutType("alert"))
        assertFalse(isLaidOutType("empty"))
        assertTrue(isLaidOutType("text"))
        assertTrue(isLaidOutType("spacer"))
    }
}
