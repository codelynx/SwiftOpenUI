# Screenshot Comparison: macOS vs Win32

> **Historical record.** See the [archive index](../index.md) for context and [current documentation](../../index.md) for supported behavior.

Side-by-side comparison of all Showcase and Parity examples.
Screenshots recaptured 2026-10-15 on `develop` @ `401212b` (after the DPI merges #8, #11, #22),
Windows 11 arm64 at 100% display scale (96 DPI), with `screenshots/capture-windows.ps1`
(PrintWindow + DWM crop). LayoutStress is not covered by the capture script; its screenshot is still from March.

Reference: `screenshots/macos/` (real SwiftUI) vs `screenshots/windows/` (SwiftOpenUI Win32 backend)

**What changed since the March pass**
- **Typography.** Plain `Text` now renders in Segoe UI instead of the legacy bitmap System font (#22), so
  text weight and size closely match macOS across every example. The old captures looked uniformly bold.
- **Window size.** Windows open at the shared 800x600 automatic default (`6d7d982`, April) and grow
  to fit taller or wider content, capped at 3/4 of the screen. Short examples gain empty space versus March.

## Showcase Examples

### 1. HelloWorld

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Title bar | "Hello World" | "Hello World" | OK |
| Text content | Centered in window | Centered in window | OK |
| Font | System body | Segoe UI body | OK |
| Overall | Clean minimal | Matches | A |

### 2. Stopwatch

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Dark background | Fills entire window | Fills entire window | OK |
| Timer "00:00.00" | Centered, thin weight | Centered, regular weight | Minor -- font weight |
| Reset / Start buttons | Orange / green | Orange / green, flat | OK |
| Divider | Not visible | Subtle gray line near the bottom | OK |
| Overall | Polished dark UI | Very close match | A- |

### 3. Color Studio

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Color swatch + hex/RGB readout | Correct | Correct | OK |
| RGB sliders | SwiftUI native | D2D custom (blue accent, white thumb) | Good |
| Swatches grid | Centered, evenly spaced | Centered, evenly spaced | OK |
| Lighter/Darker buttons | Rounded bordered | Flat, dark | Minor |
| Section dividers | Not visible | Subtle gray lines | OK |
| Color harmony | Centered columns | Centered columns | OK |
| Overall | Reference quality | Very close match | A- |

### 4. Calculator

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Display "0" | Right-aligned | Right-aligned | OK |
| Button grid 4x5 | Even grid, dark gaps | Even grid, light gaps | Minor |
| Orange operators | /, x, -, +, = | /, x, -, +, = | OK |
| Window sizing | Exact fit | Exact fit (contentFixed) | OK |
| Overall | Reference quality | Close match | A- |

### 5. SimplePaint

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Toolbar (New/Undo/Redo, tool name) | Correct | Correct | OK |
| Tool palette | 5 tools, selected highlighted | 5 tools, selected highlighted | OK |
| Color palette + brush size slider | Correct | Correct | OK |
| Canvas page frame | Bordered page, centered | Bordered page, centered horizontally, top-aligned | Minor |
| Drawing (pencil drag) | Works | Works | OK |
| Overall | Complete | Complete | A- |

## Parity Examples

### 6. ViewsBasic

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Text (plain/bold/colored/large/caption) | Correct | Correct, matching weights | OK |
| Button (string label) | Rounded | D2D rounded | OK |
| Button (custom label) | Faint "Custom label ->" | Faint "Custom label ->" | OK |
| TextField | Full width, system font | Full width, Segoe UI | OK |
| Color swatches | Two rows | Two rows | OK |
| Spacer / Divider sections | Visible | Visible | OK |
| Overall | Complete | Complete | A- |

### 7. ViewsLayout

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| VStack (leading/center/trailing) | 3 aligned columns | 3 aligned columns | OK |
| HStack / ZStack / Group | Correct | Correct | OK |
| ForEach (0/1/2) + +/- buttons | Working | Working | OK |
| Label text on colored boxes | Black | Black | OK |
| AnyView / EmptyView sections | Visible | Visible | OK |
| Overall | Complete | Complete | A |

### 8. ViewsContainers

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Toggle + Value: ON | Correct | Correct | OK |
| Slider + driven bar | Native | D2D custom | Good |
| Image (system) | SF Symbols `star.fill`, `heart.fill`, `gear` | Material Symbols for the same names: star and heart filled, gear outlined, about the same size (recaptured at `6ec3e7f`) | Good |
| ScrollView | Hugs content width | Fills width, content centered (SwiftUI centering) | Open -- ScrollView width |
| List | Rows leading-aligned, inset, separators | Rows leading-aligned, no inset or separators | Minor |
| Overall | Complete | Complete | A- |

### 9. Modifiers

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| .padding() | 3 colored boxes | 3 colored boxes | OK |
| .frame() | "60×30" + "Flex" (100pt) | "60×30" + "Flex" (100px) | OK |
| .foregroundColor() / .foregroundStyle() | Correct | Correct | OK |
| .background() | Yellow/Custom bg | Yellow/Custom bg | OK |
| .font() sizes | All 6 sizes | All 6 sizes | OK |
| .border() ... .modifier() | 6 sections visible | 6 sections visible | OK |
| Overall | All 11 modifiers shown | All 11 shown, all correct | A |

### 10. StateData

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| @State counter / toggle / conditional view | Working | Working | OK |
| @Binding parent/child | Working | Working | OK |
| @StateObject + @Published | Store count + label | Store count + label | OK |
| Title "State & Data" | Ampersand renders | Ampersand renders | OK |
| Overall | All state types working | All state types working | A |

### 11. Navigation

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| NavigationLink | "Go to Alpha/Beta" | "Go to Alpha/Beta" | OK |
| NavigationPath | "Path depth: 0", Push 42/99 | Same | OK |
| Navigation title | Window title bar | In-content header bar | Platform difference |
| Content fills window | Yes | Yes (#11 expansion fix) | OK |
| Overall | Clean navigation demo | Close match | A- |

### 12. Environment

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Custom accent colors | Blue/Red/Green | Blue/Red/Green | OK |
| EnvironmentObject | Theme + font size | Theme + font size | OK |
| Propagation | "Nested child sees accent" | "Nested child sees accent" | OK |
| Overall | Complete | Complete | A |

### 13. Gestures

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Tap / Double-tap / Long press | White text on color | White text on color | OK |
| 1s duration | Correct | Correct | OK |
| Drag | "(not available on macOS)" | "Drag me" + offset + reset | OK -- Win32 has more |
| Overall | Core gestures | All gestures including drag | A |

### 14. Animation

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Fade / Scale / Slide / withAnimation | 4 animations, white labels | 4 animations, white labels | OK |
| Slide / Animated label position | Centered in box | Sits low in box | Minor |
| Toggle / withAnimation buttons | Correct | Correct | OK |
| Overall | 4 animations shown | 4 animations shown | A- |

### 15. Focus

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| @FocusState (Bool) + Focus/Unfocus | Working | Working | OK |
| @FocusState (enum) + Name/Email/Notes/Clear | Working | Working | OK |
| TextFields | Full width, system font | Full width, Segoe UI | OK |
| Overall | Full focus demo | Full focus demo | A- |

### 16. AppStructure

| Aspect | macOS | Win32 | Rating |
|--------|-------|-------|--------|
| Bullet list | 4 bullet items | 4 bullet items | OK |
| @ViewBuilder / conditions / optional | Correct | Correct | OK |
| Numbers 1-6 | Colored row | Colored row | OK |
| Overall | Complete | Complete | A |

## Summary

| Rating | Examples |
|--------|----------|
| A | HelloWorld, ViewsLayout, Modifiers, StateData, Environment, Gestures, AppStructure |
| A- | Stopwatch, ColorStudio, Calculator, SimplePaint, ViewsBasic, ViewsContainers, Navigation, Animation, Focus |

One open issue remains; the A- ratings otherwise reflect the minor differences noted per example.

## DPI Scaling

Verified at 150% (144 DPI) on 2026-10-15 with HelloWorld and ParityNavigation, including a pushed
destination: window default, text, buttons, navigation header and back button all scale, nothing clips.
Evidence: `docs/evidence/win32-default-text-font/`. Not yet checked at 125% or 175%.

## Remaining Open Issues

| # | Issue | Affects | Type | Effort |
|---|-------|---------|------|--------|
| 1 | Vertical ScrollView fills the available width; on macOS it hugs its content width. Backends disagree (macOS/Web hug, GTK4/Win32 fill), so this waits on macOS reference fixtures for the `scrollview-*` layout-parity scenarios before any backend changes | ViewsContainers | Layout | Medium |

## All Fixes Applied

| Fix | Commit | Impact |
|-----|--------|--------|
| `.imageScale(.small)` / `.large` are 0.8 / 1.3 of medium (core `ImageScale` 16 / 20 / 26), as in SwiftUI (#428) | `8276a59` | Small and large symbols are 2–5 px larger at large fonts (a 40 pt star: 32 / 41 / 53 px of ink, against macOS's 34 / 43 / 55); medium is unchanged. Stock icons sized by scale grow with it. Found in the four-platform symbol comparison (`84-symbol-sizes`, finding 4) |
| ParityViewsContainers shows the same SF names on every backend (`star.fill`, `heart.fill`, `gear`) instead of Win32 stock icons | `b39e811` | ParityViewsContainers Image (system): the row matches macOS's icons (before: ⓘ, ⚠ and a shield, labelled as stock icons). The stock-icon fallback still serves SF names the Material map lacks |
| SF `.fill` names draw filled, from a bundled filled Material Symbols font (M-Symbols-3b) | `2ec4271` | ParityViewsContainers: `star.fill` and `heart.fill` are solid, as on macOS (before: outlined on every non-macOS backend). `.font()` keeps a filled symbol filled. Found in the final three-way layout recheck (`76-layout-compare`, N1); GTK4 #420 and Web #421 followed |
| A symbol (`Image(systemName:)`) is sized to its glyph, and `.font(.body)` gives the same symbol as no font | `73ec679` | ParityMaterialSymbols: the glyphs look the same but take their own size (a star 16 × 14 px, before 24 × 24), so rows of symbols and symbols beside text sit as on macOS (14.5 × 14 pt). Under `.font()` symbols are 20/14 larger than before, matching an unstyled symbol. Layout parity: `spacing-text-image` matches macOS |
| A stack's default gap depends on its neighbors, as in SwiftUI: 0 between text-like views in a VStack, 8 otherwise (`defaultStackSpacing` in core) | `5bf4049` | A default-spacing `VStack` of Texts (or symbols, or rows of text) is set like lines of text, 19 px apart, instead of 8 px apart per pair. The parity examples set explicit spacing and don't change. Layout parity: 5 more scenarios match macOS. Measured from the macOS `spacing-*` fixtures (#409) |
| `.subheadline`, `.title2` and `.caption2` are regular weight, as in SwiftUI; only `.headline` is bold | `380f104` | Every parity example: the gray section headers ("VStack", "Toggle", "Slider"…) are regular weight, as on macOS and Web (before: bold only on Windows). Found in the Mac recheck of `76-layout-compare` (R1) |
| A `Text` is sized to its glyphs (GDI's extent in its font), not DirectWrite's measure padded twice | `a728e26` | ParityViewsLayout: the colored A/BB/CCC backgrounds fit their text; the ForEach and LazyVGrid digits are centered in their boxes; "Wide" to "Spacing" is the 20 pt gap; lines are 19 px, not 23, so the whole page is shorter and EmptyView now shows in the first screen (before: every text box was 8 px wider and 4 px taller than its glyphs). Layout parity: 7 more scenarios match the macOS fixtures. Found in the Mac three-way layout comparison (`76-layout-compare`, W1) |
| Slider fills its row; Divider in the light separator color; Stepper label without a gray box | `11bf578` | ParityViewsContainers: the Slider runs to "50" at the row's right edge, as on macOS (before: a fixed 200 pt); "Count: 0" sits on the window background (before: a 240-gray box); dividers in both layout examples are a light line, black at 10% (before: near-black). Found in the Mac three-way layout comparison (`76-layout-compare`) |
| `.shadow` softness checked against macOS: Win32 already matches (σ ≈ radius); Web and GTK4 now blur at 2 × radius (#394, #393) | `7dc04f6` | No Win32 change. Fitted σ for the ParityModifiers Card (radius 4) / orange box (radius 3): macOS 4.0 / 2.6–3.0 pt, Win32 3.6–3.8 / 2.5–2.9 pt; Web and GTK4 were about half that before |
| `.shadow()` offsets default to 0 (core), as in SwiftUI | `6eca68f` | ParityModifiers `.shadow()` row: the Card's gray shadow is even on all four sides, as on macOS (before: 2 pt lower, dark only below, on Win32 and Web). Found in the Mac three-way comparison |
| Scaled and rotated Direct2D views overflow see-through (halo window) | `f5637d6` | ParityModifiers `.scaleEffect()` row: "1.5x" no longer paints a white box over the top border of "Button 1.3x" below it; the rotated labels and green bar blend over their neighbors. Found in the Mac three-way comparison |
| Direct2D controls (Pickers, Slider, Canvas, shapes) draw in native-effect snapshots; no paint loop in hidden windows | `44caaab` | A segmented Picker or Slider under `.scaleEffect`, `.rotationEffect` or `.blur` is drawn instead of blank; covered by `Win32NativeEffectTests` |
| `.scaleEffect` / `.rotationEffect` on native controls, drawn from live snapshots | `b771090` | ParityModifiers `.scaleEffect()` and `.rotationEffect()` rows, new native controls: "Button 1.3x", "Toggle 0.8x", "Button 10°" and a TextField at −8° draw scaled and turned; clicking the turned field and typing updates it (before: native controls ignored both) |
| `.blur` on native controls, drawn from live snapshots | `515f4bb` | ParityModifiers `.blur()` row, new native controls: "Blurred field" (TextField) and "Blurred toggle" draw blurred and stay usable; clicking the field and typing updates the blurred text (before: native controls ignored `.blur`) |
| Blur spreads draw in a see-through halo window | `47dc75c` | ParityModifiers `.blur()` row, screen grab: same blur, its spread now blended over what is beside it instead of over a copy of the background |
| Shadows draw in a see-through halo window (layered child, per-pixel alpha) | `84b0eba` | ParityModifiers `.shadow()` row, screen grab (PrintWindow omits layered children): same soft shadows as #376, now blended over whatever is beside them instead of leaving those views' windows out |
| `.opacity` fades native controls (layered child windows) | `33d506a` | ParityModifiers `.opacity()` row, new native controls: "Button 40%" and "Toggle 40%" draw faded beside a full "Button 100%" (before: native controls ignored `.opacity`) |
| withAnimation's fade and scale start with its offset; an animated offset leaves no trail | `9ddafa8` | ParityAnimation withAnimation row, screen grabs every ~60 ms: "Animated" moves, shrinks and fades together from the first moving frame (before: it moved for ~70 ms at full size and opacity, and a 1 px sliver stayed at its old left edge) |
| An animated `.offset` no longer raises its lifted window over an effect lifted inside it | `8c29885` | ParityAnimation withAnimation row, screen grabs every ~60 ms: "Animated" is in every frame as it fades, shrinks and moves (before: 3 of 27 frames had none) |
| `.shadow` is a soft Gaussian blur in its own color, even on every side; views beside it show through the halo | `1310b1d` | ParityModifiers `.shadow()` row: the orange box's shadow is soft and black, the Card's a gray halo on all four sides, as on macOS (before: a hard-edged gray block, and a Card shadow mostly on the right and bottom). The `.shadow()` heading and divider stay visible over the larger halo |
| `.rotationEffect` angle and `.blur` radius animate from their last value; a rotation folds with the opacity/scale around it | `df121af` | No Parity example changes either under an animation yet; covered by `Win32OffsetAnimationTests` (a 0→90° turn is partway at 200 ms, with room for the diagonal; a 4→0 blur still draws while it sharpens) |
| Stacked `.opacity`/`.scaleEffect` fold into one animated surface | `ec8ddf7` | ParityAnimation, 150 ms after withAnimation: "Animated" is mid-fade as it moves and shrinks (before: already at its end opacity) |
| `.offset` animates; effects animate from their last value, only when it changed | `8c87aa8` | ParityAnimation, 120 ms after Toggle: "Slide" is partway along (before: it jumped); after any toggle, "Fade" and "Scale" stay steady (before #372's labels became surfaces this was hidden; after, every rebuild re-faded them from transparent) |
| Direct2D effects reach padded, colored, styled content (generic drawing state, transform stack) | `5c31073` | ParityAnimation, after each Toggle: "Fade" fades, "Scale" grows 1.5× past its slot, "Animated" fades, shrinks and moves (before: all three ignored the effect, their padded colored labels falling back to native controls) |
| `.scaleEffect` / `.rotationEffect` keep their unscaled size in layout and draw past it (lifted layer) | `296a765` | ParityModifiers: "1.5x" no longer widens its slot and "0.7x" keeps its full one; new `.rotationEffect()` row: the 45° green box draws whole past the 24 pt row (before: its corners were cut off) and the rotated labels keep their unrotated spacing |
| `.shadow` draws outside its slot (lifted layer) instead of growing the view | `0438a46` | ParityModifiers new `.shadow()` row: "Card" and the orange box cast shadows past their bounds, "next to it" keeps the row's 16 pt spacing; the shadow is darkest under the view (it was reversed) |
| `.blur` spreads past the view's bounds (lifted layer) instead of fading inside them | `43b850b` | ParityModifiers `.blur()` row, enlarged: the blue box and "radius 3" fade out past their edges; before, the fade stopped at a hard rectangle |
| `.offset` draws outside its slot (lifted layer) instead of being clipped by it | `08c0453` | ParityModifiers: "Offset(10,5)" shows in full. ParityAnimation, after Toggle: "Slide" moves 60 px right (before: it vanished, clipped away) |
| `.offset` text no longer sits on a gray box; D2D surfaces (`.opacity`, `.scaleEffect`, `.blur`) clear to the background behind them, not white | `1862cad` | ParityModifiers `.offset()` row: the orange text is on white. Still clipped at its wrapper's edge (an offset doesn't draw outside its layout slot yet) |
| `.blur(radius:)` blurs Text, Color and Divider (was a pass-through) | `7bb6db0` | ParityModifiers (now in a ScrollView), `.blur()` row: radius 1 is soft, radius 3 unreadable, a blurred solid Color has soft edges (fades into the background inside its bounds) |
| `.textSelection(.enabled)` text is selectable: a read-only Edit (was a Static) | `de662c9` | ParityCosmeticModifiers: a mouse drag selects part of the path; the text is at the same x as before, about 2 px higher (an Edit draws from the top) |
| Text in LazyVStack rows and LazyVGrid cells wraps to the row's width (was one line, cut off) (#342 phase 4) | `90e7974` | Checked with longer ParityViewsContainers lazy rows: a row wraps onto four lines in its column |
| `.lineSpacing()` spaces wrapped text (was a pass-through): a wrapped label with spacing paints its own lines (#342 phase 3) | `ba0c4b7` | Checked with `.lineSpacing(8)` on the ParityAccessibility caption at 380 px: wider gaps, same font and colors |
| An HStack too narrow for its children squeezes the texts in it (lowest `layoutPriority` first, down to the longest word), which wrap (#342 phase 2) | `9b84bb7` | Checked with a "Note:" + caption row at 380 px: the label keeps its width, the caption wraps onto three lines |
| Text wraps to the width it gets (was one line, cut off): height for width in stacks, frames, padding and ScrollView content; `.lineLimit(n)` caps lines (#342 phase 1) | `1ae8dc8` | ParityAccessibility at 380 px: both long captions wrap onto two lines and push the rows below down |
| LinearGradient/RadialGradient drawn with D2D gradient brushes (were the first color only); `.clipShape` region follows resizes (was cut at the creation size) | `4ee9e7d` | GradientDemo (not in the capture set): all three gradients match macOS, the rounded one spans the full width |
| Bounded expansion for finite maxWidth/maxHeight frames | `bfb6862` | Modifiers A- -> A |
| D2D views (Divider) clear to the inherited background, not white | `b3fcf03` | Stopwatch/ColorStudio dividers subtle on dark backgrounds |
| SimplePaint: border the non-macOS canvas (example only had it on macOS) | `4a161bd` | SimplePaint B+ -> A- |
| List rows leading-aligned | `6c75b5e` | ViewsContainers B+ -> A- |
| Outer .foregroundColor() reaches text through .background()/ZStack; innermost color wins | `7b399b8` | Gestures B+ -> A, Animation B+ -> A-; also fixes label colors in ViewsLayout, Modifiers, Navigation |
| Automatic window grows to fit content | `a557817` | ViewsBasic B+ -> A-, ViewsLayout A- -> A, Modifiers B+ -> A- |
| TextField/SecureField/TextEditor/search field font + TextField width | `d26f7bb` | Focus B+ -> A-, ViewsBasic B -> B+ |
| Default Segoe UI font for plain Text (#22) | `83c32bd` | Typography matches macOS everywhere; "×" glyph renders (Modifiers "D0x30" fixed) |
| Navigation expansion + header DPI (#11) | `fd4d1e3`..`c646d8e` | Navigation content fills the window; header scales at 125-175% |
| DPI-scaled text, D2D, symbols, window default (#8) | `dc482d8`, `9181cd8`, `6ca8904` | Correct sizing at 150% |
| HelloWorld centering | before `9896fa8` | HelloWorld B -> A |
| OffsetView (0,0) orphan | `39ef76c` | Animation B- -> A- |
| ComCtl32 v6 visual styles | `c795721` | Focus B -> A- |
| ZStack HOLLOW_BRUSH | `dad6bb6` | ViewsLayout B+ -> A |
| D2D custom slider | `62e572c` | All slider examples improved |
| Shared layout migration | `a393333` | FrameView/VStack/HStack/ZStack on shared helpers |
| SS_NOPREFIX for & rendering | `f0b42ec` | StateData A- -> A |
| Win32 stock icons | `d5aa146` | ViewsContainers B+ -> A- |
| Navigation title extraction | `3e4c5b0` | Navigation B+ -> A- |
| Window sizing for explicit sizes | `3e4c5b0` | Calculator gutters fixed |
| FrameView expand propagation | `cded1d1` | Calculator right-align fixed |
| Slider background inheritance | `62e572c` | ColorMixer slider blends |
| ForegroundColor WM_CTLCOLORSTATIC | session fix | Stopwatch buttons visible |
| Phase 6 dependency tracking | `d2b52d5` | Aligned with GTK4/Web |
| Phase 7 input-equality | `d25c1d1` | Aligned with GTK4/Web |
| Slot validation | `785990b` | Aligned with GTK4/Web |
| Shadow-free screenshots | `db47b65` | Clean captures via PrintWindow |

Rating drops in the October pass came from closer side-by-side checking and the then-fixed 800x600 window
(since fixed), not from rendering regressions. The March captures were content-sized, so alignment gaps weren't visible then.

## Platform Differences (Expected)

These are inherent Win32 vs SwiftUI differences, not bugs:
- Button style: D2D flat buttons with rounded corners (close to SwiftUI but not identical)
- Font weight: .thin weight not available in Win32 text pipeline
- Slider: D2D custom slider is close but not identical to SwiftUI native
- Scroll bars: a ScrollView's native scroll bar takes its own strip at the side and draws its own track, so a `.background` on the ScrollView stops at it; macOS's overlay scroll bars float over the content
- Navigation title: drawn as an in-content header bar rather than in the window title bar
- Window chrome: Win32 title bar vs macOS traffic lights
