# RFC: Canvas gradients and DragGesture

> **Status: accepted 2027-01-02. Done: all parts in the core, on the Web, GTK4,
> Win32 and Android. Open: a drag step in Color Studio takes about 385 ms on
> Win32.** Written against `develop` @ `2283934c`. The SwiftUI behavior below was measured on macOS 27.3.1.

## Goal

The redesigned Color Studio (hue ring, saturation and brightness square,
gradient sliders) exists only in Apple SwiftUI, on the branch
`fix/color-studio-macos`. It should be one source on macOS, Linux, Windows and
the Web. Two things it can't work without are missing:

1. gradients in `Canvas`, which today takes only solid colors;
2. `.gesture(DragGesture(...))`, including a reaction to the press itself, and
   a drag that goes on while the view redraws.

Both are common in SwiftUI code, so they are worth having beyond this example.

## Part 1: gradients in Canvas

### What we add

```swift
context.fill(path, with: .linearGradient(gradient, startPoint: a, endPoint: b))
context.stroke(path, with: .conicGradient(gradient, center: c, angle: .degrees(-90)), lineWidth: 18)
```

- `Shading.linearGradient(_:startPoint:endPoint:)`
- `Shading.conicGradient(_:center:angle:)`, where `angle` is zero by default
- `stroke(_:with:lineWidth:)`; today there is only `stroke(_:with:style:)`

Points are in the Canvas's own coordinates, in logical points, and follow
`scale(x:y:)` like the path does.

### What SwiftUI does, and every backend must do

| Case | Measured in SwiftUI |
|---|---|
| Where the gradient lies | At the given points of the canvas, whatever path is filled |
| Before the first and after the last stop | That stop's color goes on |
| Two stops at one location | A hard edge |
| Stops out of order | Drawn as if sorted by location |
| One stop | A solid color |
| No stops | Nothing is drawn |
| Start and end are the same point | The last stop's color |
| Stops outside 0...1 | The gradient is cut there: the color it has at 0 or 1 goes on |
| Conic, angle 0 | Starts at the right (3 o'clock) and runs clockwise |
| Conic, angle -90 | Starts at the top and runs clockwise |
| Transparency | Colors blend with their alpha applied: red to clear blue stays red, with no purple in between |

The last row needs care: Canvas 2D on the Web blends without alpha applied, as
does the Direct2D call we use now, and Cairo is expected to. Core evens this out,
so the backends don't have to: where alpha changes between two stops, it puts extra
stops in between. In a calculation with 16 steps the difference from SwiftUI
stays under one color level of 255. Neighboring stops with equal alpha need none.

Core also handles sorting and the one-stop, no-stop and same-point cases. A
backend only ever gets a sorted list of two or more stops from 0 to 1, or a solid
color, or nothing to draw: it reads `Shading.paint` (`Shading.swift`).

### Backends

| Backend | Linear | Conic |
|---|---|---|
| Web | `createLinearGradient` | `createConicGradient`, which has the same start and direction |
| GTK4 | `cairo_pattern_create_linear` | Cairo has none. Suggested: a mesh pattern made of narrow sectors |
| Win32 | The brush `LinearGradient` uses already | Direct2D has none. Suggested: a bitmap brush, kept until the gradient, its center or the scale changes |
| Android | `LinearGradient` | `SweepGradient`, which has the same start and direction |

The core's `conicGradientPixels` makes the image, in the pixel format of both.
GTK4 and Win32 choose how to draw the conic gradient. What counts is the result:
no visible seams between sectors, and no delay while dragging.

### Not included

Repeating and mirrored gradients, `.radialGradient` in `Canvas`, and an
`AngularGradient` view. Each can be added later without changing this.

## Part 2: DragGesture

### What we add

```swift
.contentShape(Rectangle())
.gesture(
    DragGesture(minimumDistance: 0)
        .onChanged { value in ... }
        .onEnded { value in ... }
)
```

- `DragGesture(minimumDistance:)`, 10 by default, with `onChanged` and `onEnded`
- `DragGesture.Value` with `startLocation`, `location` (`CGPoint`) and
  `translation` (`CGSize`)
- `gesture(_:)`, which takes a `DragGesture`
- `contentShape(_:)` for a `Rectangle`. In SwiftUI, the empty parts of a stack don't
  react without it

`.onDrag(minimumDistance:onChanged:onEnded:)` stays and keeps its own value type.
Both end up in the same `DragGestureView`, so each backend has one
implementation to change.

### What SwiftUI does, and every backend must do

| Case | Measured in SwiftUI |
|---|---|
| Distance 0, press | `onChanged` at once, with a translation of zero |
| Distance 0, click without moving | `onChanged`, then `onEnded` |
| Distance 10 | `onChanged` first comes at 10 points or more, and carries the whole translation |
| Moving back under the distance | The drag goes on |
| Released before the distance | Neither is called |
| First movement far enough comes with the release | Only `onEnded` is called |
| Pointer leaves the view | The drag goes on, also with negative locations |
| Location | In the view's own coordinates, in logical points |
| The view disappears during the drag | `onChanged` and `onEnded` still come |
| The view redraws during the drag | The drag goes on, and the newest closures are called |
| A `Button` or tap gesture inside | A click goes to that view, not to the drag. Moved 4 points it is still a click, at 5 it is a drag, and the button or tap isn't called |
| A drag from such a view, distance 0 | `onChanged` comes with a translation of zero first, then with the movement |
| A tap gesture around the drag, distance 0 | The drag takes the click |
| A drag inside another | The inner one gets it. The outer one gets a click the inner one doesn't take (distance 10 in distance 0), at the release |
| `.disabled` | Nothing |

If the system cancels the drag (another window takes the pointer, a touch is
taken over), it ends and `onEnded` is not called. I didn't measure this one.

### Where the backends are today

Before this change, from reading the code; not run. The rules above are in the
core's `DragPress`, without any native view, with their tests: a backend finds
the drags under the pointer and sends it the events. Web
(`WebDragGesture.swift`), GTK4 (`GTKDragGesture.swift`), Win32
(`Win32DragGesture.swift`) and Android (`AndroidDragGesture.swift`,
`DragRoot.kt`) use it.

| | Press at distance 0 | Redraw during the drag | Canceled by the system |
|---|---|---|---|
| Web | Nothing until the pointer moves; a still click does nothing | Goes on, but calls the old closures | Not handled: `pointercancel` is missing, so the drag stays open |
| Win32 | The same | A full rebuild destroys the dragged window, which should end the drag | Handled |
| GTK4 | No `onChanged`; a still click gives `onEnded` only | Goes on when the change can be applied in place; otherwise a full rebuild cancels it | Handled |

### The main risk: redrawing during a drag

Color Studio redraws the ring, sliders, numbers and palettes at every step of a
drag. SimplePaint doesn't show the problem, because it reads the changing stroke
only while painting, so its body isn't rebuilt.

The rule is: **a drag belongs to its place in the view tree, not to one native
widget.** After a redraw, the drag goes on with the gesture now at that place,
and the rest of the window shows the new values during the drag, not only after
it. Putting the redraw off until the release is not enough.

Each backend worker checks this first, with a small test, before the rest of
part 2: a view whose text and `Canvas` both change at every step, and that also
adds and removes a child during the drag.

### Not included

The general `Gesture` protocol (so `var drag: some Gesture` won't compile),
`.updating` with `@GestureState`, combined gestures, `coordinateSpace`, velocity and
predicted end. Other shapes than `Rectangle` in `contentShape`.

## Part 3: the shared Color Studio

Runs on macOS, the Web, Linux, Windows and Android, from the same view files. Not
in `develop` yet. On Windows every step of a drag rebuilds the whole window, which
takes about 385 ms; most of it goes into placing windows again and again.

What differs by platform is in `Examples/Showcase/ColorMixer/ColorStudio/StudioPlatform.swift`:
arrow keys, the beep, spoken values, and the dark look of native controls exist on
macOS only so far. The copy button is missing only on GTK4.

- One view, one color model, one drag logic for all four targets.
- The first step is to compile the macOS view against SwiftOpenUI, which gives the
  exact list of what else is missing. Already known: `preferredColorScheme`,
  `allowsHitTesting`, `background(_:in:)` with a color, and the accessibility value,
  hint and adjustable action.
- Small `#if` blocks for the clipboard (`NSPasteboard`), the arrow keys
  (`focusable`, `onKeyPress`) and the beep. Outside macOS these may be missing at first;
  the README or the code says so.
- Explicit colors instead of `preferredColorScheme`.
- Until then, the macOS version stays on its branch, and `develop` keeps the
  current Color Studio and its pictures.

## Tests

- **Core:** the stop list (sorting, one, none, same point, alpha steps), and that
  `.gesture(DragGesture())` builds the same view as `.onDrag`.
- **Each backend, gradients:** pixel colors at the places measured above, within 3
  of 255, at 100% and 200% scale. The conic ones at 1/8, 3/8, 5/8 and 7/8 of the
  turn, and on both sides of the seam.
- **Each backend, drag:** every row of the table above, and the redraw test.
- **By hand:** dragging on the hue ring with a real pointer on each platform.
- The parity Gestures example gets a drag that starts on press.

## Steps and who does them

| Step | Who |
|---|---|
| 1. Core for part 1, and the Web | Mac coordinator |
| 2. GTK4 gradients; Win32 gradients (independent) | Linux worker; Windows worker |
| 3. Core for part 2, and the Web | Mac coordinator |
| 4. GTK4 drag; Win32 drag (independent), redraw test first | Linux worker; Windows worker |
| 5. Shared Color Studio | Mac coordinator, from the macOS reference |
| 6. Visual check and new pictures | README worker, with captures from each platform |

Until a backend has its step, its `Canvas` draws a gradient in the color of the
first stop, so everything keeps compiling.
