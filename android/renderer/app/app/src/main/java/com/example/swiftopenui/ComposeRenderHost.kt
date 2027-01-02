package com.example.swiftopenui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.material3.*
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.horizontalScroll
import androidx.compose.runtime.*
import kotlin.math.roundToInt
import androidx.compose.ui.Alignment
import androidx.compose.ui.BiasAlignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.draw.alpha
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.takeOrElse
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import org.json.JSONArray
import org.json.JSONObject

/** Whether a node is a direct child of a row Swift laid out: RenderSwiftRow,
 *  not the node, applies its size and position (#248). */
private val LocalSwiftRowChild = compositionLocalOf { false }

/** In a row of a List, but not in a sheet shown from it. */
private val LocalInListRow = compositionLocalOf { false }

/** Inside a frame with a height: what fills has a height to fill. Not in the
 *  window or a ScrollView, which scroll. */
private val LocalHasHeight = compositionLocalOf { false }

/** The stack a view is in is a row: a Divider is upright. */
private val LocalInRow = compositionLocalOf { false }

/// Compose-based renderer: JSON render tree → @Composable tree.
/// Replaces the imperative RenderHost for Compose-based rendering.
@OptIn(ExperimentalMaterial3Api::class)
object ComposeRenderHost {

    /// Callback invoked when a button is clicked. Set by MainActivity.
    var onButtonClick: ((Long) -> String?)? = null

    /// Callback invoked when text input changes. Set by MainActivity.
    var onTextInput: ((Long, String) -> String?)? = null

    /// Callback invoked when toggle changes. Set by MainActivity.
    var onToggleChange: ((Long, Boolean) -> String?)? = null

    /// Callback invoked when slider changes. Set by MainActivity.
    var onSliderChange: ((Long, Double) -> String?)? = null

    /// Callback invoked when focus changes. Set by MainActivity.
    var onFocusChange: ((Long, Boolean) -> String?)? = null

    /// For drags and canvases, which need more than a callback. Set by MainActivity.
    var bridge: RenderBridge? = null

    /// The back button nodeId from the current NavigationStack, or 0 if at root.
    /// Updated each time a navigationStack node is rendered.
    var currentBackNodeId: Long = 0

    /// Callback to update the root JSON (used by system back button).
    var onJsonUpdate: ((String) -> Unit)? = null

    @Composable
    fun RenderFromJSON(json: String, onNewJson: (String) -> Unit) {
        val root = remember(json) { JSONObject(json) }
        DragRootBox(bridge, onNewJson) { RenderNode(root, onNewJson) }
    }

    @Composable
    private fun RenderNode(node: JSONObject, onNewJson: (String) -> Unit) {
        val type = node.getString("type")
        val nodeId = node.optString("id", "0").toLongOrNull() ?: 0L
        val props = if (node.has("props")) node.getJSONObject("props") else JSONObject()
        val children = if (node.has("children")) node.getJSONArray("children") else JSONArray()
        val focusedProp = props.optString("focused", "")

        // Focus handling
        val focusRequester = remember { FocusRequester() }
        var focusModifier = Modifier as Modifier
        if (focusedProp.isNotEmpty() && nodeId != 0L) {
            // It's also called at first, without a change.
            var wasFocused by remember { mutableStateOf(false) }
            focusModifier = Modifier
                .focusRequester(focusRequester)
                .onFocusChanged { state ->
                    if (state.isFocused != wasFocused) {
                        wasFocused = state.isFocused
                        onFocusChange?.invoke(nodeId, state.isFocused)?.let(onNewJson)
                    }
                }
        }

        val dragModifier = dragModifier(props.optString("drags", ""))

        val tapModifier = tapModifier(props) { id ->
            onButtonClick?.invoke(id)?.let(onNewJson)
        }

        // Layout handling (Swift-driven absolute positioning). A child of a
        // row Swift laid out is sized and placed by RenderSwiftRow instead,
        // and a Swift-laid row sizes itself to its content (#248).
        val inSwiftRow = LocalSwiftRowChild.current
        val layout = if (node.has("layout")) node.getJSONObject("layout") else null
        var layoutModifier = Modifier as Modifier
        if (layout != null && !inSwiftRow && type != "hstack") {
            val lx = layout.optDouble("x", Double.NaN)
            val ly = layout.optDouble("y", Double.NaN)
            val lw = layout.optDouble("width", Double.NaN)
            val lh = layout.optDouble("height", Double.NaN)
            if (!lx.isNaN() && !ly.isNaN()) {
                layoutModifier = layoutModifier.absoluteOffset(lx.dp, ly.dp)
            }
            if (!lw.isNaN()) {
                layoutModifier = layoutModifier.width(lw.dp)
            }
            if (!lh.isNaN()) {
                layoutModifier = layoutModifier.height(lh.dp)
            }
        }

        // A color or shape is as tall as its frame's minimum where nothing gives a height.
        Box(layoutModifier.then(dragModifier).then(tapModifier), propagateMinConstraints = type in colorTypes) {
            CompositionLocalProvider(
                LocalSwiftRowChild provides false,
                LocalInRow provides (LocalInRow.current && type !in containerTypes)
            ) {
            when (type) {
                "window" -> {
                    RenderContainer(children, onNewJson)
                    if (props.optString("clearFocus", "") == "true") {
                        val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
                        LaunchedEffect(Unit) { focusManager.clearFocus() }
                    }
                }
                "text" -> RenderText(props)
                "button" -> RenderButton(nodeId, props, children, onNewJson)
                "textfield" -> RenderTextField(nodeId, props, focusModifier, onNewJson)
                "securefield" -> RenderSecureField(nodeId, props, focusModifier, onNewJson)
                "texteditor" -> RenderTextEditor(nodeId, props, focusModifier, onNewJson)
                "toggle" -> RenderToggle(nodeId, props, onNewJson)
                "slider" -> RenderSlider(nodeId, props, onNewJson)
                "vstack" -> RenderVStack(node, props, children, onNewJson)
                "hstack" -> RenderHStack(node, props, children, onNewJson)
                "zstack" -> RenderZStack(node, props, children, onNewJson)
                "overlay" -> RenderOverlay(props, children, onNewJson)
                "shadow" -> RenderShadow(props, children, onNewJson)
                "geometry" -> RenderGeometry(nodeId, children, onNewJson)
                "grid" -> RenderGrid(props, children, onNewJson)
                // A GridRow outside a Grid is a Group, as in SwiftUI (#256).
                "gridrow" -> RenderContainer(children, onNewJson)
                "scrollview" -> RenderScrollView(props, children, onNewJson)
                "list" -> RenderList(children, onNewJson)
                "progressview" -> RenderProgressView(props)
                "filledShape" -> RenderFilledShape(props)
                "strokedShape" -> RenderStrokedShape(props)
                "clipShape" -> RenderClipShape(props, children, onNewJson)
                "sheet" -> RenderSheet(nodeId, children, onNewJson)
                "alert" -> RenderAlert(nodeId, props, children, onNewJson)
                "spacer" -> Spacer(modifier = Modifier.height(0.dp))
                "symbol" -> RenderSymbol(props)
                "image" -> RenderImage(props)
                "label" -> RenderLabel(children, onNewJson)
                "picker" -> RenderPicker(props, children, onNewJson)
                "divider" -> RenderDivider()
                "color" -> RenderColor(props)
                "canvas" -> RenderCanvas(node, nodeId)
                "empty" -> {}
                "group" -> RenderContainer(children, onNewJson)
                "padding" -> RenderPadding(props, children, onNewJson)
                "frame" -> RenderFrame(props, children, onNewJson)
                "foregroundColor" -> RenderForegroundColor(props, children, onNewJson)
                "backgroundColor" -> RenderBackgroundColor(props, children, onNewJson)
                "font" -> RenderFont(props, children, onNewJson)
                "textStyle" -> RenderTextStyle(props, children, onNewJson)
                "hidden" -> RenderHidden(children, onNewJson)
                "border" -> RenderBorder(props, children, onNewJson)
                "opacity" -> RenderOpacity(props, children, onNewJson)
                "offset" -> RenderOffset(props, children, onNewJson)
                "scaleEffect" -> RenderScale(props, children, onNewJson)
                "navigationStack" -> RenderNavigationStack(props, children, onNewJson)
                "navigationLink" -> RenderButton(nodeId, props, children, onNewJson, isLink = true)
                else -> Text("[$type]")
            }
            }

            // Global pass for modal children (sheets, alerts).
            // This ensures they are rendered even by leaf views that ignore children.
            for (i in 0 until children.length()) {
                val child = children.getJSONObject(i)
                if (isModalType(child.optString("type", ""))) {
                    RenderNode(child, onNewJson)
                }
            }
        }

        // Apply programmatic focus after composition.
        // Only requestFocus for the focused node — do NOT clearFocus for others,
        // as clearFocus() clears ALL focus globally and would undo the requestFocus.
        if (focusedProp == "true") {
            LaunchedEffect(Unit) {
                focusRequester.requestFocus()
            }
        }
    }

    @Composable
    private fun RenderToggle(nodeId: Long, props: JSONObject, onNewJson: (String) -> Unit) {
        val label = props.optString("label", "")
        val isOn = props.optString("isOn", "false") == "true"
        
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier.fillMaxWidth().padding(8.dp)
        ) {
            if (label.isNotEmpty()) {
                Text(label, color = if (isEnabled(props)) Color.Unspecified else Color.Gray,
                    style = LocalTextEmphasis.current.applied(androidx.compose.material3.LocalTextStyle.current))
            }
            Switch(
                checked = isOn,
                enabled = isEnabled(props),
                onCheckedChange = { checked ->
                    if (nodeId != 0L) {
                        val newJson = onToggleChange?.invoke(nodeId, checked)
                        if (newJson != null) onNewJson(newJson)
                    }
                }
            )
        }
    }

    /** The icon and title of a `Label`. */
    @Composable
    private fun RenderLabel(children: JSONArray, onNewJson: (String) -> Unit) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            RenderChildren(children, onNewJson)
        }
    }

    /** `Picker`: a button that opens a menu, or a row of segments. Its
     *  children are the options; picking one is a click on its id. */
    @Composable
    private fun RenderPicker(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val options = (0 until children.length()).map { children.getJSONObject(it) }
        val titles = options.map { it.optJSONObject("props")?.optString("label") ?: "" }
        val selected = props.optInt("selected", 0)
        val label = props.optString("label", "")
        val enabled = isEnabled(props)
        val pick = { index: Int ->
            val id = options[index].optString("id", "0").toLongOrNull() ?: 0L
            if (id != 0L && index != selected) onButtonClick?.invoke(id)?.let(onNewJson)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (label.isNotEmpty()) {
                CompositionLocalProvider(LocalContentColor provides if (enabled) LocalContentColor.current else Color.Gray) {
                    RenderText(JSONObject().put("content", label))
                }
            }
            if (props.optString("style") == "segmented") {
                SingleChoiceSegmentedButtonRow {
                    titles.forEachIndexed { index, title ->
                        SegmentedButton(
                            selected = index == selected,
                            // The fill shows it; a check mark takes the title's room.
                            icon = {},
                            enabled = enabled,
                            onClick = { pick(index) },
                            shape = SegmentedButtonDefaults.itemShape(index, titles.size)
                        ) { Text(title, softWrap = false) }
                    }
                }
            } else {
                var isOpen by remember { mutableStateOf(false) }
                Box {
                    OutlinedButton(enabled = enabled, onClick = { isOpen = true }) {
                        Text(titles.getOrNull(selected) ?: "", modifier = Modifier.weight(1f, fill = false),
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        SymbolGlyph("arrow_drop_down", false, 20.dp, androidx.compose.material3.LocalContentColor.current)
                    }
                    DropdownMenu(expanded = isOpen, onDismissRequest = { isOpen = false }) {
                        titles.forEachIndexed { index, title ->
                            DropdownMenuItem(
                                text = { Text(title) },
                                trailingIcon = if (index == selected) {
                                    { SymbolGlyph("check", false, 20.dp, androidx.compose.material3.LocalContentColor.current) }
                                } else null,
                                onClick = { isOpen = false; pick(index) }
                            )
                        }
                    }
                }
            }
        }
    }

    @Composable
    private fun RenderSlider(nodeId: Long, props: JSONObject, onNewJson: (String) -> Unit) {
        val value = props.optDouble("value", 0.0).toFloat()
        val min = props.optDouble("min", 0.0).toFloat()
        val max = props.optDouble("max", 1.0).toFloat()
        val step = props.optDouble("step", 0.0).toFloat()
        val steps = if (step > 0.0f) Math.max(0, ((max - min) / step).roundToInt() - 1) else 0

        Slider(
            value = value,
            enabled = isEnabled(props),
            onValueChange = { newValue ->
                if (nodeId != 0L) {
                    val newJson = onSliderChange?.invoke(nodeId, newValue.toDouble())
                    if (newJson != null) onNewJson(newJson)
                }
            },
            valueRange = min..max,
            steps = steps,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)
        )
    }

    @Composable
    private fun RenderScrollView(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val axis = props.optString("axis", "vertical")
        
        when (axis) {
            "horizontal" -> {
                Row(modifier = Modifier.horizontalScroll(rememberScrollState())) {
                    RenderChildren(children, onNewJson)
                }
            }
            "both" -> {
                Box(modifier = Modifier.scrollHeight().verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState())) {
                    CompositionLocalProvider(LocalHasHeight provides false) {
                        Column {
                            RenderChildren(children, onNewJson)
                        }
                    }
                }
            }
            else -> {
                CompositionLocalProvider(LocalHasHeight provides false) {
                    Column(modifier = Modifier.scrollHeight().verticalScroll(rememberScrollState())) {
                        RenderChildren(children, onNewJson)
                    }
                }
            }
        }
    }

    @Composable
    private fun RenderList(children: JSONArray, onNewJson: (String) -> Unit) {
        // Filter out modal children for correct count and divider placement
        val filteredChildren = remember(children) {
            val list = mutableListOf<JSONObject>()
            for (i in 0 until children.length()) {
                val child = children.getJSONObject(i)
                if (!isModalType(child.optString("type", ""))) {
                    list.add(child)
                }
            }
            list
        }
        val itemCount = filteredChildren.size

        LazyColumn(modifier = Modifier.fillMaxWidth().scrollHeight(fills = true)) {
            items(itemCount) { index ->
                val child = filteredChildren[index]
                Column(modifier = Modifier.fillMaxWidth()) {
                    Box(modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                        CompositionLocalProvider(LocalInListRow provides true, LocalHasHeight provides false) { RenderNode(child, onNewJson) }
                    }
                    if (index < itemCount - 1) {
                        HorizontalDivider(
                            modifier = Modifier.padding(start = 16.dp),
                            color = Color(0xFFCCCCCC),
                            thickness = 0.5.dp
                        )
                    }
                }
            }
        }
    }

    @Composable
    private fun RenderFilledShape(props: JSONObject) {
        val shape = propsToShape(props)
        val color = propsToColor(props)
        Box(modifier = Modifier.fillMaxSize().background(color, shape))
    }

    @Composable
    private fun RenderStrokedShape(props: JSONObject) {
        val shape = propsToShape(props)
        val color = propsToColor(props)
        val width = props.optDouble("lineWidth", 1.0).toFloat()
        Box(modifier = Modifier.fillMaxSize().border(width.dp, color, shape))
    }

    @Composable
    private fun RenderClipShape(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val shape = propsToShape(props)
        Box(modifier = Modifier.clip(shape)) {
            if (children.length() > 0) {
                RenderNode(children.getJSONObject(0), onNewJson)
            }
        }
    }

    @Composable
    private fun RenderSheet(nodeId: Long, children: JSONArray, onNewJson: (String) -> Unit) {
        if (children.length() > 0) {
            val content = children.getJSONObject(0)
            ModalBottomSheet(
                onDismissRequest = {
                    if (nodeId != 0L) {
                        val nj = onButtonClick?.invoke(nodeId)
                        if (nj != null) onNewJson(nj)
                    }
                }
            ) {
                Box(modifier = Modifier.fillMaxWidth().padding(16.dp).navigationBarsPadding(), contentAlignment = Alignment.TopCenter) {
                    CompositionLocalProvider(LocalInListRow provides false, LocalHasHeight provides false) {
                        DragRootBox(bridge, onNewJson) { RenderNode(content, onNewJson) }
                    }
                }
            }
        }
    }

    @Composable
    private fun RenderAlert(nodeId: Long, props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        AlertDialog(
            onDismissRequest = {
                if (nodeId != 0L) {
                    val nj = onButtonClick?.invoke(nodeId)
                    if (nj != null) onNewJson(nj)
                }
            },
            title = { Text(props.optString("title", "Alert")) },
            text = { Text(props.optString("message", "")) },
            confirmButton = {
                // If there are buttons, render them. Otherwise default to OK.
                if (children.length() > 0) {
                    Row {
                        for (i in 0 until children.length()) {
                            val btn = children.getJSONObject(i)
                            val btnProps = btn.getJSONObject("props")
                            val btnId = btn.optString("id", "0").toLongOrNull() ?: 0L
                            val role = btnProps.optString("role", "default")
                            
                            TextButton(
                                onClick = {
                                    if (btnId != 0L) {
                                        val nj = onButtonClick?.invoke(btnId)
                                        if (nj != null) onNewJson(nj)
                                    }
                                },
                                colors = if (role == "destructive") {
                                    ButtonDefaults.textButtonColors(contentColor = Color.Red)
                                } else {
                                    ButtonDefaults.textButtonColors()
                                }
                            ) {
                                Text(btnProps.optString("label", "OK"))
                            }
                        }
                    }
                } else {
                    TextButton(onClick = {
                        if (nodeId != 0L) {
                            val nj = onButtonClick?.invoke(nodeId)
                            if (nj != null) onNewJson(nj)
                        }
                    }) {
                        Text("OK")
                    }
                }
            }
        )
    }

    @Composable
    private fun RenderText(props: JSONObject) {
        val color = LocalContentColor.current
        val style = LocalTextStyle.current
        Text(
            text = props.optString("content", ""),
            color = color,
            style = LocalTextEmphasis.current.applied(style.copy(fontSize = style.fontSize.takeIf { it.isSp } ?: 16.sp))
        )
    }

    @Composable
    private fun RenderButton(nodeId: Long, props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit, isLink: Boolean = false) {
        val enabled = isEnabled(props)
        val onClick = {
            if (nodeId != 0L) {
                val newJson = onButtonClick?.invoke(nodeId)
                if (newJson != null) onNewJson(newJson)
            }
        }
        // One line, ending in "…" when the button is squeezed (#248). A link's
        // title wraps in a List row, as in SwiftUI.
        val maxLines = if (isLink && LocalInListRow.current) Int.MAX_VALUE else 1
        val label: @Composable RowScope.() -> Unit = { RenderButtonLabel(props, children, maxLines, onNewJson) }
        when (props.optString("buttonStyle", "")) {
            "plain", "borderless" -> RenderBareButton(props, children, enabled, onClick, onNewJson)
            "bordered" -> OutlinedButton(enabled = enabled, onClick = onClick, content = label)
            else -> Button(enabled = enabled, onClick = onClick, content = label)
        }
    }

    /** A button that is just its label. A borderless one is half as strong as
     *  text, unless `.foregroundColor` set a color; that color stays when the
     *  button is disabled, as in SwiftUI on macOS. */
    @Composable
    private fun RenderBareButton(props: JSONObject, children: JSONArray, enabled: Boolean, onClick: () -> Unit, onNewJson: (String) -> Unit) {
        val borderless = props.optString("buttonStyle", "") == "borderless"
        val color = LocalContentColor.current
        val shown = if (borderless && !LocalHasForegroundColor.current) color.copy(alpha = color.alpha * if (enabled) 0.5f else 0.25f) else color
        // A label keeps its own width, also with a divider in it.
        val fills = (0 until children.length()).any { widthLimit(children.getJSONObject(it)) != null }
        Box((if (fills) Modifier else Modifier.width(IntrinsicSize.Max))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .alpha(if (enabled || borderless) 1f else 0.4f)) {
            CompositionLocalProvider(LocalContentColor provides shown) { RenderChildren(children, onNewJson) }
        }
    }

    /** The label of a button or link: Swift sends plain text as `label`, any
     *  other view as the only child. */
    @Composable
    private fun RenderButtonLabel(props: JSONObject, children: JSONArray, maxLines: Int, onNewJson: (String) -> Unit) {
        val view = children.optJSONObject(0)
        if (view == null) {
            Text(props.optString("label", ""), maxLines = maxLines, overflow = TextOverflow.Ellipsis,
                style = LocalTextEmphasis.current.applied(androidx.compose.material3.LocalTextStyle.current))
        } else {
            // Texts in it look like a plain label, in the button's color.
            CompositionLocalProvider(
                LocalContentColor provides androidx.compose.material3.LocalContentColor.current,
                LocalTextStyle provides androidx.compose.material3.LocalTextStyle.current
            ) {
                // A label keeps its own width, also with a divider in it.
                Box(if (widthLimit(view) != null) Modifier else Modifier.width(IntrinsicSize.Max)) {
                    RenderNode(view, onNewJson)
                }
            }
        }
    }

    /** The child that alone gives a view its size: what a `.background(view)`
     *  or an `.overlay` is on. Null for another view. */
    private fun sizingChild(node: JSONObject): JSONObject? = when {
        isBackground(node) -> node.getJSONArray("children").getJSONObject(1)
        node.optString("type", "") == "overlay" -> node.optJSONArray("children")?.optJSONObject(0)
        else -> null
    }

    /** "leading", but also "topLeading"; centered without one. */
    private fun alignment(props: JSONObject): Alignment {
        val name = props.optString("alignment", "")
        val horizontal = if (name.contains("leading", ignoreCase = true)) -1f else if (name.contains("trailing", ignoreCase = true)) 1f else 0f
        val vertical = if (name.contains("top")) -1f else if (name.contains("bottom")) 1f else 0f
        return BiasAlignment(horizontal, vertical)
    }

    /** Whether a zstack is a `.background(view)`: the background, then the content. */
    private fun isBackground(node: JSONObject): Boolean =
        node.optString("type", "") == "zstack" && node.optJSONObject("props")?.has("spacingContent") == true
            && node.optJSONArray("children")?.length() == 2

    /** How wide a view gets that takes the width it's offered: infinity, or
     *  the maximum of its frame. Null if it is as wide as its content. One
     *  with a width must not be asked for its own: a List can't tell. */
    private fun widthLimit(node: JSONObject): Float? {
        val type = node.optString("type", "")
        if (type in expandingRowChildTypes) return Float.POSITIVE_INFINITY
        if (type == "frame") {
            val props = node.optJSONObject("props")
            if ((props?.optDouble("width", -1.0) ?: -1.0) > 0) return null
            val maxWidth = props?.optString("maxWidth", "") ?: ""
            if (maxWidth == "infinity") return Float.POSITIVE_INFINITY
            maxWidth.toFloatOrNull()?.let { return maxOf(it, minWidth(node)) }
        }
        val children = node.optJSONArray("children") ?: return null
        // A view's background or overlay takes the view's size.
        sizingChild(node)?.let { return widthLimit(it) }
        return (0 until children.length()).map { children.getJSONObject(it) }
            // A column's Spacer is as wide as nothing; a sheet isn't in here.
            .filter { !isModalType(it.optString("type", "")) && !(type == "vstack" && it.optString("type", "") == "spacer") }
            .mapNotNull { widthLimit(it) }.maxOrNull()
    }

    private fun minWidth(frame: JSONObject): Float =
        frame.optJSONObject("props")?.optString("minWidth", "")?.toFloatOrNull() ?: 0f

    /** Whether a view takes all the height it's offered. */
    private fun fillsHeight(node: JSONObject): Boolean {
        val type = node.optString("type", "")
        val props = node.optJSONObject("props")
        if (type in colorTypes || type == "list") return true
        if (type == "scrollview") return props?.optString("axis", "vertical") != "horizontal"
        if (type == "frame") {
            if ((props?.optDouble("height", -1.0) ?: -1.0) > 0) return false
            if (props?.has("maxHeight") == true) return props.optString("maxHeight") == "infinity"
        }
        val children = node.optJSONArray("children") ?: return false
        sizingChild(node)?.let { return fillsHeight(it) }
        return (0 until children.length()).map { children.getJSONObject(it) }.any {
            when (it.optString("type", "")) {
                "sheet", "alert" -> false
                "spacer" -> type == "vstack"
                // Drawn as large as the others in it.
                "color" -> type != "zstack"
                else -> fillsHeight(it)
            }
        }
    }

    @Composable
    private fun RenderTextField(nodeId: Long, props: JSONObject, focusModifier: Modifier, onNewJson: (String) -> Unit) {
        val placeholder = props.optString("placeholder", "")
        val text = props.optString("text", "")

        // Use TextFieldValue to preserve cursor position, selection, and
        // IME composition across external updates from Swift JSON.
        var tfValue by remember {
            mutableStateOf(TextFieldValue(text, TextRange(text.length)))
        }

        // When Swift sends new text (e.g. after "Clear All" button), update
        // the value while preserving cursor position where possible.
        LaunchedEffect(text) {
            if (text != tfValue.text) {
                tfValue = tfValue.copy(
                    text = text,
                    selection = TextRange(text.length.coerceAtMost(tfValue.selection.start),
                                          text.length.coerceAtMost(tfValue.selection.end))
                )
            }
        }

        val style = fieldTextStyle(props)
        BasicTextField(
            value = tfValue,
            enabled = isEnabled(props),
            onValueChange = { newValue ->
                tfValue = newValue
                if (nodeId != 0L && newValue.text != text) {
                    val newJson = onTextInput?.invoke(nodeId, newValue.text)
                    if (newJson != null) onNewJson(newJson)
                }
            },
            singleLine = true,
            modifier = focusModifier.then(fieldModifier(props)),
            textStyle = style,
            cursorBrush = SolidColor(style.color.takeOrElse { Color.Black }),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
            keyboardActions = submitActions(nodeId, props, onNewJson),
            decorationBox = { innerTextField ->
                Box {
                    if (tfValue.text.isEmpty()) {
                        Text(placeholder, style = style.copy(color = Color.Gray), modifier = Modifier.fillMaxWidth())
                    }
                    innerTextField()
                }
            }
        )
    }

    @Composable
    private fun RenderSecureField(nodeId: Long, props: JSONObject, focusModifier: Modifier, onNewJson: (String) -> Unit) {
        val placeholder = props.optString("placeholder", "")
        val text = props.optString("text", "")

        var tfValue by remember {
            mutableStateOf(TextFieldValue(text, TextRange(text.length)))
        }

        LaunchedEffect(text) {
            if (text != tfValue.text) {
                tfValue = tfValue.copy(
                    text = text,
                    selection = TextRange(text.length.coerceAtMost(tfValue.selection.start),
                                          text.length.coerceAtMost(tfValue.selection.end))
                )
            }
        }

        val style = fieldTextStyle(props)
        BasicTextField(
            value = tfValue,
            enabled = isEnabled(props),
            onValueChange = { newValue ->
                tfValue = newValue
                if (nodeId != 0L && newValue.text != text) {
                    val newJson = onTextInput?.invoke(nodeId, newValue.text)
                    if (newJson != null) onNewJson(newJson)
                }
            },
            singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
            modifier = focusModifier.then(fieldModifier(props)),
            textStyle = style,
            cursorBrush = SolidColor(style.color.takeOrElse { Color.Black }),
            keyboardActions = submitActions(nodeId, props, onNewJson),
            decorationBox = { innerTextField ->
                Box {
                    if (tfValue.text.isEmpty()) {
                        Text(placeholder, style = style.copy(color = Color.Gray), modifier = Modifier.fillMaxWidth())
                    }
                    innerTextField()
                }
            }
        )
    }

    @Composable
    private fun RenderTextEditor(nodeId: Long, props: JSONObject, focusModifier: Modifier, onNewJson: (String) -> Unit) {
        val text = props.optString("text", "")

        var tfValue by remember {
            mutableStateOf(TextFieldValue(text, TextRange(text.length)))
        }

        LaunchedEffect(text) {
            if (text != tfValue.text) {
                tfValue = tfValue.copy(
                    text = text,
                    selection = TextRange(text.length.coerceAtMost(tfValue.selection.start),
                                          text.length.coerceAtMost(tfValue.selection.end))
                )
            }
        }

        BasicTextField(
            value = tfValue,
            enabled = isEnabled(props),
            onValueChange = { newValue ->
                tfValue = newValue
                if (nodeId != 0L && newValue.text != text) {
                    val newJson = onTextInput?.invoke(nodeId, newValue.text)
                    if (newJson != null) onNewJson(newJson)
                }
            },
            singleLine = false,
            modifier = focusModifier
                .fillMaxWidth()
                .border(1.dp, Color.Gray)
                .padding(8.dp)
                .heightIn(min = 100.dp),
            textStyle = fieldTextStyle(props)
        )
    }

    @Composable
    private fun RenderProgressView(props: JSONObject) {
        if (props.has("progress")) {
            val progressVal = props.optDouble("progress", 0.0).toFloat()
            LinearProgressIndicator(
                progress = { progressVal },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)
            )
        } else {
            LinearProgressIndicator(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)
            )
        }
    }

    @Composable
    private fun RenderVStack(node: JSONObject, props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        if (node.has("layout")) {
            // Precision Layout: Swift-driven absolute positions.
            // Using a Box allows children to use absoluteOffset.
            Box {
                RenderChildren(children, onNewJson)
            }
        } else {
            // Fallback: Compose-driven layout
            val spacing = props.optInt("spacing", 0)
            val alignment = props.optString("alignment", "center")

            val hAlign = when {
                alignment.contains("leading") -> Alignment.Start
                alignment.contains("trailing") -> Alignment.End
                else -> Alignment.CenterHorizontally
            }

            // Default spacing: a gap per pair of neighbors (#414).
            val laidOut = (0 until children.length()).map { children.getJSONObject(it) }
                .filter { isLaidOutType(it.optString("type", "")) }
            val gaps = stackGaps(if (props.has("gaps")) props.optString("gaps") else null, laidOut.size)

            // As wide as its widest child; one that fills the width widens it.
            Column(
                verticalArrangement = Arrangement.spacedBy((if (gaps != null) 0 else spacing).dp),
                horizontalAlignment = hAlign
            ) {
                if (gaps != null) {
                    RenderChildrenWithGaps(laidOut, gaps, onNewJson)
                } else {
                    RenderChildren(children, onNewJson)
                }
            }
        }
    }

    @Composable
    private fun RenderHStack(node: JSONObject, props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val spacing = props.optInt("spacing", 0)
        val alignment = props.optString("alignment", "center")
        val laidOut = (0 until children.length()).map { children.getJSONObject(it) }
            .filter { !isModalType(it.optString("type", "")) }
        RenderSwiftRow(laidOut, spacing, alignment, precision = node.has("layout"), onNewJson)
    }

    /**
     * A horizontal stack as SwiftUI lays one out (#248).
     *
     * When its children fit, each gets its ideal width: Swift's size in a row
     * Swift laid out (`precision`, placed as before; at least the child's own
     * width), else its own width, the content centered as before. When they
     * don't, [distributeRowWidths] shares the width out from the children's
     * own widths: `.fixedSize()` children and dividers keep theirs,
     * a lower `.layoutPriority` shrinks first, equal ones shrink equally, a
     * text down to its longest word (it wraps, so the row grows taller) and a
     * button down to Material's 58 dp (its label ends in "…").
     *
     * Modal children (sheets, alerts) are left to RenderNode's modal pass.
     */
    @Composable
    private fun RenderSwiftRow(
        children: List<JSONObject>,
        spacing: Int,
        alignment: String,
        precision: Boolean,
        onNewJson: (String) -> Unit
    ) {
        // Titles on one line can end in "…"; a link's in a List row wraps.
        val oneLineTypes = if (LocalInListRow.current) setOf("button") else setOf("button", "navigationLink")
        Layout(
            content = {
                CompositionLocalProvider(LocalSwiftRowChild provides precision, LocalInRow provides true) {
                    for (child in children) RenderNode(child, onNewJson)
                }
            },
            modifier = Modifier
        ) { measurables, constraints ->
            val spacingPx = spacing.dp.roundToPx()
            val gaps = spacingPx * (measurables.size - 1).coerceAtLeast(0)
            val maxHeight = if (constraints.hasBoundedHeight) constraints.maxHeight else Constraints.Infinity
            val available = if (constraints.hasBoundedWidth) constraints.maxWidth - gaps else Int.MAX_VALUE
            // Each child's own width (a child of a Swift-laid row is
            // measured without Swift's size), and in a Swift-laid row the
            // width Swift gave it, at least its own: an estimate that's too
            // small would wrap or cut it.
            // One that fills asks for all there is, so those share what the
            // others leave. It isn't asked for its own width: a List can't tell.
            val limits = children.map { child ->
                widthLimit(child)?.let { if (!constraints.hasBoundedWidth) 0 else if (it.isInfinite()) maxOf(0, available) else minOf(it.dp.roundToPx(), maxOf(0, available)) }
            }
            val isDivider = children.map { it.optString("type", "") == "divider" }
            val ownWidths = measurables.mapIndexed { i, measurable -> limits[i] ?: measurable.maxIntrinsicWidth(maxHeight) }
            val swiftWidths = measurables.indices.map { i ->
                val swiftSize = children[i].optJSONObject("layout")
                if (precision && swiftSize != null && !isDivider[i]) {
                    maxOf(swiftSize.optDouble("width", 0.0).dp.roundToPx(), ownWidths[i])
                } else {
                    ownWidths[i]
                }
            }
            // A row that fits with those widths is drawn with them. One that
            // doesn't is shared out from the children's own widths: Swift's
            // estimate has no say once the row is squeezed.
            val fits = swiftWidths.sum() <= available
            val specs = measurables.mapIndexed { i, measurable ->
                val child = children[i]
                val type = child.optString("type", "")
                val childProps = child.optJSONObject("props") ?: JSONObject()
                RowChildSpec(
                    ideal = if (fits) swiftWidths[i] else ownWidths[i],
                    min = if (limits[i] != null) minWidth(child).dp.roundToPx() else if (type in oneLineTypes && childProps.optString("buttonStyle", "") !in setOf("plain", "borderless")) 58.dp.roundToPx() else measurable.minIntrinsicWidth(maxHeight),
                    // A Spacer gets what all others leave, as in SwiftUI.
                    priority = if (type == "spacer") Double.NEGATIVE_INFINITY else childProps.optString("layoutPriority", "0").toDoubleOrNull() ?: 0.0,
                    fixed = type == "divider" || childProps.optString("fixedSize", "").contains("h")
                )
            }
            val widths = distributeRowWidths(specs, available)
            // A Divider is as high as the others, so it waits for them.
            val others = measurables.mapIndexed { i, measurable ->
                val swiftSize = children[i].optJSONObject("layout")
                val width = widths[i]
                if (isDivider[i]) {
                    null
                } else if (precision && swiftSize != null) {
                    val height = swiftSize.optDouble("height", 0.0).dp.roundToPx()
                    if (fits) {
                        measurable.measure(Constraints.fixed(width, height))
                    } else {
                        // Squeezed: the width it got, as tall as it needs.
                        measurable.measure(Constraints(width, width, height, Constraints.Infinity))
                    }
                } else if (children[i].optString("type", "") == "spacer") {
                    measurable.measure(Constraints.fixed(width, 0))
                } else if (limits[i] != null && !constraints.hasBoundedWidth) {
                    // In a horizontal ScrollView there is nothing to fill.
                    measurable.measure(Constraints(0, Constraints.Infinity, 0, maxHeight))
                } else {
                    measurable.measure(Constraints(0, width, 0, maxHeight))
                }
            }
            val dividerHeight = others.maxOfOrNull { it?.height ?: 0 } ?: 0
            val placeables = others.mapIndexed { i, placeable ->
                placeable ?: measurables[i].measure(Constraints.fixed(1.dp.roundToPx(), dividerHeight))
            }
            val contentWidth = placeables.sumOf { it.width } + gaps
            val rowWidth = contentWidth.coerceIn(constraints.minWidth, constraints.maxWidth)
            val rowHeight = (placeables.maxOfOrNull { it.height } ?: 0)
                .coerceIn(constraints.minHeight, constraints.maxHeight)
            layout(rowWidth, rowHeight) {
                var x = if (precision) 0 else ((rowWidth - contentWidth) / 2).coerceAtLeast(0)
                for (placeable in placeables) {
                    val y = when {
                        alignment.contains("top") -> 0
                        alignment.contains("bottom") -> rowHeight - placeable.height
                        else -> (rowHeight - placeable.height) / 2
                    }
                    placeable.place(x, y)
                    x += placeable.width + spacingPx
                }
            }
        }
    }

    /**
     * A Grid (#256): rows of cells, each column as wide as its widest
     * single-column cell ([gridColumns]), each row as tall as its tallest
     * cell, cells centered in their area, the grid as wide as its columns.
     * A child that isn't a "gridrow" is a row of one cell spanning the grid.
     * A grid wider than its space isn't shrunk: it's cut at the right edge.
     */
    @Composable
    private fun RenderGrid(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val hSpacing = props.optInt("hSpacing", 0)
        val vSpacing = props.optInt("vSpacing", 0)
        val rowNodes = (0 until children.length()).map { children.getJSONObject(it) }
            .filter { !isModalType(it.optString("type", "")) }
        // Each row's cells, with their spans.
        val rows: List<List<Pair<JSONObject, Int>>> = rowNodes.map { row ->
            if (row.optString("type") == "gridrow") {
                val cells = row.optJSONArray("children") ?: JSONArray()
                (0 until cells.length()).map { cells.getJSONObject(it) }
                    .filter { !isModalType(it.optString("type", "")) }
                    .map { cell ->
                        val span = cell.optJSONObject("props")?.optString("gridColumns", "1")?.toIntOrNull() ?: 1
                        cell to span.coerceAtLeast(1)
                    }
            } else {
                listOf(row to SPAN_ALL)
            }
        }
        val cells = rows.flatten()

        Layout(content = { for ((cell, _) in cells) RenderNode(cell, onNewJson) }) { measurables, constraints ->
            val hPx = hSpacing.dp.roundToPx()
            val vPx = vSpacing.dp.roundToPx()
            val maxHeight = if (constraints.hasBoundedHeight) constraints.maxHeight else Constraints.Infinity
            var k = 0
            val specs = rows.map { row ->
                row.map { (_, span) -> GridCellSpec(measurables[k++].maxIntrinsicWidth(maxHeight), span) }
            }
            val columns = gridColumns(specs, hPx)

            // Measure each cell in its area: its column, or the columns it spans.
            k = 0
            val measured = specs.map { row ->
                var column = 0
                row.map { spec ->
                    val span = spec.columns(columns.count)
                    val areaWidth = columns.spanWidth(column, span)
                    val placeable = measurables[k++].measure(Constraints(0, areaWidth, 0, maxHeight))
                    val placed = Triple(placeable, column, areaWidth)
                    column += span
                    placed
                }
            }
            val rowHeights = measured.map { row -> row.maxOfOrNull { it.first.height } ?: 0 }
            val totalHeight = rowHeights.sum() + vPx * (rowHeights.size - 1).coerceAtLeast(0)
            val width = columns.totalWidth.coerceIn(constraints.minWidth, constraints.maxWidth)
            val height = totalHeight.coerceIn(constraints.minHeight, constraints.maxHeight)
            layout(width, height) {
                var y = 0
                measured.forEachIndexed { r, row ->
                    for ((placeable, column, areaWidth) in row) {
                        placeable.place(
                            columns.x(column) + (areaWidth - placeable.width) / 2,
                            y + (rowHeights[r] - placeable.height) / 2
                        )
                    }
                    y += rowHeights[r] + vPx
                }
            }
        }
    }

    @Composable
    private fun RenderZStack(node: JSONObject, props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        if (isBackground(node)) {
            Box {
                Box(Modifier.matchParentSize(), contentAlignment = Alignment.Center) { RenderNode(children.getJSONObject(0), onNewJson) }
                RenderNode(children.getJSONObject(1), onNewJson)
            }
            return
        }
        // A Color takes the size of the others below, but fills the width.
        val hasColor = (0 until children.length()).any { children.getJSONObject(it).optString("type", "") == "color" }
        Box(modifier = if (hasColor) Modifier.fillMaxWidth() else Modifier) {
            for (i in 0 until children.length()) {
                val child = children.getJSONObject(i)
                val childType = child.getString("type")
                if (isModalType(childType)) continue

                if (childType == "color") {
                    Box(modifier = Modifier.matchParentSize()) {
                        RenderNode(child, onNewJson)
                    }
                } else {
                    Box(modifier = Modifier.align(alignment(props))) {
                        RenderNode(child, onNewJson)
                    }
                }
            }
        }
    }

    @Composable
    private fun RenderColor(props: JSONObject) {
        val color = propsToColor(props)
        Box(modifier = Modifier
            .fillMaxSize()
            .background(color))
    }

    /** Across its stack; its gray shows on light and dark. */
    @Composable
    private fun RenderDivider() {
        val line = if (LocalInRow.current) Modifier.fillMaxHeight().width(1.dp) else Modifier.fillMaxWidth().height(1.dp)
        Box(line.background(Color(0x66808080)))
    }

    /** `.overlay`: on top of the first child, and as large. */
    @Composable
    private fun RenderOverlay(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        Box(propagateMinConstraints = children.getJSONObject(0).optString("type", "") in colorTypes) {
            RenderNode(children.getJSONObject(0), onNewJson)
            Box(Modifier.matchParentSize(), contentAlignment = alignment(props)) {
                CompositionLocalProvider(LocalHasHeight provides true) { RenderNode(children.getJSONObject(1), onNewJson) }
            }
        }
    }

    @Composable
    private fun RenderShadow(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        fun length(name: String) = props.optDouble(name, 0.0).dp
        Box(Modifier.contentShadow(propsToColor(props), length("radius"), length("x"), length("y"))) {
            RenderNode(children.getJSONObject(0), onNewJson)
        }
    }

    /** `GeometryReader`: takes the space offered and tells Swift its size;
     *  then Swift sends the content. */
    @Composable
    private fun RenderGeometry(nodeId: Long, children: JSONArray, onNewJson: (String) -> Unit) {
        val density = LocalDensity.current.density
        var size by remember { mutableStateOf<IntSize?>(null) }
        // Again if Swift lost it, and for another reader in the same place.
        LaunchedEffect(size, nodeId, children.length() == 0) {
            size?.let { bridge?.nativeOnGeometry(nodeId, (it.width / density).toDouble(), (it.height / density).toDouble())?.let(onNewJson) }
        }
        // As high as in SwiftUI where nothing gives a height.
        Box(Modifier.fillMaxSize().defaultMinSize(minHeight = 10.dp).onSizeChanged { size = it }) {
            Box(Modifier.matchParentSize()) {
                CompositionLocalProvider(LocalHasHeight provides true) {
                    if (children.length() > 0) RenderNode(children.getJSONObject(0), onNewJson)
                }
            }
        }
    }

    /** `Canvas`: Swift draws once the size is known, and again for each new tree. */
    @Composable
    private fun RenderCanvas(node: JSONObject, nodeId: Long) {
        val player = remember(node) {
            var size = androidx.compose.ui.geometry.Size.Unspecified
            var player: CanvasPlayer? = null
            { newSize: androidx.compose.ui.geometry.Size ->
                if (newSize != size) {
                    size = newSize
                    player = bridge?.nativeDrawCanvas(nodeId, newSize.width.toDouble(), newSize.height.toDouble())?.let(::CanvasPlayer)
                }
                player
            }
        }
        Canvas(Modifier.fillMaxSize().clipToBounds()) {
            val canvas = drawContext.canvas.nativeCanvas
            canvas.save()
            canvas.scale(density, density)
            player(size / density)?.play(canvas)
            canvas.restore()
        }
    }

    @Composable
    private fun RenderContainer(children: JSONArray, onNewJson: (String) -> Unit) {
        Column(
            // A window centers its content, as in SwiftUI.
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp)
        ) {
            RenderChildren(children, onNewJson)
        }
    }

    @Composable
    private fun RenderPadding(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val top = props.optInt("top", 0)
        val bottom = props.optInt("bottom", 0)
        val leading = props.optInt("leading", 0)
        val trailing = props.optInt("trailing", 0)

        Box(modifier = Modifier.padding(
            start = leading.dp,
            top = top.dp,
            end = trailing.dp,
            bottom = bottom.dp
        )) {
            if (children.length() > 0) {
                RenderNode(children.getJSONObject(0), onNewJson)
            }
        }
    }

    @Composable
    private fun RenderFrame(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val width = props.optDouble("width", -1.0)
        val height = props.optDouble("height", -1.0)

        var modifier = Modifier as Modifier
        // A minimum or maximum, or none; "infinity" is no number to Kotlin.
        fun limit(name: String): Dp =
            if (props.optString(name) == "infinity") Dp.Infinity else props.optString(name).toFloatOrNull()?.dp ?: Dp.Unspecified
        if (width > 0) {
            modifier = modifier.width(width.dp)
        } else {
            modifier = modifier.widthIn(limit("minWidth"), limit("maxWidth"))
            // As wide as offered, up to the maximum.
            if (props.has("maxWidth")) modifier = modifier.fillMaxWidth()
        }
        // Where nothing gives a height, a maximum is the height of what fills.
        val fillsMaximum = limit("maxHeight").value.isFinite() && children.length() > 0 && fillsHeight(children.getJSONObject(0))
        val hasHeight = height > 0 || LocalHasHeight.current || fillsMaximum
        if (height > 0) {
            modifier = modifier.height(height.dp)
        } else {
            modifier = modifier.heightIn(limit("minHeight"), limit("maxHeight"))
            if (props.has("maxHeight") && hasHeight) modifier = modifier.fillMaxHeight()
        }

        val fillsMinimum = children.optJSONObject(0)?.optString("type", "") in colorTypes
        Box(modifier, contentAlignment = alignment(props), propagateMinConstraints = fillsMinimum) {
            if (children.length() > 0) {
                CompositionLocalProvider(LocalHasHeight provides hasHeight) { RenderNode(children.getJSONObject(0), onNewJson) }
            }
        }
    }

    @Composable
    private fun RenderForegroundColor(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val color = propsToColor(props)
        CompositionLocalProvider(LocalContentColor provides color, LocalHasForegroundColor provides true) {
            if (children.length() > 0) {
                RenderNode(children.getJSONObject(0), onNewJson)
            }
        }
    }

    @Composable
    private fun RenderBackgroundColor(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val color = propsToColor(props)
        Box(modifier = Modifier.background(color)) {
            if (children.length() > 0) {
                RenderNode(children.getJSONObject(0), onNewJson)
            }
        }
    }

    @Composable
    private fun RenderFont(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val size = props.optDouble("size", 17.0).toFloat()
        val fontWeight = FontWeight(props.optInt("weight", 400))

        CompositionLocalProvider(
            LocalTextStyle provides TextStyle(fontSize = size.sp, fontWeight = fontWeight)
        ) {
            if (children.length() > 0) {
                RenderNode(children.getJSONObject(0), onNewJson)
            }
        }
    }

    /** Bold, italic, weight, underline, strikethrough (#534). Kept apart from
     *  the font, which would undo them. */
    @Composable
    private fun RenderTextStyle(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val outer = LocalTextEmphasis.current
        val emphasis = TextEmphasis(
            weight = if (props.has("weight")) FontWeight(props.optInt("weight", 400)) else outer.weight,
            italic = outer.italic || props.has("italic"),
            underline = if (props.has("underline")) props.optString("underline") == "true" else outer.underline,
            strikethrough = if (props.has("strikethrough")) props.optString("strikethrough") == "true" else outer.strikethrough,
            align = when (props.optString("align", "")) {
                "leading" -> TextAlign.Start
                "center" -> TextAlign.Center
                "trailing" -> TextAlign.End
                else -> outer.align
            }
        )
        CompositionLocalProvider(LocalTextEmphasis provides emphasis) {
            if (children.length() > 0) RenderNode(children.getJSONObject(0), onNewJson)
        }
    }

    /** The content's space, without the content: what isn't placed isn't
     *  drawn, can't be tapped or focused, and isn't read out. */
    @Composable
    private fun RenderHidden(children: JSONArray, onNewJson: (String) -> Unit) {
        Box(modifier = Modifier.layout { measurable, constraints ->
            val content = measurable.measure(constraints)
            layout(content.width, content.height) {}
        }) {
            if (children.length() > 0) RenderNode(children.getJSONObject(0), onNewJson)
        }
    }

    /** `.onTapGesture` and `.onLongPressGesture`: `run` gets the id of the
     *  one that happened. What a view inside took, a button say, doesn't
     *  count. A tap waits for the next one only if more are asked for. */
    @Composable
    private fun tapModifier(props: JSONObject, run: (Long) -> Unit): Modifier {
        val tapsProp = props.optString("taps", "")
        val longPressProp = props.optString("longPress", "")
        val currentRun by rememberUpdatedState(run)
        if (tapsProp.isEmpty() && longPressProp.isEmpty()) return Modifier
        return Modifier.pointerInput(tapsProp, longPressProp) {
            val taps = tapsProp.split(",").filter { it.isNotEmpty() }
                .associate { it.substringBefore(":").toInt() to it.substringAfter(":").toLong() }
            val mostTaps = taps.keys.maxOrNull() ?: 0
            val holdMillis = (longPressProp.substringBefore(":").toDoubleOrNull() ?: 0.0) * 1000
            awaitEachGesture {
                awaitFirstDown().consume()
                var count = 0
                while (true) {
                    var held = false
                    val up = if (longPressProp.isNotEmpty() && count == 0) {
                        held = true
                        withTimeoutOrNull(holdMillis.toLong()) { waitForUpOrCancellation().also { held = false } }
                    } else {
                        waitForUpOrCancellation()
                    }
                    if (held) {
                        currentRun(longPressProp.substringAfter(":").toLong())
                        // Its end is not a tap of a view around.
                        waitForUpOrCancellation()?.consume()
                        break
                    }
                    if (up == null || mostTaps == 0) break
                    up.consume()
                    count += 1
                    val next = if (count < mostTaps) {
                        withTimeoutOrNull(viewConfiguration.doubleTapTimeoutMillis) { awaitFirstDown() }
                    } else null
                    if (next == null) {
                        taps[count]?.let { currentRun(it) }
                        break
                    }
                    next.consume()
                }
            }
        }
    }

    private fun isEnabled(props: JSONObject): Boolean = props.optString("enabled", "") != "false"

    /** The text of a field, gray when it's disabled. */
    @Composable
    private fun fieldTextStyle(props: JSONObject): TextStyle {
        // A plain field looks like the text around it.
        val own = if (props.optString("style") == "plain") {
            LocalTextStyle.current.let { it.copy(fontSize = it.fontSize.takeIf { size -> size.isSp } ?: 16.sp, color = LocalContentColor.current) }
        } else TextStyle(fontSize = 16.sp)
        return LocalTextEmphasis.current.applied(if (isEnabled(props)) own else own.copy(color = Color.Gray))
    }

    /** The border and padding of a text field; a plain one has none. */
    private fun fieldModifier(props: JSONObject): Modifier =
        if (props.optString("style") == "plain") Modifier.fillMaxWidth()
        else Modifier.fillMaxWidth().border(1.dp, Color.Gray).padding(8.dp)

    /** Return runs the field's `.onSubmit`. */
    private fun submitActions(nodeId: Long, props: JSONObject, onNewJson: (String) -> Unit): KeyboardActions =
        if (props.optString("submits") == "true") KeyboardActions { onButtonClick?.invoke(nodeId)?.let(onNewJson) } else KeyboardActions.Default

    @Composable
    private fun RenderBorder(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val color = propsToColor(props)
        val width = props.optDouble("width", 1.0)

        Box(modifier = Modifier.border(width.dp, color)) {
            if (children.length() > 0) {
                RenderNode(children.getJSONObject(0), onNewJson)
            }
        }
    }

    @Composable
    private fun RenderOpacity(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val opacity = props.optDouble("value", 1.0).toFloat()
        Box(modifier = Modifier.alpha(opacity)) {
            if (children.length() > 0) RenderNode(children.getJSONObject(0), onNewJson)
        }
    }

    @Composable
    private fun RenderOffset(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val x = props.optDouble("x", 0.0)
        val y = props.optDouble("y", 0.0)
        Box(modifier = Modifier.offset(x.dp, y.dp)) {
            if (children.length() > 0) RenderNode(children.getJSONObject(0), onNewJson)
        }
    }

    @Composable
    private fun RenderScale(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val scaleX = props.optDouble("scaleX", 1.0).toFloat()
        val scaleY = props.optDouble("scaleY", 1.0).toFloat()
        Box(modifier = Modifier.graphicsLayer(scaleX = scaleX, scaleY = scaleY)) {
            if (children.length() > 0) RenderNode(children.getJSONObject(0), onNewJson)
        }
    }

    @Composable
    private fun RenderNavigationStack(props: JSONObject, children: JSONArray, onNewJson: (String) -> Unit) {
        val title = props.optString("title", "Home")
        val showBack = props.optString("showBack", "") == "true"
        val destTitle = props.optString("destTitle", "")
        val backNodeId = props.optString("backNodeId", "0").toLongOrNull() ?: 0L

        // Expose back node ID for system back button handling
        currentBackNodeId = if (showBack) backNodeId else 0

        Column(modifier = Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            // Header bar
            Row(
                modifier = Modifier.fillMaxWidth().background(Color(0xFFF0F0F0)).padding(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (showBack && backNodeId != 0L) {
                    Button(onClick = {
                        // Back button triggers Swift-side path pop via JNI
                        val newJson = onButtonClick?.invoke(backNodeId)
                        if (newJson != null) onNewJson(newJson)
                    }) {
                        Text("← Back")
                    }
                    Spacer(modifier = Modifier.width(8.dp))
                }
                Text(
                    text = if (showBack) destTitle else title,
                    style = TextStyle(fontWeight = FontWeight.Bold, fontSize = 17.sp)
                )
            }
            // Content — Swift already resolved which view to show
            for (i in 0 until children.length()) {
                val child = children.getJSONObject(i)
                if (!isModalType(child.optString("type", ""))) {
                    RenderNode(child, onNewJson)
                }
            }
        }
    }

    @Composable
    private fun RenderChildren(children: JSONArray, onNewJson: (String) -> Unit) {
        for (i in 0 until children.length()) {
            val child = children.getJSONObject(i)
            if (!isModalType(child.optString("type", ""))) {
                RenderNode(child, onNewJson)
            }
        }
    }

    @Composable
    private fun ColumnScope.RenderChildren(children: JSONArray, onNewJson: (String) -> Unit) {
        val laidOut = (0 until children.length()).map { children.getJSONObject(it) }
            .filter { !isModalType(it.optString("type", "")) }
        for (child in laidOut) RenderColumnChild(child, laidOut, onNewJson)
    }

    @Composable
    private fun ColumnScope.RenderChildrenWithGaps(laidOut: List<JSONObject>, gaps: List<Int>, onNewJson: (String) -> Unit) {
        laidOut.forEachIndexed { i, child ->
            if (i > 0 && gaps[i - 1] > 0) {
                Spacer(modifier = Modifier.height(gaps[i - 1].dp))
            }
            RenderColumnChild(child, laidOut, onNewJson)
        }
    }

    /** In a column with a height, views that fill share what the others
     *  leave; a Spacer gets that only without one, as in SwiftUI. */
    @Composable
    private fun ColumnScope.RenderColumnChild(child: JSONObject, all: List<JSONObject>, onNewJson: (String) -> Unit) {
        val hasHeight = LocalHasHeight.current
        when {
            child.optString("type", "") == "spacer" -> if (!hasHeight || all.none { fillsHeight(it) }) Spacer(Modifier.weight(1f))
            hasHeight && fillsHeight(child) -> Box(Modifier.weight(1f)) { RenderNode(child, onNewJson) }
            else -> RenderNode(child, onNewJson)
        }
    }

    @Composable
    private fun RowScope.RenderChildren(children: JSONArray, onNewJson: (String) -> Unit) {
        for (i in 0 until children.length()) {
            val child = children.getJSONObject(i)
            val type = child.optString("type", "")
            if (type == "spacer") {
                Spacer(modifier = Modifier.weight(1f))
            } else if (!isModalType(type)) {
                RenderNode(child, onNewJson)
            }
        }
    }

    // MARK: - Helpers

    /** Children that take a row's free space rather than having a width of
     *  their own: a row with one keeps Compose's Row (#248). */
    private val expandingRowChildTypes = setOf(
        "spacer", "color", "canvas", "geometry", "filledShape", "strokedShape",
        "textfield", "securefield", "texteditor", "toggle", "slider",
        "progressview", "scrollview", "list"
    )

    /** What lays out its content in its own way, not as the row around it. */
    private val containerTypes = setOf("vstack", "zstack", "grid", "scrollview", "list", "sheet")

    private val colorTypes = setOf("color", "canvas", "geometry", "filledShape", "strokedShape")

    private fun isModalType(type: String): Boolean {
        return type == "sheet" || type == "alert"
    }

    /// A true inscribed circle shape for SwiftUI "Circle" semantics.
    /// Unlike CircleShape (which is an oval/pill), this always stays circular.
    private val TrueCircleShape = object : androidx.compose.ui.graphics.Shape {
        override fun createOutline(
            size: androidx.compose.ui.geometry.Size,
            layoutDirection: androidx.compose.ui.unit.LayoutDirection,
            density: androidx.compose.ui.unit.Density
        ): androidx.compose.ui.graphics.Outline {
            val minDim = kotlin.math.min(size.width, size.height)
            val rect = androidx.compose.ui.geometry.Rect(
                left = (size.width - minDim) / 2f,
                top = (size.height - minDim) / 2f,
                right = (size.width + minDim) / 2f,
                bottom = (size.height + minDim) / 2f
            )
            val path = androidx.compose.ui.graphics.Path()
            path.addOval(rect)
            return androidx.compose.ui.graphics.Outline.Generic(path)
        }
    }

    private fun propsToShape(props: JSONObject): androidx.compose.ui.graphics.Shape {
        val type = props.optString("shapeType", "rectangle")
        return when (type) {
            "circle" -> TrueCircleShape
            "capsule", "ellipse" -> androidx.compose.foundation.shape.CircleShape
            "roundedRectangle" -> {
                val radius = props.optDouble("cornerRadius", 0.0).toFloat()
                androidx.compose.foundation.shape.RoundedCornerShape(radius.dp)
            }
            else -> androidx.compose.ui.graphics.RectangleShape
        }
    }

    private fun propsToColor(props: JSONObject): Color {
        val r = props.optDouble("r", 0.0).toFloat()
        val g = props.optDouble("g", 0.0).toFloat()
        val b = props.optDouble("b", 0.0).toFloat()
        val a = props.optDouble("a", 1.0).toFloat()
        return Color(r, g, b, a)
    }
}

/// CompositionLocal for propagating foreground color through the tree.
private val LocalContentColor = compositionLocalOf { Color.Black }

/** Whether a `.foregroundColor` set [LocalContentColor]. */
private val LocalHasForegroundColor = compositionLocalOf { false }

/// CompositionLocal for propagating text style through the tree.
private val LocalTextStyle = compositionLocalOf { TextStyle.Default }

/** Text styles set around a text, on top of its font. */
private data class TextEmphasis(
    val weight: FontWeight? = null,
    val italic: Boolean = false,
    val underline: Boolean = false,
    val strikethrough: Boolean = false,
    val align: TextAlign? = null
) {
    fun applied(style: TextStyle): TextStyle {
        val lines = listOfNotNull(
            TextDecoration.Underline.takeIf { underline },
            TextDecoration.LineThrough.takeIf { strikethrough }
        )
        return style.merge(TextStyle(
            fontWeight = weight,
            fontStyle = FontStyle.Italic.takeIf { italic },
            textDecoration = TextDecoration.combine(lines).takeIf { lines.isNotEmpty() },
            textAlign = align ?: TextAlign.Unspecified
        ))
    }
}

private val LocalTextEmphasis = compositionLocalOf { TextEmphasis() }

/** `Image(systemName:)` and `Image(material:)`: as tall as the font in effect
 *  asks for, in the color of the text around it; a resizable one is as large
 *  as the space it's offered. */
@Composable
private fun RenderSymbol(props: JSONObject) {
    val fontSize = LocalTextStyle.current.fontSize.takeIf { it.isSp } ?: 16.sp
    val em = with(LocalDensity.current) { fontSize.toDp() } * props.optDouble("emScale", 1.0).toFloat()
    SymbolGlyph(props.optString("name"), props.optString("filled") == "true", em, LocalContentColor.current,
        label = props.optString("label"), fills = props.optString("resizable") == "true")
}

/** A Material Symbols glyph: its name, which the font turns into the glyph. */
@Composable
private fun SymbolGlyph(name: String, filled: Boolean, size: Dp, color: Color, label: String? = null, fills: Boolean = false) {
    val assets = LocalContext.current.assets
    val paint = remember(filled) {
        android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            val file = if (filled) "MaterialSymbolsRounded-Regular-Filled.ttf" else "MaterialSymbolsRounded-Regular.ttf"
            typeface = symbolTypefaces.getOrPut(file) { android.graphics.Typeface.createFromAsset(assets, file) }
            textAlign = android.graphics.Paint.Align.CENTER
        }
    }
    val sized = if (fills) Modifier.defaultMinSize(size, size).fillMaxSize() else Modifier.size(size)
    val described = if (label == null) sized else sized.semantics { contentDescription = label; role = Role.Image }
    Canvas(described) {
        paint.textSize = this.size.minDimension
        paint.color = color.toArgb()
        drawContext.canvas.nativeCanvas.drawText(name, center.x, center.y - (paint.ascent() + paint.descent()) / 2, paint)
    }
}

private val symbolTypefaces = mutableMapOf<String, android.graphics.Typeface>()

/** `Image(filePath:)` and `Image(resource:)`: a file, or else one of the
 *  app's assets; one that can't be read shows a broken image. A pixel is a
 *  point, unless the image is resizable. */
@Composable
private fun RenderImage(props: JSONObject) {
    val path = props.optString("path")
    val assets = LocalContext.current.assets
    val bitmap = remember(path) {
        (BitmapFactory.decodeFile(path) ?: runCatching { assets.open(path).use(BitmapFactory::decodeStream) }.getOrNull())?.asImageBitmap()
    }
    if (bitmap == null) {
        SymbolGlyph("broken_image", false, 24.dp, Color.Gray, label = path.substringAfterLast("/"))
        return
    }
    val mode = props.optString("contentMode")
    val modifier = when {
        props.optString("resizable") != "true" -> Modifier.requiredSize(bitmap.width.dp, bitmap.height.dp)
        mode == "fit" -> Modifier.aspectRatio(props.optDouble("ratio", bitmap.width.toDouble() / bitmap.height).toFloat())
        else -> Modifier.defaultMinSize(bitmap.width.dp, bitmap.height.dp).fillMaxSize()
    }
    Image(bitmap, contentDescription = null, modifier = modifier,
        contentScale = if (mode == "fill") ContentScale.Crop else ContentScale.FillBounds)
}

/// Text that respects the local content color and text style.
@Composable
private fun RenderStyledText(text: String) {
    val color = LocalContentColor.current
    val style = LocalTextStyle.current
    Text(text = text, color = color, style = style)
}
