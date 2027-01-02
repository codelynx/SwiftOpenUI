# Views

Selected views for building a first screen. See [layout](layout.md), [the API catalog](implementation-tracker/views.md) and [platform support](../architecture/swiftui-parity-matrix.md#views). Primitive views are rendered directly. Composite views describe their content in `body`.

## Display

| View | Description |
|------|-------------|
| `Text(_ string:)` | Static text label. Supports `.font()`, `.foregroundColor()`, `.foregroundStyle()`. |
| `Color` | Fills available space with a solid color. |
| `Divider` | Horizontal separator line. |
| `Spacer` | Flexible space that expands along the stack axis. |

## Controls

| View | Description |
|------|-------------|
| `Button(_ label:, action:)` | Tappable button with a text label and action closure. |
| `TextField(_ placeholder:, text: Binding<String>)` | Single-line text input bound to a `@State` string. |
| `Toggle(_ label:, isOn: Binding<Bool>)` | Checkbox/switch control bound to a boolean state. |
| `Slider(value:in:step:)` | Horizontal range slider bound to a `Binding<Double>`. GTK4 uses debounced commits (150ms) to keep drag alive during rebuilds. |

## Layout

| View | Description |
|------|-------------|
| `VStack(spacing:)` | Vertical stack via `@ViewBuilder`. |
| `HStack(spacing:)` | Horizontal stack via `@ViewBuilder`. |
| `ZStack` | Overlay stack (back-to-front). |
| `ScrollView(_ axes:)` | Scrollable container. Axes: `.vertical` (default), `.horizontal`, or both. Defines `Axis` OptionSet. |

## Containers

| View | Description |
|------|-------------|
| `Group` | Transparent grouping — no visual effect, passes children through. |
| `ForEach` | Data-driven repetition of views from a `RandomAccessCollection`. |
| `List` | Scrollable list rendering each child in a row with separators. Content-based: `List { ForEach(...) { } }`. |
| `AnyView` | Type-erased wrapper for heterogeneous view storage. |
| `EmptyView` | Renders nothing. Used as a default placeholder. |

## Media

| View | Description |
|------|-------------|
| `Image(systemName:)` | Uses SF Symbols in Apple SwiftUI. The other backends use a [Material Symbols mapping](../architecture/icon-symbols.md). |
| `Image(filePath:)` | Displays an image from a file path. |
| `Image(decoded:width:height:format:)` | Displays an already-decoded in-memory pixel buffer (rgba8/bgra8, straight or premultiplied) — e.g. a PDF page or generated bitmap. GTK4 implemented; Win32/Web/Android placeholder pending a platform pass. |

`ImageScale` enum (`.small` 16pt, `.medium` 20pt, `.large` 26pt) controls size via `.imageScale()` modifier.

## Navigation

| View / Modifier | Description |
|-----------------|-------------|
| `NavigationStack` | Container managing a push/pop view stack. Accepts optional `path: Binding<NavigationPath>` for programmatic navigation. |
| `NavigationLink(_ label:, title:, destination:)` | Button that pushes a destination view onto the stack. |
| `NavigationPath` | Type-erased collection of navigation stack elements. Methods: `append()`, `removeLast()`. |
| `.navigationTitle(_ title:)` | Sets the title displayed in the header bar for this view. |
| `.navigationDestination(for:destination:)` | Registers a destination factory for path-based navigation. |
| `NavigateAction` | Environment value (`.navigate`) with `push()`, `pop()`, `popToRoot()` for programmatic control. |

### Backend support

- **GTK4**: GtkStack + GtkHeaderBar with back button and slide transitions.
- **macOS**: Uses real SwiftUI's NavigationStack.
- **Win32**: Show/hide HWND stack with header bar (back button + title), thread-local navigation context. NavigationLink supports both destination-based and value-based (via destination registry). NavigationSplitView with 2/3-column, draggable divider, visibility control.
- **Web**: DOM stack with show/hide, NavigationLink, NavigationPath. NavigationSplitView supports multiple columns.
- **Android**: the Compose stack can follow a bound path. An untitled destination can display its path value. Provide a title explicitly.

## Scheduled content

`TimelineView` passes a date and cadence into its content. Use the supplied date to draw the current entry. GTK4 schedules the next entry in a dedicated host. Animation schedules use the frame clock and other schedules use a timer. Updates pause while hidden. Minimization pauses animation ticks but can leave timer-driven entries running. A change in the timeline can update its content without rebuilding the parent.

Win32, Web and Android render a snapshot until the parent rebuilds. Avoid relying on scheduled updates for required business logic. See the [timeline decision](../proposals/timeline-view.md) and [GTK4 schedule tests](../../Tests/BackendTests/GTK4Tests/GTK4TimelineViewTests.swift).

## Lists and scroll targets

Use stable IDs for repeated content. Within a reader, `scrollTo` can locate an explicit ID or a ForEach element. A matching ID outside the reader is out of scope. Without an anchor the inner scroll view moves only as far as necessary. With an anchor it aligns corresponding points of the target and viewport when possible.

On GTK4 and Win32, use the element ID to reach a lazy row that has not yet been built. An explicit ID inside the row exists only after construction. Android renders reader content without programmatic scrolling. See [identity and reordering](../architecture/state-management.md).
