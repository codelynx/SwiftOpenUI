# Views

Summary: 89 total, 55 implemented, 0 partial, 34 missing.

## Text Views

5 total, 5 implemented, 0 partial, 0 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `Label` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Label.swift` | Icon + text; the icon is a Material Symbols glyph on GTK4/Win32/Web/Android |
| `SecureField` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/SecureField.swift` | GTK: PasswordEntry; Win32: EDIT+ES_PASSWORD; Web: password input |
| `Text` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Text.swift` | - |
| `TextEditor` | Both | iOS, macOS 11, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/TextEditor.swift` | GTK: TextView+ScrolledWindow; Win32: EDIT+ES_MULTILINE; Web: textarea |
| `TextField` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/TextField.swift` | Single-line; Binding<String> |

## Controls

16 total, 8 implemented, 0 partial, 8 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `Button` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Button.swift` | Generic Label view supported |
| `ColorPicker` | Both | iOS, macOS 11, visionOS 1 | Current | Missing | `-` | - |
| `ContactAccessButton` | Curated only | iOS, visionOS 2 | Current | Missing | `-` | - |
| `ControlGroup` | Both | iOS, macOS 12, tvOS 17, visionOS 1 | Current | Missing | `-` | - |
| `DatePicker` | Both | iOS, macOS 10.15, watchOS 10, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/DatePicker.swift` | GTK: GtkCalendar; Win32: SysDateTimePick32; Web: date input |
| `EditButton` | Both | iOS, visionOS 1 | Current | Missing | `-` | - |
| `Link` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Link.swift` | GTK: LinkButton; Win32: ShellExecuteW; Web: anchor tag |
| `Menu` | Both | iOS, macOS 11, tvOS 17, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Menu.swift` | SwiftUI-shaped generic Menu<Label,Content>. GTK4: GtkMenuButton (view label) + popover (view items); Win32: native popup (TrackPopupMenu) built from the content views, text-only items; Web: button trigger + dropdown of the rendered items |
| `MultiDatePicker` | Both | iOS, visionOS 1 | Current | Missing | `-` | - |
| `PasteButton` | Both | iOS, macOS 10.15, visionOS 1 | Current | Missing | `-` | - |
| `Picker` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Picker.swift` | GTK: dropdown/segmented; Win32: ComboBox; Web: select; Android: a button with a menu, or Material segments |
| `RenameButton` | Both | iOS, macOS 13, tvOS 16, visionOS 1 | Current | Missing | `-` | - |
| `ShareLink` | Both | iOS, macOS 13, watchOS 9, visionOS 1 | Current | Missing | `-` | - |
| `Slider` | Both | iOS, macOS 10.15, watchOS 6, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Slider.swift` | Debounced on GTK4; container subclass on Win32; Web range input |
| `Stepper` | Both | iOS, macOS 10.15, watchOS 9, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Stepper.swift` | Label and −/+ only, no value readout (as in SwiftUI); the button that can't move the value is disabled at a range end. GTK: linked buttons; Win32: native BUTTONs; Web: buttons. format: initializers not yet (RFC docs/proposals/stepper-value-display.md) |
| `Toggle` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Toggle.swift` | GtkCheckButton / Win32 checkbox / Web checkbox |

## Indicators

2 total, 1 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `Gauge` | Both | iOS, macOS 13, watchOS 7, visionOS 1 | Current | Missing | `-` | - |
| `ProgressView` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ProgressView.swift` | GTK: GtkProgressBar; Win32: msctls_progress32; Web: progress element |

## Images & Media

5 total, 1 implemented, 0 partial, 4 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `AsyncImage` | Both | iOS, macOS 12, watchOS 8, tvOS 15, visionOS 1 | Current | Missing | `-` | - |
| `Image` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Image.swift` | GTK Material Symbols + file; Win32: WIC; Web: img tag; Android: a file or one of the app's assets. Image(systemName:) / Image(material:) draw Material Symbols glyphs on GTK4/Win32/Web/Android (Web #164). Image(resource:) on Wasm resolves under Resources/ (#166) |
| `PhotosPicker` | Curated only | iOS, macOS 13, watchOS 9, visionOS 1 (PhotosUI) | Current | Missing | `-` | - |
| `SpriteView` | Curated only | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 (SpriteKit) | Current | Missing | `-` | - |
| `VideoPlayer` | Curated only | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 (AVKit) | Current | Missing | `-` | - |

## Layout Containers

15 total, 14 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `ContentUnavailableView` | Both | iOS, macOS 14, watchOS 10, tvOS 17, visionOS 1 | Current | Missing | `-` | - |
| `Divider` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Spacer.swift` | - |
| `GeometryReader` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/GeometryReader.swift` | GTK: map+tick; Win32: parent rect; Web: ResizeObserver (real size since #149); Android: Compose measures, then Swift sends the content |
| `Grid` | Both | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Grid.swift` | Each column as wide as its widest cell; default spacing 8 pt (#250, #257); a child that isn't a GridRow spans every column (#261). GTK: shared core layout or GtkGrid; Win32: cells placed by column; Web: CSS grid with auto tracks; Android: Compose grid layout (#260) |
| `GridRow` | Both | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/GridRow.swift` | MultiChildView, .gridCellColumns() span; outside a Grid, acts like a Group (#261) |
| `HStack` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Stacks.swift` | A stack's content splits into separate children only when it's list content (stackElements(of:)); a real stack, even as the only child, stays one child (#311: core/Win32 #325, Web #401, GTK4 #402, Android #432). Default spacing is chosen per pair of neighbors, as in SwiftUI: text-like neighbors in a VStack touch (0), every other pair and every HStack pair is 8 (defaultStackSpacing; macOS fixtures #409; core/Win32 #410, GTK4 #411, Web #413, Android #433) |
| `LazyHGrid` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/LazyGrids.swift` | GTK: horizontal GtkGridView; Win32: own grid layout, virtualized a column at a time in a horizontal ScrollView (#287); Web: CSS grid. SwiftUI init (rows:alignment:spacing:pinnedViews:) { ForEach } (#296); fills a column at a time; sizes, spacing and alignment applied on GTK, Win32 and Web, with the same limits as LazyVGrid. Android: as LazyVGrid, with rows |
| `LazyHStack` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/LazyStacks.swift` | GTK: horizontal; Web: non-virtualized; Win32: virtualized in a horizontal ScrollView (items built as they scroll into view, state kept by identity, as LazyVStack; #287), eager elsewhere. SwiftUI init (#296): alignment/spacing applied on GTK, Win32 and Web. Android: every row is built |
| `LazyVGrid` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/LazyGrids.swift` | GTK: GtkGridView, virtualized; Win32: own grid layout, virtualized a line of cells at a time inside a vertical ScrollView (#287), eager elsewhere; Web: CSS grid, non-virtualized. SwiftUI init (columns:alignment:spacing:pinnedViews:) { ForEach } and GridItem sizes .fixed(_:) / .flexible(minimum:maximum:) / .adaptive(minimum:maximum:) (#296): sizes, GridItem spacing/alignment and the grid's alignment/spacing applied on GTK, Win32 and Web. Limits: GTK columns are equal width with one column gap (the first GridItem's), capped cells don't shrink the grid, and GTK sets the adaptive column count; Web supports one .adaptive item per grid, and with an adaptive item mixed with others a cell's column alignment isn't applied; pinnedViews accepted, not applied. GTK prints a harmless cell-size warning on the console for grids with more than one column and non-zero spacing; it comes from a GTK bug (GtkGridView leaves column spacing out of its minimum width) and the final layout is correct. Android: as many columns as GridItems (an adaptive one counts as those that fit 360 dp); their sizes and alignments aren't applied; every cell is built |
| `LazyVStack` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/LazyStacks.swift` | GTK: virtualized; Win32: virtualized inside a vertical ScrollView (#287), eager elsewhere; a Section in it splits into header, item and footer rows, so a long section stays lazy (core, #287; pinnedViews not applied yet), and keeps its visible rows in place when items are inserted or removed above them, as SwiftUI does; Web: non-virtualized. SwiftUI init (alignment:spacing:pinnedViews:) { ForEach } (#296): alignment/spacing applied on GTK, Win32 and Web; pinnedViews accepted, not applied. Android: every row is built; as wide as its widest row |
| `ScrollViewReader` | Both | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ScrollViewReader.swift` | scrollTo(_:anchor:) finds an .id() or a ForEach element in the reader's content. GTK, Win32 and Web, as measured in SwiftUI (#703-#705): with an anchor, that point of the view meets the same point of the visible area; without one it moves only as far as needed; only the innermost scroll view moves. GTK and Win32 also reach rows of a lazy stack, grid or List that aren't built yet, by their ForEach element id (#287; an .id(_:) inside a row only while the row is built). Limits: GTK may briefly show another place on the way with very uneven lazy rows; Win32 places a lazy grid's whole line of cells, and a lazy stack in a two-axis ScrollView moves only along its own axis; Web is off inside a .rotationEffect. Android: shows the content; scrollTo does nothing yet |
| `Spacer` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Spacer.swift` | - |
| `ViewThatFits` | Both | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ViewThatFits.swift` | Batch A fallback on Web: initial-mount first-fit selection with fallback-to-last, but no resize reevaluation yet. GTK: GtkStack + tick-driven remeasurement; Win32: WM_SIZE remeasurement. Android: always the first candidate |
| `VStack` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Stacks.swift` | A stack's content splits into separate children only when it's list content (stackElements(of:)); a real stack, even as the only child, stays one child (#311: core/Win32 #325, Web #401, GTK4 #402, Android #432). Default spacing is chosen per pair of neighbors, as in SwiftUI: text-like neighbors in a VStack touch (0), every other pair and every HStack pair is 8 (defaultStackSpacing; macOS fixtures #409; core/Win32 #410, GTK4 #411, Web #413, Android #433) |
| `ZStack` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Stacks.swift` | - |

## Collection Views

6 total, 5 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `ForEach` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ForEach.swift` | Identifiable, keyPath, Range |
| `Form` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Form.swift` | GTK: styled GtkBox; Win32: VStack+padding; Web: styled div |
| `List` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ListView.swift` | Content-based; no selection yet. Takes the space offered (Web: #149). Lazy rows (built as they scroll into view, with onAppear/onDisappear per row): GTK and Win32 (#287; on Win32 a Section is one row, and rows inserted above the visible ones move them down: the scroll offset stays, as in SwiftUI); Web/Android build every row |
| `ScrollView` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ScrollView.swift` | Axis OptionSet; Web: CSS overflow. Win32 scrolls along .horizontal too: a horizontal scroll bar, Shift+wheel and the tilt wheel (the plain wheel over a horizontal-only ScrollView), and the offset kept across rebuilds; it used to scroll vertically only. Web sizing, as in SwiftUI: expands along its scroll axes; across them it hugs narrow content and takes the offered space when its content expands (a LazyVStack/LazyVGrid, .frame(maxWidth: .infinity)) (#308). Web limit: with several children directly inside (e.g. a ForEach of Color) it still hugs, where SwiftUI fills. Win32: non-virtual content taller or wider than 32,767 px scrolls in full: layout positions are kept apart from the 16-bit window positions Windows allows, and large containers are shifted in 8,192 px steps (#292, #435). Win32 tracks logical sizes beyond the native 65,535 px window limit, so non-virtual content remains reachable on both axes (#436) |
| `Section` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Section.swift` | Header and footer as strings or views (Section { } header: { } footer: { }, Section { } footer: { }). GTK: header (a view, or bold Pango text), footer below the content (a view, or small dimmed text), each part at its own view path; Win32: header+divider, footer below the content, views or strings; Web: header above and footer below the content, views or strings, each part at its own view path. Android: header, content and footer below each other, as one child of its container |
| `Table` | Both | iOS, macOS 12, visionOS 1 | Current | Missing | `-` | - |

## Grouping & Disclosure

5 total, 3 implemented, 0 partial, 2 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `DisclosureGroup` | Both | iOS, macOS 11, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/DisclosureGroup.swift` | GTK: GtkExpander; Win32: toggle+show/hide; Web: details/summary. Custom label support. |
| `Group` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Group.swift` | - |
| `GroupBox` | Both | iOS, macOS 10.15, visionOS 1 | Current | Missing | `-` | - |
| `LabeledContent` | Both | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Missing | `-` | - |
| `OutlineGroup` | Both | iOS, macOS 11, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/OutlineGroup.swift` | Hierarchical list view. GTK: recursive GtkExpander tree. Win32: a scrolling tree of rows with disclosure glyphs (Win32OutlineTree), expansion kept across rebuilds. |

## Navigation

6 total, 5 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `NavigationLink` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Navigation/NavigationLink.swift` | String and custom ViewBuilder labels |
| `NavigationSplitView` | Both | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/NavigationSplitView.swift` | GTK: GtkPaned; Win32: draggable divider; Web: flexbox columns. preferredCompactColumn: is accepted but has no effect: no backend collapses to one column |
| `NavigationStack` | Both | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Navigation/NavigationStack.swift` | GtkStack / Win32 HWND stack / DOM stack |
| `NavigationView` | Both | iOS, macOS 10.15, watchOS 7, tvOS 13, visionOS 1 | Deprecated | Missing | `-` | Yes (iOS 16) — use NavigationStack/NavigationSplitView |
| `Tab` | Curated only | iOS, macOS 15, watchOS 11, tvOS 18, visionOS 2 | Current | Implemented | `Sources/SwiftOpenUI/Views/TabView.swift` | - |
| `TabView` | Both | iOS, macOS 10.15, watchOS 7, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/TabView.swift` | GTK: Stack+Switcher; Win32: button bar; Web: tab bar+panels. Win32: only the selected tab's views appear, and switching tabs runs onDisappear/onAppear (#290) |

## Drawing & Graphics

9 total, 5 implemented, 0 partial, 4 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `AngularGradient` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Missing | `-` | - |
| `Canvas` | Both | iOS, macOS 12, watchOS 8, tvOS 15, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Canvas.swift` | GTK: Cairo; Win32: D2D subset; Web: Canvas 2D API; Android: recorded in the core, played back in Compose. Canvas { context, size in } takes the space offered on Web (#149); fill/stroke consume the path on every backend (Web: #150). .linearGradient and .conicGradient shading, as in SwiftUI. No repeating, mirrored or radial ones |
| `Color` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Color.swift` | RGBA, hex, HSB, white constructors |
| `ContainerRelativeShape` | Curated only | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Missing | `-` | - |
| `EllipticalGradient` | Both | iOS, macOS 12, watchOS 8, tvOS 15, visionOS 1 | Current | Missing | `-` | - |
| `LinearGradient` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Gradients.swift` | GTK4: CSS linear-gradient; Web: CSS, takes the space offered (#153); Win32: D2D linear gradient brush, startPoint to endPoint of the bounds; over a view, translucent stops let it show through with layered child windows (subsystem 6.2), otherwise they blend with the background; Android: a Canvas filled with it |
| `MeshGradient` | Both | iOS, macOS 15, watchOS 11, tvOS 18, visionOS 2 | Current | Missing | `-` | - |
| `RadialGradient` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Gradients.swift` | GTK4: CSS radial-gradient; Web: CSS (radii ignored), takes the space offered (#153); Win32: D2D radial gradient brush, stops from startRadius to endRadius |
| `TimelineView` | Both | iOS, macOS 12, watchOS 8, tvOS 15, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/TimelineView.swift` | Core types, the four schedules and the entry logic. GTK4: a host of its own, which alone updates at each entry, from GTK's frame clock for .animation and a timer for other schedules. Updates stop while the view is hidden; in a minimized window only those of .animation do. Win32, Web and Android render the content once, at the current entry (a static frame), and again only when a parent rebuilds. Backend phases: RFC docs/proposals/timeline-view.md |

## Shapes

6 total, 5 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `Capsule` | Curated only | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Shapes.swift` | GTK4: Cairo; Win32: D2D; Web: SVG |
| `Circle` | Curated only | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Shapes.swift` | Shape protocol + path(in:); GTK: Cairo; Win32: D2D; Web: SVG |
| `Ellipse` | Curated only | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Shapes.swift` | GTK4: Cairo; Win32: D2D; Web: SVG |
| `Rectangle` | Curated only | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Shapes.swift` | GTK4: Cairo; Win32: D2D; Web: SVG |
| `RoundedRectangle` | Curated only | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Shapes.swift` | cornerRadius + RoundedCornerStyle; GTK4: Cairo; Win32: D2D; Web: SVG |
| `UnevenRoundedRectangle` | Curated only | iOS, macOS 14, watchOS 10, tvOS 17, visionOS 1 | Current | Missing | `-` | - |

## Structural / Utility Views

5 total, 3 implemented, 0 partial, 2 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `AnyView` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/AnyView.swift` | - |
| `EmptyView` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/View.swift` | - |
| `EquatableView` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Missing | `-` | - |
| `SubscriptionView` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Missing | `-` | - |
| `TupleView` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/TupleView.swift` | - |

## Map & Location

2 total, 0 implemented, 0 partial, 2 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `LocationButton` | Curated only | iOS, macOS 12, watchOS 8 (CoreLocationUI) | Current | Missing | `-` | - |
| `Map` | Curated only | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 (MapKit) | Current | Missing | `-` | No core type defined; needs external map library |

## Auth Views

1 total, 0 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `SignInWithAppleButton` | Curated only | iOS, macOS 11, watchOS 7, tvOS 14 (AuthenticationServices) | Current | Missing | `-` | - |

## visionOS-Specific Views

2 total, 0 implemented, 0 partial, 2 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `Model3D` | Curated only | visionOS (RealityKit) | Current | Missing | `-` | - |
| `RealityView` | Curated only | visionOS (RealityKit) | Current | Missing | `-` | - |

## StoreKit Views

3 total, 0 implemented, 0 partial, 3 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `ProductView` | Curated only | iOS, macOS 14, watchOS 10, tvOS 17, visionOS 1 | Current | Missing | `-` | - |
| `StoreView` | Curated only | iOS, macOS 14, watchOS 10, tvOS 17, visionOS 1 | Current | Missing | `-` | - |
| `SubscriptionStoreView` | Curated only | iOS, macOS 14, watchOS 10, tvOS 17, visionOS 1 | Current | Missing | `-` | - |

## WWDC25 (iOS 26 / macOS 26)

1 total, 0 implemented, 0 partial, 1 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `WebView` | Curated only | iOS, macOS 26, visionOS 26 (WebKit) | Current | Missing | `-` | - |
