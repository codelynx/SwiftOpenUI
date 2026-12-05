# Win32: checks suggested by the GTK4 narrow-path fixes

> **Status: run on Windows, 2026-12-02** (`develop` @ `d48892b`). Check 1
> reproduced (#71, fixed by the layout propagation in
> `Win32NaturalSize.swift`); check A didn't; check B's held press did (#72,
> fixed by refreshing buttons in place). Results are in RFC #59's thread and
> `docs/cross-platform-changelog.md`;
> the fix direction is RFC #73. The notes below are the original handoff, from
> reading `develop` @ `2b31b3d`; the GTK4 numbers were measured on Linux
> (GTK 4.22.4).

GTK4 and Win32 both keep widgets on a *narrow path*: after a state change, the
host describes the new body, compares it with the last description, and
updates text and color in place instead of rebuilding. On GTK4 that path had
two bugs that came from the design rather than from GTK. Each section below
gives a check for Win32, what reading suggests, and how GTK4 fixed it.

## 1. Layouts placed once (GTK4 #62, fixed by #64)

**What happened on GTK4.** The shared `HStack` and `ZStack` paths and the
general `.frame` case measured their children when built and placed them at
fixed coordinates. When a child's text changed in place, its neighbours didn't
move.

**Win32, by reading.** `WinRenderer.swift` (~line 1970): the shared `HStack`
path places children from `info.naturalSizes`, measured when built, then
`SetWindowPos`. The narrow path updates text in place
(`tryTextColorMutationRebuild` in `Win32ViewHost.swift`; gate
`winCanApplyTextColorHostMutation`, which accepts `textContent` and
`colorFill`). So a text child of a shared `HStack` that grows may overlap its
neighbour. Check `ZStack` (~2036) and `computeFrameLayout` (~2338, ~2454) the
same way.

**Check.** Each view has `@State var n = 0`; set it to 1, let the rebuild run,
lay out, then read the position of "END" (or of the text). `t` is `"i"` when
`n == 0` and `"WWWWWWWWWWWW"` when `n == 1`. "Full rebuild" means the same body
with an opaque modifier such as `.bold()`, which makes Win32's gate reject the
narrow path.

| Body | What to read | GTK4 before #64 (in place) | GTK4 full rebuild |
| --- | --- | --- | --- |
| `HStack { Text(t); Text("END") }` | x of "END" | stays 12 | 12 → 173 |
| `ZStack(alignment: .trailing) { Text(t); Text("END") }` | x of "END" | stays 0 | 0 → 135 |
| `VStack { Text(t).frame(width: 250, alignment: .trailing) }` | x of the text | 246 (ends at 411) | 160 |
| `HStack { Child(); Text("END") }`, `Child` owns the state and rebuilds fully | x of "END" | stays 13 | n/a |

Expected on Win32 if the bug is shared: the "in place" values don't move.
Pixel values will differ from GTK4's; compare the in-place result with the
full rebuild. The last row tests a child host's own rebuild: the parent's
layout isn't told.

**How GTK4 fixed it.** `gtkComputedLayoutContainer` (`GTKRenderer.swift`)
runs the shared layout functions on every measure and allocate, instead of
once. A frame also decides on every layout whether its content overflows and
must be clipped. Tests to port: `GTK4LayoutRecomputeTests`, which compare
every label's frame after an in-place change with a fresh render.

## 2. Buttons and other controls in a host (GTK4 #58)

**What happened on GTK4.** `Button` had a descriptor without its label or
action, so the narrow path kept a button with a stale label and an outdated
action (#58). GTK4 fixed that by refreshing the title and action in place
(#61) and comparing undescribed custom labels by their recorded values (#66,
#68, #69).

**Win32, by reading.** `Win32DescriptorKind` has no `button`, so a `Button` is
an opaque `.composite` leaf. `winCanApplyTextColorHostMutation` rejects an
opaque composite with no described children (`Win32DescriptorTree.swift`
~line 424). A host that contains any button should therefore always take the
full rebuild. Expected consequences, not verified:
- **No stale label or action** (GTK4's #58 doesn't reproduce).
- **But the button is destroyed and recreated on every change in that host.**
  A press held across an update is lost, as is keyboard focus on the button,
  unless `saveInputState`/`restoreFocus` cover it. A slider dragged beside the
  button is also recreated.

**Check A, stale label and action** (GTK4 #58's table). Each view has
`@State var n = 0`; set it to 1, rebuild, then read the button text and invoke
its action.

| Body | GTK4 before #61 |
| --- | --- |
| `Button("Count: \(n)") { tapped = n }` | stayed "Count: 0" |
| `Button(action: {}) { Text("C\(n)") }` | stayed "C0" |
| `let v = n; Text("T\(n)"); Button("B\(n)") { tapped = v }` | "T1", button stayed "B0", action ran with `v` = 0 |
| `Text("X\(n)").bold(); Button("B\(n)")` | correct (opaque node forced a rebuild) |

Expected on Win32: all correct. If any row is stale, Win32 has #58.

**Check B, interaction across updates.** A view whose text ticks every 0.1 s
(a background thread incrementing `@State`), with a button beside it. Press
and hold the button for 0.8 s, three times, and count the taps. Also drag a
`Slider` with pauses beside a button.

| Scenario | GTK4 before the fixes | GTK4 now |
| --- | --- | --- |
| Press held 0.8s on a button labelled `Text("hold \(n)").frame(...)` beside ticking text | 0 of 3 taps (`881aea9`) | 3 of 3 (#64) |
| Slider drag with pauses beside a button labelled `Image(systemName: "star").padding(8)` | stopped at 26 (#64's head) | 26, 41, 55, 70 (#66) |
| Slider drag with pauses beside a title button | 26, 41, 55, 70 | same |

The slider values are where the drag had reached at each pause; "stopped at
26" means the host rebuilt and cancelled the drag. On Win32, if a host with a
button always rebuilds, the press row should fail. The slider rows might still
pass, because Win32 defers rebuilds while a control is being interacted with
(`interactiveUpdateDepth` in `Win32ViewHost.swift`); whether that covers a
slider drag is part of the check.

GTK4 drove this with injected compositor input. On Windows, `SendInput` or a
UI Automation script would do the same.

**How GTK4 handles it.** The approach, and why rebuilding every host with a
button was rejected, are in RFC #59
(`docs/proposals/gtk4-narrow-path-contract.md`, alternative B). In short: a
button's title and action are refreshed in place through a replaceable box
(`GTKButtonBox`). A custom label is either described, or compared by a
signature of its structure and recorded values (`omittedLabel`, `gtkStructure`,
`gtkLeafValue` in `GTK4DescriptorTree.swift`). Tests: `GTK4ButtonRefreshTests`.

## 3. Drags during an update (GTK4 #60)

On GTK4, an `@Observable` change during a drag rebuilt the host and cancelled
the drag. #60 keeps the narrow path's widgets during a drag, then rebuilds once
when the drag ends. Win32's `rebuild()` already defers during interaction
(`interactiveUpdateDepth`, `rebuildDeferredDuringInteraction`), so it may not
have this bug; check B's slider row would show it.

## What to report

- Results of check 1, check A and check B: a table like the ones above, with
  the Win32 commit.
- A Win32 issue for anything that reproduces, linked from RFC #59 (question 5
  asks exactly this) and from the 2026-12-01 entry in
  `docs/cross-platform-changelog.md`.

## References
- Issues: #58, #62, #63, #65, #67.
- PRs: #60, #61, #64, #66, #68, #69.
- RFC #59: `docs/proposals/gtk4-narrow-path-contract.md` (on its branch until
  merged).
