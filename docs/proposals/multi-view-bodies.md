# Proposal: A View Contributes Every View in Its Body

> **Status: Accepted (2026-12-31)** by the project owner, all three decisions
> as recommended. **Done:** core and all four backends, with lazy stacks and
> grids on Web. **To do:** lazy rows on GTK4 and Win32 (Win32's `List`
> included), then the modifiers that keep a list as one unit. See "For the
> other backends" below. Affects core and every backend. Builds on
> [modifier-distribution.md](modifier-distribution.md) (#5) and
> [child-state-reconciliation.md](child-state-reconciliation.md) (#37).

## Problem

```swift
struct Two: View {
    var body: some View { Text("a"); Text("b") }
}

HStack { Two(); Text("c") }     // SwiftUI: a b c, side by side
```

SwiftOpenUI puts `a` above `b` in a box of their own, beside `c`. A `ForEach`,
`Group` or `if` written directly in the `HStack` is laid out correctly since
#503. Moving the same views into a custom view changes the layout, which it
never does in SwiftUI.

The same fault makes `Two` one cell in a `GridRow` and one row in a `List`,
gives `Two().padding(10)` one padding around both texts, and gives a view whose
body is empty a place in a stack, with spacing around it.

## What SwiftUI does

Measured on macOS 27.3.1. `Two` has the two views above. **Every result was the
same with and without `@State` in `Two`** where both were tried, so state must
not change a view's layout.

| Case | Result |
|---|---|
| `HStack`, `VStack`, `ZStack`, `LazyVStack`, `LazyVGrid` with `Two(); c` | three children |
| `GridRow { Two(); c }` | three cells |
| `Grid { Two(); … }` | two rows of their own |
| a body of two `GridRow`s in a `Grid` | two rows |
| `List`, `Form`, `Section` | a row each |
| `Picker` options in a custom view | an option each |
| a custom view in a custom view, `Group`, `ForEach` or `AnyView` | the same as without the wrapper |
| a body that is a `ForEach`, or an `if` | its views; none when it's empty |
| an empty body in `HStack(spacing: 20)` | takes no place, adds no spacing |
| a `Spacer` or `.layoutPriority` in the body | acts in the outer stack |
| `.gridCellColumns(2)` on a view in the body | spans in the outer grid |
| `Two()` with `.padding`, `.frame`, `.background`, `.overlay` or a custom modifier | applied to each view |
| a custom modifier whose body adds a view beside `content` | that view joins the stack too, once |
| a custom modifier whose body is `VStack { content }` | one stack with both views in it |
| a body that is one `GridRow` | a row in a `Grid`; its cells join any other container |
| `EmptyView()`, also with `.padding` or `.frame` | takes no place, adds no spacing |
| `.id("x")`, `.onAppear`, `.onChange` on `Two()` | still laid out as two views |
| `Two().onAppear { }` | runs once, not once per view; never for an empty body |
| root of a window, `ScrollView`, `NavigationStack`, `DisclosureGroup` | stacked vertically |
| `Button` label | side by side |
| `overlay`, `GeometryReader` | on top of each other |
| `ViewThatFits { Two() }` | two candidates |

When the number of views in the body changes (2, 3, 0, then 1, driven by the
view's own data):
- the outer stack is laid out again each time
- the view keeps its state, also while it has no views
- its siblings keep theirs, and don't appear again
- only the views that come or go appear or disappear

Not measured: `TabView` and `Menu`.

## Design

### 1. The rule

**A custom view whose body is a list of views is itself a list of views.** It
contributes them to its container exactly as if they were written there, with or
without state, at any depth. A list is what it already is in #5: a builder block,
`ForEach`, `Group`, or `if`, or a modifier over one of these. `AnyView` is what
it wraps.

A view whose body is one view, such as `VStack { … }`, stays one view. Most
views are like this, and nothing changes for them. An `if`/`else` with one view
in each branch is always one view too, so it also stays as it is.

**A custom modifier runs its body once**, with all the views as its `content`.
(modifier-distribution.md says once per view, which is not what SwiftUI does.)

### 2. State

- A view that contributes several views has no box, widget or element of its own.
- Its state is kept by its identity, as now. It exists as long as the view is in
  the tree, however many views it contributes, zero included.
- The views in its body keep the paths they have now.

### 3. Updates

**When such a view's state changes, the view that contains it updates.** The
nearest enclosing view with a host evaluates the body and lays out the result.

This is the main decision here. The alternative is a host that owns a range of
its container's children. The Linux agent's review of GTK4 shows what that would
break: the host's lifetime, its rebuilds, the container's choice of layout, grid
columns, modifiers applied outside the view, and in-place updates. With the rule
above, none of these need a new mechanism.

- **Cost:** a state change in such a view does more work than today: the
  enclosing view is evaluated again, not only this one. Where a backend updates
  in place, unchanged siblings aren't rebuilt.
- **Who pays:** only stateful views with a list as their body. An app can avoid
  it by putting the body in a stack, which also was the only way to get a
  predictable layout until now.
- **Android already works this way:** one host evaluates the whole tree, and each
  view's state is kept by identity.

### 4. What must hold

1. Whether a view is a list is decided from its type, without evaluating its
   body. A long `List` must not evaluate every row to count them, when each row
   is one view. One exception: an `AnyView` in a body can hold anything, so that
   body is evaluated.
2. A body is evaluated at most once per update. The result is shared by
   everything that needs it (describing, laying out, rendering). A second
   evaluation would claim the view's identity twice, and reset its state.
3. A body is evaluated when the container renders, with the view's state,
   path and environment in place. It is not evaluated while the parent's builder
   block runs.
4. What a body reads (observed models, environment) is tracked for the enclosing
   host, so that a change updates it.
5. A view that a backend, or an app, draws itself is never split. Core can't
   recognize these views, so each backend tells it.
6. Two views of the same type side by side don't share state.

## Not part of this

- **Modifiers that keep a list as one unit**, such as `.onAppear`, `.onChange`,
  `.id`, `.environment` and `.disabled`. SwiftUI lays out the views separately
  under these too, but SwiftOpenUI doesn't yet, for a plain `ForEach` either.
  Until that's done, `Two().onAppear { }` stays in one box. This is the natural
  next step: the same modifiers for both.
- **A custom modifier on a `ForEach` or `Group` beside other views** in a
  builder block still runs once per view, since the block splits it first. It
  only matters for a modifier that adds views or wraps `content` in a stack.
- **`ViewThatFits { Two() }`** is still one candidate, not two. `Picker` options
  in a custom view, and a `Button` label with several views, aren't checked.
- Animating views as they come and go.
- A smaller update than the enclosing view's. Worth adding only if a real app
  needs it.

## Prototype

Tried on core and the Android renderer, then removed:
- **Recognizing a list by type** worked for nested views, padding over a custom
  view, `if`, and views that contain themselves. `if`/`else` needs the extra rule
  in section 1.
- **Changing the number of views** (2, 3, 0, 1) gave the same layout as SwiftUI,
  and siblings and children kept their state as in SwiftUI. Each update evaluated
  the body once.
- The macOS test suite passed with the prototype in place.

It didn't cover GTK4, Win32 or Web, where a stateful view had its own host.

## For the other backends

Core splits custom views only for a caller that passes `bodies`; without it,
nothing changes. The Android renderer (`androidLayoutElements`, `androidBody`)
is the example. A backend:

1. Calls `layoutElements(of:keepingRows:bodies:)` and `gridRowCells(of:bodies:)`
   wherever it splits a container's content, and where it renders a modified list
   outside a container. **Once per render:** each call evaluates bodies.
2. Passes an evaluator that returns nil for a view it draws itself. For any other
   it restores the view's state by identity, wires it to the host being built,
   tracks what the body reads for that host, and returns the body.
3. Renders a view that comes back unsplit as before. A stateful one gets its own
   host, as now.
4. Describes and renders from the same result, if it describes views first.
5. Uses the elements when they aren't nil, and doesn't ask again: a list's
   custom views have been evaluated by then.
6. Passes a lazy stack's or grid's rows (`items`, when they are `LazyStackRow`s)
   through `lazyStackRows(_:bodies:)`, once per render of the container and at
   its path, and renders what it returns. Their type tells which rows to split,
   so the others are still built only when shown. A header or footer is split
   too, and `Section`s in a custom view's body become sections of the stack.
   With the data initializer (`LazyVStack(data) { … }`), an item stays one row.

A view that is split has no host, so it needs one around it. Web, GTK4 and
Win32 therefore give a window's root a host even when it has no state (Web's
`webRenderRoot`, for example). Where no host is being built, a stateful view
stays whole.

## Order of work

Each step can be merged on its own. A backend that hasn't done its step keeps
today's layout, and both kinds of view, with and without state, change together
in each backend.

1. **Core** (coordinator): the rule and the points in section 4, with tests.
   No visible change until a backend uses it. **Done.**
2. **Android** (coordinator): the smallest step, and the first real check.
   **Done.**
3. **Web** (coordinator), **GTK4** (Linux agent) and **Win32** (Windows agent),
   in parallel. **Done**, except lazy rows on GTK4 and Win32.
4. **Modifiers that keep a list as one unit**, in core and every backend.

Each backend tests the table above, the changing number of views, a stateful
view beside another of its type, a model read in the body, and a long `List`
whose rows are single views. Each also runs the examples, since a layout that
relied on the box will change.

## Decisions

1. **State changes update the enclosing view** (section 3).
2. **Views with and without state change together.** Otherwise adding `@State`
   to a view would change its layout.
3. **Existing layouts change** without a switch to turn it off: the old layout is
   a bug, and wrapping the body in a `VStack` gives it back.
