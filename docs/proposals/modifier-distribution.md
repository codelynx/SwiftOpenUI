# Proposal: Modifiers on Multi-View Content Apply to Each Child

> The initial failure below motivated the list-content implementation. See [multi-view bodies](multi-view-bodies.md) for the later rules and outstanding exceptions.

> **Status: Accepted (coordinator), for issue #5.** Core: `fix/core-modifier-distribution`.
> Backend sections are filled in by each platform's PR.

## Problem

In SwiftUI, a modifier applied to content made of several views applies to
each view separately:

```swift
VStack {
    ForEach(1..<5) { i in Text("Child \(i)") }
        .border(Color.red)          // SwiftUI: four borders, one per row
}
```

SwiftOpenUI draws one border around all four rows, on every backend
(reported in #5, confirmed on `develop` @ `2819cb8`). The same happens for
`Group { A; B }.padding()`, a `.frame` on a `ForEach` in an `HStack`, and
so on.

**Cause.** `.border()` returns `BorderView<ForEach<…>>`. A `BorderView` is
not a `MultiChildView`, so:

- `VStack.children` (`Sources/SwiftOpenUI/Views/Stacks.swift`) sees one
  child, the `BorderView`;
- `ViewBuilder.statementChildren` splices only `TransparentMultiChildView`
  statements, so a modified `ForEach` among other statements stays one
  child too;
- the backend renders the `BorderView` around its content, and its content,
  a `ForEach`, falls back to a vertical box (`gtkRenderView`'s
  `MultiChildView` branch, and the same in each backend).

Core has no notion that a modifier over a *list of views* is itself a list
of modified views.

## SwiftUI semantics (the reference)

- `ForEach`, `Group`, a `ViewBuilder` block (`TupleView`), and `if`/`else`
  (the transparent aggregates) are not views in layout. They're lists of
  views. A modifier on such a list applies to every element, and the result
  is again a list that a container lays out element by element.
- Modifiers stack: `ForEach { … }.padding().border(.red)` is a list of
  `Text.padding().border(.red)`.
- An empty list stays empty: a border on an empty `ForEach` draws nothing.
- Environment modifiers (`.font`, `.foregroundColor`, `.disabled`, …) give the
  same result either way, because each element inherits the environment.
- A custom view whose `body` has several top-level views behaves the same:
  `MyRows().border(.red)` borders each top-level view of `MyRows.body`.

## Design

### 1. A core protocol for modifiers that distribute

```swift
/// A modifier view that SwiftUI applies to each element of list content
/// (ForEach, Group, a builder block, if/else).
public protocol _DistributableModifierView: PrimitiveView {
    /// The modified content.
    var _distributableContent: any View { get }
    /// This modifier, with the same parameters, around `child`.
    func _applied(to child: any View) -> any View
}
```

A modifier view adopts it with two lines, opening the existential to rebuild
itself around one child:

```swift
extension BorderView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { BorderView<C>(content: c, color: color, width: width) }
        return wrap(child)
    }
}
```

### 2. One core function decides what a view contributes to a container

```swift
/// The elements `view` contributes to an enclosing container, with each
/// one's path, when `view` is list content: a transparent aggregate, or a
/// distributable modifier (any number of them) over one. Nil when `view`
/// is a single view.
public func listElements(of view: any View) -> [(path: ViewPath, view: any View)]?
```

- For a `TransparentMultiChildView`, it returns `identifiedChildren(of:)`
  (unchanged paths).
- For a `_DistributableModifierView`, it calls `listElements` on the
  content. If that's nil, so is the result. Otherwise it returns each
  element wrapped with `_applied(to:)`, **with the element's path
  unchanged**. The modifier adds no path component, as today, where a
  modifier renders its content at its own path. That keeps identity,
  `@State`, `onAppear`, and kept UI state the same as for the unmodified
  element.
- Nesting works by recursion:
  `ForEach.padding().border()` → `border(padding(each))`.

### 3. Core call sites use it

These sites today check `as? MultiChildView` or
`is any TransparentMultiChildView` on a container's content or a builder
statement. They switch to `listElements(of:)`:

- `ViewBuilder.statementChildren` (a modified `ForEach` among other
  statements splices);
- `VStack` / `HStack` / `ZStack` `.children`, `Group.children`, `Form`,
  `GridRow`, and `Picker`'s option scan;
- `identifiedChildren(of:)`, `branchChildren`, and `activeBranchChildren`
  (a modified list inside an `if` branch).

A container whose content is a single modifier over a list (the #5 snippet:
one statement, so the builder returns it as is) then sees its elements in
its core `.children`.

`identifiedChildren(of:)` also returns a modified list's elements, and
`isDistributedList(_:)` says whether a view is a distributable modifier
over list content.

**What the core change alone fixes on screen:** the builder splices a
modified list among other statements, so `VStack { Text("head");
ForEach…border() }` renders per element on every backend with no backend
change. A single-statement container doesn't: backends lay out a stack by
walking its `content` themselves (`gtkRenderChildren`, `winRenderChildren`,
…), not through the core `.children`. That's the backend step below.

### 4. Backend contract

Each backend changes two kinds of sites. No modifier's rendering changes,
because each element is an ordinary single-view `BorderView`, `PaddingView`, …

1. **The central dispatch** (`gtkRenderView`, `winRenderView`,
   `webRenderView`, Android's equivalent): before the `Renderable` check,
   if `listElements(of: view)` is non-nil, render it as the existing
   multi-child fallback renders a `MultiChildView` (each element at its
   path). This covers list content outside any container (a window root, a
   `ScrollView`'s content, a `NavigationStack` root).
2. **Backend-side child enumeration**: every place a backend reads
   `content as? MultiChildView` / `is MultiChildView` directly instead of
   the core container's `.children`. The main one is each backend's
   render-children function. Its `view is MultiChildView` guard must also
   admit `isDistributedList(view)`. `identifiedChildren(of:)` then returns
   the elements. These include GTK4 `GTKRenderer.swift`
   ~881, ~960, ~1068, ~4948, and the flatten helper ~5411. Each place calls
   `listElements(of:)`. Each backend PR lists the sites it changed.
3. **Descriptors / narrow paths:** a modified list now describes as N
   modified elements, not one modifier node. The narrow-path diff compares
   descriptors, so it falls back to a full rebuild the first time and is
   stable afterwards. No special handling, but each backend checks that its
   narrow path doesn't assert on the new shape.

### 5. Which modifiers distribute (phase 1)

Layout and decoration modifiers, where one wrapper around the list is
visibly wrong:

`.border`, `.padding`, `.frame` (both forms), `.background`, `.overlay`,
`.cornerRadius`, `.clipShape` / `.clipped`, `.opacity`, `.offset`,
`.shadow`, `.scaleEffect`, `.rotationEffect`, `.fixedSize`,
`.layoutPriority`, `.hidden`, gestures (`.onTapGesture`,
`.onLongPressGesture`), and `ModifiedContent` (custom `ViewModifier`). For
`ModifiedContent`, `_applied` builds `ModifiedContent(content: child,
modifier: modifier)`, so a custom modifier's `body` runs once per element,
as in SwiftUI.

**Not in phase 1:**

- **Environment modifiers** (`.font`, `.foregroundColor`,
  `.foregroundStyle`, `.disabled`, `.environment`, styles): the result
  doesn't change. Leave them as is to avoid churn.
- **Lifecycle** (`.onAppear`, `.onDisappear`, `.task`, `.onChange`):
  SwiftUI runs them per element. That interacts with the identity-based
  appearance tracking (RFC #37), so it's phase 2 with its own tests.
- **Presentations** (`.sheet`, `.popover`, `.alert`,
  `.confirmationDialog`, `.fullScreenCover`), `.id`, `.tag`, and
  `.navigationDestination`: per-element would present N sheets or re-key
  the list. These keep applying to the list as one unit (today's
  behavior). Document it in the parity matrix.

### 6. Custom views with multi-view bodies (phase 2)

`MyRows().border(.red)`, where `MyRows.body` is a `TupleView`, needs the
body evaluated to know it's a list. Core can't do that safely: `body`
must run inside the backend's pass, so the view's `@State` is bound.
Phase 2 adds a backend-side step: when rendering a distributable modifier
whose content isn't primitive, the backend builds the content's body in
its normal stateful path, and if that body yields list content, renders
it as distributed elements. Out of scope for phase 1.

Done since, for every container and with one rule for all of them:
[multi-view-bodies.md](multi-view-bodies.md).

### Every view of a container's content

`listElements` splits one level and leaves style modifiers on the list. A
container needs every view, so core's `layoutElements(of:)`
(`Sources/SwiftOpenUI/Views/LayoutElements.swift`) also splits lists inside
lists and applies styles (`.foregroundColor`, `.font`, `.bold`, `.italic`,
`.fontWeight`) to each view. `gridRowCells(of:)` gives a Grid the cells of a
row, with the modifiers on the whole row applied to each cell. Web and Android
use both; GTK4 keeps its own version in its renderer.

Not covered here: a custom view whose `body` has several top-level
views is still one child.

## Rollout

1. **Core PR (coordinator):** the protocol, `listElements(of:)`, the core
   call sites, the phase-1 conformances, and core tests (below). It changes
   what `VStack.children` returns, so backends see the fix in stacks
   immediately. Stacks are the issue's case.
2. **One PR per backend** (GTK4 → Linux agent; Win32 → here; Web and
   Android → Mac agent), from the merged core: central dispatch plus the
   backend's own enumeration sites, plus a test of the #5 snippet that
   counts four borders. Each lists its sites and any narrow-path changes.
3. **Layout parity:** a scenario with `ForEach { Text }.border()` and
   `.padding()` in a `VStack`, recorded from macOS SwiftUI, checked on
   GTK4 and Win32.
4. **Docs:** parity matrix rows for distribution, including what doesn't
   distribute yet.

## Core tests

- `VStack { ForEach(1..<5) { Text } .border(.red) }.children` gives four
  `BorderView<Text>`, at the `ForEach` element paths.
- The two-statement form (`Text("head"); ForEach…border()`) splices, with
  statement-prefixed paths.
- Nesting: `.padding().border()` gives `BorderView<PaddingView<Text>>`
  per element.
- An empty `ForEach` with a modifier gives no elements.
- `if flag { Group { A; B }.padding() }` gives two padded elements, with
  branch paths.
- A modifier over a single view: `listElements` is nil, so nothing
  changes.
- A non-distributing modifier (`.sheet`) over a `ForEach` stays one child.
- `ModifiedContent` with a custom modifier distributes; its `body` runs per
  element.

## Risks

- **Silent layout changes** in apps that relied on the old single-wrapper
  behavior (for example a `.background` meant to sit behind a whole
  `ForEach`). The SwiftUI way is to wrap the list in a `VStack` first. Call
  it out in the release notes.
- **Performance:** each element gets its own wrapper widgets. That's
  linear, and the same as writing the modifier inside the `ForEach`.
- **Lazy containers:** `LazyVStack { ForEach … .border() }` must keep
  building rows lazily. A lazy container that reads
  `ForEach.data` directly instead of `children` has to unwrap modifiers
  (row view = `_applied(to: content(element))`). Each backend's PR checks
  its lazy containers and `List`.
