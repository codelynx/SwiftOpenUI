package com.example.swiftopenui

/**
 * One cell of a Grid row: its own width and how many columns it spans.
 * A span of [SPAN_ALL] covers every column (a Grid child that isn't a GridRow).
 */
data class GridCellSpec(val width: Int, val span: Int = 1)

/** [GridCellSpec.span] for a cell that spans the whole grid. */
const val SPAN_ALL = 0

/** A Grid's columns: their widths and the spacing between them, in px. */
data class GridColumns(val widths: List<Int>, val spacing: Int) {
    val count: Int get() = widths.size

    /** The grid's width: its columns and the spacing between them. */
    val totalWidth: Int get() = widths.sum() + spacing * (count - 1).coerceAtLeast(0)

    /** The left edge of [column]. */
    fun x(column: Int): Int = widths.take(column).sum() + spacing * column

    /** The width of [span] columns from [column], with the spacing between them. */
    fun spanWidth(column: Int, span: Int): Int {
        val end = minOf(count, column + span)
        if (end <= column) return 0
        return widths.subList(column, end).sum() + spacing * (end - column - 1)
    }
}

/** The number of columns a cell covers in a grid of [count] columns. */
fun GridCellSpec.columns(count: Int): Int = if (span == SPAN_ALL) count else span.coerceAtLeast(1)

/**
 * A Grid's column widths, as core's computeExplicitGridLayout sizes them
 * (#250, #256): each column as wide as its widest single-column cell; then a
 * cell spanning several columns widens them, sharing the extra equally (the
 * remainder to the first ones, so they fit it exactly), only when they're
 * narrower than it, with the spacing between them.
 *
 * The grid has as many columns as its widest row, at least 1.
 */
fun gridColumns(rows: List<List<GridCellSpec>>, spacing: Int): GridColumns {
    val count = rows.maxOfOrNull { row ->
        row.filter { it.span != SPAN_ALL }.sumOf { it.span.coerceAtLeast(1) }
    }?.coerceAtLeast(1) ?: 1
    val widths = MutableList(count) { 0 }

    // Single-column cells first: each column takes its widest one.
    for (row in rows) {
        var column = 0
        for (cell in row) {
            val span = cell.columns(count)
            if (span == 1 && column < count) widths[column] = maxOf(widths[column], cell.width)
            column += span
        }
    }
    // Then spanning cells: widen their columns equally if they're short.
    for (row in rows) {
        var column = 0
        for (cell in row) {
            val span = cell.columns(count)
            val end = minOf(count, column + span)
            if (span > 1 && end > column) {
                val n = end - column
                val current = widths.subList(column, end).sum() + spacing * (n - 1)
                if (cell.width > current) {
                    val extra = cell.width - current
                    for (i in 0 until n) widths[column + i] += extra / n + if (i < extra % n) 1 else 0
                }
            }
            column += span
        }
    }
    return GridColumns(widths, spacing)
}
