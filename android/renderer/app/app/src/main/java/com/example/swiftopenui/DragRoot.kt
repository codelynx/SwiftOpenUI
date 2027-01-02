package com.example.swiftopenui

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.Density

/**
 * The finger on a window or a sheet. Views with a drag add themselves as it
 * goes down; then the root follows it, as a redraw can replace those views.
 * Swift decides what becomes of it (`AndroidDrag`, `DragPress`).
 */
class DragRoot(private val bridge: RenderBridge?) {
    var onNewJson: (String) -> Unit = {}
    private var finger: PointerId? = null
    private var down = Offset.Zero
    private var hasDrag = false

    /** A drag's view was touched, the innermost first. */
    fun Density.add(ids: List<Long>, pointer: PointerId, local: Offset, hasClickInside: Boolean) {
        if (pointer != finger) return
        for (id in ids) {
            send(if (hasDrag) ADD else FIRST, down, id, down - local, hasClickInside)
            hasDrag = true
        }
    }

    private fun Density.send(event: Int, at: Offset, id: Long = 0, origin: Offset = Offset.Zero, hasClickInside: Boolean = false) {
        bridge?.nativeOnDrag(event, id, (at.x / density).toDouble(), (at.y / density).toDouble(),
            (origin.x / density).toDouble(), (origin.y / density).toDouble(), hasClickInside)?.let(onNewJson)
    }

    /** Follows the finger before any view in here sees its events. */
    val modifier = Modifier.pointerInput(this) {
        awaitEachGesture {
            val first = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            finger = first.id
            down = first.position
            hasDrag = false
            try {
                while (true) {
                    val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == first.id } ?: break
                    // The system took the finger.
                    if (!change.pressed && change.isConsumed) break
                    if (!hasDrag) {
                        if (change.pressed) continue else break
                    }
                    send(if (change.pressed) MOVE else RELEASE, change.position)
                    val state = bridge?.nativeDragState() ?: 0
                    val isFar = (change.position - down).getDistance() >= viewConfiguration.touchSlop
                    val isOurs = state == TOOK_PRESS || (state == HOLDS_SCROLLING && isFar)
                    if (isOurs) change.consume()
                    if (!change.pressed) {
                        hasDrag = false
                        break
                    }
                    // Another view took it, such as one that scrolls.
                    if (!isOurs && awaitPointerEvent(PointerEventPass.Final).changes.any { it.id == first.id && it.isConsumed }) break
                }
            } finally {
                if (hasDrag) send(CANCEL, down)
                hasDrag = false
                finger = null
            }
        }
    }

    private companion object {
        const val FIRST = 0
        const val ADD = 1
        const val MOVE = 2
        const val RELEASE = 3
        const val CANCEL = 4
        const val TOOK_PRESS = 1
        const val HOLDS_SCROLLING = 2
    }
}

private val LocalDragRoot = compositionLocalOf<DragRoot?> { null }

/** The root of a window's or a sheet's views. */
@Composable
fun DragRootBox(bridge: RenderBridge?, onNewJson: (String) -> Unit, content: @Composable () -> Unit) {
    val root = remember(bridge) { DragRoot(bridge) }
    root.onNewJson = onNewJson
    Box(root.modifier) { CompositionLocalProvider(LocalDragRoot provides root, content = content) }
}

/** A view with the drags `ids`, "id,id", the innermost first. */
@Composable
fun dragModifier(ids: String): Modifier {
    val root = LocalDragRoot.current
    if (ids.isEmpty() || root == null) return Modifier
    return Modifier.pointerInput(root, ids) {
        val list = ids.split(",").map { it.toLong() }
        awaitEachGesture {
            // A view inside that takes a tap has consumed it.
            val down = awaitFirstDown(requireUnconsumed = false)
            with(root) { add(list, down.id, down.position, down.isConsumed) }
        }
    }
}
