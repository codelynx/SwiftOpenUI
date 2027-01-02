package com.example.swiftopenui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context

/// JNI bridge to Swift BackendAndroid.
class RenderBridge {
    /// Legacy: render a named example to a JSON render tree (one-shot, no state).
    external fun nativeRenderApp(name: String): String

    /// Create a session for a named example. Returns initial JSON render tree.
    /// The session lives in Swift module scope (survives Activity recreation).
    external fun nativeCreateSession(name: String): String

    /// Handle a button click. Returns new JSON if @State changed, or null if not.
    external fun nativeOnButtonClick(nodeId: Long): String?

    /// Handle a text input change. Returns new JSON if @State changed, or null if not.
    external fun nativeOnTextInput(nodeId: Long, text: String): String?

    external fun nativeOnToggleChange(nodeId: Long, isOn: Boolean): String?

    external fun nativeOnSliderChange(nodeId: Long, value: Double): String?

    /// The finger and a drag under it, in logical points (see DragRoot). Returns
    /// new JSON if @State changed.
    external fun nativeOnDrag(event: Int, nodeId: Long, x: Double, y: Double, originX: Double, originY: Double, hasClickInside: Boolean): String?

    /// After a drag event: 1 = a drag took the press, 2 = it isn't to scroll, 0.
    external fun nativeDragState(): Int

    /// Draw a canvas at a size in logical points: the numbers for CanvasPlayer.
    external fun nativeDrawCanvas(nodeId: Long, width: Double, height: Double): DoubleArray?

    /// Notify Swift of a focus change, which updates @FocusState. Returns new JSON.
    external fun nativeOnFocusChange(nodeId: Long, hasFocus: Boolean): String?

    /// The size of a GeometryReader, in logical points. Returns new JSON if it's a new one.
    external fun nativeOnGeometry(nodeId: Long, width: Double, height: Double): String?

    companion object {
        private var loaded = false
        var loadError: String? = null

        init {
            try {
                System.loadLibrary("BackendAndroid")
                loaded = true
            } catch (e: UnsatisfiedLinkError) {
                loadError = e.message
            }
        }

        val isLoaded get() = loaded

        /// Set by the Activity; the application, so it outlives that.
        var application: Context? = null

        /// Called from Swift, for Clipboard.copy.
        @JvmStatic
        fun copy(text: String) {
            application?.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText(null, text))
        }
    }
}
