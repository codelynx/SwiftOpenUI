# Win32: drawing outside the layout slot

Status: proposal (2026-12-10). Owner: Win32 backend.

## Problem

Some modifiers draw past the view's layout bounds without changing its
layout size. SwiftUI and the GTK4/Web backends (CSS transforms, filters
and box shadows) do this. Win32 can't today:

| Modifier | SwiftUI | Win32 now |
|---|---|---|
| `.offset(x:y:)` | moves the drawing; the slot stays where it was | moves the content inside a wrapper of the content's size, so the moved part past the wrapper is clipped ("Offset(10,5)" loses its last 10 px) |
| `.blur(radius:)` | the blur spreads about 3σ past the bounds | the fade is cut at the bounds; only its inner half shows (#364) |
| `.shadow(...)` | the shadow is drawn outside; layout is unchanged | the container grows by the shadow's extent, so the view takes more space and its siblings move |

Candidates for later: `.scaleEffect` above 1 and `.rotationEffect`, which
can also draw past the bounds.

## Why the window can't just grow

1. **Ancestors clip.** A Win32 child window is clipped to its parent's
   client area, and so on up the chain. Stacks are sized to their
   content, so a window that grew past its slot would still be cut off at
   the stack's edge.
2. **Layout reads window rectangles.** Layout measures children with
   `GetWindowRect` (about 60 call sites) and places them with
   `SetWindowPos`/`DeferWindowPos` (about 170). A window larger than its
   slot would be measured as larger, which moves its siblings and grows
   it again on the next pass.

## Options

**A. Overflow insets on every window.** Each window records how far it
draws past its layout bounds. Every read subtracts that, and every write
adds it. Rejected: it touches about 230 call sites. It also doesn't solve
point 1, because every ancestor would have to grow as well.

**B. Ancestors paint the overflow.** The parent paints what lies outside
the child. Rejected: native controls (Button, Edit) can't be painted by
anyone else, and Direct2D content would have to be drawn twice.

**C. A lifted layer (recommended).** The effect keeps a *placeholder* of
its layout size in its slot, so layout is unchanged. The content renders
into a *lifted* window, a child of a nearby ancestor that doesn't clip
it. The lifted window is placed over the placeholder plus the effect's
geometry: moved by the offset, or enlarged by the blur or shadow margin.

## Design (option C)

### Lift root

The lifted window's parent is the nearest ancestor of the placeholder
that is a lift root. That's any window that bounds where content may
draw anyway:

- the view host's container (`SwiftUIContainer`);
- a scroll view's content window, so lifted content scrolls with it;
- a clip container (`.clipped()`, `.clipShape()`), so clipping still
  applies;
- a page that is shown and hidden as a unit: a tab page, a navigation
  page, or a sheet's root.

Each of these gets a `SwiftUILiftRoot` window property when it's created.

### Keeping the lifted window in place

- **Registry:** the lift root keeps a list of its placeholders.
- **Sync:** after every layout pass that ends at or below the root, the
  root recomputes each lifted window's rectangle: the placeholder's
  rectangle mapped into the root's coordinates, plus the effect's
  geometry. The hook goes into the shared layout code, at the end of a
  stack/ZStack layout and the root's `WM_SIZE`, rather than into every
  modifier.
  - A placeholder doesn't get `WM_WINDOWPOSCHANGED` when only an ancestor
    moves, so per-placeholder messages aren't enough.
- **Visibility:** the sync also hides the lifted window when the
  placeholder isn't visible (`IsWindowVisible`). Hiding a page is already
  covered, because pages are lift roots.
- **Lifetime:** the placeholder's `WM_NCDESTROY` destroys the lifted
  window and removes it from the registry.

### Drawing order and input

- **Z-order:** the lifted window goes on top of the root's children.
  SwiftUI draws an offset view above earlier siblings but under later
  ones. Win32 would draw it above all of them, which is acceptable for
  the common uses (badges, shadows, nudged labels). Document it.
- **Hit testing:**
  - an offset's lifted window is the moved content, so it takes clicks
    where it's drawn, as in SwiftUI;
  - a blur or shadow margin returns `HTTRANSPARENT` from `WM_NCHITTEST`
    outside the content, so clicks reach the views beneath.
- **Tab order:** lifted controls come last in the root's tab order.
  Accept for now, and document it.

### Integration with rebuilds

- The descriptor of an effect with a lifted layer is opaque, so a change
  falls back to a full rebuild. The narrow path finds controls through
  their parent chain, and lifted content has moved to another parent.
  Revisit if it turns out to matter.
- Input state (TextField selection and focus) is saved by walking the
  container. The walk has to include the lifted windows of the
  container's lift roots, or a TextField inside `.offset` loses its
  selection on rebuild.
- DPI: the effect geometry is stored in logical points and converted
  with `px()` at sync time, so `WM_DPICHANGED` needs nothing extra.

## Phases

1. **Infrastructure:**
   - lift-root marking, the registry, the layout-end sync, visibility,
     destruction, and input-state walking;
   - tests: a lifted window follows its placeholder through stack
     relayout, scrolling, a tab switch and a rebuild, and is destroyed
     with it.
2. **`.offset`:** the moved content is no longer clipped. Test that the
   lifted window's rectangle is the placeholder's moved by the offset,
   and that the layout sizes match the unmodified view.
3. **`.blur`:** the surface is enlarged by 3σ and shows the whole fade.
   Test that the size is the slot plus the margin, and that margin clicks
   pass through.
4. **`.shadow`:** layout no longer grows. Test that the siblings'
   positions are the same with and without the shadow.
5. **Later:** `.scaleEffect` above 1 and `.rotationEffect`.

Each phase is its own PR, with ParityModifiers captures before and after.

## Open questions

- Nested effects, such as `.offset` inside `.shadow`: the inner one lifts
  to the same root, and its placeholder lives inside the outer lifted
  window. The sync must handle a placeholder whose parent chain passes
  through another lifted window. One option is to make lifted windows
  lift roots themselves.
- ZStack and `.overlay`: does lifting above *all* of the root's children
  break overlays that are meant to cover the effect? A per-root z-order
  that follows the slot's position may be needed.
- Performance: the sync runs after every layout pass. A root with no
  placeholders must cost nothing, and a root with many should be checked
  in LayoutStress.
