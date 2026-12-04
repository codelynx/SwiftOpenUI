# RFC: Stepper shows its label and −/+, not its value

> **Status: request for comment (revision 1, 2026-12-03).** Measured on
> `develop` @ `8cd96bc`, Windows 11 (aarch64), Swift 6.2.4. Tracks #96.

## Summary

SwiftUI's `Stepper(_:value:in:step:)` shows a label and a −/+ control. It
shows no value. An app that wants the value on screen puts it in the label,
for example `Stepper("Count: \(count)", value: $count)`.

All three SwiftOpenUI backends that render `Stepper` add a value readout.
Each one formats it differently, and two of them get it wrong (#96):

- Win32 shows an `Int` stepper's 3 as "3.0".
- Web shows a fractional stepper's 2.5 as "2".

With a label like `"Count: \(count)"`, every backend shows the value twice.

This RFC proposes that the default `Stepper` render only its label and
−/+ on every backend, as SwiftUI does. That removes the readout, the
formatting question and the duplication together. A visible value
belongs to SwiftUI's `format:` initializers, which are out of scope here.

## What each backend does today

Core keeps every stepper's value as `Binding<Double>`. The `Int`
initializer wraps its binding (`Sources/SwiftOpenUI/Views/Stepper.swift`),
so no backend can tell an integer stepper from a fractional one.

| Backend | Renders | Value formatting | `Int`, value 3 | `Double`, step 0.5, value 2.5 | Source |
| --- | --- | --- | --- | --- | --- |
| GTK4 | label + `GtkSpinButton` (an editable entry with −/+) | the spin button's digits, set from the step by `gtk_spin_button_new_with_range` | "3" | "2.5" | `GTKRenderer.swift`, `extension Stepper` |
| Win32 | label STATIC + value STATIC + − and + BUTTONs | `"\(value.wrappedValue)"` | **"3.0"** | "2.5" | `WinRenderer.swift`, `extension Stepper` |
| Web | label span + − button + value span + + button | `"\(Int(value.wrappedValue))"` | "3" | **"2"** | `WebRenderer.swift`, `extension Stepper` |
| Android | not rendered | — | — | — | — |

The Win32 `Int` row was captured at 200% in PR #95
(`docs/evidence/dpi/win32-200/button-fonts/controls-after.png`, Stepper
row). The GTK4 and Web rows come from reading the code and the GTK
documentation; they were not run.

No example uses `Stepper`. The only backend test is
`Win32RenderTests.testStepperCreatesContainer`, which counts at least
three child windows ("label + value + buttons").

## What SwiftUI does

| Initializer | Shows |
| --- | --- |
| `Stepper(_:value:in:step:onEditingChanged:)` (iOS 13, macOS 10.15) | label and a −/+ control (iOS) or up/down arrows (macOS) |
| `Stepper(_:onIncrement:onDecrement:onEditingChanged:)` | the same, without a binding |
| `Stepper(_:value:in:step:format:)` and `Stepper(value:step:format:label:)` (iOS 16, macOS 13) | adds the value, formatted by a `FormatStyle` |

SwiftOpenUI implements only the first. Its renders match none of these:
each adds a value that the first initializer doesn't show.

## Proposal

### 1. Render label and −/+ only

| Backend | Change |
| --- | --- |
| Win32 | Remove the value STATIC. The row becomes label, −, +. Move the buttons left by the readout's 44 pt and shrink the container width to match. |
| Web | Remove the value `span`. |
| GTK4 | Replace `GtkSpinButton` with two buttons in a box with the `linked` style class, GNOME's usual −/+ pair. The spin button's entry is a value readout that can also be typed into; it belongs to the `format:` variant (section 3). |

Behaviour stays the same: − and + still clamp to the range and step by
`step`.

### 2. Disable − and + at the range ends

SwiftUI disables the decrement half of the control at the lower bound
and the increment half at the upper bound. Today Win32 and Web keep both
buttons enabled and clamp silently; GTK4's spin button already greys them.
With no readout, a button that does nothing gives no feedback, so this
belongs in the same change. When the value changes, the next render sets
each button's enabled state from the value and the range.

### 3. Out of scope: `format:`

The `format:` initializers are where a visible value belongs. They need a
`FormatStyle`-like type in core, and that is a larger design. When they
come, core should carry the format, so each backend shows one formatted
string instead of choosing its own formatting. That fixes the cause of
#96, not just its symptoms. GTK4's spin button is the natural render for
that variant.

### 4. Tests and docs

- Win32: change `testStepperCreatesContainer` to expect exactly three
  children: label, −, +. Add tests that − is disabled at the lower bound
  and + at the upper bound, and that a click clamps.
- GTK4 and Web: add the same structure and bounds tests, which neither
  backend has today.
- Update the `Stepper` row in `docs/architecture/swiftui-parity-matrix.md`
  and `docs/api/implementation-tracker/views.md`. Its note becomes "label
  + −/+ (no value readout, as in SwiftUI)".
- Add a `Stepper` to a parity example, with its value in the label, so
  the captures cover it.

## Alternatives

**Keep the readout and fix its formatting.** Core would record whether a
stepper is integral (or record its step's precision), and Win32 and Web
would format the way GTK4 does. That fixes #96. But it keeps an extra
readout that SwiftUI doesn't have, so a typical label still shows the
value twice, and apps written against SwiftUI look different here.

**Keep GTK4's spin button.** It's the native GTK widget for a number. But
it is a typed-in field, which SwiftUI's default stepper isn't, and it
keeps the duplicate value. Under this RFC it moves to the `format:`
variant.

## Open questions

1. Should Win32 draw the −/+ pair as one segmented D2D control, like the
   segmented Picker and closer to iOS, rather than two native BUTTONs?
   This RFC keeps the BUTTONs, which PR #95 just fixed for DPI, and leaves
   the restyle to a later change.
2. Should `Stepper(_:onIncrement:onDecrement:)` be added in the same
   change? It needs no binding and no range, so the bounds rule in
   section 2 wouldn't apply. It's independent, so this RFC leaves it out.
3. Does macOS SwiftUI disable the arrows at the range ends the way iOS
   disables the segments? This needs checking on a Mac before section 2
   is final.
