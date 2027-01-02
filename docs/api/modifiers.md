# Modifiers

Some modifiers wrap content, others set environment values or compose existing views. This guide covers common choices. Check [platform behavior](../architecture/swiftui-parity-matrix.md#modifiers) for each destination.

## Layout & Appearance

| Modifier | Description |
|----------|-------------|
| `.padding(_:)` | Adds padding around the view. |
| `.frame(width:height:alignment:)` | Sets explicit dimensions. |
| `.foregroundColor(_:)` | Sets text/icon color. |
| `.foregroundStyle(_:)` | Sets a foreground color. General ShapeStyle support is limited. |
| `.background(_:)` | Sets background color. |
| `.font(_:)` | Sets text font (.title, .headline, .body, etc.). |
| `.border(_:width:)` | Adds a border around the view. |

## Gestures

| Modifier | Description |
|----------|-------------|
| `.onTapGesture(count:perform:)` | Fires action after `count` taps (default 1). |
| `.onLongPressGesture(minimumDuration:perform:)` | Fires action after a long press (default 0.5s). |
| `.onDrag(minimumDistance:onChanged:onEnded:)` | Tracks drag gestures. Requests a movement threshold via `minimumDistance` (default 10pt). Android uses the Compose detector threshold. Provides `DragGestureValue` with `startLocation`, `location`, and `translation`. |
| `.gesture(_:)` | Attaches a `DragGesture(minimumDistance:)` with `onChanged` and `onEnded`, written as in SwiftUI, so the code also runs on Apple platforms. At distance 0 it begins with the press (Web; GTK4 and Win32 not yet). |
| `.contentShape(_:)` | Accepts a `Rectangle`, for code shared with SwiftUI. |

### Backend support

- **GTK4**: GtkGestureClick, GtkGestureLongPress, GtkGestureDrag event controllers.
- **Win32**: Recursive subclassing on all HWNDs. TapGesture uses armed down→up tracking. LongPress via SetTimer. Drag with minimumDistance filtering and WM_MOUSEMOVE capture.
- **macOS**: Uses real SwiftUI gesture modifiers.
- **Web**: Pointer events. Tap via `click` (with multi-tap counter + 400ms timeout). LongPress via `setTimeout` + `pointerdown`/`pointerup`. Drag via `pointerdown`/`pointermove`/`pointerup` with document-level listeners and distance threshold.

- **Android**: Compose handles taps, long presses and drags. Disabled content suppresses gesture registration.

## Image

| Modifier | Description |
|----------|-------------|
| `.imageScale(_:)` | Sets icon size: `.small` (16pt), `.medium` (20pt), `.large` (26pt). These reference sizes scale with the font for symbols. Use a resizable image and frame for file dimensions. |

## Animation & Transform

| Modifier / Function | Description |
|---------------------|-------------|
| `.opacity(_:)` | Sets view opacity (0.0–1.0). |
| `.offset(x:y:)` | Translates the view by the given amounts. |
| `.scaleEffect(_:)` | Uniform scale. Also `.scaleEffect(x:y:)` for independent axes. |
| `.animation(_:value:)` | Associates an animation curve with the view. |
| `withAnimation(_:_:)` | Wraps a state change so the resulting rebuild animates. |

### Animation curves

`Animation.linear()`, `.easeIn()`, `.easeOut()`, `.easeInOut()`, `.spring` — each with configurable `duration` (default 0.35s).

### Backend support

- **GTK4**: [Frame-clock updates](../architecture/gtk4-animation-pipeline.md) interpolate opacity, offset, scale and rotation with `withAnimation`. A value-based modifier alone does not start the interpolation.
- **Win32**: D2D surface rendering with `SetTimer` at 60fps for `OpacityView`/`ScaleEffectView` on D2D-renderable subtrees (Text, Color, Divider). Easing curves: linear, easeIn, easeOut, easeInOut, spring. `consumePendingAnimation()` captures animation across deferred PostMessage rebuilds.
- **Android**: The renderer applies changed values without interpolating them.
- **macOS**: Uses real SwiftUI animation.
- **Web**: CSS `transition` property. On rebuild, old computed values are captured from `data-anim-role` marked wrappers, applied to new DOM nodes, then new values are set on the next `requestAnimationFrame` so the browser interpolates. Strict key-based pairing (role + depth) with uniqueness guard.

## Environment

| Modifier | Description |
|----------|-------------|
| `.environmentObject(_:)` | Injects an `ObservableObject` into the environment. |
| `.environment(_:_:)` | Sets a custom `EnvironmentKey` value. |
| `ViewModifier` protocol | Custom reusable modifier via `func body(content:) -> some View`. |

## Text Formatting

| Modifier | Description |
|----------|-------------|
| `.lineLimit(_:)` | Limits the number of lines text can occupy. `nil` for unlimited. |
| `.truncationMode(_:)` | Sets truncation mode: `.head`, `.tail`, `.middle`. |
| `.lineSpacing(_:)` | Sets additional spacing between lines of text. |
| `.multilineTextAlignment(_:)` | Sets text alignment: `.leading`, `.center`, `.trailing`. |

## Clipping

| Modifier | Description |
|----------|-------------|
| `.clipShape(_:)` | Clips the view to a shape (Circle, RoundedRectangle, etc.). |
| `.clipped()` | Clips the view to its bounding rectangle. |

## Appearance

| Modifier | Description |
|----------|-------------|
| `.hidden()` | Hides the view while preserving layout space. |
| `.blur(radius:opaque:)` | Applies a Gaussian blur. Win32 supports a subset of content. See [control effects](../proposals/win32-native-control-effects.md). |

## Control Styles

| Modifier | Description |
|----------|-------------|
| `.buttonStyle(_:)` | Sets button style: `.automatic`, `.plain`, `.bordered`, `.borderedProminent`, `.borderless`. |
| `.toggleStyle(_:)` | Sets toggle style: `.automatic`, `.checkbox`, `.switch`. |
| `.textFieldStyle(_:)` | Sets text field style: `.automatic`, `.plain`, `.roundedBorder`. |

## Text Decoration

| Modifier | Description |
|----------|-------------|
| `.bold()` | Applies bold font weight. |
| `.italic()` | Applies italic style. |
| `.fontWeight(_:)` | Sets font weight (ultraLight through black). |
| `.underline(_:)` | Applies underline decoration. |
| `.strikethrough(_:)` | Applies strikethrough decoration. |
| `.textCase(_:)` | Transforms text case: `.uppercase`, `.lowercase`, or `nil` to reset. |

## Aspect Ratio

| Modifier | Description |
|----------|-------------|
| `.aspectRatio(_:contentMode:)` | Constrains view to a specific aspect ratio with fit or fill mode. |
| `.scaledToFit()` | Scales to fit within parent, preserving aspect ratio. |
| `.scaledToFill()` | Scales to fill parent, preserving aspect ratio. |

## Interaction

| Modifier | Description |
|----------|-------------|
| `.task` | Starts work per appearance and requests cancellation on disappearance. See [lifecycle](../architecture/state-management.md). |
| `.onChange(of:perform:)` | Fires action when a tracked value changes between renders. |
| `.contextMenu(menuItems:)` | Attaches a context menu triggered by right-click. |
| `.onSubmit(of:_:)` | Fires action when user presses Return in a text field. Environment-based. |
| `.tag(_:)` | Tags a view with a Hashable value for selection-based controls. |

## Presentation

| Modifier | Description |
|----------|-------------|
| `.sheet(isPresented:)` | Present content while a binding is true. Also supports item-based presentation. |
| `.alert` and `.confirmationDialog` | See [button ordering and dismissal](../guides/desktop-integration.md#confirm-destructive-actions). |
| `.interactiveDismissDisabled()` | Prevent user dismissal on GTK4, Win32 and Web. Programmatic dismissal remains available. |
| `.popover(isPresented:content:)` | Presents a popover attached to the anchor view. |
| `.fullScreenCover(isPresented:onDismiss:content:)` | Presents a full-screen modal cover. |

## Layout

| Modifier | Description |
|----------|-------------|
| `.position(x:y:)` | Places the center of the view at absolute coordinates. |
| `.layoutPriority(_:)` | Influences [stack space distribution](layout.md). |
| `.fixedSize()` | Requests ideal size on the specified axes. [Vertical support varies](layout.md). |
| `.id(_:)` | Assigns explicit identity for use with ScrollViewReader. |
