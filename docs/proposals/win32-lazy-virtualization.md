# Win32: virtualized lazy containers (#287)

**Status: Phase 1 done** (`LazyVStack` in a vertical `ScrollView`, `feat/win32-lazy-vstack`). **Phase 2: `List` done** (`feat/win32-lazy-list`): a List renders as a `LazyVStack` that is its `ScrollView`'s whole content, so it runs in virtual mode; a `Section` is one row. **`LazyVGrid` done** (`feat/win32-lazy-grid`): in a vertical `ScrollView` it is built a line of cells at a time, by the same stack state laying its items out in lines of the columns' tracks; elsewhere it builds every cell. **Phase 3: `scrollTo` into unbuilt rows done** (`feat/win32-lazy-scrollto`): `scrollTo` with a `ForEach` element's id finds the row in a lazy stack or grid under the reader, built or not, scrolls to its estimated offset, and corrects the position as rows are built and measured. An `.id(_:)` inside a row is found only while the row is built. Row updates across parent rebuilds: designed ("Phase 3b" below); its first change, a cached offset table, done; steps 1–2, keeping the container and the rows that render the same, done (`feat/win32-lazy-keep-rows`); step 3, focus around kept rows, done (`feat/win32-lazy-keep-focus`); step 4, keeping the visible rows in place on data changes above them, done (`feat/win32-lazy-anchor-inserts`).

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
- **Narrow path:** v1 doesn't describe lazy rows. A host whose tree has a lazy container takes the full-rebuild path when anything inside the container changes. Phase 3b (below) keeps the container and its rows across that rebuild instead.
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
| 3 | `ScrollViewReader` into unbuilt rows (done); keeping rows across parent rebuilds (3b) | See "Phase 3b" |
| 4 | `LazyHStack` / `LazyHGrid` in a horizontal `ScrollView` (done) | Needed horizontal scrolling first (#335). The same stack state runs along either axis: its geometry works in lengths along and across the axis, turned into x and y only where it meets windows. A horizontal-only `ScrollView` whose content is exactly one of them runs in virtual mode. Elsewhere (e.g. in a vertical `ScrollView`) they stay eager. |

## Phase 3b: keeping rows across parent rebuilds

### Problem
A row's own state is cheap already: a stateful row view has its own host, so a change to its `@State` rebuilds that row only.

A change in the *parent* is not. Any change to state the parent's body reads (or that rows read: rows built on scroll are tracked into the parent host) takes the parent's full rebuild:
- The narrow path can't see into a lazy container. It describes as an opaque leaf, which rejects the narrow plan, so even a counter beside the list rebuilds everything.
- The full rebuild destroys the old tree: the `ScrollView`, the stack window and every built row (30–60 of them). It then builds them again. Row lifecycles keep state and appearance (no `onAppear`/`onDisappear`), but each row's windows are recreated, so:
  - the cost grows with the rows on screen, not with what changed;
  - a focused `TextField` in a row gets a new window. Focus restore by control index puts the focus back, but an IME composition or a selection in progress is lost.
- Data changes are the common case: appending a page from the last row's `onAppear` (infinite scrolling) rebuilds every visible row, though none changed.

SwiftUI re-evaluates only the rows whose inputs changed, and inserts or removes the others.

### Rule
On a parent rebuild, a lazy container with the same identity keeps its window and its built rows. Then, for each built row:
1. **Its path left the data:** destroy it; its lifecycle is torn down (`beginGeneration`, as today).
2. **Its path stayed, and its new view describes the same as the old one:** keep its windows as they are. This is the common case and costs one describe per visible row.
3. **Its path stayed, but it describes differently (or can't be compared):** rebuild that row in place, as a pass of its lifecycle. Its state stays, and its views don't appear or disappear (same identities).

Rows not built yet just use the new data when they are built. Row heights are kept by path (`Win32LazyRows.heights`, as today), so inserting above the viewport keeps the visible rows where they are, by the existing anchor correction.

### Design
- **Parking the container.** Before the host's full rebuild destroys its old child, it detaches each lazy stack window under it (`SetParent` to a hidden parking window kept per host). They are found through `Win32LazyRows`, which already lives in the host's lifecycle by the container's identity. After the build, any still parked are destroyed, as if the rebuild had destroyed them.
- **Adopting it.** `winCreateVirtualizedLines` finds a parked stack for its `Win32LazyRows` and adopts it instead of creating a window:
  - It moves the window under the new parent, and registers it as a viewport observer of the new `ScrollView`. In virtual mode it becomes the new scroll view's content; the kept offset (#220) restores the position.
  - It replaces the stack's paths, `makeRow`, and the new `describeRow` closure, its configuration (lines, spacing) and its deferred render context (environment, navigation context, host), all from the new render.
  - It runs the per-row rule above, then lays out.
  - It adopts only when the kind is the same (stack, or grid). If the kind or the enclosing scroll axis changes, it builds a new container, as today.
- **Describing a row.** Each built row keeps the descriptor of the view it was built from (`winDescribeView`, no windows), taken when it is built. On adoption the new view's descriptor is compared to it with `winStructure` (the same comparison button labels use). A stateful row describes as `.childHost` with its inputs, so a row whose inputs didn't change compares equal and keeps its host. An opaque leaf (`.composite` without children or a leaf value) never compares equal, so the row is rebuilt: correct, only slower.
- **Dependency tracking.** Rows kept across the rebuild aren't rendered again, so their state reads would drop out of the parent host's read set, and a later change to state only rows read would be missed (the unchanged-inputs skip). Adoption runs during the parent's body pass, under its dependency tracking, and describing a kept row runs its view's body, so the reads are recorded again. The tests must cover a value read only by rows, changed after a rebuild that kept every row.
- **Focus and input state.** A kept row keeps its windows, so its focus, IME composition and edit state stay as they are. `saveInputState` / `restoreFocus` count controls by index across the whole host. A kept row's controls must be left out of that count, or skipped on restore, so that restoring doesn't move focus to another control.
- **What doesn't change:** the narrow path still rejects lazy containers. A full rebuild only gets cheaper. Lazy rows don't need to be added to the descriptor or executor trees.

### Baseline (step 0, measured 2026-12-09)
Debug build, Windows on ARM VM, a 400 × 300 window, rows of one `Text` (or a stateful row with one `Text`). Each time is one parent rebuild (`Win32ViewHost.rebuild()`), median of 20 runs:

| Case | Rows built | Rebuild |
|---|---|---|
| A host with two labels, no list (floor) | – | 0.5 ms |
| 100 items; a label beside the list changes | 18 | 21 ms |
| 1,000 items; a label beside the list changes | 18 | 31 ms |
| 1,000 items; 20 items appended | 18 | 34–38 ms |
| 1,000 items, 400 × 1000 window; a label changes | 64 | 67 ms |
| 10,000 items; a label beside the list changes | 18 | 157 ms |

And one line of scrolling (`SB_LINEDOWN`), median of 40: 3.4 ms at 1,000 items, **22 ms at 10,000** (up to 86 ms).

Two costs add up:
- **Per built row, about 0.8 ms:** recreating the row's windows. Phase 3b removes this for rows that didn't change.
- **Per item, about 13 µs, on every rebuild and every scroll step:** the stack recomputes every row's offset from scratch. `offsets()` and `estimatedHeight()` each walk all paths through a `ViewPath`-keyed dictionary (about 5 ms per walk at 10,000 items), and several run per update, layout and resize. Building the paths and starting a generation add about 7 ms at 10,000 items. This cost grows with the data, not with the screen, and it also slows scrolling. Phase 3b doesn't fix it.

So the first change is a **cached offset table**:
- Row offsets are kept as prefix sums, with a running sum and count of measured heights for the estimate.
- A change to one row's height updates its line onward; scrolling then costs O(log n) to find the visible lines.
- The table is invalidated when the width (items per line) or the paths change.

This comes before phase 3b's steps.

**Done** (`perf/win32-lazy-offset-cache`). Measured heights live in an array by index, with a running sum and count for the estimate. The lines' offsets are cached until a height or the items per line change. (Offsets are recomputed in full then, but as plain array arithmetic, not a dictionary lookup per item.) Same setup as above:

| Case | Before | After |
|---|---|---|
| 1,000 items; label beside the list | 31 ms | 19 ms |
| 10,000 items; label beside the list | 157 ms | 36 ms |
| 10,000 items; 20 appended | – | 33 ms |
| 64 rows built; label | 67 ms | 58 ms |
| One line of scrolling, 1,000 items | 3.4 ms | 1.5 ms |
| One line of scrolling, 10,000 items | 22 ms (max 86) | 3.3 ms (max 4.0) |

What's left per item on a rebuild, about 17 ms at 10,000, is building the paths, starting the generation and reading the kept heights once. The per-row cost is what phase 3b addresses.

### Steps
0. Measure first: a 1,000-row list with 40 rows built. Time a parent rebuild that changes a label beside the list, and one that appends 20 items. That gives the baseline the change must beat.
1. Parking and adoption, with every kept row rebuilt (rule 3 for all). This already keeps the window, the scroll state and the row lifecycles; the tests must show no `onAppear`/`onDisappear` and no flicker.
2. Per-row descriptors, and rule 2: keep the rows that describe the same.
3. Focus and input-state restore around kept rows; a focused `TextField` in a row keeps its window and its composition (#249).
4. Data changes: insert and remove around built rows, by path, keeping the visible rows in place.

### Steps 1–2: done
`feat/win32-lazy-keep-rows`:
- `Win32ViewHost.rebuild` parks the lazy stacks under its old child before destroying it (`win32ParkLazyStacks`). The render adopts the stack parked for its `Win32LazyRows`, and the rebuild destroys any stack left unadopted.
- A parked stack takes no viewport updates until it is adopted. Otherwise `SetParent`'s move would build rows against the old scroll view, and their `onAppear` would be posted to the parking window and lost.
- Each built row keeps the signature its view had when it was built (`win32RowSignature`: `winStructure` when `winLabelIsComparedByValue`). A row is kept when its path is still in the data, its lifecycle is the one kept for it, its new view has the same signature, and the environment is the same (`win32EnvironmentSignature`: values by `String(reflecting:)`, objects by identity).
- `.font` is applied to the windows after the render (`applyFontRecursively`), so kept rows get it too. Foreground color and backgrounds come through the window tree.

Measured as in the baseline:

| Case | Offset cache only | Keeping rows |
|---|---|---|
| 1,000 items; label beside the list | 19 ms | 9.3 ms |
| 1,000 items; 20 appended | 20 ms | 9.0 ms |
| 64 rows built; label | 58 ms | 17 ms |
| 10,000 items; label beside the list | 36 ms | 26 ms |
| Rows with `onAppear` (not comparable, all rebuilt); label | 19 ms | 18 ms |

Limits:
- A closure in the environment prints as `(Function)`, so a change to it alone doesn't rebuild a kept row. A view with its own host has the same limit under the narrow path.
- A class inside an environment value (not an environment object) is compared by type only.
- A row with a view the descriptors don't capture is always rebuilt. That includes `onAppear`, gestures, buttons and sliders: correct, only slower.

### Step 4: done
`feat/win32-lazy-anchor-inserts`. Measured on SwiftUI first: macOS 27.2.1, Xcode 27.2; the Mac agent's report is in `swiftopenui-share/68-swiftui-scroll-insert/`.
- A `ScrollView` + `LazyVStack` keeps its visible rows in place when items are inserted or removed above them: 0 pt shift, the same with `defaultScrollAnchor` or `scrollPosition(id:)`.
- A `List` keeps its scroll offset instead, so its rows move down when rows are inserted above.
- Changes below the visible rows move nothing.

Win32 now matches:
- When parked, a stack records its built rows from the top of the visible area down (`recordAnchors`). On adoption, the first of them still in the data gives the shift: its new offset less its old one.
- A recreated scroll view (the usual case) adds the shift to the offset it restores, in the same rebuild, so no frame shows the old position. It also saves that offset, so the next rebuild starts from it. A scroll view that stayed (the stack is in a child's body) scrolls by the shift directly.
- A `List` (`win32RenderingListStack`) keeps its offset, its rows moving by the inserted rows' height. Not measured on SwiftUI: inserting while scrolled to the very top. Win32 keeps the top row in place there too.
- Fixed with it: a host whose body is a lazy stack itself parked it and then destroyed it as its old child (#322). It is no longer destroyed.

### Step 3: done
`feat/win32-lazy-keep-focus`. A focused field in a kept row already kept its window, focus and selection when its index among the host's controls stayed the same. A row inserted above it shifted the index, and `restoreFocus` moved the focus to the control now at the old index.
- `saveInputState` now records the focused window and each `Edit` too.
- On restore, a window the rebuild kept keeps the focus and its own selection, and no other control's selection is applied to it. Controls not kept are restored by index, as before; a rebuild that keeps nothing behaves exactly as before.
- An IME composition in a row already holds back the parent's full rebuild until it ends (#249). The rebuild that follows keeps the field.

### Tests
- Changing a label beside the list: no built row's window changes (same HWNDs), and no row view appears or disappears.
- A value read by every row changes: every built row is rebuilt once, and each shows the new value.
- A value read only by rows changes, after a rebuild that kept every row: the rows still update (dependency tracking).
- Appending 20 items at the end: the visible rows keep their windows, and the new rows are built when scrolled to. Removing the first visible row: it disappears once, and the rows below move up.
- Inserting 10 items above the viewport: the visible rows stay where they are on screen.
- A focused `TextField` in a row keeps focus and its window through a parent rebuild; a composition isn't cut.
- A `List` and a `LazyVGrid` behave the same.
- Changing a stack into a grid (same identity, different kind) builds a new container.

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
