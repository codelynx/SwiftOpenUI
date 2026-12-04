# RFC: What should Stepper show?

> **Status: request for comment (revision 2, 2026-12-03).** Measured on
> `develop` @ `8cd96bc`, Windows 11 (aarch64), Swift 6.2.4. Tracks #96.
> No option is chosen; this RFC collects the options and their costs.
>
> **Revision 1** argued for one option (dropping the value readout).
> Revision 2 sets out all the options side by side, without choosing.

## Summary

The three SwiftOpenUI backends that render `Stepper` disagree about what it
shows and how. Each adds a value readout next to the −/+ control, and each
formats it its own way. Two of them get it wrong (#96):

- Win32 shows an `Int` stepper's 3 as "3.0".
- Web shows a fractional stepper's 2.5 as "2".

SwiftUI's default `Stepper` shows no value at all, only a label and the −/+
control. An app that wants the value on screen puts it in the label, as in
`Stepper("Count: \(count)", value: $count)`. On SwiftOpenUI that label shows
the value twice.

The question for reviewers: what should `Stepper` show, and who decides how
its value is formatted?

## What each backend does today

Core keeps every stepper's value as `Binding<Double>`. The `Int` initializer
wraps its binding (`Sources/SwiftOpenUI/Views/Stepper.swift`), so no backend
can tell an integer stepper from a fractional one.

| Backend | Renders | Value formatting | `Int`, value 3 | `Double`, step 0.5, value 2.5 | Source |
| --- | --- | --- | --- | --- | --- |
| GTK4 | label + `GtkSpinButton` (an editable entry with −/+) | the spin button's digits, set from the step by `gtk_spin_button_new_with_range` | "3" | "2.5" | `GTKRenderer.swift`, `extension Stepper` |
| Win32 | label STATIC + value STATIC + − and + BUTTONs | `"\(value.wrappedValue)"` | **"3.0"** | "2.5" | `WinRenderer.swift`, `extension Stepper` |
| Web | label span + − button + value span + + button | `"\(Int(value.wrappedValue))"` | "3" | **"2"** | `WebRenderer.swift`, `extension Stepper` |
| Android | not rendered | — | — | — | — |

The Win32 `Int` row was captured at 200% in PR #95
(`docs/evidence/dpi/win32-200/button-fonts/controls-after.png`, Stepper row).
The GTK4 and Web rows come from reading the code and the GTK documentation;
they were not run.

No example uses `Stepper`. The only backend test is
`Win32RenderTests.testStepperCreatesContainer`, which counts at least three
child windows ("label + value + buttons").

## What SwiftUI does

| Initializer | Shows |
| --- | --- |
| `Stepper(_:value:in:step:onEditingChanged:)` (iOS 13, macOS 10.15) | label and a −/+ control (iOS) or up/down arrows (macOS) |
| `Stepper(_:onIncrement:onDecrement:onEditingChanged:)` | the same, without a binding |
| `Stepper(_:value:in:step:format:)` and `Stepper(value:step:format:label:)` (iOS 16, macOS 13) | adds the value, formatted by a `FormatStyle` |

SwiftOpenUI implements only the first. All three of its renders add a value
that this initializer doesn't show.

## Options

### A. Match SwiftUI: label and −/+ only

Every backend drops its readout. Win32 removes the value STATIC, Web the value
span. GTK4 replaces `GtkSpinButton` with two buttons in a `linked` box.

- **For:** looks the same as SwiftUI and as an app's macOS build. The
  formatting question goes away, and so does the doubled value.
- **Against:** an app that relied on the readout must move the value into
  its label. GTK4 gives up its native number widget. A user can no longer
  type a value on GTK4.
- **Cost:** smallest. Three render changes and their tests.

### B. Keep the readout, format it the same way everywhere

Core records whether a stepper is integral, or its step's precision. Every
backend formats the value from that, the way GTK4 does now.

- **For:** fixes #96 directly, and the value stays visible without any change
  to apps.
- **Against:** the readout still isn't in SwiftUI, so the doubled value stays
  and apps look different from their macOS build. Adds state to core that
  SwiftUI's API doesn't have.
- **Cost:** a small core change plus the Win32 and Web formatting.

### C. A now, and a readout later through `format:`

Option A for the existing initializer. Later, add the `format:` initializers,
which carry a `FormatStyle`-like value in core so that every backend shows
one formatted string. GTK4's spin button would be the natural render for
that variant.

- **For:** matches SwiftUI for both kinds of stepper, and when a readout
  exists, core owns its formatting, so #96 can't come back.
- **Against:** needs a format type in core, which is a bigger design. Core
  has no `FormatStyle` yet, and `TextField(value:format:)` would want the
  same type. Until then there's no way to get
  a readout.
- **Cost:** A now, plus a separate RFC for formats.

### D. Use an editable value field everywhere

Follow GTK4: every backend shows an editable number field with −/+ (a Win32
EDIT with an up-down control, a Web `<input type="number">`).

- **For:** one model everywhere, and a native widget on each platform.
- **Against:** goes furthest from SwiftUI's default stepper, which can't be
  typed into. Typed input brings parsing, validation and focus questions.
- **Cost:** largest.

### Comparison

| | Matches SwiftUI | Fixes #96 | Doubled value with `"Count: \(n)"` | Core change | Backend changes |
| --- | --- | --- | --- | --- | --- |
| A | yes | removes the readout | no | none | GTK4, Win32, Web |
| B | no | yes | yes | integral flag or precision | Win32, Web |
| C | yes, both initializers | removes it now; core-owned later | no | format type, later | as A, then per format |
| D | no | yes, if parsing is shared | yes | precision, parsing | all three |

## A related question: disable − and + at the range ends?

UIKit's stepper (iOS) disables its decrement half at the lower bound and its
increment half at the upper bound. GTK4's spin button greys its buttons the
same way. Win32 and Web keep both buttons enabled and clamp silently. This
fits any option. Without a readout (A, C) a dead button gives no feedback at
all, so it matters most there. Whether macOS does the same for its arrows has
not been checked.

## Tests and docs, whichever option

- Win32: `testStepperCreatesContainer` asserts the child count, which
  changes under A and C.
- GTK4 and Web have no Stepper test. Each needs structure and clamping tests,
  and bounds tests if the buttons are disabled.
- The `Stepper` row in `docs/architecture/swiftui-parity-matrix.md` and
  `docs/api/implementation-tracker/views.md` describes the current renders
  and needs updating.
- No example uses `Stepper`. Adding one to a parity example would put it in
  the captures.

## Questions for reviewers

1. Which option: A, B, C or D? Or another?
2. Is matching SwiftUI's default look worth GTK4 losing its spin button, or
   should native widgets win on each platform?
3. Should − and + be disabled at the range ends? What does macOS SwiftUI do?
4. If a readout is kept (B, D), who owns its formatting, core or each backend?
5. Should `Stepper(_:onIncrement:onDecrement:)` be part of this work, or
   separate?

## Author's lean (not a decision)

C, with the range-end rule, because it keeps SwiftOpenUI's behaviour
predictable from SwiftUI's. That leans on SwiftUI parity being the priority;
if native look on each platform matters more, D or B is the better fit.
