package com.example.swiftopenui

import org.junit.Assert.assertEquals
import org.junit.Test

// A Grid's column widths (#256), as core's computeExplicitGridLayout sizes them.
class GridLayoutTest {
    private fun cell(width: Int, span: Int = 1) = GridCellSpec(width, span)

    @Test
    fun eachColumnIsAsWideAsItsWidestCell() {
        // GridRow { "x"; "longer label" } / GridRow { "y"; "z" }
        val columns = gridColumns(listOf(listOf(cell(10), cell(100)), listOf(cell(12), cell(9))), spacing = 0)
        assertEquals(listOf(12, 100), columns.widths)
    }

    @Test
    fun aSpanThatFitsChangesNothing() {
        val rows = listOf(listOf(cell(100), cell(100)), listOf(cell(150, span = 2)))
        assertEquals(listOf(100, 100), gridColumns(rows, spacing = 8).widths)
    }

    @Test
    fun aWideSpanWidensItsColumnsEquallyToFitExactly() {
        // 10 + 8 + 20 = 38; the 101 cell adds 63: 32 and 31.
        val columns = gridColumns(listOf(listOf(cell(10), cell(20)), listOf(cell(101, span = 2))), spacing = 8)
        assertEquals(listOf(42, 51), columns.widths)
        assertEquals(101, columns.spanWidth(0, 2))
        assertEquals(101, columns.totalWidth)
    }

    @Test
    fun theSpacingIsBetweenColumns() {
        val columns = gridColumns(listOf(listOf(cell(20), cell(100), cell(30))), spacing = 8)
        assertEquals(listOf(0, 28, 136), (0 until 3).map(columns::x))
        assertEquals(20 + 100 + 30 + 16, columns.totalWidth)
        assertEquals(128, columns.spanWidth(0, 2))
    }

    @Test
    fun theWidestRowSetsTheColumnCount() {
        // Rows uneven in length: the short row's columns are sized by the others.
        val columns = gridColumns(listOf(listOf(cell(10)), listOf(cell(20), cell(30), cell(40))), spacing = 0)
        assertEquals(listOf(20, 30, 40), columns.widths)
    }

    @Test
    fun aCellSpanningTheGridWidensEveryColumnOnlyIfNeeded() {
        val fits = gridColumns(listOf(listOf(cell(50), cell(50)), listOf(cell(60, SPAN_ALL))), spacing = 0)
        assertEquals(listOf(50, 50), fits.widths)
        val wide = gridColumns(listOf(listOf(cell(50), cell(50)), listOf(cell(130, SPAN_ALL))), spacing = 0)
        assertEquals(listOf(65, 65), wide.widths)
    }

    @Test
    fun aSpanCountsTowardTheColumnCount() {
        // GridRow { a; b; c } / GridRow { d.gridCellColumns(5) }: 5 columns, as in core.
        val columns = gridColumns(listOf(listOf(cell(10), cell(10), cell(10)), listOf(cell(5, span = 5))), spacing = 0)
        assertEquals(5, columns.count)
        assertEquals(listOf(10, 10, 10, 0, 0), columns.widths)
    }

    @Test
    fun anEmptyGridHasOneEmptyColumn() {
        val columns = gridColumns(emptyList(), spacing = 8)
        assertEquals(listOf(0), columns.widths)
        assertEquals(0, columns.totalWidth)
    }
}
