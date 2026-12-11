package com.example.swiftopenui

/**
 * The gaps of a VStack with default spacing (#414), from its "gaps" prop:
 * one per pair of laid-out neighbors (see [isLaidOutType]), in dp.
 * Null when the prop is missing or doesn't match `laidOutCount`; the
 * stack then keeps its uniform `spacing`.
 */
fun stackGaps(prop: String?, laidOutCount: Int): List<Int>? {
    if (prop == null) return null
    val gaps = if (prop.isEmpty()) emptyList() else prop.split(",").map { it.trim().toIntOrNull() ?: return null }
    return if (gaps.size == maxOf(laidOutCount - 1, 0)) gaps else null
}

/** Whether a child takes a place in its stack: modals and empty views don't. */
fun isLaidOutType(type: String): Boolean = type != "sheet" && type != "alert" && type != "empty"
