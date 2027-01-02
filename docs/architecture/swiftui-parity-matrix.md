# SwiftUI vs SwiftOpenUI Feature Matrix

Comparison of SwiftUI features and their SwiftOpenUI implementation status across backends.

Reviewed against `fbbfbe23` on 2027-01-01. See [documentation](../index.md), the [API tracker](../api/implementation-tracker/README.md) and the [summary](#summary).

## Legend

- Y — Implemented
- ~ — Partial / limited
- `-` — Not implemented
- N/A — Not applicable

## Views
<!-- Parity: Examples/Parity/ViewsBasic, ViewsLayout, ViewsContainers -->

| View | SwiftUI | Core | GTK4 | Win32 | Web | Android | Notes |
|------|---------|------|------|-------|-----|---------|-------|
| Text | Y | Y | Y | Y | Y | Y | |
| Button | Y | Y | Y | Y | Y | Y | Generic Label view supported |
| TextField | Y | Y | Y | Y | Y | Y | Single-line; Binding<String> |
| Toggle | Y | Y | Y | Y | Y | Y | GtkCheckButton / Win32 checkbox / Web checkbox |
| Slider | Y | Y | Y | Y | Y | Y | Debounced on GTK4; container subclass on Win32; Web range input |
| Image | Y | Y | Y | Y | Y | Y | GTK Material Symbols + file; Win32: WIC; Web: img tag; Android: a file or one of the app's assets. `Image(systemName:)` / `Image(material:)` draw Material Symbols glyphs on GTK4/Win32/Web/Android (Web #164). `Image(resource:)` on Wasm resolves under `Resources/` (#166) |
| Color | Y | Y | Y | Y | Y | Y | RGBA, hex, HSB, white constructors |
| Spacer | Y | Y | Y | Y | Y | Y | |
| Divider | Y | Y | Y | Y | Y | Y | |
| VStack | Y | Y | Y | Y | Y | Y | A stack's content splits into separate children only when it's list content (`stackElements(of:)`); a real stack, even as the only child, stays one child (#311: core/Win32 #325, Web #401, GTK4 #402, Android #432). Default spacing is chosen per pair of neighbors, as in SwiftUI: text-like neighbors in a VStack touch (0), every other pair and every HStack pair is 8 (`defaultStackSpacing`; macOS fixtures #409; core/Win32 #410, GTK4 #411, Web #413, Android #433) |
| HStack | Y | Y | Y | Y | Y | Y | A stack's content splits into separate children only when it's list content (`stackElements(of:)`); a real stack, even as the only child, stays one child (#311: core/Win32 #325, Web #401, GTK4 #402, Android #432). Default spacing is chosen per pair of neighbors, as in SwiftUI: text-like neighbors in a VStack touch (0), every other pair and every HStack pair is 8 (`defaultStackSpacing`; macOS fixtures #409; core/Win32 #410, GTK4 #411, Web #413, Android #433) |
| ZStack | Y | Y | Y | Y | Y | Y | |
| Group | Y | Y | Y | Y | Y | Y | |
| ForEach | Y | Y | Y | Y | Y | Y | Identifiable, keyPath, Range |
| List | Y | Y | Y | Y | Y | Y | Content-based; no selection yet. Takes the space offered (Web: #149). Lazy rows (built as they scroll into view, with `onAppear`/`onDisappear` per row): GTK and Win32 (#287; on Win32 a `Section` is one row, and rows inserted above the visible ones move them down: the scroll offset stays, as in SwiftUI); Web/Android build every row |
| ScrollView | Y | Y | Y | Y | Y | Y | Axis OptionSet; Web: CSS overflow. Win32 scrolls along `.horizontal` too: a horizontal scroll bar, Shift+wheel and the tilt wheel (the plain wheel over a horizontal-only ScrollView), and the offset kept across rebuilds; it used to scroll vertically only. Web sizing, as in SwiftUI: expands along its scroll axes; across them it hugs narrow content and takes the offered space when its content expands (a LazyVStack/LazyVGrid, `.frame(maxWidth: .infinity)`) (#308). Web limit: with several children directly inside (e.g. a `ForEach` of `Color`) it still hugs, where SwiftUI fills. Win32: non-virtual content taller or wider than 32,767 px scrolls in full: layout positions are kept apart from the 16-bit window positions Windows allows, and large containers are shifted in 8,192 px steps (#292, #435). Win32 tracks logical sizes beyond the native 65,535 px window limit, so non-virtual content remains reachable on both axes (#436) |
| ScrollViewReader | Y | Y | Y | Y | Y | ~ | `scrollTo(_:anchor:)` finds an `.id()` or a `ForEach` element in the reader's content. GTK, Win32 and Web, as measured in SwiftUI (#703-#705): with an anchor, that point of the view meets the same point of the visible area; without one it moves only as far as needed; only the innermost scroll view moves. GTK and Win32 also reach rows of a lazy stack, grid or `List` that aren't built yet, by their `ForEach` element id (#287; an `.id(_:)` inside a row only while the row is built). Limits: GTK may briefly show another place on the way with very uneven lazy rows; Win32 places a lazy grid's whole line of cells, and a lazy stack in a two-axis ScrollView moves only along its own axis; Web is off inside a `.rotationEffect`. Android: shows the content; `scrollTo` does nothing yet |
| LinearGradient | Y | Y | Y | Y | Y | Y | GTK4: CSS linear-gradient; Web: CSS, takes the space offered (#153); Win32: D2D linear gradient brush, startPoint to endPoint of the bounds; over a view, translucent stops let it show through with layered child windows (subsystem 6.2), otherwise they blend with the background; Android: a `Canvas` filled with it |
| RadialGradient | Y | Y | Y | Y | Y | - | GTK4: CSS radial-gradient; Web: CSS (radii ignored), takes the space offered (#153); Win32: D2D radial gradient brush, stops from startRadius to endRadius |
| AnyView | Y | Y | Y | Y | Y | Y | |
| EmptyView | Y | Y | Y | Y | Y | Y | |
| NavigationStack | Y | Y | Y | Y | Y | Y | GtkStack / Win32 HWND stack / DOM stack |
| NavigationLink | Y | Y | Y | Y | Y | Y | String and custom ViewBuilder labels |
| SecureField | Y | Y | Y | Y | Y | Y | GTK: PasswordEntry; Win32: EDIT+ES_PASSWORD; Web: password input |
| TextEditor | Y | Y | Y | Y | Y | Y | GTK: TextView+ScrolledWindow; Win32: EDIT+ES_MULTILINE; Web: textarea |
| ProgressView | Y | Y | Y | Y | Y | Y | GTK: GtkProgressBar; Win32: msctls_progress32; Web: progress element |
| Stepper | Y | Y | Y | Y | Y | - | Label and −/+ only, no value readout (as in SwiftUI); the button that can't move the value is disabled at a range end. GTK: linked buttons; Win32: native BUTTONs; Web: buttons. `format:` initializers not yet (RFC `docs/proposals/stepper-value-display.md`) |
| Label | Y | Y | Y | Y | Y | Y | Icon + text; the icon is a Material Symbols glyph on GTK4/Win32/Web/Android |
| Link | Y | Y | Y | Y | Y | - | GTK: LinkButton; Win32: ShellExecuteW; Web: anchor tag |
| TabView | Y | Y | Y | Y | Y | - | GTK: Stack+Switcher; Win32: button bar; Web: tab bar+panels. Win32: only the selected tab's views appear, and switching tabs runs `onDisappear`/`onAppear` (#290) |
| Grid | Y | Y | Y | Y | Y | Y | Each column as wide as its widest cell; default spacing 8 pt (#250, #257); a child that isn't a GridRow spans every column (#261). GTK: shared core layout or GtkGrid; Win32: cells placed by column; Web: CSS grid with `auto` tracks; Android: Compose grid layout (#260) |
| GridRow | Y | Y | Y | Y | Y | Y | MultiChildView, .gridCellColumns() span; outside a Grid, acts like a Group (#261) |
| DisclosureGroup | Y | Y | Y | Y | Y | - | GTK: GtkExpander; Win32: toggle+show/hide; Web: details/summary. Custom label support. |
| OutlineGroup | Y | Y | Y | Y | - | - | Hierarchical list view. GTK: recursive GtkExpander tree. Win32: a scrolling tree of rows with disclosure glyphs (`Win32OutlineTree`), expansion kept across rebuilds. |
| Form | Y | Y | Y | Y | Y | - | GTK: styled GtkBox; Win32: VStack+padding; Web: styled div |
| Section | Y | Y | Y | Y | Y | ~ | Header and footer as strings or views (`Section { } header: { } footer: { }`, `Section { } footer: { }`). GTK: header (a view, or bold Pango text), footer below the content (a view, or small dimmed text), each part at its own view path; Win32: header+divider, footer below the content, views or strings; Web: header above and footer below the content, views or strings, each part at its own view path. Android: header, content and footer below each other, as one child of its container |
| LazyVStack | Y | Y | Y | Y | Y | ~ | GTK: virtualized; Win32: virtualized inside a vertical ScrollView (#287), eager elsewhere; a `Section` in it splits into header, item and footer rows, so a long section stays lazy (core, #287; `pinnedViews` not applied yet), and keeps its visible rows in place when items are inserted or removed above them, as SwiftUI does; Web: non-virtualized. SwiftUI init `(alignment:spacing:pinnedViews:) { ForEach }` (#296): alignment/spacing applied on GTK, Win32 and Web; pinnedViews accepted, not applied. Android: every row is built; as wide as its widest row |
| LazyHStack | Y | Y | Y | Y | Y | ~ | GTK: horizontal; Web: non-virtualized; Win32: virtualized in a horizontal `ScrollView` (items built as they scroll into view, state kept by identity, as LazyVStack; #287), eager elsewhere. SwiftUI init (#296): alignment/spacing applied on GTK, Win32 and Web. Android: every row is built |
| LazyVGrid | Y | Y | Y | Y | Y | ~ | GTK: GtkGridView, virtualized; Win32: own grid layout, virtualized a line of cells at a time inside a vertical ScrollView (#287), eager elsewhere; Web: CSS grid, non-virtualized. SwiftUI init `(columns:alignment:spacing:pinnedViews:) { ForEach }` and `GridItem` sizes `.fixed(_:)` / `.flexible(minimum:maximum:)` / `.adaptive(minimum:maximum:)` (#296): sizes, `GridItem` spacing/alignment and the grid's alignment/spacing applied on GTK, Win32 and Web. Limits: GTK columns are equal width with one column gap (the first `GridItem`'s), capped cells don't shrink the grid, and GTK sets the adaptive column count; Web supports one `.adaptive` item per grid, and with an adaptive item mixed with others a cell's column alignment isn't applied; `pinnedViews` accepted, not applied. GTK prints a harmless cell-size warning on the console for grids with more than one column and non-zero spacing; it comes from a GTK bug (GtkGridView leaves column spacing out of its minimum width) and the final layout is correct. Android: as many columns as `GridItem`s (an adaptive one counts as those that fit 360 dp); their sizes and alignments aren't applied; every cell is built |
| LazyHGrid | Y | Y | Y | Y | Y | ~ | GTK: horizontal GtkGridView; Win32: own grid layout, virtualized a column at a time in a horizontal `ScrollView` (#287); Web: CSS grid. SwiftUI init `(rows:alignment:spacing:pinnedViews:) { ForEach }` (#296); fills a column at a time; sizes, spacing and alignment applied on GTK, Win32 and Web, with the same limits as LazyVGrid. Android: as LazyVGrid, with rows |
| Picker | Y | Y | Y | Y | Y | Y | GTK: dropdown/segmented; Win32: ComboBox; Web: select; Android: a button with a menu, or Material segments |
| DatePicker | Y | Y | Y | Y | Y | - | GTK: GtkCalendar; Win32: SysDateTimePick32; Web: date input |
| GeometryReader | Y | Y | Y | Y | Y | Y | GTK: map+tick; Win32: parent rect; Web: ResizeObserver (real size since #149); Android: Compose measures, then Swift sends the content |
| ViewThatFits | Y | Y | Y | Y | ~ | ~ | Batch A fallback on Web: initial-mount first-fit selection with fallback-to-last, but no resize reevaluation yet. GTK: GtkStack + tick-driven remeasurement; Win32: WM_SIZE remeasurement. Android: always the first candidate |
| Menu | Y | Y | Y | Y | Y | - | SwiftUI-shaped generic `Menu<Label,Content>`. GTK4: GtkMenuButton (view label) + popover (view items); Win32: native popup (TrackPopupMenu) built from the content views, text-only items; Web: button trigger + dropdown of the rendered items |
| ConfirmationDialog | Y | Y | Y | Y | Y | - | GTK: vertical modal; Win32: task dialog; Web: inline overlay |
| Canvas | Y | Y | Y | ~ | Y | Y | GTK: Cairo; Win32: D2D subset; Web: Canvas 2D API; Android: recorded in the core, played back in Compose. `Canvas { context, size in }` takes the space offered on Web (#149); fill/stroke consume the path on every backend (Web: #150). `.linearGradient` and `.conicGradient` shading, as in SwiftUI. No repeating, mirrored or radial ones |
| Circle | Y | Y | Y | Y | Y | Y | Shape protocol + path(in:); GTK: Cairo; Win32: D2D; Web: SVG |
| Rectangle | Y | Y | Y | Y | Y | Y | GTK4: Cairo; Win32: D2D; Web: SVG |
| RoundedRectangle | Y | Y | Y | Y | Y | Y | cornerRadius + RoundedCornerStyle; GTK4: Cairo; Win32: D2D; Web: SVG |
| Capsule | Y | Y | Y | Y | Y | Y | GTK4: Cairo; Win32: D2D; Web: SVG |
| Ellipse | Y | Y | Y | Y | Y | Y | GTK4: Cairo; Win32: D2D; Web: SVG |
| TimelineView | Y | Y | Y | ~ | ~ | ~ | Core types, the four schedules and the entry logic. GTK4: a host of its own, which alone updates at each entry, from GTK's frame clock for `.animation` and a timer for other schedules. Updates stop while the view is hidden; in a minimized window only those of `.animation` do. Win32, Web and Android render the content once, at the current entry (a static frame), and again only when a parent rebuilds. Backend phases: RFC `docs/proposals/timeline-view.md` |
| Map | Y | - | - | - | - | - | No core type defined; needs external map library |

## Modifiers
<!-- Parity: Examples/Parity/Modifiers, Gestures, Animation -->

| Modifier | SwiftUI | Core | GTK4 | Win32 | Web | Android | Notes |
|----------|---------|------|------|-------|-----|---------|-------|
| .padding() | Y | Y | Y | Y | Y | Y | Edge-specific variants |
| .frame() | Y | Y | Y | Y | Y | Y | width/height/min/max |
| .foregroundColor() | Y | Y | Y | Y | Y | Y | |
| .foregroundStyle() | Y | Y | Y | Y | Y | Y | Color only (no gradients) |
| .tint() | Y | ~ | ~ | ~ | - | - | `Color?` only, kept in the environment. Colors the bar of a `ProgressView`; other controls ignore it. Win32: a tinted bar is drawn without its visual style, and a translucent tint is blended with the track's color. Web and Android don't read it yet |
| .background() | Y | Y | Y | Y | Y | Y | Color, arbitrary view, and `in:` shape overloads |
| .font() | Y | Y | Y | Y | Y | Y | Preset + custom |
| .border() | Y | Y | Y | Y | Y | Y | |
| .opacity() | Y | Y | Y | Y | Y | Y | Win32: content drawn with Direct2D fades on its surface; other content, native controls included, fades as a layered child window (needs the executable linked at subsystem 6.2, see docs/porting/platform-notes.md; otherwise shown unfaded) |
| .offset() | Y | Y | Y | Y | Y | Y | CSS transform on GTK4; Win32: the slot keeps the content's size and the content draws from a lifted window moved by the offset (docs/proposals/win32-visual-overflow.md), so it isn't clipped, and slides under an animation; it draws above its siblings |
| .scaleEffect() | Y | Y | Y | ~ | Y | Y | Win32: scales content drawn on a D2D surface (Text, Color, shapes, and `.padding`/`.background`/`.foregroundColor`/`.font`/`.opacity` over them) with a transform about the center, keeping the unscaled size in layout and drawing past it through a lifted layer (docs/proposals/win32-visual-overflow.md); native controls (with layered child windows) stay live in a nearly invisible window and are drawn scaled from `WM_PRINT` snapshots, clicks on the drawing reaching them |
| .animation() | Y | Y | ~ | ~ | Y | ~ | GTK4 uses a frame clock for four effects with `withAnimation`. The value argument alone does not trigger interpolation. Win32: `.offset`, and `.opacity`/`.scaleEffect`/`.rotationEffect`/`.blur` radius on content drawn with Direct2D, animating from the value they had in the last pass, a stack of opacity/scale/rotation animating as one; Web: CSS transition with two-phase rebuild; Android renders the content directly without interpolating the change. |
| .imageScale() | Y | Y | Y | Y | Y | Y | Win32: sizes symbol images, Material Symbols glyphs and stock icons alike (small < medium < large). Small and large are 0.8 and 1.3 of medium (16 / 20 / 26), close to SwiftUI's 0.79 / 1.28 (#428). Core: a `View` modifier setting `\.imageScale` for the images below, as in SwiftUI; an image's own `.imageScale` wins. Web sizes Material Symbols relative to the current font (#426). |
| .onTapGesture() | Y | Y | Y | Y | Y | Y | count parameter. Android: a single tap waits for a second one only if a double tap is asked for |
| .onLongPressGesture() | Y | Y | Y | Y | Y | Y | minimumDuration |
| .onDrag() | Y | Y | Y | Y | Y | Y | Android: a drag of 10 points or less goes before a scroll view around it, a longer one after |
| .gesture() | Y | ~ | Y | Y | Y | Y | Takes a `DragGesture` only (`minimumDistance`, `onChanged`, `onEnded`); no `Gesture` protocol, `.updating` or combined gestures. As measured in SwiftUI: begins with the press at distance 0, goes on through redraws, leaves a click to a button or tap inside. GTK4: not tried by touch |
| .contentShape() | Y | ~ | ~ | ~ | ~ | ~ | `Rectangle` only. It changes nothing: a view's whole rectangle reacts to gestures anyway, where in SwiftUI the empty parts of a stack don't |
| .disabled() | Y | Y | ~ | Y | ~ | Y | Batch A on GTK/Win32/Web: inherited `isEnabled` environment; main interactive controls disabled. Web fallback: priority controls covered, but non-priority controls like Link/Menu remain enabled. Android: buttons, navigation links, pickers, fields, toggles and sliders. Taps, long presses and drags inside it stop too on Win32, Web and Android; not yet on GTK |
| .environmentObject() | Y | Y | Y | Y | Y | Y | |
| .environment() | Y | Y | Y | Y | Y | Y | |
| .navigationTitle() | Y | Y | Y | Y | Y | ~ | |
| .navigationDestination() | Y | Y | Y | Y | Y | Y | Type-based registry |
| .focused() | Y | Y | Y | Y | Y | Y | Focus changes from code and from the user (click, Tab, blur) reach the view on GTK4, Win32 and Web (#276); a rebuild keeps the focused field's state. After a rebuild, Win32 and GTK4 give the focus back to the control of the same view (each text field also gets its selection back), or to none when it's gone, as on macOS (#291); Web still matches by position. Web: DOM focus/blur |
| .modifier() | Y | Y | Y | Y | Y | Y | Custom ViewModifier |
| withAnimation() | Y | Y | Y | Y | Y | ~ | GTK4 interpolates opacity, offset, scale and rotation. Win32 and Web support selected transitions. Android applies the state change without animation. |
| .clipShape() | Y | Y | Y | Y | Y | Y | GTK: CSS border-radius + overflow; Win32: SetWindowRgn, made again on every resize; Web: CSS clip-path. Custom shapes: GTK, Win32 and Web clip to the path, also after a resize; GTK needs 4.14 when building (a rectangle before that), and clipped-away parts inside the view still take clicks. Android describes supported shapes for Compose |
| .clipped() | Y | Y | Y | Y | Y | - | GTK/Web: overflow hidden; Win32: CreateRectRgn |
| .hidden() | Y | Y | Y | Y | Y | Y | GTK: wrapper with opacity 0 + interaction disabled (layout preserved); Win32: ShowWindow(SW_HIDE) (layout preservation observed but not explicitly guaranteed); Web: visibility hidden + pointer-events none. Android: measured but not placed |
| .blur() | Y | Y | Y | ~ | Y | - | GTK/Web: CSS filter blur; Win32: content drawn with Direct2D (Text, Color, Divider, `.padding`/`.background`/`.foregroundColor`/`.font` and the effects over them, and a fixed centered `.frame(width:height:)` around them) is blurred on the CPU and spreads 3 radii past its bounds (with layered child windows, subsystem 6.2: drawn with alpha into a see-through halo window, so views beside it show through; otherwise over a copy of the background in a lifted layer, docs/proposals/win32-visual-overflow.md), clicks in the spread passing through, and a changed radius animates; native controls and other content (with layered child windows) stay live in a nearly invisible window and are drawn blurred from `WM_PRINT` snapshots refreshed when they repaint, otherwise shown unblurred |
| .cornerRadius() | Y | Y | Y | Y | Y | - | GTK/Web: CSS; Win32: SetWindowRgn rounded region |
| .shadow() | Y | Y | Y | Y | Y | Y | Offsets default to 0 (centered), as in SwiftUI. The radius is the blur's standard deviation (σ), as measured on macOS; every backend matches within about 10%. GTK/Web: CSS `box-shadow` with a blur of 2 × radius (a CSS blur length is 2σ); GTK draws it past the view with no margin, so layout is unchanged, as in SwiftUI (#395); Win32: the shadow color Gaussian-blurred (sigma = radius) and moved by the offset, drawn past the view through a lifted layer (docs/proposals/win32-visual-overflow.md), so layout is unchanged; with layered child windows (subsystem 6.2) the shadow is a per-pixel see-through halo window, so views beside it show through it, otherwise neighbors' windows are left out of the halo; follows the bounds, not the shape. Android: of what the view draws, blurred, from version 12 (API 31); none before |
| .lineLimit() | Y | Y | Y | Y | Y | - | GTK: GtkLabel wrap/lines; Win32: wraps by height for width (#342), caps lines; Web: -webkit-line-clamp |
| .truncationMode() | Y | Y | Y | ~ | Y | - | GTK: Pango ellipsize (all 3 modes); Win32: SS_ENDELLIPSIS/PATHELLIPSIS (head→tail fallback); Web: text-overflow ellipsis; `.middle` cuts single-line text in the middle (#130), multi-line text at the end |
| .textSelection() | Y | Y | Y | Y | ~ | ~ | GTK4: gtk_label_set_selectable on subtree labels; Win32: through the environment, each Text below is a read-only multi-line Edit (mouse selection, Ctrl+C, Copy menu; `.truncationMode` and `.lineSpacing` don't apply to it); Web/Android: body pass-through (deferred) |
| .lineSpacing() | Y | Y | Y | Y | Y | - | GTK/Web: CSS line-height; Win32: through the environment (`\.lineSpacing`, core); a wrapped label paints its spaced lines itself |
| .multilineTextAlignment() | Y | Y | Y | Y | Y | Y | GTK: justify + xalign; Win32: SS_LEFT/CENTER/RIGHT; Web: text-align; Android: also in text fields |
| .rotationEffect() | Y | Y | Y | Y | Y | - | GTK/Web: CSS transform; Win32: D2D SetTransform for content drawn with Direct2D, keeping the unrotated size in layout and drawing past it through a lifted layer, and animating a changed angle; native controls (with layered child windows) are drawn rotated from `WM_PRINT` snapshots and stay usable, clicks on the drawing reaching them |
| .overlay() | Y | Y | Y | Y | Y | Y | GTK: GtkOverlay; Win32: container; Web: absolute positioning |
| .sheet() | Y | Y | Y | Y | Y | Y | Batch A: `isPresented`, `item`, and `onDismiss` families on GTK/Win32/Web. GTK: modal window; Win32: popup; Web: modal overlay. Android: ModalBottomSheet. |
| .alert() | Y | ~ | ~ | ~ | ~ | ~ | Batch B: title + `isPresented` + actions/message + error families via simplified `AlertButton[]` + `String` API. The view-builder forms (`actions:` / `message:`, also with `presenting:`) are built in core into that API: each `Button`'s title, role and action, and the message's `Text`s, so every backend shows them. A `TextField` or `SecureField` in `actions` becomes one of `AlertModifierView.textFields`, shown by GTK4 only so far (entries above the buttons); Win32, Web and Android leave them out. Other views in `actions` are left out. GTK: modal dialog; Win32: task dialog; Web: modal overlay; all three with the buttons and the Return and Escape keys as SwiftUI has them (core's `DialogButtons`). Without a cancel button the dialog stays open on Escape, and a window's close button does what Escape does. Win32 defaults to Cancel when a default is required and no other button qualifies. Android uses supplied buttons or OK. Outside dismissal clears the binding without running a cancel action. |
| .confirmationDialog() | Y | Y | ~ | ~ | ~ | - | Batch D fallback on GTK/Win32/Web: `titleVisibility == .hidden`, `message`, and `dismissalConfirmationDialog(_:shouldPresent:actions:)` are supported; `.automatic` currently behaves like `.visible`. The view-builder forms are built into the `AlertButton[]` API in core, as for `.alert()`. `dismissalConfirmationDialog` now intercepts user-triggered sheet dismiss for `sheet(isPresented:)` and `sheet(item:)`; broader presenter interception remains deferred. GTK: vertical modal; Win32: task dialog; Web: modal overlay; the buttons and keys of `DialogButtons`, as `.alert()`. |
| .onAppear() | Y | Y | Y | Y | ~ | Y | GTK4 uses map. Win32, Android and Web track new identities in a host pass (#173). Web schedules the action on the next frame, or runs it on each render outside a pass. |
| .onDisappear() | Y | Y | Y | Y | ~ | Y | GTK4 uses unmap. Win32, Android and Web track identities removed from a host pass (#173). Web misses removal outside a pass, including closure-pushed pages. |
| .searchable() | Y | Y | ~ | ~ | ~ | - | Batch E fallback on GTK/Win32/Web: search field above content; placement stored but not differentiated yet; tokens and editableTokens render as display-only chips; suggestions render as simple rows with click-to-complete behavior, including core-filtered `searchSuggestions(_:for:)`; scopes render as simple mutually exclusive controls. Search UI is hidden when `isPresented == false`. |
| .toolbar() | Y | Y | Y | Y | Y | - | Batch B fallback on GTK/Win32/Web: `toolbar(_:for:)` and `toolbar(removing:)` are supported for the active navigation/header toolbar surface; target handling is narrower than SwiftUI. GTK: header bar; Win32: nav header; Web: header right area. Placements `.automatic`, `.navigation`, `.primaryAction`, `.confirmationAction`, `.cancellationAction`, `.destructiveAction` and `ToolbarItemGroup` are in core; GTK4 and Win32 put an item at the bar edge of its placement (`ToolbarItemPlacement.barEdge`: navigation and cancellation lead). `.principal` is missing. |
| .gridCellColumns() | Y | Y | Y | Y | Y | Y | Grid spans use column counts. Web uses CSS grid. Android passes gridColumns to Compose. |
| .buttonStyle() | Y | Y | Y | Y | Y | Y | Environment-based: automatic, plain, bordered, borderedProminent, borderless. |
| .toggleStyle() | Y | Y | Y | Y | Y | - | Environment-based: automatic, checkbox, switch. GTK: GtkSwitch |
| .textFieldStyle() | Y | Y | Y | Y | Y | Y | Environment-based: automatic, plain, roundedBorder. Android: `.plain`; the others look alike |
| .onChange() | Y | Y | Y | Y | Y | Y | GTK4, Win32 and Web track previous values by identity during host passes. Android too. |
| .contextMenu() | Y | Y | Y | Y | Y | - | GTK: GtkPopoverMenu (right-click); Win32: TrackPopupMenu (WM_RBUTTONUP); Web: CSS overlay (contextmenu event, submenus omitted) |
| .menuStyle() | Y | Y | Y | Y | ~ | ~ | `.automatic`/`.borderlessButton` environment value; GTK4: menu-button has-frame; Win32: read by the menu trigger |
| .popover() | Y | Y | Y | Y | Y | - | GTK: GtkPopover; Win32: popup window; Web: absolute overlay (dismiss listener leaks on non-click dismiss paths) |
| .interactiveDismissDisabled() | Y | Y | Y | Y | Y | - | The first one in the presented content decides, as in SwiftUI. GTK4: Escape and the window's close button on sheets and covers, Escape and a click outside on popovers; Win32: the same as GTK4; Web: Escape, a click outside a popover and the sheet's Close button. Android: body pass-through, so the user can still close the presentation |
| .fullScreenCover() | Y | Y | Y | Y | Y | - | GTK4: fullscreen modal window; Win32: WS_POPUP + WS_EX_TOPMOST + Escape hook; Web: fixed overlay. Android: no renderer |
| .position() | Y | Y | Y | Y | Y | - | GTK: GtkFixed; Win32: SetWindowPos; Web: CSS absolute positioning |
| .layoutPriority() | Y | Y | Y | Y | Y | ~ | GTK4 and Win32 use priority when distributing stack space. Web weights flexible children. Android shrinks lower priorities first in overflowing rows (#252). |
| .fixedSize() | Y | Y | Y | ~ | Y | ~ | GTK4 requests natural sizes. Web prevents flex shrinking. Win32 prevents horizontal text wrapping. Android preserves ideal row width. Win32 and Android have limited vertical support. |
| .id() | Y | Y | Y | Y | Y | ~ | Explicit identity and a scroll target within the surrounding reader (#599). Android uses identity for state but cannot scroll to the ID. |
| .tag() | Y | Y | Y | Y | Y | - | Thread-local tag propagation for selection controls |
| .onSubmit() | Y | Y | Y | Y | Y | Y | Environment-based SubmitAction. GTK4: activate signal; Win32: VK_RETURN subclass; Web: keydown Enter; Android: the keyboard's action and Return. TextField + SecureField wired, TextEditor excluded |
| .onExitCommand() | Y | Y | Y | Y | Y | ~ | GTK4/Win32: Escape via the window KeyboardShortcutRegistry (GTK4: the innermost one around the focus first; Win32: dispatched at the message pump, whichever control has focus; innermost wins); Web: Escape while something inside the view has focus; Android: body pass-through (deferred) |
| .accessibilityLabel() | Y | Y | Y | Y | ~ | ~ | GTK4: GTK_ACCESSIBLE_PROPERTY_LABEL (a value change forces a rebuild via the `.widgetProperty` descriptor); Win32: accessible name by Dynamic Annotation (`PROPID_ACC_NAME`, read by MSAA and native UI Automation), a changed label rebuilds the host; Web/Android: body pass-through (deferred) |
| .accessibilityIdentifier() | Y | Y | Y | Y | ~ | ~ | Win32: UI Automation AutomationId by Dynamic Annotation (a changed identifier rebuilds the host); GTK4: the widget's accessible ID, set as its GtkBuildable ID (AT-SPI `AccessibleId` on GTK 4.22+; GTK Inspector only before that; a changed identifier rebuilds the host); Web, Android: pass-through, no automation-id wiring yet |
| .bold() | Y | Y | Y | Y | Y | Y | GTK4/Web: CSS font-weight bold; Win32: LOGFONTW FW_BOLD. Android: Compose text style, the inner one of two wins |
| .italic() | Y | Y | Y | Y | Y | Y | GTK4/Web: CSS font-style italic; Win32: LOGFONTW lfItalic. Android: Compose text style, the inner one of two wins |
| .fontWeight() | Y | Y | Y | Y | Y | Y | GTK4/Web: CSS font-weight 100-900; Win32: LOGFONTW lfWeight. Android: Compose text style, the inner one of two wins |
| .underline() | Y | Y | Y | Y | Y | Y | GTK4: Pango underline; Web: CSS underline; Win32: LOGFONTW lfUnderline. Android: Compose text style, the inner one of two wins |
| .strikethrough() | Y | Y | Y | Y | Y | Y | GTK4: Pango strikethrough; Web: CSS line-through; Win32: LOGFONTW lfStrikeOut. Android: Compose text style, the inner one of two wins |
| .textCase() | Y | Y | Y | Y | Y | - | GTK4: string transform (markup no-op); Web: CSS text-transform; Win32: through the environment (`\.textCase`, core), each Text cased before it's measured |
| .aspectRatio() | Y | Y | Y | Y | Y | ~ | GTK4/Web: CSS aspect-ratio + object-fit; Win32: SetWindowPos; Android: only on a resizable `Image` of a file |
| .scaledToFit() | Y | Y | Y | Y | Y | ~ | Convenience for .aspectRatio(nil, contentMode: .fit) |
| .scaledToFill() | Y | Y | Y | Y | Y | ~ | Convenience for .aspectRatio(nil, contentMode: .fill) |
| .pickerStyle() | Y | Y | Y | Y | Y | Y | .automatic (select), .segmented (button row), .palette (alias) |
| .navigationSplitViewColumnWidth() | Y | Y | Y | Y | Y | - | min/ideal/max; Web: pass-through (consumed by NavigationSplitView) |
| .ignoresSafeArea() | Y | Y | Y | ~ | ~ | - | GTK: passthrough; Win32/Web: passthrough pending safe-area model |
| .safeAreaInset() | Y | Y | Y | ~ | ~ | - | GTK: GtkBox reserved-space layout; Win32/Web: reservation with spacing/alignment |
| .safeAreaPadding() | Y | Y | ~ | ~ | ~ | - | Batch A synthetic fallback on GTK/Win32/Web: explicit length uses exact amount; nil length uses synthetic default 16; not measured native safe-area padding. |
| .task() | Y | Y | Y | Y | ~ | Y | Core (#201): starts a `Task` from `onAppear` once per appearance and cancels it from `onDisappear`, so each backend has what its lifecycle gives. Web: a task in a closure-pushed page isn't cancelled (no `onDisappear` there) |

## State & Data
<!-- Parity: Examples/Parity/StateData, Environment, Focus -->

| Feature | SwiftUI | SwiftOpenUI | Notes |
|---------|---------|-------------|-------|
| @State | Y | Y | Thread-safe storage |
| @Binding | Y | Y | .constant() helper; `$value.property` gives a binding to a property (`@dynamicMemberLookup`) |
| @ObservedObject | Y | Y | |
| @StateObject | Y | Y | Lazy creation, survives rebuilds |
| @EnvironmentObject | Y | Y | |
| @Published | Y | Y | Observer-based change notification |
| @Environment | Y | Y | Custom keys supported |
| @FocusState | Y | Y | Bool and enum variants; a change rebuilds the view that reads it, from code or from a platform focus event (#276) |
| @Bindable | Y | Y | Projects writable properties of observable objects as bindings. |
| @Observable | Y | Y | Swift Observation framework, withObservationTracking |
| ObservableObject | Y | Y | Protocol marker |
| OpenWindowAction (env) | Y | ~ | Opens a `Window`, or a new window of a `WindowGroup`, by its id. GTK4 and Win32. The window gets the app's environment, not the opener's. Web: resolves to no-op default. |
| @AppStorage | Y | Y | `UserDefaults` (`.standard` or `store:`), through swift-corelibs-foundation on Linux and Windows, where each write is saved to disk at once. A write rebuilds every view with the same key, in any window. A write straight to `UserDefaults`, not through `@AppStorage`, doesn't. On Web each write is also kept in the browser's `localStorage`, under the app's name, so values survive a reload; only for the standard store, not a `store:` of your own |
| @SceneStorage | Y | - | |
| @FetchRequest | Y | - | Core Data specific |

## Navigation
<!-- Parity: Examples/Parity/Navigation -->

| Feature | SwiftUI | Core | GTK4 | Win32 | Web | Android | Notes |
|---------|---------|------|------|-------|-----|---------|-------|
| NavigationStack | Y | Y | Y | Y | Y | Y | |
| NavigationLink | Y | Y | Y | Y | Y | Y | String and custom ViewBuilder labels |
| NavigationPath | Y | Y | Y | Y | Y | ~ | A bound path drives stack content. GTK4, Win32 and Web recreate pushed pages from path values. Android handles push, pop and back with a host and uses path values as fallback titles. |
| .navigationTitle() | Y | Y | Y | Y | Y | ~ | Header bar / title bar. A page pushed by value shows its destination's title, including one set inside a custom view's `body`; without one, the root page's title, as SwiftUI on macOS (#155). Never the value. Android falls back to path value |
| .navigationDestination() | Y | Y | Y | Y | Y | Y | Type-based |
| NavigateAction (env) | Y | Y | Y | Y | Y | Y | push/pop/popToRoot |
| NavigationSplitView | Y | Y | Y | Y | Y | - | GTK: GtkPaned; Win32: draggable divider; Web: flexbox columns. `preferredCompactColumn:` is accepted but has no effect: no backend collapses to one column |
| .navigationBarItems() | Y | - | - | - | - | - | |

## App Structure
<!-- Parity: Examples/Parity/AppStructure -->

| Feature | SwiftUI | SwiftOpenUI | Notes |
|---------|---------|-------------|-------|
| App protocol | Y | Y | |
| Scene protocol | Y | Y | |
| Window | Y | Y | Single-instance identified scene; GTK4 + Win32 render it and support openWindow(id:) (`OpenWindowAction`). As in SwiftUI, only the app's first scene opens at launch, or the windows with `.defaultLaunchBehavior(.presented)` instead. Where SwiftUI opens nothing (the first scene is a `MenuBarExtra` or is suppressed), the first `WindowGroup` without an id opens, as nothing else can open it |
| WindowGroup | Y | Y | Title + content, and an optional id: as in SwiftUI, each `openWindow(id:)` opens a new window with its own state (GTK4, Win32). No `WindowGroup(for:)`. Centers its root view on each axis where the view doesn't expand (Win32; GTK4 #137; Web #147) |
| MenuBarExtra | Y | ~ | A tray icon on GTK4 (`StatusNotifierItem` over D-Bus) and Win32 (`Shell_NotifyIconW`), with `.menu` and `.window` styles. The icon is a PNG (`image:`) or a symbol (`systemImage:`). Without a tray at launch (GNOME needs its AppIndicator extension), or if Windows doesn't take the icon, the content opens in a window. On GNOME a click opens the menu in both styles, and a double click shows or hides the `.window` style's window. No `isInserted:`, no label view, and a `Toggle` isn't a checked menu item. Web and Android skip the scene |
| @SceneBuilder | Y | Y | Two-scene overload (TupleScene). Web shows the first WindowGroup; a `Window(id:)` isn't shown at launch, a second WindowGroup is skipped with a warning (#152) |
| @ViewBuilder | Y | Y | Up to 12 children |
| .defaultWindowSize() | Y | ~ | GTK4 + Win32 implemented; maps to native initial size |
| .windowSizeConstraints() | Y | ~ | Win32 min/max; GTK4 min only in first pass |
| .windowSizing() | Y | ~ | GTK4 + Win32: automatic/content/contentFixed/explicit size |
| .windowResizeBehavior() | Y | ~ | GTK4 + Win32: automatic/fixed/resizable |
| @main | Y | - | Platform-specific entry points instead |
| DocumentGroup | Y | - | |
| Settings | Y | - | macOS only in SwiftUI |
| Commands / menus | Y | Y | GTK4: GtkPopoverMenuBar; Win32: HMENU. M2.1 |
| @FocusedValue / .focusedValue() | Y | Y | Active-window-scoped state. GTK4 + Win32. M2.1 |
| .keyboardShortcut() | Y | Y | KeyEquivalent + EventModifiers + window-scoped registry. GTK4: GtkEventControllerKey; Win32: ACCEL. M1 |
| .dropDestination(for:) | Y | Y | URL payloads only. GTK4: GtkDropTarget (GDK_TYPE_FILE_LIST); Win32: OLE IDropTarget. M3 |
| Image(systemName:) | Y | ~ | Apple SwiftUI uses native SF Symbols. GTK4, Win32, Web and Android map names to bundled regular and filled Material Symbols. Unknown names draw a placeholder. Font and image scale affect size. See docs/architecture/icon-symbols.md. |
| Image(material:) | N/A (SwiftOpenUI-specific) | ~ | Direct Material Symbols name rendering on non-macOS. API shipped; GTK4 renders glyphs via Pango + SwiftOpenUISymbols font. Win32, Web (#164) and Android render glyphs with the same font. macOS renders placeholder — use `Image(systemName:)` instead. M-Symbols-2 |
| Image(decoded:) | - (use SwiftUI `Image(decorative: cgImage)`) | ~ | In-memory pixel buffer (rgba8/bgra8, straight + premultiplied variants), for runtime-rendered content (PDF pages, generated bitmaps). **GTK4: implemented + runtime-verified** (GdkMemoryTexture → GtkPicture; honors `.resizable()`). Win32/Web/Android: API present but **placeholder glyph** pending a platform pass (Win32: WIC/DIB bitmap; Web: `<canvas>` + ImageData). macOS: not bridged (real SwiftUI has its own CGImage init). |

## Layout System
<!-- Parity: Examples/Parity/ViewsLayout (Alignment, Edge, EdgeInsets, ProposedViewSize) -->

| Feature | SwiftUI | SwiftOpenUI | Notes |
|---------|---------|-------------|-------|
| HorizontalAlignment | Y | Y | leading, center, trailing |
| VerticalAlignment | Y | Y | top, center, bottom |
| Alignment | Y | Y | 9 compound values |
| Edge / Edge.Set | Y | Y | OptionSet |
| EdgeInsets | Y | Y | |
| ProposedViewSize | Y | Y | |
| GeometryReader | Y | Y | Deferred + tick-based resize |
| Layout protocol | Y | - | Custom layout engine |
| AlignmentGuide | Y | - | |

## Summary

Each cell counts rows marked `Y` and shows the percentage of rows in that section. Partial implementations do not count. A blank cell means the section has no backend ratings. Sections overlap, so adding them would count some features twice.

| Category | Rows | Core | GTK4 | Win32 | Web | Android |
|---|---:|---:|---:|---:|---:|---:|
| Views | 54 | 53 (98%) | 53 (98%) | 51 (94%) | 50 (93%) | 32 (59%) |
| Modifiers | 80 | 76 (95%) | 71 (89%) | 67 (84%) | 64 (80%) | 33 (41%) |
| State & Data | 15 | 12 (80%) |  |  |  |  |
| Navigation | 8 | 7 (88%) | 7 (88%) | 7 (88%) | 7 (88%) | 4 (50%) |
| App Structure | 21 | 10 (48%) |  |  |  |  |
| Layout System | 9 | 7 (78%) |  |  |  |  |

The percentages describe selected rows in this matrix. For public declarations and overload families, use the [API tracker](../api/implementation-tracker/README.md).
