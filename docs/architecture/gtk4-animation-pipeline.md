# GTK4 Animation Pipeline — Technical Notes

## How animation works on GTK4

`withAnimation` animates four effects: `.opacity`, `.offset`, `.scaleEffect` and `.rotationEffect`. A change rebuilds the host's widgets, so the new widget of a view takes over what the old one showed, and a frame clock callback sets the values in between. The code is in `GTKEffects.swift`.

```
withAnimation(.easeInOut) { someState.toggle() }
        │
        ▼
GTKViewHost.rebuild():
  1. take the animation of this rebuild
  2. GTKEffectStates(of: host, animation)   what each view's effects show
  3. replace the widgets
  4. oldEffects.animate(in: container)      for each view that is still there:
        │                                   add a change from old to new
        ▼
tick callback on the widget, each frame:
  opacity     → gtk_widget_set_opacity
  transforms  → a CSS provider for this widget only
```

### Which view is which

A widget with an effect carries the identity of its view (`GTKEffectKey`): the structural path, the type of the effect view, and the lifecycle it is rendered in. Views with the same identity before and after a rebuild are the same view, wherever they are. An element of a `ForEach` that moves keeps its animation.

A view is in its place at once, without an animation, if

- it is new, or has another `.id`;
- it has other effect modifiers than before;
- two views have the same identity, as with a repeated `ForEach` id.

A row of a lazy list that is built after the rebuild, because it is further down, takes its state from `effectsLeft` of its lifecycle.

### A change in the middle of another

Each value keeps its running changes (`GTKChanges`). A newer one doesn't replace the older one, but runs on top of it:

```
value = old(t) + (target − old(t)) · curve(progress)
```

`old(t)` is what the older changes show at that moment. A change that ends takes the older ones with it. This is what SwiftUI does on macOS (measured). CSS transitions would start anew instead, and end with their widget.

A rebuild for another reason doesn't end or restart an animation. A change of the value without an animation ends it.

Nothing is animated when the desktop's animations are switched off.

## Transform composition

Offset, scale and rotation share the CSS `transform` property of one widget. They apply in the order they are written, each to the result of those further in, as in SwiftUI. In CSS the outermost is first:

```
.offset(x: 5).scaleEffect(2).offset(x: 9)
transform: translate(9px, 0px) scale(2, 2) translate(5px, 0px);     → 19 to the right
```

Each widget keeps its list of transforms (`GTKEffects.transforms`, innermost first). Two neighbors of one kind are merged into one. An animation goes from each transform to the one in its position, so a transform that changes nothing stays in the list.

Opacity is separate: `gtk_widget_set_opacity()`, and two multiply.

## `.animation(_:)`

`AnimatedView` sets `transition: all <duration>s <timing>;` on its widget. That doesn't animate a change of state: a rebuild makes a new widget, and a CSS transition needs the old one. While an effect is animated by `withAnimation`, its transform has no transition, which would lag behind.

## Descriptor conformance and the narrow-mutation path

All five animation views (`OpacityView`, `OffsetView`, `ScaleEffectView`, `RotationView`, `AnimatedView`) conform to `GTKDescribable`. This has two effects:

1. **Subtree reuse** — When the animation wrapper's props haven't changed, the descriptor plan marks it as `reuse`. Child nodes (e.g. a `Text` underneath) can then take the narrow-mutation path for supported updates (text content, color fill, slider value, canvas redraw, padding layout) without triggering a full rebuild of the host.

2. **Change detection** — When props do change (e.g. opacity goes from 0.5 to 1.0, or animation curve changes from linear to easeIn), the plan marks it as `update` with the appropriate intent. These intents are currently descriptive-only — the mutation gate does not handle them, so the host falls through to a full rebuild. Extending the gate to handle these intents in-place is future work.

`AnimatedView` records the animation's curve (as a string) and duration in its descriptor. `.animation(nil)` emits `.none` props, distinguishing it from any non-nil animation.

## Timing curve mapping

`gtkCurveValue` computes the curves with the points of the CSS timing functions:

| SwiftUI curve | CSS timing function |
|---------------|-------------------|
| `.linear` | `linear` |
| `.easeIn` | `ease-in` |
| `.easeOut` | `ease-out` |
| `.easeInOut` | `ease-in-out` |
| `.spring` | `cubic-bezier(0.5, 1.8, 0.3, 0.8)` |

The spring approximation is a single cubic-bezier that overshoots. It does not model damping or mass — it is a visual approximation only.

## Known limitations

- **No transition API** — Views appearing/disappearing (via conditionals) cannot animate their entry/exit. Host identity exists, but this path pairs surviving effects only (see `docs/archive/plans/animation-gtk4-plan.md` Batch B).
- **No in-place mutation for animation properties** — Changing opacity, offset, scale, or rotation still triggers a full rebuild. The descriptor infrastructure is in place but the mutation gate needs extension.
- **`.animation(_:value:)` alone animates nothing** — Only `withAnimation` does. The shared core doesn't keep the `value` either.
- **Only the four effects are animated** — A change of layout, such as an element that moves in a list, or of a color or size isn't.
- **Lazy rows** — A row that is scrolled away during an animation can be at its end when it comes back.
- **Spring is approximate** — The cubic-bezier spring does not support configurable damping, stiffness, or mass.
- **No `Animatable` protocol** — Custom view properties cannot opt into animation interpolation.
