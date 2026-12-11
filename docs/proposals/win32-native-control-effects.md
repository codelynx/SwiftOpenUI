# Win32: effects on native controls

Status: phases 0–3 done (2026-12-10). Owner: Win32 backend.

Phase 2 as built, for shadows: the content draws from a lifted layer at its own size, and the shadow from a halo. The halo is a per-pixel alpha window (`UpdateLayeredWindow`) just below the lifted window (`Win32LiftHalo`). A spike confirmed three things:
- per-pixel alpha works on child windows;
- a neighbor shows through (red under 50% black reads (127, 0, 0));
- a layered window's own children don't draw, which is why the halo is a separate window.

`PrintWindow` doesn't capture layered child windows, so captures of halos must be screen grabs. Blur spreads use the halo too. The surface draws the content with alpha, blurs it with a 3-radius margin and pushes it to the halo. The lifted window keeps the slot's size with an empty region: it shows nothing itself, and clicks go to the slot.

The surface doesn't push from `WM_PAINT`. A push repaints the window, which looped. And a child of a layered window inside a hidden parent receives `WM_PAINT` without end. So the surface pushes on creation, on each animation tick and on resize, and only when the drawn values or size changed.

Phase 1 as built: `.opacity` over content not drawn with Direct2D makes the content's own window layered (`win32FadeWindow`), with no wrapper, so layout is unchanged. Nested opacities on one window multiply. The last value is kept by identity and animates on a timer started in the rebuild. Content in a lifted layer fades its lifted window.

## Problem

On Win32, `.opacity`, `.scaleEffect`, `.rotationEffect` and `.blur` work
only on content drawn with Direct2D: Text, Color, Divider and the
modifiers over them. Native controls are left as they are. These include
Button, TextField, SecureField, TextEditor, Toggle, Slider, Stepper,
Picker, DatePicker and ProgressView. So:

| Code | SwiftUI | Win32 now |
|---|---|---|
| `Button("Save").opacity(0.4)` | the button is faded and still works | the button is fully opaque |
| `TextField(...).opacity(fade ? 0 : 1).animation(...)` | the field fades out | it jumps between shown and hidden |
| `Toggle(...).scaleEffect(1.5)` | the toggle draws 1.5× larger | normal size |
| `Form { ... }.blur(radius: 3)` behind a sheet | everything blurs | only the text and colors blur; the controls stay sharp |

A related gap: a shadow's halo and a blur's spread are opaque child
windows. A child window can't be see-through, so the halo paints the
background over the views next to it. #376 works around this for shadows
by leaving the neighbors' windows out of the halo's region. Where a
neighbor overlaps the halo, the shadow is missing instead of being drawn
over it.

## Finding: layered child windows need only a linker flag

Windows 8 added `WS_EX_LAYERED` for child windows. The documentation
says an app turns this on by declaring Windows 8 support in its
manifest. SwiftPM can't embed a manifest here: `lld-link
/MANIFEST:EMBED` needs `mt.exe`, which isn't installed. But a spike
showed that the manifest isn't what Windows checks. It reads the
subsystem version in the executable's PE header:

| Build of the same 12-line program | PE subsystem version | `CreateWindowExW(WS_EX_LAYERED, ... WS_CHILD ...)` |
|---|---|---|
| `swiftc` with MSVC `link.exe` (ARM64 default) | 6.2 | succeeds; `SetLayeredWindowAttributes` works |
| `swiftc -use-ld=lld` (what SwiftPM uses) | 6.0 | fails (returns NULL) |
| `swiftc -use-ld=lld -Xlinker /SUBSYSTEM:CONSOLE,6.02` | 6.2 | succeeds |

The checks:
- None of the three executables has a manifest.
- Each result was the same on three runs.
- The examples are linked at 6.0 today (`ParityAnimation.exe`).
- So is the test bundle, `SwiftOpenUIPackageTests.xctest`: a layered child
  fails to create inside `swift test`.

So setting the subsystem version to 6.02 when linking gives layered
child windows. The examples already share `exampleLinkerSettings` in
`Package.swift`, so the flag goes there, for Windows only. An app that
depends on SwiftOpenUI as a package has to add the same flag itself:
SwiftPM refuses `unsafeFlags` in dependencies.

## Options

**A. Layered child windows.** Give the window that holds an effect's
subtree `WS_EX_LAYERED`:
- **Constant alpha** (`SetLayeredWindowAttributes(LWA_ALPHA)`) fades the
  whole subtree. Native controls stay live: they keep focus, the caret,
  IME and accessibility. An animation changes the alpha on each tick.
  This covers `.opacity` on any content.
- **Per-pixel alpha** (`UpdateLayeredWindow`) could make shadow halos
  and blur spreads truly see-through, replacing #376's region
  workaround. It needs a spike first: Windows 8 allows it on child
  windows, but we haven't tried it with our Direct2D surfaces.

It doesn't help with scale, rotation or blur: those change the pixels
themselves, not only their alpha.

**B. Draw a snapshot.** Render the native subtree into a bitmap
(`PrintWindow` or `WM_PRINT`). Draw the bitmap with the effect, scaled,
rotated or blurred, on a Direct2D surface (the lifted layer that the
Direct2D effects already use), and hide the live controls while the
effect isn't the identity.

Costs:
- The snapshot goes stale whenever a control repaints: hover, the caret,
  a changed value. Each repaint has to be captured again (subclass and
  watch `WM_PAINT`).
- Input. SwiftUI hit-tests through a transform. A snapshot needs clicks
  mapped back through the inverse transform to the hidden controls, and
  keyboard focus can't go to a hidden control. A first version would
  make the subtree non-interactive while it's transformed. SwiftUI's
  behavior differs here, and that has to be documented.

**C. Draw the controls ourselves in Direct2D.** Rejected: it gives up
native behavior, IME, accessibility and the system look, and it's the
largest amount of work by far.

## Recommendation

Do A now, and B only for blur and transforms, after A ships:

0. **Toolchain.**
   - Add `-Xlinker /SUBSYSTEM:CONSOLE,6.02` (Windows only) to
     `exampleLinkerSettings`, and to the test target if SwiftPM applies
     it to the test bundle.
   - At startup, probe once whether layered children work: create a
     hidden one. When they don't, every effect falls back to what it
     does today. An app built without the flag still runs, just as now.
   - Document the flag in `docs/porting/platform-notes.md` and the
     Windows setup guide.
1. **`.opacity` on native subtrees.** When the content isn't drawn with
   Direct2D, wrap it in a layered container with constant alpha.
   - Kept by identity and animated, the same way as the Direct2D
     surfaces.
   - Direct2D content inside keeps its own surface.
   - Nested opacities multiply, so either fold them into one layered
     container (as #374 folds effects into one surface) or nest the
     containers. The spike decides which.
2. **Per-pixel alpha for halos.** If `UpdateLayeredWindow` works on the
   lifted window, shadows and blur spreads draw see-through. #376's
   region code then comes out.
3. **Blur and transforms on native subtrees** (option B). This needs a
   short design of its own, covering the interaction rules and how
   often to capture. Blur behind a modal sheet is the common case.

## Phase 0 results

- `Package.swift`: `win32SubsystemLinkerSettings` (`-Xlinker /SUBSYSTEM:CONSOLE,6.02`, Windows only) on the examples and `Win32RenderTests`. Both now link at 6.2. `Win32LayeredWindowsTests` checks the test bundle's PE header and that a layered child can be created.
- `win32LayeredChildrenSupported` (`Win32LayeredWindows.swift`) probes once with a hidden window.
- Risk spike, on a visible window with real screen pixels and real mouse input:

| Risk | Result |
|---|---|
| Direct2D surface under a layered parent at alpha 128 | blends correctly: blue over white reads (127, 127, 255) |
| Native Button inside, real mouse click | alpha 128 and 255: hit and clicked. Alpha 0: the click passes through. This matches SwiftUI, which doesn't hit-test a view at `.opacity(0)` |
| ClearType | a Static control in a layered child at alpha 255 keeps the same colored subpixel edges as plain text (649 of 857 inked pixels in both) |
| Cost, 100 rows of text each in its own layered child (alpha 160) | create and first paint 140 ms against 125 ms without layering; repainting all of them showed no measurable cost |

Not yet checked: text at partial alpha, and per-pixel alpha (`UpdateLayeredWindow`) on a child window for phase 2.

## Phase 3 spike results

The spike ran on a visible top-level window holding a container with a
push Button and an Edit. It isn't committed.

| Question | Result |
|---|---|
| `PrintWindow` on a control itself | fails (returns false, blank bitmap) |
| `PrintWindow(…, PW_RENDERFULLCONTENT)` on a control | works, but takes 32–47 ms per snapshot: too slow for every frame |
| `PrintWindow` on the container | works in about 0.9 ms, children included |
| `WM_PRINT` (`PRF_CLIENT \| PRF_CHILDREN \| PRF_NONCLIENT \| PRF_ERASEBKGND`) | works on the controls (0.3–1 ms each) and on the container (median 0.86 ms, max 1.45 ms over 20) |
| Hiding the subtree with an empty region | snapshots come out blank, and clicks miss the control: ruled out |
| Hiding it with an alpha-1 layered container | clicks reach the control; snapshots still work; no `WM_PAINT` loop in a visible parent |
| Live state while hidden | text typed into the Edit, and the Button's pressed state (`BM_SETSTATE`), both show in the next snapshot |
| Caret | not drawn by `WM_PRINT`: it would have to be drawn into the snapshot |

**Decision: go for blur.** Blur keeps the control's place, so no click
mapping is needed:
- the native subtree sits in an alpha-1 layered lifted window, which
  keeps it live and clickable while nearly invisible;
- the backend `WM_PRINT`s the lifted window into a bitmap, blurs it and
  pushes it to the halo, as phase 2 does for Direct2D content;
- it refreshes when a child repaints, with a timer as the fallback.
  Snapshots take about 1 ms, so a 30 Hz cap is affordable.

Open points for the implementation:
- **Hidden parent:** a child of a layered window inside a hidden parent
  gets `WM_PAINT` without end (seen in phase 2), so the alpha-1 path
  needs a guard there, or tests with a visible window.
- **Snapshot fidelity:** the spike's controls were unthemed, because the
  test bundle has no comctl32 v6 manifest. Themed snapshots still need
  checking in an app.
- **Caret:** it isn't in the snapshot, so it would have to be drawn in.

**Scale and rotation** need hit-test mapping from the drawn position
back to the control. They stay a separate step after blur.

### Phase 3 as built, for blur

`Win32NativeBlur` (`Win32NativeBlur.swift`):
- The subtree stays in the lifted window, layered at alpha 1.
- Each refresh `WM_PRINT`s it at a 3-radius margin, makes the subtree's
  pixels opaque and the margin transparent, blurs it, and pushes it to
  the halo only if the pixels changed.
- Every window in the subtree requests a refresh on `WM_PAINT`,
  `WM_SETTEXT`, `WM_CHAR`, `BM_SETSTATE`, `BM_SETCHECK` and `WM_SIZE`.
  Requests coalesce into one posted message.
- A changed radius under an animation runs on a 16 ms timer.

How the open points came out:
- **Hidden parent:** native controls in an alpha-1 layered window
  inside the hidden test window showed no paint loop, so no guard was
  needed. The loop seen in phase 2 is specific to a Direct2D surface
  that doesn't draw on `WM_PAINT`.
- **Themed controls:** they snapshot correctly. ParityModifiers'
  blurred TextField and Toggle show the Windows 11 look.
- **Caret:** it isn't drawn into the snapshot. Typing into a blurred
  field works and the blurred text follows it.
- **Idle cost:** a focused blurred field costs about one timer tick of
  CPU in 3 s.

## Transform spike results

The question: when a native control is drawn scaled or rotated, how do
clicks on the drawing reach the real control? Forwarding synthetic mouse
messages breaks capture. A Button captures the mouse on button-down, so
the real release then reaches it with unmapped coordinates.

**Approach tried:** move the real control under the cursor instead. The
control is invisible (alpha 1), so it can be repositioned freely. Then:
- the halo covers the drawing;
- on its `WM_NCHITTEST` it maps the cursor through the inverse
  transform to a point in the control;
- it moves the control's lifted window so that point sits under the
  cursor, and returns `HTTRANSPARENT`;
- the next hit test (the press itself) finds the real control at the
  right local position, so capture, hover and caret placement are all
  native;
- outside the drawing the control's own hit test returns
  `HTTRANSPARENT`, and while it has capture it doesn't move.

Results, with real `SendInput` clicks on a visible window. The spike
isn't committed.

| Case | Result |
|---|---|
| Button drawn at scale 2: clicks near two opposite corners of the drawing | 1 click each |
| Button rotated 30°, and at scale 0.6 rotated 45° | 1 click each, both corners |
| A click on the control's own slot, outside the drawing | no click, correctly |
| Edit drawn at scale 2: a click on a character in the drawing | focuses the Edit; the caret lands at the character under the cursor |
| Cost of moving the lifted window | 0.06–0.36 ms per move |

**Decision: go.** Scale and rotation of native controls:
- draw the `WM_PRINT` snapshot transformed into the halo (from the
  phase 3 blur pipeline);
- the halo's hit test moves the real control under the cursor.

Known limits:
- IME candidate windows, tooltips and the accessibility tree see the
  real control at its moved, untransformed place.
- The halo has to cover the transformed bounds: the bounding box of the
  rotated rectangle, as `.rotationEffect` already lifts.
- The caret isn't drawn, as with blur.

### Phase 3 as built, for scale and rotation

`Win32NativeBlur` became `Win32NativeEffect`
(`Win32NativeEffect.swift`). It carries blur, scale, angle and opacity
as `D2DEffectValues`.

**Drawing:**
- The snapshot is sampled bilinearly (premultiplied) through the
  inverse scale and turn about the slot's center, then blurred, and
  faded by a folded `.opacity`.
- The halo grows to the drawing's bounds. That's the bounding box, or
  the diagonal while the angle animates.
- `.scaleEffect`, `.rotationEffect` and an `.opacity` inside them fold
  into one set of values. It's kept by identity and animates, as a
  Direct2D surface's does.

**Clicks:**
- The halo's `WM_NCHITTEST` calls `moveUnder(screen:)`, as in the
  transform spike.
- The subtree's own hit tests return `HTTRANSPARENT` where nothing is
  drawn.
- Nothing moves while a control has the mouse captured.

**Direct2D-drawn windows in a snapshot:**
- `WM_PRINT` can't read an HWND render target, so the flat Button and
  Direct2D surfaces answer `WM_PRINTCLIENT` through a DC render target
  bound at the printing DC's viewport origin (`win32DrawIntoDC`).
- The other Direct2D-drawn windows answer it through
  `win32PrintSwappingTarget`, which swaps that DC target in for their
  own target while they run their usual paint. These are the segmented
  and dropdown Pickers, the Slider, Canvas, shapes, and generic Direct2D
  views.
- Those windows used to validate `WM_PAINT` with only `ValidateRect`.
  Under the layered window, inside a hidden window (an unshown window or
  a hidden tab), that brought `WM_PAINT` back without end. They now use
  `BeginPaint`/`EndPaint`, and a test guards it.
- A `.scaleEffect` or `.rotationEffect` over Direct2D content (a Text or
  a shape) draws into a see-through halo too, as a blur does, so its
  overflow no longer covers the views beside it with the background.

**Verified in ParityModifiers:**
- a Button at 1.3×, a Toggle at 0.8×, a Button at 10° and a TextField
  at −8° all draw;
- clicking the turned field past its slot and typing works, and the
  turned text follows.

## Risks to check in phase 0 (as proposed)

- **Direct2D inside a layered child.** Our `ID2D1HwndRenderTarget`
  surfaces must still present correctly under a layered ancestor. If
  they don't, a Direct2D subtree keeps today's path.
- **Cost.** Windows redirects each layered window into its own
  off-screen surface. Many faded rows, such as a `List` of `.opacity`
  cells, could be slow. Measure 100 of them.
- **Text quality.** ClearType text in a layered window with alpha may
  fall back to grayscale antialiasing. Compare captures.
- **Hit testing at alpha 0.** SwiftUI still hit-tests a view at
  `.opacity(0)`. Check that a layered child at alpha 0 still gets clicks,
  and that `WS_EX_TRANSPARENT` isn't set.
- **DPI changes.** These can't be tested on this machine (one monitor;
  changing the scale needs a sign-out), so they're covered by code
  review only.

## Tests

- A unit test that a layered child can be created in the test bundle.
  It skips with `XCTSkip` when the bundle isn't linked at 6.2, so the
  suite still passes before the flag lands.
- `Button("x").opacity(0.4)`: the button's window has `WS_EX_LAYERED`
  with alpha 102, and it still receives `BM_CLICK`.
- An opacity animation on a TextField reaches its target alpha, and the
  field keeps keyboard focus throughout.
- Captures:
  - ParityModifiers' `.opacity()` row with a native control added;
  - ParityAnimation's opacity row with a Button inside it.
