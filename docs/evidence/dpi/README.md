# DPI evidence

Screenshots and measurements behind the logical-coordinate contract
([`docs/architecture/logical-coordinates.md`](../../architecture/logical-coordinates.md)).

| Folder | What it holds |
| --- | --- |
| `win32-<scale>/` | Every mapped example at one Windows display scale, with `dimensions.csv` (from `Scripts/capture-dpi-baseline.ps1`) |
| `150-d3a/`, `150-d3b/` | Win32 at 150% after D3a and D3b, the examples those steps fixed |
| `gtk4-150/` | GTK4 at 100%, 150% and 200% (D8); see its README |

The Win32 "before" set at 150%, `150/`, is part of the RFC in PR #16 and
not on `develop`.

## Capturing a Win32 scale

```powershell
.\Scripts\capture-dpi-baseline.ps1                # every example
.\Scripts\capture-dpi-baseline.ps1 ColorMixer     # one example
.\Scripts\capture-dpi-baseline.ps1 -Label after   # win32-<scale>/after/, to compare two code states
.\Scripts\capture-dpi-baseline.ps1 -OutDir C:\tmp # write somewhere other than this folder
```

The script reads the scale from the active display DPI, builds and launches
each example, and saves its window to `win32-<scale>/`. A single-example run
updates only that example's row in `dimensions.csv`.

- **Set the scale first.** The Win32 backend takes its scale from the OS
  (`GetDpiForWindow`); there is no per-app override. Change it in
  Settings → System → Display → Scale. On the test machine the change only
  reached new processes after signing out and back in.
- **Keep the display awake.** A sleeping display drops Direct2D-drawn
  controls from the captures.
- **Run it from a checkout nothing else is building in.** It runs
  `swift build` in the repo root the script lives in.

## Reading `dimensions.csv`

Each row has the client rect (`ClientW`, `ClientH`) and the outer window
bounds (`OuterW`, `OuterH`), in physical pixels. **Compare scales on the
client rect**: that is the content area the contract governs, and it should
grow about linearly with the scale. The outer bounds add the title bar and
borders, which scale in steps, so they are recorded for reference only.

At 100% a pixel is a logical point, so `win32-100/dimensions.csv` gives each
window's size in points: 800×600 for the automatic default, taller where the
window grows to fit its content (ParityModifiers, ParityViewsBasic, …), and
the explicit sizes of Calculator, ColorMixer and SimplePaint. The expected
client size at a scale is that size times the scale, give or take a pixel of
rounding.

## Win32 at 200% (D5, issue #19)

`win32-200/` was captured on `develop` @ 8cd96bc, on a 3008×1622 display
(work area 1526 px tall).

**Client rects.** Every width is exactly 2× its `win32-100/` value. So is
every height except four: ParityModifiers, ParityViewsBasic,
ParityViewsContainers and ParityViewsLayout all stop at 1216 px, against
the 2× values 1906, 1448, 1336 and 1468. Those windows grow to fit their
content, and that growth has a default cap of three quarters of the screen
height (`Win32Backend.swift`, `screenH * 3 / 4`). With 1622 px of screen,
the cap is 1216. At 100% their content (953 px at most) fit under the same
cap; at 200% it doesn't, so the cap applies. That is the cap working as
designed, not unscaled geometry.

**Rendering.** Text, padding, borders, sliders, icons and fixed frames all
scale with the window, and the screenshots match `win32-100/` at double
size. Two defects that were already visible at 100% are unchanged: the
low-contrast "Custom label" button in ParityViewsBasic, and the faint slider
thumb in SimplePaint.

**One defect.** In ParityViewsContainers the Toggle's "Enabled" label is
regular weight and about 1× size, where 100% shows it bold. Toggle creates a
native BUTTON and never sends it `WM_SETFONT`, so the control falls back to
its class default font. That font doesn't follow the window's DPI and
doesn't match the body font its size was measured with. Stepper's −/+
buttons, TabView's tab buttons, DisclosureGroup's arrow and `.searchable`'s
scope buttons are built the same way. None of those appears in a captured
example.
