# Cross-platform changelog

Append-only log of **shared-surface** changes — anything in a backend or the
shared core that *another* backend/platform consumes and could be affected by
(the shared symbol map, core `View`/`Layout` types, the view-host, cross-cutting
behavior). Backend-only internals that can't regress another platform don't
belong here — keep those in the backend's own docs/issues.

Every SwiftOpenUI backend agent clones this repo, so this is the discovery
point for "did someone change something under me?" **Newest entries on top.**
One entry per shared change; always say who to ping if it regresses your
backend.

```
## YYYY-MM-DD — <platform/agent> — <summary>
- Shared surface: <what shared/core file or type changed>
- Impact: <who consumes it / could regress; verification if known>
- Ping: <owner/agent>
- Refs: <commits / issue docs>
```

---

## 2027-01-02 — Win32 (Windows) — Color Studio

- Color Studio runs, and its copy button works (`Clipboard.backendCopy`). Drags and
  conic gradients use the core's `DragPress` and `conicGradientPixels`; the copies
  are gone, and the nested-drag step is in.
- Translucent colors and gradients show the view beneath them, with layered child
  windows (subsystem 6.2). Plain text fields have no box.
- A Divider's axis follows the same list of wrappers as GTK4
  (`Win32KeepsDividerAxis`, `GTKKeepsDividerAxis`): change both together.
- **Impact:** Win32 only. A drag step in Color Studio is still slow, about 385 ms.
- **Ping:** Windows worker.

## 2027-01-02 — GTK4 (Linux) — gradients, drags and Color Studio

- `Canvas` draws linear and conic gradients, and `.gesture(DragGesture())` and
  `.onDrag` follow SwiftUI's rules through full rebuilds, both with the core's
  `conicGradientPixels` and `DragPress`.
- Plain text fields have no box and take the font, color and alignment around
  them; a Divider in an HStack is upright also in a frame; Escape goes to the
  focused field's `.onExitCommand`.
- Color Studio's copy button works (`Clipboard.backendCopy`).
- **Impact:** GTK4 only. A tap inside or around a drag now waits for the release.
- **Ping:** Linux agent.

## 2027-01-02 — Web (Mac) — a drag around another one in an `AnyView`

- After a redraw during the drag, the inner drag called the outer one's handlers:
  both had the same `DragPlace`. Web now renders a drag's content one step further
  down the path, `withViewPathComponent(.child(0))`. Android isn't affected.
- **Impact:** GTK4 and Win32 have the same bug; the same step fixes it. Use it
  wherever `DragGestureView` renders or describes its content.
- **Ping:** Mac coordinator.

## 2027-01-02 — Core, Web and Android (Mac) — `Clipboard.copy`

- **Shared surface (core):** new `Clipboard.copy(_:)` and `Clipboard.isAvailable`,
  for plain text. A backend sets `Clipboard.backendCopy` before the first view is
  built.
- **Impact:** Color Studio has its copy button wherever copying works. GTK4 and
  Win32: set `backendCopy`, and the button appears; the example needs no change.
- **Ping:** Mac coordinator.

## 2027-01-02 — Examples (Mac) — Color Studio's view is a library target

- **Shared surface:** the files of `Examples/Showcase/ColorMixer` except
  `main.swift` moved to its folder `ColorStudio`, a target of the same name in
  `Package.swift`. The Android app shows the same view (`Examples/Android`).
- **Impact:** GTK4 and Win32 build it as part of `ColorMixer`; not compiled
  there yet. Changes to `StudioPlatform.swift` go to its new place, and a type
  from your backend that it uses must be public.
- **Ping:** Mac coordinator.

## 2027-01-02 — Android and core (Mac) — what Color Studio needs

- Android renders `GeometryReader`, `LinearGradient`, `.overlay`, `.shadow`,
  `.onChange`, `.onSubmit`, `.textFieldStyle(.plain)`, `.labelsHidden`,
  `.multilineTextAlignment`, a ZStack's alignment and upright dividers, and a
  focus change reaches the views that read it. Its JSON is written much faster.
- **Shared surface (core):** new `RestorableStateStore.fireOnChange(_:_:recorder:_:)`,
  the rule for `.onChange` that Web, GTK4 and Win32 each had.
- **Impact:** Web uses it. GTK4 and Win32: please use it in place of your own
  (`GTKOnChangePrevious`, `Win32OnChangePrevious`) when you're there next.
- **Ping:** Mac coordinator.

## 2027-01-02 — Android and core (Mac) — Canvas and drags

- Android draws `Canvas`, with gradients, and its drags follow SwiftUI, with
  `DragPress`.
- **Shared surface (core):** new `DrawingRecorder` and `DrawingCommand`, which
  list what a `Canvas` draws, and `PathElement.arcSweep(from:to:clockwise:)`,
  copied from `win32ArcSweep` with its tests.
- **Impact:** none on the others. Win32: please use `arcSweep` in place of
  `win32ArcSweep` when you're there next.
- **Ping:** Mac coordinator.

## 2027-01-02 — Core (Mac) — shared drag rules and conic gradient image

- **Shared surface (core):** new `DragPress` with `DragHandlers` and `DragPlace`
  (the rules of a press, from Web and Win32), and `conicGradientPixels` (from
  Win32).
- **Impact:** Web uses `DragPress`. Win32: please replace `Win32DragPress`,
  `Win32DragHandlers`, `Win32DragPlace` and `win32ConicPixels` with them. GTK4:
  please use them from the start.
- **Ping:** Mac coordinator.

## 2027-01-02 — Win32 (Windows) — gradients and drags

- `Canvas` draws linear and conic gradients. `.gesture(DragGesture())` and
  `.onDrag` follow SwiftUI, as on Web, also through full rebuilds.
- **Impact (GTK4):** two bugs there showed only with a real mouse: a click that
  moved the focus held the rebuilds until the release, and a repeated move at the
  same point, after each rebuild, made an endless loop. Please check for both.
- **Ping:** Windows worker.

## 2027-01-02 — Core / Web (Mac) — the shared Color Studio

- **Shared surface (core):** `Color(white:opacity:)` and `.background(_:in:)` with
  a `Color`. The `ColorMixer` example is now the macOS Color Studio, one view for
  all platforms.
- **Impact (GTK4, Win32):** no backend change needed to compile. The example needs
  gradients and drags there first. Please check the app's other parts as well: a
  shape or `Canvas` as a background or an overlay, an empty `.background { if … }`,
  a `Divider` in a frame inside an `HStack`, a plain button whose label stretches,
  and clicks through an outline drawn over a field.
- **Web:** shapes are drawn in their real size and fill the space offered (the
  corners and circles were stretched), and take clicks only where painted. Also
  fixed: the five cases above, `.labelsHidden()` on a `Picker`, a plain `TextField`
  (font, color, no box), and its text alignment. New: `.onExitCommand`. Dividers
  are softer on dark.
- **Ping:** Mac coordinator.
- **Refs:** `docs/proposals/canvas-gradients-drag-gesture.md`

## 2027-01-02 — Core / Web (Mac) — `DragGesture`

- **Shared surface (core):** new `DragGesture`, `.gesture(_:)` for it, and
  `.contentShape(Rectangle())`, which changes nothing. `.gesture` makes a
  `DragGestureView`, the same as `.onDrag`.
- **Impact:** it works on every backend through `DragGestureView`, with that
  one's limits. On Web both now follow SwiftUI: they begin with the press at
  distance 0, go on through redraws with the newest handlers, and leave clicks
  to buttons and taps inside. GTK4 and Win32 still need this.
- **Ping:** Mac coordinator.
- **Refs:** `docs/proposals/canvas-gradients-drag-gesture.md`

## 2027-01-02 — Core / Web (Mac) — gradients in `Canvas`

- **Shared surface (core):**
  - New `Shading.linearGradient(_:startPoint:endPoint:)` and
    `Shading.conicGradient(_:center:angle:)`. `Shading` moved to
    `Views/Shading.swift`.
  - New `Shading.paint`: what a backend draws, with SwiftUI's rules for the
    stops already applied. `colorComponents` gives a gradient's first color.
  - New `DrawingContext.stroke(_:with:lineWidth:)` in the GTK4, Win32 and Web
    backends.
- **Impact:** only Web draws the gradients. GTK4 and Win32 draw the first
  stop's color until they read `Shading.paint` in `stroke` and `fill`.
- **Ping:** Mac coordinator.
- **Refs:** `docs/proposals/canvas-gradients-drag-gesture.md`

## 2027-01-02 — Core / GTK4 (Mac), Win32 (Windows) — `openWindow(id:)` opens a `WindowGroup`

- **Shared surface (core):**
  - New `WindowGroup(_:id:)`. As in SwiftUI, each `openWindow(id:)` opens a
    new window with its own state, also after the others were closed.
  - `WindowGroup.content` is made anew each time it is read: read it once
    for each window.
  - `appScenes(in:)`: a group with an id no longer opens at launch in place
    of a `MenuBarExtra` or suppressed `Window` before it. One without still
    does.
- **Impact:** GTK4 and Win32 open such groups. There, a window opened from a
  button also no longer takes that button's environment (tint, disabled): it
  has the app's. Web and Android show one window, as before.
- **Ping:** Mac (core, GTK4); Windows (Win32).

## 2027-01-01 — Core / Web (Mac) — `@AppStorage` survives a reload on Web

- **Shared surface (core, `State/AppStorage.swift`):** new
  `appStorageDidWrite`, called after each `@AppStorage` write with the key,
  the stored value and the store. Nothing sets it except the Web backend.
- **Impact:** Web copies an app's values from `localStorage` at launch and
  saves each write there. Values in a `store:` of your own, or written
  straight to `UserDefaults`, still last for the page only. GTK4 and Win32
  don't change. Android could use the hook for its own store.
- **Ping:** Mac (core, Web).

## 2027-01-01 — Core / GTK4 (Mac), Win32 (Windows) — only the first scene opens at launch

- **Shared surface (core, new `App/SceneLaunch.swift`):**
  - `appScenes(in:)` lists an app's scenes with their paths, and says which
    open at launch. As in SwiftUI that is the first one, or instead every
    `Window` with the new `.defaultLaunchBehavior(.presented)`.
  - Where SwiftUI would open nothing, the first `WindowGroup` opens:
    `openWindow(id:)` can't open one.
- **Impact:** on GTK4 and Win32, a second `Window` or `WindowGroup` no longer
  opens at launch. Open a `Window` with `openWindow(id:)`, as `ParityCommands`
  does now, or give it `.presented`. On Win32, an app that opens no window
  and has no tray icon now quits, as on GTK4. Web and Android don't change.
- **Ping:** Mac (core, GTK4); Windows (Win32).

## 2026-12-31 — GTK4 (contributor) — text fields in alerts

- **Shared surface (core, `Modifiers/AlertModifier.swift`):**
  - New `AlertTextField` (title, `text` binding, `isSecure`).
  - New `AlertModifierView.textFields`, filled from a `TextField` or
    `SecureField` in the view-builder `.alert` actions. It defaults to empty,
    so the existing initializer still compiles.
- **Impact:** GTK4 shows the fields above the buttons (an entry, or a
  password entry; `GTKDialog.Content.textFields`), covered by
  `GTK4AlertViewBuilderTests`. Win32, Web and Android don't read
  `textFields` yet: their alerts show without the fields, as before this
  change. The parity matrix marks alert text fields as GTK4-only.
- **Ping:** GTK4 contributor; each backend owner to render the fields.

## 2026-12-31 — GTK4 and Win32 — `MenuBarExtra` as a system tray icon (#579)
- Shared surface: new `MenuBarExtra` scene (`App/MenuBarExtra.swift`) and
  `menuEntries(from:)` (`Views/MenuEntries.swift`), moved out of `Win32Menu.swift`.
- Impact: Win32 `Menu` content now also expands views the app composed and
  applies environment modifiers. Closing the Win32 main window no longer quits
  an app that has a `MenuBarExtra`. Web and Android ignore the scene.
- The icon is a PNG (`image:`) or an SF Symbol (`systemImage:`). Without a tray
  at launch, or if Windows doesn't take the icon, the content opens in a window, and the
  app quits when it closes. `CWin32` now links `advapi32`.
- Ping: lorypelli
- Refs: branch `feat/menubarextra`

## 2026-12-31 — GTK4 (contributor) — `@AppStorage`

- **Shared surface (core, `State/AppStorage.swift`):**
  - New `@AppStorage` with SwiftUI's value types and optionals, and
    `store:`. Values are in `UserDefaults`; the view keeps nothing.
  - Except on Apple platforms and Web, each write is also saved to disk
    at once (`synchronize()`): Foundation doesn't do it by itself there.
  - New `AppStorageStorage`, an `AnyStateStorage` whose generation is its
    key's: a write rebuilds the hosts of every storage with the same key,
    in any window, through the view host's `scheduleRebuild()`.
- **Impact:** every backend that hosts `AnyStateStorage` (all of them) gets
  it without changes; GTK4 is covered by `GTK4AppStorageTests`. On Web,
  `UserDefaults` isn't kept across reloads, so values last for the page
  only until the backend mirrors them to `localStorage`.
- **Ping:** GTK4 contributor; Web owner for `localStorage`.

## 2026-12-31 — Core / GTK4 / Win32 — `.tint(_:)` for `ProgressView`

- **Shared surface (core):** `EnvironmentValues.tint` (`TintKey`, a `Color?`,
  `nil` by default) and `View.tint(_:)`, which sets it through
  `EnvironmentModifierView`.
- **Impact:** GTK4 and Win32 color a `ProgressView`'s bar with it; other
  controls ignore it, and an untinted bar renders as before. Web and Android
  do not read it yet. Win32 drops the visual style of a tinted bar, because a
  themed progress bar ignores `PBM_SETBARCOLOR`. `CWin32` now links `uxtheme`.
  Win32 colors have no alpha, so a translucent tint is blended with the bar's
  track, which is a little darker or lighter than the window.
- **Ping:** coordinator (core); Web and Android owners for adoption.
- **Refs:** #564.

## 2026-12-31 — Coordinator — the view id registry is gone (#599)

- **Shared surface (core, `Views/ScrollViewReader.swift`):** `registerViewID`,
  `lookupViewID` and `clearViewIDRegistry` are removed. They kept one table for
  the whole app, so a `ScrollViewProxy` could reach views outside its reader.
- **Impact:** none for apps that use `scrollTo`. Every backend now looks for ids
  in the reader's own content. A new backend should do the same.
- **Ping:** the GTK4 and Win32 workers, only to know.

## 2026-12-31 — Coordinator — the `.borderless` button style (#583)

- **Shared surface (core):** `ButtonStyleType` gains `.borderless`: no border,
  a dimmed label unless `.foregroundColor` set a color, and a title that wraps.
- **Impact:** a `switch` over the styles needs the new case, and a comparison
  with `.plain` may need it too. Web and Android draw it. GTK4 and Win32 only
  leave out the border so far. Android now follows every button style.
- **Ping:** coordinator (core); the GTK4 and Win32 owners for its look.

## 2026-12-31 — GTK4 (contributor) — semantic toolbar placements, `ToolbarItemGroup`

- **Shared surface (core, `Modifiers/ToolbarModifier.swift`):**
  - `ToolbarItemPlacement` gains `.automatic`, `.navigation`,
    `.confirmationAction`, `.cancellationAction` and `.destructiveAction`.
  - New `ToolbarItemPlacement.barEdge` (`HorizontalEdge`): `.leading`,
    `.navigation` and `.cancellationAction` lead; every other placement
    trails.
  - New `ToolbarItemGroup(placement:content:)`, one `AnyToolbarItem` whose
    `wrapped` view is an `HStack` of the group's content.
- **Impact:** a backend that switches on `item.placement` no longer compiles
  until it handles the new cases; switch on `item.placement.barEdge`
  instead. GTK4 and Win32 now do. GTK4 is covered by
  `GTK4ToolbarPlacementTests`. The Win32 change wasn't compiled (no Windows
  host). Web filters by placement only; Android doesn't read it.
- **Ping:** the GTK4 and Win32 workers; Win32 for its switch.

## 2026-12-31 — Coordinator — dialogs, sheets and lazy rows

- **Shared surface (core):**
  - `DialogButtons` (#544): the buttons an alert or confirmation dialog
    shows, and what Return and Escape press.
  - `.interactiveDismissDisabled()`.
  - `lazyStackRows(_:bodies:)`: a row for every view in a row's body.
  - A lazy row beside other views is found by its `ForEach` element's id
    (`LazyStackRow.scrollID`).
- **Impact:** a backend changes only when it uses them. Web, GTK4 and Win32
  use `DialogButtons`; Android doesn't yet. Win32 differs on purpose: when
  Return would press nothing, a task dialog's default is Cancel.
- **Ping:** coordinator (core).
- **Refs:** 895ac896, be72474e, 028f0f3c, 43fd8c0b.

## 2026-12-31 — Coordinator — a view contributes every view in its body

- **Shared surface (core, `Views/LayoutElements.swift`):**
  `layoutElements(of:)` and `gridRowCells(of:)` are the one splitter of
  nested lists and modified `GridRow`s. With `bodies`, they also split a
  custom view into the views of its body. Rows and cells of a `Grid` have
  their elements' paths.
- **Impact:** without `bodies` nothing changes. A backend that passes it must
  keep the state of a split view by identity.
- **Ping:** coordinator (core).
- **Refs:** `docs/proposals/multi-view-bodies.md`; 631006d7, 36f9a70a,
  e092b7bb.

## 2026-12-30 — Coordinator — `TimelineView`

- **Shared surface (core, `Views/TimelineView.swift`):** the view, its
  schedules, and `timelineEntry` / `TimelineEntryCursor` for backends.
- **Impact:** a backend that doesn't drive the updates shows the content once.
- **Ping:** coordinator (core).
- **Refs:** `docs/proposals/timeline-view.md`; 099bd07a, a7625a31.

## 2026-12-11 — Coordinator — sizes, spacing and symbols as in SwiftUI

- **Shared surface (core, `SwiftOpenUISymbols`):**
  - `ImageScale` `.small` and `.large` are 0.8 and 1.3 of `.medium` (#428).
  - The default stack spacing depends on the neighbors:
    `defaultStackSpacing(between:and:axis:)`; texts in a `VStack` touch.
  - `.shadow()` offsets default to 0.
  - A second font, `MaterialSymbolsRounded-Regular-Filled.ttf`, for SF
    `.fill` names (`SFSymbolCompatibility.isFilled`).
- **Impact:** every backend's layout and symbol sizes. Each one applies the
  spacing rule to its own tree.
- **Ping:** coordinator (core).
- **Refs:** 8276a59f, 5bf40491, 6eca68f8, 2ec4271a.

## 2026-12-09 — Coordinator — lists, lazy containers, environment and focus

- **Shared surface (core):**
  - A modifier on list content applies to each element:
    `listElements(of:)`, `_DistributableModifierView` (#5).
  - A container's only stack stays one child: `containerChildren(of:)` (#311).
  - A `GridRow` outside a `Grid` acts like a `Group`: `stackElements(of:)`
    (#261).
  - SwiftUI's initializers for lazy stacks and grids, whose content becomes
    `LazyStackRow`s (#296). A `Section` in one is split into header, item and
    footer rows (#287).
  - `Section` has `footerView`.
  - `EnvironmentValues.imageScale` and `.textCase`.
  - `InputKey`, to restore the focus by identity (#291). `FocusStateStorage`
    is tracked, so a change from code reaches the view (#276).
- **Behavior changes:** `Color(hue:)` takes 0–1 instead of degrees, and
  `Color`'s 0–255 `Int` initializer is gone (#313).
- **Impact:** every backend's containers. A new container must go through
  these splitters, not `MultiChildView` directly.
- **Ping:** coordinator (core).
- **Refs:** a26d6cbb, 98b1d4de, 21f2378c, bfb24a65, dab0a612, 10c9712a,
  d40b27a5, 3462b770, fbeab675, 7e903a81, ceedb4e0, b82175ba, 323fb7ee.

## 2026-12-04 — Coordinator — view identity, appearance, widget state and child state (RFC #37)

- **Shared surface (core, `Sources/SwiftOpenUI/State/`):**
  - `ViewIdentity` / `ViewPath` / `ViewPassRecorder` (#177). `ViewList`
    keeps its children's paths, and `identifiedChildren(of:)` exposes them.
  - `ViewAppearanceTracker` (#178).
  - `RestorableStateStore` (#186).
  - `ChildStateSlot` and `ViewPassRecorder.timesRecorded(_:)` (#190).
  - `StateObjectStorage.restoreValue` now takes over the previous object, and
    `AnyPublishedStorage.removeObserver(token:)` is new (#190).
  - `TaskModifierView` cancels its task on disappear (#202).
  - `ViewAppearanceActions.init()` (#202).
- **Impact:** every backend renders children at their identity path, runs
  each full body build as a pass, fires `onAppear` / `onDisappear` by
  identity, and keeps child `@State` / `@StateObject` and UI-only widget
  state across parent rebuilds. Win32, GTK4, Web and Android all adopted it
  (#179, #180, #185, #191, #195, #197, #199, #204). This closes the
  2026-07-10 reconciliation item below.
- **A backend that adds a container** must render each child at its own path
  (`withViewPathComponent`); otherwise same-type siblings share one identity
  and lose their state.
- **Ping:** coordinator (core); the backend owner for its adoption.
- **Refs:** `docs/proposals/child-state-reconciliation.md`,
  `docs/proposals/rebuild-appearance-and-expansion.md`; #173, #175, #181,
  #192, #201 (all closed).

## 2026-12-02 — Windows (Win32) — AnyView described as the view it wraps

- **Shared surface:** the Win32 descriptor tree. Core is unchanged. `AnyView`
  is now `WinDescribable` and is described as its wrapped view; it was an
  undescribed leaf, which rejected the narrow path for its whole host.
- **Impact:** #78 proposal B, everywhere `AnyView` is used, not only in
  button labels. A text inside `AnyView` now updates in place (it was
  recreated), and a press held on a button with an `AnyView` label is kept
  (0 of 3 rounds before, 3 of 3 after). A changed wrapped type or content
  still rebuilds. **Backends differ here:** GTK4 records only the wrapped
  type (`AnyView<T>`), so it still rebuilds on a content change. Both are
  correct; RFC #59 question 2 asks whether GTK4 should follow. Web: not
  affected.
- **Ping:** Windows (Win32); Linux (GTK4) for RFC #59 question 2.
- **Refs:** issue #78; RFC #59; `Win32NarrowPathChecksTests` (AnyView section).

## 2026-12-02 — Windows (Win32) — decoded images in button labels compared by value

- **Shared surface:** the Win32 narrow path's leaf values (`winLeafValue`).
  Core is unchanged. An `Image(decoded:)` is now recorded by its size,
  format, byte count and a hash of every pixel byte, so a button label that
  contains one can be compared by value.
- **Impact:** #78 proposal C. Such a label rebuilt its host on every change
  and lost a held press (0 of 3 rounds); it is now kept (3 of 3), and a
  change in the last byte of the pixels still rebuilds the button.
  `Data.hashValue` was measured on Win32 (Swift 6.2.4) to cover only a prefix
  of the bytes (a change at byte 100 of 4 MB went unnoticed), so it isn't
  used; a control run with it fails the changed-pixels test. A full hash
  costs about 1.1 ms per 4 MB, on every describe. Win32 still draws a
  placeholder for decoded images, so the visible output is unchanged.
  **GTK4:** `gtkLeafValue` still returns nil for `.decoded` (same gap); if it
  adopts this, hash every byte, not `Data.hashValue`. Web: not affected.
- **Ping:** Windows (Win32); Linux (GTK4) for the matching gap.
- **Refs:** issue #78; `Win32NarrowPathChecksTests` (decoded image section).

## 2026-12-02 — Windows (Win32) — button labels with a child host compared by value

- **Shared surface:** the Win32 narrow path's button-label comparison
  (`winLabelIsComparedByValue`). Core is unchanged. A view with its own state
  in a button label (`.childHost`) is now compared by its inputs
  (`winInputSignature`), like the rest of the label, instead of making the
  label uncomparable.
- **Impact:** #78 proposal A. A label made only of a child host was already
  kept (it counts as fully described). A label that also needs comparing by
  value, e.g. an `Image` beside the child host, rebuilt its host on every
  change and lost a held press (0 of 3 rounds); it is now kept (3 of 3). A
  changed input still rebuilds, and the child's own state change resizes the
  kept button to match a fresh render. `AnyView` and decoded images are
  unchanged (#78 B, C). GTK4/Web: not affected.
- **Ping:** Windows (Win32).
- **Refs:** issue #78; RFC #73; `Win32NarrowPathChecksTests` (#78 section).

## 2026-12-02 — Windows (Win32) — focused button found by its label after a full rebuild

- **Shared surface:** the Win32 view-host's focus restore after a full rebuild
  (`saveInputState`/`restoreFocus`). Core is unchanged. A focused button is
  now found again by its label text (`winButtonLabelText`: a flat button's
  title, or the texts in a custom label) and which of the same-labelled
  buttons it is. Other controls, and buttons whose label changed, still use
  window class and index.
- **Impact:** answers RFC #73 open question 4 (#81). Focus already survived a
  plain full rebuild. When a control of the same class was inserted before the
  focused button, focus moved to the wrong button (`B` → `A`); it now stays on
  `B`, for flat and custom-label buttons. A descriptor-identity key was tried
  and rejected: a false `if` adds no child to the description, so paths shift.
  Web: not checked.
- **Ping:** Windows (Win32).
- **Refs:** issue #81; RFC #73; `Win32FocusAcrossRebuildTests`.

## 2026-12-02 — Windows (Win32) — child host boundaries; drags hold every host

- **Shared surface:** the Win32 narrow path and interaction deferral
  (view-host behavior). Core is unchanged.
  - **Child hosts:** a view with its own state, inside another host's body, is
    now described as one `.childHost` node carrying the signature of what its
    parent passes in (`winInputSignature`), not by its body. Slot capture stops
    at nested host containers.
  - **Drags:** a dragged slider holds back full rebuilds in every host from
    itself to the root, not only the nearest one.
- **Impact:**
  - **Fixes a regression from #75 and #77:** a parent's narrow pass described
    a child host's body from a fresh copy with detached `@State`, then
    installed that copy's button actions and slider bindings on the child's
    live controls. The child's button then wrote nowhere (`c0` stayed `c0`),
    and its shown state was reset (`c1` → `c0`).
  - **Changed inputs:** a parent input that changes now rebuilds the parent,
    recreating the child with it. Inputs that can't be compared (a closure,
    an `ObservedObject`) always rebuild.
  - **Fixes #80:** a slider dragged in a child host survives the parent's full
    rebuild, which runs on release.
  - **Web:** not checked. GTK4 skips nested stateful views' buttons for the
    same reason (RFC #59, section 3).
- **Ping:** Windows (Win32).
- **Refs:** issue #80; RFC #73; RFC #59 section 4; `Win32ChildHostBoundaryTests`.

## 2026-12-02 — Windows (Win32) — .buttonStyle() and .disabled() described

- **Shared surface:** the Win32 narrow path (view-host behavior). Core is
  unchanged. `ButtonStyleModifier` and `DisabledView` now have Win32
  descriptors (`.buttonStyle`, `.disabled`), with their style or flag as a
  property and their content described in the same environment it is
  rendered in. Neither creates an HWND, so slot capture and layout are
  unaffected.
- **Impact:** buttons inside them stay on the narrow path, so a press held
  across an update survives (0 of 3 → 3 of 3), and a disabled button beside
  changing text is kept, still disabled. A changed style or flag has no update
  intent yet, so it rebuilds the host. Web: not checked.
- **Ping:** Windows (Win32).
- **Refs:** issue #79; RFC #73; `Win32NarrowPathChecksTests`.

## 2026-12-02 — Windows (Win32) — interactions defer only full rebuilds

- **Shared surface:** the Win32 view-host's interaction deferral
  (`beginInteractiveUpdate`/`endInteractiveUpdate`). Core is unchanged.
  Rebuilds are no longer held back during an interaction: what the narrow
  path can apply in place runs, and only a full rebuild, which would destroy
  the control being used, waits for the end of the interaction. A deferred
  rebuild triggered by `@Observable` keeps its observation flag, so it isn't
  skipped as "inputs unchanged". The slider's value is now applied in place
  (`sliderValue` passes the host gate), except while it's being dragged, and
  every narrow pass installs its current binding. RFC #73, step 4; GTK4's
  drag exception (#60) solves the same problem differently.
- **Impact:** text beside a dragged slider keeps updating (check B: frozen at
  "tick 0" → "tick 12" during the drag), and the slider is kept across the
  drag and its release. A slider value set from code is updated without a
  rebuild. Still deferred: a change needing a full rebuild (an opaque node,
  `@Observable`). A parent host's full rebuild can still destroy a slider
  dragged in a child host, as before. Web: not checked.
- **Ping:** Windows (Win32).
- **Refs:** RFC #73; `Win32NarrowPathChecksTests`.

## 2026-12-02 — Windows (Win32) — button labels compared by value

- **Shared surface:** the Win32 narrow path (view-host behavior). Core is
  unchanged. A custom button label that isn't fully described is compared by
  a signature of its structure and recorded values (`winStructure`,
  `winLabelIsComparedByValue`), as GTK4 does since #66, #68 and #69. An
  `Image` is recorded by its symbol or file path, scale and resizability; a
  `Label` by its title and icon.
- **Impact:** a button labelled with, for example, `Image(systemName:)` keeps
  its HWND across updates elsewhere in its host, so a press held on it
  survives (0 of 3 → 3 of 3). A changed icon or title still rebuilds it. Still
  rebuilt on any change: labels with a view that has its own state, a decoded
  image, an `AnyView`, or a slider or button inside; and buttons inside
  `.buttonStyle()` or `.disabled()`. A file edited on disk under the same path
  isn't noticed. Web: not checked.
- **Ping:** Windows (Win32).
- **Refs:** RFC #73 (step 3 follow-up); `Win32NarrowPathChecksTests`.

## 2026-12-02 — Windows (Win32) — buttons refreshed in place

- **Shared surface:** the Win32 narrow path (view-host behavior). Core is
  unchanged. `Button` now has a Win32 descriptor (`.button`): a plain `Text`
  label is its title, any other label is described as children. Every narrow
  pass installs the current action on each kept button, and a changed title
  in place. This is RFC #73 step 3, the Win32 counterpart of GTK4's #61.
- **Impact:** a host containing a button no longer rebuilds on every change,
  so a press held across an update survives (check B: 0 of 3 → 3 of 3, #72).
  Check A stays correct, now with the button HWND kept. Still rebuilt: labels
  the descriptor can't see into (an `Image`, a nested stateful view, a
  `.buttonStyle()` or `.disabled()` wrapper). A slider drag still freezes the
  rest of its host until release (RFC #73 step 4). Keyboard shortcuts now run
  the button's current action. Web: not checked.
- **Ping:** Windows (Win32).
- **Refs:** issue #72; RFC #73; `Win32NarrowPathChecksTests`.

## 2026-12-02 — Windows (Win32) — layouts follow children that change size; GTK4 checks run

- **Shared surface:** the Win32 counterpart of the 2026-12-01 GTK4 entry. Core
  is unchanged; the shared layout functions are still called as before. Win32
  containers now record a child's new natural size and lay out again when it
  changes (`winPropagateNaturalSize`, `Win32NaturalSize.swift`), after an
  in-place text update or a child host's full rebuild.
- **Impact:** answers RFC #59, question 5, for Win32. The checks in
  `docs/issues/win32-narrow-path-checks-from-gtk4.md` were run on `develop` @
  `d48892b`:
  - **Check 1 (layouts, #62's table):** reproduced in all four rows, including
    a child host's full rebuild (#71). Fixed here: every row now matches a fresh
    render.
  - **Check A (stale button label or action, #58):** doesn't reproduce. A host
    with a `Button` always takes the full rebuild.
  - **Check B (interaction):** a press held across an update is lost, 0 of 3
    (#72, open). A slider drag survives, but its host's other content is frozen
    until release.
  - **Web:** not checked.
  - **Tests that catch it:** `Win32NarrowPathChecksTests`; the held-press test
    is skipped until #72.
- **Direction:** RFC #73 proposes adopting RFC #59's contract for Win32: these
  layouts first, then buttons refreshed in place for #72.
- **Ping:** Windows (Win32).
- **Refs:** issues #71, #72; RFC #73.

## 2026-12-01 — Linux (GTK4) — layouts follow children that change size in place

- **Shared surface:** cross-cutting behavior of `HStack`, `ZStack` and
  `.frame`. The shared layout functions in `Sources/SwiftOpenUI/Layout/`
  (`computeHStackLayout`, `computeZStackLayout`, `computeFrameLayout`) are
  unchanged. GTK4 now calls them on every layout pass
  (`gtkComputedLayoutContainer` in `GTKRenderer.swift`) instead of once when
  the container is built.
- **Impact:** a layout computed once from its children's sizes keeps that
  geometry when a child changes size in place, as after an update that
  rewrites a label's text without rebuilding the view. On GTK4, text overlapped
  its neighbour or left its frame (measurements in #62).
  - **Win32:** its shared `HStack` path places children from natural sizes
    measured when built (`info.naturalSizes`, `WinRenderer.swift`), which looks
    like the same pattern. It matters only where Win32 changes a child's size
    without rebuilding the stack, as its in-place update path may. This is from
    reading; Win32 was not run. Check it with #62's table:
    `HStack { Text(t); Text("END") }`, `t` changing from "i" to twelve W's.
  - **Web:** not checked.
  - **Tests that catch it:** `GTK4LayoutRecomputeTests`, which compare every
    label's frame after an in-place change with a fresh render.
- **Related, same backends:** GTK4's in-place update also kept stale button
  labels and actions (#58, fixed by #61, #66, #68, #69). Win32 and Web have
  their own descriptor trees and in-place update paths. RFC #59, question 5,
  asks whether they share that bug.
- **Win32 checks:** `docs/issues/win32-narrow-path-checks-from-gtk4.md`
  has views to run, GTK4's numbers to compare against, and what reading
  suggests for Win32.
- **Ping:** Linux (GTK4).
- **Refs:** issue #62, PR #64.

## 2026-10-16 — Linux (GTK4) — lazily built rows keep the list's render context

- **Shared surface:** cross-cutting behavior of lazy containers (`List` over
  200 rows, `LazyVStack`, `LazyHStack`, `LazyVGrid`, `LazyHGrid`,
  `OutlineGroup`). Code is GTK4-only: `GTKDeferredRenderContext` in
  `GTKRenderer.swift`, `GTKViewHost.trackDeferredChildRender`.
- **Impact:** a virtualized container builds a row when it scrolls into view,
  after the body pass that created the container has returned. On GTK4 such
  rows lost `.environment` / `.environmentObject` values set above the
  container and the navigation context, and state read only inside a row
  closure never rebuilt the list. **Win32 and Web: check your lazy
  containers for the same three bugs** — they come from rendering a row
  outside the body pass, not from GTK. Tests that catch them:
  `GTK4ListVirtualizationTests`.
- **Ping:** Linux (GTK4).
- **Refs:** issue #47.

## 2026-10-16 — Linux (GTK4) — `StrokedShape.isBorder` (core)

- **Shared surface:** `Sources/SwiftOpenUI/Views/Shapes.swift` —
  `StrokedShape` gained `isBorder`, set by `strokeBorder()`. Before,
  `strokeBorder()` and `stroke()` produced identical values. Additive; the
  memberwise call `StrokedShape(shape:color:style:)` still compiles.
- **Impact:** GTK4 now insets the outline by half the line width for
  `strokeBorder`, so the line stays inside the frame, and lets `stroke` draw
  past the frame, as in SwiftUI. **Win32 and Web ignore the flag**, so
  `strokeBorder` there may still draw half the line outside the frame.
- **Ping:** Linux (GTK4).
- **Refs:** issue #45, PR #49. (Missed when #49 landed; recorded here.)

## 2026-10-10 — Windows (Win32) — shared symbol map: device / media entries

- **Shared surface:** `SwiftOpenUISymbols/SFSymbolCompatibility.swift` +
  `MaterialSymbolsCodepoints.swift` — added `camera → photo_camera` (0xE412),
  `iphone.gen3 → smartphone` (0xE32C), `iphone.slash → no_sim` (0xE0CC),
  `record.circle → fiber_manual_record` (0xE061), `square.on.square → history`
  (0xE889). Additive; no existing mapping changed.
- **Impact:** every backend resolves these five SF names now (macOS uses native
  SF Symbols → no-op). All 65 codepoints in the table were checked against the
  bundled `MaterialSymbolsRounded-Regular.ttf`; the PR's original `no_sim`
  value (0xE0CE) was `wifi_tethering_off` and is corrected here. Not yet seen
  rendered on Win32 or GTK4.
- **Open question:** `square.on.square → history` is a loose match (the SF
  symbol usually reads as copy/duplicate; `doc.on.doc` already maps to
  `content_copy`). Kept as contributed; revisit if it reads wrong in an app.
- **Ping:** coordinator (symbol map).
- **Refs:** PR #9 (`8d5deb6`, cherry-picked) + follow-up codepoint fix.

## 2026-07-10 — Windows (Win32) — shared symbol map entry + child-@State convergence

- **Shared surface:** `SwiftOpenUISymbols/SFSymbolCompatibility.swift` +
  `MaterialSymbolsCodepoints.swift` — added `circle.dotted →
  radio_button_unchecked` (0xE836). Additive; no existing mapping changed.
- **Impact:** every backend resolves `circle.dotted` now (macOS uses native SF
  Symbols → no-op). Verified benign on macOS; **net positive on GTK4** (the
  `SyncAction.ignore` badge now resolves to a real Material glyph instead of a
  missing symbol).
- **Awareness (not a shared-code change):** the Win32 child-`@State`
  reconciliation gap (`docs/issues/win32-conditional-view-rebuild.md`) is a
  **shared view-host problem** — GTK4 independently hits the same
  OutlineGroup-expansion-resets-on-ancestor-rebuild failure. Likely **one fix
  at the shared view-host layer** (ID-keyed child-state persistence) retires
  the workarounds on *both* Win32 and GTK4. Reconcile the two designs before
  either backend invests further.
- **Ping:** Win32 agent (symbol map); Win32 + Linux agents (reconciliation).
- **Refs:** SwiftOpenUI `629323a`;
  `docs/issues/win32-outlinegroup-dropdown-followups.md`.
