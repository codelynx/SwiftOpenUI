package com.example.swiftopenui

/**
 * One child of a row, for sharing out the row's width (#248).
 *
 * @property ideal the width it wants.
 * @property min the narrowest it can be: the longest word of a text, a
 *   button's minimum width.
 * @property priority its `.layoutPriority` (0 by default).
 * @property fixed whether it keeps its ideal width (`.fixedSize()`, a divider).
 */
data class RowChildSpec(
    val ideal: Int,
    val min: Int,
    val priority: Double = 0.0,
    val fixed: Boolean = false,
)

/**
 * The width of each child of a row given `available` (the row's width less
 * its spacing), as SwiftUI's HStack shares it out.
 *
 * - When every child's ideal width fits, each gets it.
 * - Otherwise fixed children keep their ideal width. The rest are served in
 *   descending priority, each group leaving the lower groups their minimum
 *   widths. Within a group the narrowest is served first, and each child gets
 *   its equal share of what's left, no more than its ideal width and no less
 *   than its minimum. So equal children shrink equally, and a lower priority
 *   shrinks first.
 * - A row whose minimum widths alone don't fit still overflows.
 */
fun distributeRowWidths(children: List<RowChildSpec>, available: Int): List<Int> {
    val ideals = children.map { it.ideal }
    if (ideals.sum() <= available) return ideals

    val mins = children.map { if (it.fixed) it.ideal else minOf(it.min, it.ideal) }
    val widths = IntArray(children.size)
    var remaining = available
    for (i in children.indices) {
        if (children[i].fixed) {
            widths[i] = ideals[i]
            remaining -= ideals[i]
        }
    }

    val flexible = children.indices.filter { !children[it].fixed }
    val priorities = flexible.map { children[it].priority }.distinct().sortedDescending()
    for (priority in priorities) {
        val group = flexible.filter { children[it].priority == priority }.sortedBy { ideals[it] }
        val lowerMins = flexible.filter { children[it].priority < priority }.sumOf { mins[it] }
        var space = remaining - lowerMins
        var count = group.size
        for (i in group) {
            val share = maxOf(0, space) / count
            val width = maxOf(mins[i], minOf(ideals[i], share))
            widths[i] = width
            space -= width
            count -= 1
        }
        remaining -= group.sumOf { widths[it] }
    }
    return widths.toList()
}
