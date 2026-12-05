# RFC: When Win32 may update controls in place

> **Status: implemented through proposal section 4; all open questions answered
> (revision 3, 2026-12-02).** Sections 1–2 landed in #74 (fixes #71), section 3
> in #75, #76 and #82 (fixes #72, #79), and section 4 in #77 and #84 (fixes
> #80); question 4 in #85 (fixes #81); `develop` @ `fa98cb5`. #84 also fixed a
> regression from #75 and #77: a parent's narrow pass refreshed a child host's
> controls from a fresh copy with detached `@State`; a child host is now one
> `.childHost` node (RFC #59, section 4). Still open: labels that rebuild (#78)
> and an intermittent test (#83). The tests are `Win32NarrowPathChecksTests`,
> `Win32ChildHostBoundaryTests` and `Win32FocusAcrossRebuildTests`.
>
> **Revision 2** marked sections 1–4 implemented (`develop` @ `acaaf52`).
>
> **Revision 1** (request for comment) measured on `develop` @ `d48892b`,
> Windows 11 (aarch64), Swift 6.2.4. The measurements and proposal below are
> unchanged from it.

## Summary

`Win32ViewHost.rebuild()` tries a *narrow path* before a full rebuild: it
describes the new body, plans it against the retained description, and applies
text and color changes in place (`tryTextColorMutationRebuild`). Anything else
takes a full rebuild, which destroys the host's child tree and builds a new one.

Running the GTK4 checks (`docs/issues/win32-narrow-path-checks-from-gtk4.md`)
shows that the narrow path avoids stale button labels and actions in these
checks, but has two other problems:

- **Geometry (#71).** Layouts are placed once. A text change in place, or a child
  host's own rebuild, leaves the old geometry, so text is clipped and neighbours
  don't move.
- **Interaction (#72).** Because the gate is conservative, every host containing
  a `Button` takes a full rebuild on every change, which destroys a button while
  it is being pressed.

This RFC proposes adopting RFC #59's contract (safe reuse and live dependencies)
for Win32, and reaching it in the same order GTK4 did: layouts first, then
buttons refreshed in place.

## What the checks found

Each view has `@State var n = 0`; the test sets it to 1 through the state
binding and pumps `WM_SWIFTUI_REBUILD`. `t` goes from `"i"` to `"WWWWWWWWWWWW"`.
"Expected" is a fresh render at `n = 1`. Pixels at 100%.

### Check 1: layouts (#71)

| Body | Path | Measured | After | Expected |
| --- | --- | --- | --- | --- |
| `HStack { Text(t); Text("END") }` | in place | x of END | stays 20 | 173 |
| `ZStack(alignment: .trailing) { Text(t); Text("END") }` | in place | x of END | stays 0 | 129 |
| `VStack { Text(t).frame(width: 250, alignment: .trailing) }` | in place | text x / width | 238 / 12, clipped | 85 / 165 |
| `HStack { Child(); Text("END") }`, `Child` owns the state | child host, full | END x / child width | 16 / 8, clipped | 180 / 172 |
| Row 2 with `.bold()` | full | x of END | stays 0 | 136 |

### Check A: stale label or action (#58)

Doesn't reproduce. All four rows show the new label and run the new action,
because a host with a `Button` never takes the narrow path.

### Check B: interaction across updates (#72)

Message-level (`SendMessageW`), not `SendInput`.

| Scenario | Result |
| --- | --- |
| Press held over 8 ticks on a custom-label button beside ticking text, 3 times | 0 of 3 taps; the pressed HWND was destroyed each time |
| Slider drag with pauses beside an image or title button | reached 23, 40, 56, 72; not cancelled |
| Same, text beside the slider | frozen at "tick 0" for the whole drag, then 12 on release |

## Causes (from reading)

1. **Text in place doesn't resize.** `winSetTextContent` only calls
   `SetWindowTextW`; the Static keeps its creation-time size.
2. **Shared layouts are placed once.** The `HStack` and `ZStack` paths without
   flexible children, and `computeFrameLayout`, place children with
   `SetWindowPos` at creation. The flexible `HStack` path does lay out again on
   `WM_SIZE` (`performHorizontalLayout`).
3. **A host's container keeps its size.** `addChild` sizes the container once;
   `rebuild()` lays the new child into the container's current rect
   (`layoutChild`) and doesn't tell the parent. `ZStack`'s `WM_SIZE` then lays
   out inside the old box (row 5).
4. **Buttons are opaque.** `Win32DescriptorKind` has no button, so a `Button` is
   a `.composite` leaf, which `winCanApplyTextColorHostMutation` rejects.
   `FlatButtonState.title` and `.action` are `let`, so nothing could refresh them
   in place anyway.
5. **Deferral is per host.** The slider calls `beginInteractiveUpdate`, which
   holds back *every* rebuild of its host until release. Buttons don't call it.

Also from reading, not tested:
- `@Observable` changes always skip the narrow path (`observationDidFire`), so
  requirement B is met by full rebuilds today.
- The planner already recognizes `sliderValue`, `paddingLayout`, `frameLayout`,
  `hStackLayout`, `vStackLayout`, `zStackLayout` and `fontStyle` intents; the
  host gate rejects them.

## Goals and non-goals

**Goals**
1. After any update, layout matches a fresh render, with live state kept.
2. A press, drag or focus on a control survives an update elsewhere in the host.
3. No stale label or action (keep check A passing).

**Non-goals**
- Widening the gate for speed alone.
- Allowing `@Observable` on the narrow path (RFC #59 step 6 decides that).
- Web; open question 5 is still open there.

## Proposal

### 1. Layouts follow their children (fixes #71)
Do what #64 did for GTK4: the shared `HStack`, `ZStack` and frame layouts keep
their inputs (spacing, alignment, frame spec) and run the shared layout
functions on every `WM_SIZE` and every measure, not once at creation. The frame
decides on each layout whether its content overflows.

### 2. Size changes propagate upward
When a child's natural size changes, whether by a text change in place or a
child host's rebuild, its parents are asked to lay out again, up to the nearest
container with a fixed or window-assigned size.
- The narrow text hook remeasures the Static and resizes it before asking.
- `Win32ViewHost.rebuild()` measures its new child, resizes its container when
  the host is sized by its content, and asks its parent to lay out again.

One relayout per rebuild, after all mutations, with `WM_SETREDRAW` held as it is
today.

### 3. Buttons refreshed in place (fixes #72)
As GTK4 did in #61, #66 and #68:
- Add a `button` descriptor kind. A text title is a property; a custom label is
  described as children.
- Hold the title and action in a replaceable box (`FlatButtonState`,
  `CustomButtonInfo`), swapped on each narrow pass. The HWND, its press state
  and its capture are kept.
- A custom label that isn't fully described is compared by a signature of its
  structure and recorded values, as in `gtkStructure`/`gtkLeafValue`; a changed
  signature forces a full rebuild.
- Nested stateful views in a label keep the full rebuild until child host
  boundaries are settled (RFC #59, section 4).

Step 3 depends on steps 1 and 2: GTK4's #61 had to rebuild labels inside
`HStack`, `ZStack` and frames until #64 landed.

### 4. Narrow the interaction deferral (later)
Once controls are refreshed in place, deferral can apply only to a full rebuild
that would destroy the control being used, instead of every rebuild of the host.
An in-place update of the ticking text would then go through during a drag.

## Alternatives

- **A. Defer the host's rebuild while a button is pressed**, as the slider does.
  A few lines, and it fixes the held press. But everything else in the host
  freezes during the press (check B's slider rows show this), and keyboard focus
  is still lost on a full rebuild. Acceptable only as a stopgap.
- **B. Reject `textContent` changes that change the measured size.** Fixes #71's
  in-place rows by giving up the narrow path for most text changes, and doesn't
  fix the child host rows. Not recommended.
- **C. Separate Win32 contract.** Rejected unless the GTK4 owner objects: the
  descriptor trees are close enough that RFC #59's requirements carry over.
- **D. This proposal, in steps.** Preferred.

## Rollout

1. **Done (#74):** layouts recompute (1) and size changes propagate (2), with
   check 1 as tests. Fixes #71.
2. **Done (#75, #76):** buttons refreshed in place (3), with check A and the
   held-press row as tests. Fixes #72. #76 compares undescribed labels
   (`Image`, `Label`) by signature; the labels that still rebuild are #78.
   Buttons inside `.buttonStyle()` / `.disabled()` stay in place since #82.
3. **Done (#77, #84):** narrow the interaction deferral (4). Only a full
   rebuild waits for the end of an interaction, in every host from the
   dragged control to the root since #84.
4. **Partly done:** revisit the gate's other intents against RFC #59's
   completeness table. `sliderValue` passes the gate since #77;
   `sliderConfiguration`, padding, frame, font and the stack layouts still
   take a full rebuild.

## Testing

- **Layout:** the check 1 tests in `601f5d2` (`testCheck1*`): after a change in
  place, every label's frame equals a fresh render's. Port
  `GTK4LayoutRecomputeTests` for the remaining cases.
- **Reuse:** the check A tests (`testCheckA*`) keep passing after step 2, now on
  the narrow path; assert the button HWND survives.
- **Interaction:** `testCheckBPressHeldAcrossTicks` reaches 3 of 3; a slider
  drag keeps the ticker updating after step 3. Confirm with `SendInput` on a
  shown window.
- **Observation:** an `@Observable` change still re-registers (existing
  conditional-branch tests).

## Open questions

1. ~~Should the size propagation in (2) be a core API, so GTK4 and Web share one
   "my natural size changed" signal?~~ **No.** It stays in the Win32 backend
   (`winPropagateNaturalSize`, `Win32NaturalSize.swift`). GTK4 gets
   measurement from GTK; Win32 is the backend whose natural sizes exist only
   as window rects. Revisit if Web needs the same signal.
2. ~~Should the `601f5d2` tests land now, skipped and pointing at #71 and #72, or
   land with the fixes?~~ **With the fixes,** in `Win32NarrowPathChecksTests`.
3. ~~Is alternative A worth shipping as a stopgap before (3)?~~ **No.** Buttons
   are refreshed in place, and #77 replaced the whole-host deferral.
4. ~~Should keyboard focus on a button survive a full rebuild through
   `saveInputState`/`restoreFocus` regardless of (3)?~~ **Yes, fixed in #85
   (#81).** It already survived a plain full rebuild, but moved to another
   button when a control of the same class was inserted before it. A focused
   button is now found by its label text; other controls still use class and
   index.
