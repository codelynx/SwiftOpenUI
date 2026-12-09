# Win32: virtualized lazy containers (#287)

**Status: Phase 1 done** (`LazyVStack` in a vertical `ScrollView`, `feat/win32-lazy-vstack`). **Phase 2: `List` done** (`feat/win32-lazy-list`): a List renders as a `LazyVStack` that is its `ScrollView`'s whole content, so it runs in virtual mode; a `Section` is one row. **`LazyVGrid` done** (`feat/win32-lazy-grid`): in a vertical `ScrollView` it is built a line of cells at a time, by the same stack state laying its items out in lines of the columns' tracks; elsewhere it builds every cell. **Phase 3: `scrollTo` into unbuilt rows done** (`feat/win32-lazy-scrollto`): `scrollTo` with a `ForEach` element's id finds the row in a lazy stack or grid under the reader, built or not, scrolls to its estimated offset, and corrects the position as rows are built and measured. An `.id(_:)` inside a row is found only while the row is built. Row-level narrow path not started.

## Problem

In SwiftUI, a lazy container builds a row only when it is about to scroll into view. That's when the row's `onAppear` runs, and its `onDisappear` runs when it scrolls away. Code relies on this: infinite scrolling loads the next page from the last row's `onAppear`, and a list of 10,000 rows costs about one screen of rows.

On Win32, every lazy container is eager:
- `LazyVStack` and `LazyHStack` render as a plain `VStack` / `HStack` (`WinRenderer.swift`, `extension LazyVStack`: "Non-virtualized").
- `List` renders as a `VStack` inside a `ScrollView`.
- `LazyVGrid` / `LazyHGrid` build every cell. (Before phase 2.)

So every row's `onAppear` runs at launch, nothing disappears while scrolling, and a large list builds one window per view per row.

GTK4 is virtualized already. It uses `GtkListView`, with a lifecycle per row (`GTKLazyRows`, `GTKRowAppearance`, `GTKDeferredRenderContext` in `GTKViewHost.swift` / `GTKRenderer.swift`). Its lessons apply here; see "Lessons from GTK4".

## Rule

Matching SwiftUI:
1. A lazy container builds the rows that intersect the visible area plus an overscan margin, and no others.
2. A row's views `onAppear` when the row is built because it scrolled into view. They `onDisappear` when it's destroyed because it scrolled out, always in that order and always paired. A view in the row that is never shown (an unselected tab, a collapsed `DisclosureGroup`) gets neither, as in SwiftUI. One check decides both, so they can't come apart (same rule as GTK4's #285 fix).
3. A row's `@State` survives scrolling out and back, and the parent's rebuilds, by the row's identity (`.element(id)` / `.child(index)`), as on GTK4 (#192, #198).
4. A parent rebuild doesn't make visible rows disappear and appear again. Only rows whose identity is gone disappear.

## Design

### Scroll viewport → lazy container
Today the Win32 `ScrollView` sizes its child to the full content height and scrolls by moving the child (`ScrollViewState`, `WM_VSCROLL`). The content height is fixed when the ScrollView is created.

- The `ScrollView` tells the lazy containers below it about the viewport, meaning the visible rect in the container's coordinates. It does this after every scroll, resize and layout, through a registered callback (a weak registry on `ScrollViewState`, filled when a lazy container is created under it). A message broadcast to every descendant would be heavier.
- `contentHeight` becomes mutable. A lazy container's height changes as estimated row heights are replaced by measured ones, and the `ScrollView` then updates its scroll range. While the user drags, the scroll position is kept anchored to the first visible row, so measured heights don't make the content jump.
- A lazy container that isn't inside a vertical `ScrollView` has no viewport and builds every row, as today. SwiftUI shows such a `LazyVStack` in full too.

### The lazy container window
A new window class, `SwiftUILazyStack`, is the container's single child of the scroll content.
- Its content is as tall as the sum of its rows' heights. Built rows use their measured height. Unbuilt rows use the average measured height, or a 44 pt default before any row is measured.
- It keeps a sorted list of built rows: index → (row HWND, y, height, row lifecycle). When the viewport changes it builds the rows that newly intersect it (plus overscan, about half a screen each way) and destroys the rows that left it.
- Rows are laid out by the stack itself (y offsets, full width), not by the generic layout engine. Each row's natural height comes from the existing layout of its content.

### Tall content: no window as tall as the list
Windows can't place a child window more than 32,767 px from its parent's origin. So the content can't be one window as tall as the list, and the `ScrollView` can't scroll by moving it. Found in a real app: with 5,000 rows (about 150,000 px), jumping to the end showed row 1079, the last row under the limit, and blank space below. A 1,000-row list (about 30,000 px) only just fits.

When a `ScrollView`'s content is exactly a `LazyVStack`, the scroll view runs in *virtual* mode:
- The scroll view renders the stack without its usual `VStack` wrapper. The stack's window is its direct child, sized to the visible area, and never moves.
- The stack's content height (its natural height) only sets the scroll range. The scroll position is a number, not a window offset, so it can go past 32,767 px. Scrolling, a kept offset (#220) and the anchor correction change the number and tell the stack.
- The stack places each built row at its content y minus the scroll position, so every row window is within about a screen of the stack's origin.
- `ScrollViewReader.scrollTo` still works for built rows: a row's position in the visible area plus the scroll position is its content y. It scrolls by a 32-bit position, not through the 16-bit `SB_THUMBPOSITION` field.

Anything else in the content (a header above the stack, `.padding()` on it, two stacks) keeps the current one-tall-window mode, and so the 32,767 px limit. Supporting those means placing every piece of the content relative to the scroll position, which is later work. Plain `VStack` content taller than 32,767 px has the same limit today.

### Per-row lifecycle (port of `GTKLazyRows`)
- `Win32LazyRows`, kept in the parent's `Win32Lifecycle` by the container's identity, has one `Win32Lifecycle` per row path.
- **Building a row is a pass of its lifecycle:** new identities register `onAppear`, and stateful views restore their state from the row's `ChildStateSlot`s.
- **Destroying a row scrolled out of view** calls the row lifecycle's `endAppearance()`. That runs its `onDisappear`s and keeps state, as `GTKLifecycle.endAppearance` does. The row's lifecycle stays until its path leaves the data.
- **A parent pass starts a generation**, as GTK4's `beginGeneration` does. Rows whose path is gone are torn down (`onDisappear` + state dropped). Rows still present keep their lifecycle. A parent full rebuild recreates the stack window and the visible rows, but their identities and their "appeared" state are unchanged, so nothing disappears or appears.
- **Ordering guarantee (#285):** a view's `onAppear` runs when its row is built and the view is shown (not hidden by a tab or a collapsed group), not when its windows first paint. Its `onDisappear` runs only if its `onAppear` did. Win32 has no async "mapped" signal, which removes the race GTK4 had.

### Deferred render context (port of `GTKDeferredRenderContext`)
Rows built on scroll run long after the parent's body pass. The container captures, at render time:
- the environment;
- the foreground color;
- the navigation context;
- the host, for dependency tracking.

Each row build runs under these. Without them a lazily built row loses `.environmentObject`, `NavigationLink` has no stack, and state read only by rows never rebuilds the container. GTK4 hit all three.

### Interaction with existing Win32 machinery
- **Narrow path:** v1 doesn't describe lazy rows. A host whose tree has a lazy container takes the full-rebuild path when anything inside the container changes. Row-level narrow updates come later.
- **Input state, focus, IME:** restore by control index (`saveInputState`, `restoreFocus`) would mis-index when rows come and go.
  - A focused or composing row is pinned: it isn't destroyed while scrolled out until it loses focus or the composition ends. SwiftUI keeps focus too.
  - Restore matches within the row's own subtree.
- **Interactions:** a row with an active interaction (slider drag, button press, #281's press wait) is pinned the same way.
- **`ScrollViewReader.scrollTo(id)`:** find the row index for the id, scroll to its estimated y, build it, then correct the offset with its measured y.
- **Scroll offset across rebuilds (#220)** keeps working. The kept offset is applied after the visible rows are built.

## Scope and phases

| Phase | What | Notes |
|---|---|---|
| 1 | `LazyVStack` in a vertical `ScrollView`: viewport callback, `SwiftUILazyStack`, `Win32LazyRows`, deferred context, pinning | Core of the work; tests below |
| 2 | `List` (always lazy, as in SwiftUI) and `LazyVGrid` (a row of cells per stack row) | `List` keeps its row styling. `OutlineGroup` keeps its native tree. |
| 3 | `ScrollViewReader` into unbuilt rows; row-level narrow path | |
| — | `LazyHStack` / `LazyHGrid` | Blocked: Win32 `ScrollView` has no horizontal scrolling yet. They stay eager until it does. |

## Tests (phase 1)
- 1,000 rows: only about a screen plus overscan of rows are built, and `onAppear` counts match.
- Scroll to the end and back: every `onDisappear` has a matching earlier `onAppear`, and the totals balance (the #285 rule).
- A row with a `TabView`: the selected tab's view appears and disappears with the row; the unselected tab's view gets neither.
- A row's `@State` survives scrolling out and back, and a parent rebuild.
- A parent rebuild with no data change: visible rows get no `onDisappear` / `onAppear`.
- Removing an item's data tears its row down once.
- `.environmentObject` above the container reaches rows built after scrolling.
- A focused `TextField` row scrolled out stays alive and focused. A composing row isn't destroyed (#249).
- Performance: creating a 10,000-row `LazyVStack` takes about as long as a 30-row one.
- 10,000 rows in virtual mode: jumping to the end builds the last rows, and they're visible.

## Lessons from GTK4
- Tie appearance to "the row is shown" (built for the viewport), not to per-widget signals. Signals fire more often than rows enter and leave (#198), and racing them unbalanced `onAppear`/`onDisappear` (#285).
- Decide `onAppear` and `onDisappear` with one check. A view that never appeared must not disappear, and a late `onAppear` just to balance the count would report a view that was never shown (#285).
- A parent full rebuild must not count as the rows disappearing (#192, the generation model).
- Lazily built rows need the captured render context (environment, navigation, tracking host). Each was a separate GTK4 bug.

## Lessons from the Win32 phase 1 demo
- Check a real app with a long list, not only tests: the 32,767 px limit and the slow scrolling below didn't show in tests with a few hundred rows.
- Don't resize built rows when nothing about them changed. When the stack's height changed, natural-size propagation shrank the stack to its natural width before its parent stretched it back, so every built row was laid out twice per scroll step (about 190 ms per new row). A node that fills its parent's width now keeps that width during propagation.
