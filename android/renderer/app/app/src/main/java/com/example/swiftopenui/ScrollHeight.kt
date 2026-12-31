package com.example.swiftopenui

import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints

/// The height, in pixels, a scrolling view may take when nothing limits it:
/// far more than any content, and small enough for Compose's Constraints.
const val UNLIMITED_SCROLL_HEIGHT = 200_000

/// The constraints a vertically scrolling view gets. Compose doesn't allow
/// one without a height limit, and stops the app. The app's root scrolls, so
/// it limits nothing, and neither does a ScrollView around another.
///
/// - With a limit (a frame, a sheet), the view scrolls inside it, and a view
///   that `fills` (a List) takes all of it.
/// - Without one, the view is as tall as its content, and what is around it
///   scrolls.
fun scrollConstraints(offered: Constraints, fills: Boolean): Constraints =
    if (offered.hasBoundedHeight) {
        if (fills) offered.copy(minHeight = offered.maxHeight) else offered
    } else {
        offered.copy(maxHeight = maxOf(offered.minHeight, UNLIMITED_SCROLL_HEIGHT))
    }

/// Goes before a vertical scroll: see [scrollConstraints].
fun Modifier.scrollHeight(fills: Boolean = false): Modifier = layout { measurable, offered ->
    val placeable = measurable.measure(scrollConstraints(offered, fills))
    layout(placeable.width, placeable.height) { placeable.place(0, 0) }
}
