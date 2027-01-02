# Roadmap

> **Historical record.** See [current documentation](../../roadmap.md).

_Last reviewed: 2026-12-06 against `develop` @ `00322ef`._

## Completed

- Core framework: View, State, Binding, ObservedObject, StateObject, EnvironmentObject, Environment
- ViewBuilder (`buildPartialBlock` + `ViewList` accumulation, no fixed child-count ceiling), App/Scene/WindowGroup
- Views: Text, Button, TextField, VStack, HStack, ZStack, Spacer, Divider, Color, Group, ForEach, AnyView
- Modifiers: padding, frame, foregroundColor, foregroundStyle, background, font, border
- GTK4 backend (Linux) — full rendering + reactive rebuilds + focus preservation + navigation + gestures + animation (CSS transitions)
- GTK4: Navigation — NavigationStack, NavigationLink, NavigationPath, .navigationTitle(), .navigationDestination(for:)
- GTK4: Gestures — .onTapGesture(), .onLongPressGesture(), .onDrag(minimumDistance:)
- GTK4: Animation — withAnimation(), .animation(), .opacity(), .offset(), .scaleEffect()
- GTK4+Win32: Toggle, Slider, ScrollView, List, Image (+ .imageScale())
- Win32 backend (Windows) — full rendering + layout engine + reactive rebuilds
- Win32: Navigation — NavigationStack, NavigationLink, NavigationPath, .navigationTitle(), .navigationDestination(for:)
- Win32: Gestures — .onTapGesture(), .onLongPressGesture(), .onDrag() with recursive subclassing
- Win32: Animation — withAnimation(), .animation(), .opacity(), .scaleEffect() via D2D surface + SetTimer 60fps
- Win32: Phase 4 parity — SecureField, TextEditor, Stepper, ProgressView, Picker, Label, Link, TabView, Grid, GridRow, Canvas, Menu, DisclosureGroup, DatePicker, GeometryReader, LazyStacks, LazyGrids, Form, Section
- Win32: Modifiers — .cornerRadius() (SetWindowRgn), .shadow() (layered alpha), .rotationEffect() (D2D SetTransform), .pickerStyle() (segmented radio buttons), .gridCellColumns(), .searchable(), .toolbar(), .sheet(), .alert(), .overlay(), .onAppear(), .onDisappear()
- macOS support — examples use real SwiftUI via conditional compilation
- Web/Wasm backend (experimental) — DOM rendering via JavaScriptKit, verified in browser
- `./configure` script — automated toolchain + Wasm SDK setup
- GTK4+Win32: `.keyboardShortcut()` — KeyEquivalent, EventModifiers, window-scoped dispatch (M1)
- GTK4+Win32: `Commands` + `@FocusedValue` — native menu bar with observation-driven enable/disable (M2.1)
- GTK4+Win32: `.dropDestination(for: URL.self)` — drag-and-drop from OS file manager (GTK4: GtkDropTarget; Win32: OLE IDropTarget) (M3)
- GTK4: SwiftUI-parity visual polish — HStack/VStack default spacing, `Text.lineLimit(1)` hexpand in flex layouts, `.borderedProminent` filled+disabled button style, `RoundedRectangle.strokeBorder(style: StrokeStyle(dash:))` for dashed overlays (M-Visual-1)
- GTK4: bundled Material Symbols font for non-macOS icon rendering — `SwiftOpenUISymbols` target ships a ~1.7 MB static Material Symbols Rounded Regular; process-local FontConfig registration at backend startup; zero bundle weight on macOS (M-Symbols-1, packaging only; SF-to-Material name compatibility tracked as follow-up milestones — see `docs/architecture/icon-symbols.md`)
- Logical-coordinate contract — every dimension in the core API is a logical point, never a device pixel; `docs/architecture/logical-coordinates.md` is the normative doc (RFC #16 D7)
- Win32: points→pixels at a single chokepoint — API geometry scaled from logical points (D3a), hard-coded control constants scaled from points (D3b), DPI-scaled text measurement, D2D rendering, symbol glyph boxes, navigation header, window defaults, and dropdown chevron; verified by 150% captures under `docs/evidence/dpi/`
- Win32: visual-parity run after the DPI merges — Segoe UI body font for unstyled `Text` and text inputs, automatic window grows to fit content, outer `.foregroundColor()` reaches text through backgrounds, leading-aligned `List` rows, D2D views clear to the inherited background, finite `maxWidth`/`maxHeight` frames grow to their max; screenshots refreshed
- Layout parity suite — 53 scenarios comparing GTK4 and Win32 against recorded macOS SwiftUI fixtures (`Tests/LayoutParityTests/`)
- `.task()` — runs once per view identity and is cancelled when the view disappears, on GTK4, Win32, and Web (#202). On Web, `Task.sleep` and `@MainActor` work in it since the Wasm build moved to Swift 6.3.3 (#213)
- View identity drives lifecycle and state on GTK4, Win32, and Web (RFC #37, `docs/proposals/child-state-reconciliation.md`):
  - `onAppear`/`onDisappear` fire by identity, not per rebuild;
  - UI-only state (`DisclosureGroup` expansion, scroll offsets, `TabView` selection) is kept by identity (#186, #216/#220/#222, #223);
  - a nested view's `@State`/`@StateObject` survives a parent rebuild (#190).
- Navigation: pages pushed by a closure `NavigationLink`, or by value without a bound path, survive the rebuild that recreates their stack (#193: Win32 #207, Web #208, GTK4 #211)
- Lazy containers: rows keep their `@State` across parent rebuilds (GTK4 #197, Web #199); on GTK4 a row's `onAppear`/`onDisappear` and `.task` follow it scrolling out of view and back (#198), paired once per appearance, and a row without `@State` keeps its identity across parent rebuilds (#218/#219, PR #228)
- Presentations survive parent rebuilds, inside and outside lazy rows: the same sheet, popover, cover, or dialog stays open with `isPresented` still true, and dismisses once (GTK4 #230/PR #234, Win32 popover #231/PR #232; Web PR #233 fixed a popover closing on an inside click after a rebuild, `onDismiss` firing for a sheet that stayed open, and a cover's `onDismiss` on programmatic dismiss)
- A modifier on list content (`ForEach`, `Group`, a builder block, `if`/`else`) applies to each element, as in SwiftUI, on GTK4, Win32, Web and Android (#5; RFC `docs/proposals/modifier-distribution.md`; core #241, Win32 #242, GTK4 #244, Web/Android #243)
- `Grid` lays out as in SwiftUI on GTK4, Win32, Web and Android: each column is as wide as its widest cell, and a spanning cell widens its columns only when it doesn't fit; a bare `Grid { GridRow … }` compiles; left-out spacing is 8 pt, not 0. The auto-wrap `Grid(columns:)` follows the same column rule (core #250 and #257, GTK4 #255, Web #254 and #258, Win32 #257, Android #260, which also fixed a crash: #256)
- Grid children follow SwiftUI on every backend (#261): a child that isn't a `GridRow` (a `Divider` between rows) spans every column (Android #260, Win32 #262, Web #264, GTK4 #265), and a `GridRow` outside a Grid acts like a `Group` (`docs/proposals/gridrow-outside-grid.md`; core and Win32 #268, GTK4 #269)
- Android: a row that doesn't fit shrinks its children instead of running off the screen, by `.layoutPriority` and `.fixedSize`, and squeezed text wraps as in SwiftUI; `.layoutPriority` and `.fixedSize` render instead of crashing (#248, PR #252)
- Web: `.border` draws over the view without moving or growing it (#118), and `.truncationMode(.middle)` cuts one line in the middle (#130) (PR #229)
- Window sizing API — `.defaultWindowSize()`, `.windowSizeConstraints()`, `.windowSizing()`, `.windowResizability()`, `.windowResizeBehavior()`
- `Image` sources — `Image(resource:)` for bundle-relative files and `Image(decoded:width:height:format:)` for in-memory pixel buffers; SimplePaint ships generated PNG tool icons through the former
- Win32: re-layout on `WM_DPICHANGED` (RFC #16 D4, PR #39) — the window takes the size Windows suggests and re-renders at the new scale; checked with a synthetic message only (see D4 below)
- GTK4: 150% fractional scaling confirmed on GNOME Wayland, no conversion code needed (RFC #16 D8, PR #44); adds `SWIFTOPENUI_GTK_CAPTURE` and `screenshots/capture-linux-scaled.sh`
- GTK4: `List` virtualization — lists over 200 rows build only the rows near the viewport (PR #51); rows of every lazy container now keep the environment, navigation context, and state tracking of the container
- GTK4: strokes and `.offset()` content draw past a view's frame, and `strokeBorder` stays inside it (PR #49); frame alignment applies to width-filling `.lineLimit(1)` labels (PR #56)
- Win32: view-shaped `Menu` opens a native popup (PR #53), and the default trigger is a focusable button with a chevron (PR #54)
- Win32: `OutlineGroup` keeps expansion and scroll across ancestor rebuilds and DPI changes (PR #52), and flexible rows stretch to the list width (PR #55)
- Cosmetic modifiers — `.textSelection()`, `.monospacedDigit()` (per-backend behavior in the parity matrix)

## Next

### Views & Modifiers — Completed (Phase 3 & 4)
- ~~.clipShape()~~ — done
- ~~.clipped()~~ — done
- ~~.hidden(), .blur()~~ — done (blur: Win32 pass-through)
- ~~lineLimit, truncationMode, lineSpacing, multilineTextAlignment~~ — done
- ~~Circle, Rectangle, RoundedRectangle, Capsule, Ellipse~~ — done (Shape protocol + .fill()/.stroke())
- ~~.buttonStyle(), .toggleStyle(), .textFieldStyle()~~ — done (environment-based enums)
- ~~.onChange()~~ — done
- ~~.contextMenu()~~ — done
- ~~.popover()~~ — done
- ~~.position(), .layoutPriority(), .fixedSize()~~ — done (layoutPriority API only, engine deferred)
- ~~ScrollViewReader, .id(), ScrollViewProxy~~ — done

- ~~.fullScreenCover()~~ — done (GTK: fullscreen modal; Win32: WS_POPUP + WS_EX_TOPMOST; Web: fixed overlay)
- ~~.bold(), .italic(), .fontWeight(), .underline(), .strikethrough(), .textCase()~~ — done
- ~~LinearGradient, RadialGradient~~ — done (Win32: solid first-stop approximation)
- ~~.aspectRatio(), .scaledToFit(), .scaledToFill()~~ — done
- ~~.tag()~~ — done (thread-local propagation for selection controls)
- ~~.onSubmit()~~ — done (environment-based; TextField + SecureField wired on all platforms)

### Views & Modifiers — Remaining
- Canvas: bezier/quadratic curves and rotate/translate transforms — `GraphicsContext` has no transform API yet. Stroke styles (line caps, joins, dash) are done on all four backends via `StrokeStyle`
- `@AppStorage`, `@SceneStorage` — not started

### Logical coordinates & DPI — done (RFC #16)
- D4: merged (PR #39, issue #18 closed). Still to check: a real drag between monitors at different scales. Known limit: an open D2D dropdown keeps the old scale until reopened. (Nested child `@State` and scroll position are now kept across the re-render: #190, #221)
- D5: done — Win32 150% (`150-d3a/`, `150-d3b/`) and 200% (`win32-200/`) captured (issue #19). Client rects scale linearly; four content-sized windows hit the ¾-screen height cap at 200%. Found: native BUTTON controls (Toggle, Stepper, TabView, DisclosureGroup, searchable scopes) get no `WM_SETFONT`, so their text ignores DPI
- D6: done — `Scripts/capture-dpi-baseline.ps1` captures every example at the current scale into `docs/evidence/dpi/win32-<scale>/` with a `dimensions.csv`; 100% reference set in `win32-100/` (issue #20)
- D8: done (PR #44, issue #21 closed). Not tested: GNOME's "Large Text" setting and X11 sessions
- RFC #16 (`docs/proposals/dpi-scaling.md`, `docs/plans/dpi-scaling-breakdown.md`) is merged as the design record

### Cross-backend parity gaps
- GTK4: a popover rendered outside a host's pass (only seen in tests that render a view directly) keeps its anchor widget alive, and the anchor's destroy handler keeps the popover's state alive, so neither is freed. (The in-pass case was #236, fixed in PR #237)
- Web: `.truncationMode(.middle)` reads its text once per build and cuts only single-line text; multi-line text still cuts at the end
- Win32: a window-root re-render (the D4 DPI change) has no parent lifecycle, so it doesn't keep identity-based state the way a host rebuild does
- Win32, Web, and Android ignore `StrokedShape.isBorder`, so `strokeBorder` may draw half its line outside the frame there
- Grid: a flexible child (a `Divider` row) doesn't widen the grid to the space offered, as it does in SwiftUI (#266)
- Text input state across a rebuild: Web isn't checked in a browser, Android isn't checked, and IME composition isn't covered on any backend (#249)
- Win32 and Web lazy containers have not been checked for the lost-row-context bugs fixed on GTK4 in PR #51
- Modifier distribution, later phases (`docs/proposals/modifier-distribution.md`): lifecycle modifiers (`onAppear`, `.task`) on list content, and modifiers on a custom view whose `body` has several top-level views, still apply once to the whole
- GTK4: `@Observable` changes during a drag no longer cancel the gesture (PR #60, extracted from the external PR #12, which stays open for the contributor's follow-ups)
- Win32 `OutlineGroup`/dropdown follow-ups 3 and 4 (`.font()` size on icons; wider `WinMeasurable` adoption and tests) — `docs/issues/win32-outlinegroup-dropdown-followups.md`
- SimplePaint's generated tool icons are unverified on Win32 and Web; the opaque-white icon backgrounds exist because the Win32 file-image path uses `StretchBlt(SRCCOPY)` and does not alpha-blend

### State & Data
- Resolve ObservableObject/Published namespace conflict on macOS (see `docs/issues/`)

### Backends
- Web: release build optimization (reduce from 59MB debug)
- Web: `./web/run.sh <Example>` builds one example into `web/examples/` (via `build-wasm.sh`, resources in `Resources/` beside the page) and serves it with Vite; hot reload of a Wasm rebuild is still manual
- Android: core library cross-compiles; Phase 1 core views (`Text`, `Button`, `TextField`, `Toggle`, `Slider`, `List`, `ScrollView`, `VStack`, `HStack`, `ZStack`), **Shapes**, and **Presentations** (`.sheet`, `.alert`) implemented and verified.
  - **Alignment Backlog:**
    - **Precision Layout:** Infrastructure complete (absolute child positioning). Pending a real Kotlin → Swift measurement bridge to replace current intrinsic estimations.
    - **Iconography:** Bridge `Image(systemName:)` to Android Material Icons or the shared symbols font.
    - **Automated Parity:** Integrate with `capture-android.sh` for standard layout parity testing.

### Infrastructure
- CI: every PR builds and runs the full test suite on Linux (GTK4, `.github/workflows/linux-gtk4.yml`). macOS, Windows, Wasm, and Android aren't built in CI; their PRs rely on the platform agent's local build and test run
- Release build pipeline for Wasm (wasm-opt, strip)
