# RFC: What should Stepper show?

> **Implementation update.** GTK4, Win32 and Web now use the label and −/+ buttons with range limits. Android and the format overload remain open. See the [matrix](../architecture/swiftui-parity-matrix.md#views).
>
> **Decision (revision 4, 2026-12-04).** Option C,
> with the range-end buttons disabled. Answers are in the
> [review comment on PR #97](https://github.com/codelynx/SwiftOpenUI/pull/97#issuecomment-7401065214)
> and summarised under "Decision" below. Tracks #96.
>
> **Revision 3** (request for comment) set out the options without a
> recommendation, measured on `develop` @ `8cd96bc`, Windows 11 (aarch64),
> Swift 6.2.4. Everything below "Decision" is unchanged from it.
> Revisions 1 and 2 argued for, then leaned toward, one option.

## Decision

1. **Weighting.** The behaviour promised by the SwiftUI initializer, and
   consistency across backends, weigh most. Native widgets, visible values
   and typed input should be deliberate API choices, not differences that
   come from which backend renders the view.
2. **Option C.** `Stepper(_:value:in:step:)` renders the label and the −/+
   control, with no readout, on every backend. A `format:` initializer is a
   separate design and implementation decision.
3. **Range ends.** Disable the direction that can't change the value. This
   is a design choice. It is not claimed as macOS parity until question 6
   is measured.
4. **Formatting.** For a future `format:` readout, core produces the string
   and passes it to the backends.
5. **`Stepper(_:onIncrement:onDecrement:)`** is separate work.
6. **macOS at the range ends:** unverified. A Mac capture at both bounds is
   needed before it is used as a parity argument.

Implementation follows option A's render changes, plus the range-end rule:
GTK4, Win32 and Web; the tests and docs listed under "Work under any
option"; and a `Stepper` in a parity example.

## Problem

The three backends that render `Stepper` differ in what they show and how
they format the value:

- Win32 shows an `Int` stepper's value 3 as "3.0".
- Web shows a fractional stepper's value 2.5 as "2".
- With a label that contains the value, such as
  `Stepper("Count: \(count)", value: $count)`, every backend shows the
  number twice: once in the label and once in its own readout.

The questions: what should `Stepper` show, and where should the value's
formatting be decided?

## Current behaviour

Core keeps every stepper's value as `Binding<Double>`. The `Int`
initializer wraps its binding (`Sources/SwiftOpenUI/Views/Stepper.swift`),
so a backend can't tell an integer stepper from a fractional one.

| Backend | Renders | Value formatting | `Int`, value 3 | `Double`, step 0.5, value 2.5 | Source |
| --- | --- | --- | --- | --- | --- |
| GTK4 | label + `GtkSpinButton` (editable entry with −/+) | spin-button digits, set from the step by `gtk_spin_button_new_with_range` | "3" | "2.5" | `GTKRenderer.swift`, `extension Stepper` |
| Win32 | label STATIC + value STATIC + − and + BUTTONs | `"\(value.wrappedValue)"` | "3.0" | "2.5" | `WinRenderer.swift`, `extension Stepper` |
| Web | label span + − button + value span + + button | `"\(Int(value.wrappedValue))"` | "3" | "2" | `WebRenderer.swift`, `extension Stepper` |
| Android | not rendered | — | — | — | — |

The Win32 `Int` row was captured at 200% in PR #95
(`docs/evidence/dpi/win32-200/button-fonts/controls-after.png`, Stepper row).
The GTK4 and Web rows come from reading the code and the GTK documentation;
they were not run.

At the range ends, GTK4's spin button greys the button that can't move.
Win32 and Web keep both buttons enabled and clamp the value.

No example uses `Stepper`. The only backend test is
`Win32RenderTests.testStepperCreatesContainer`, which counts at least three
child windows.

## SwiftUI for reference

| Initializer | Shows |
| --- | --- |
| `Stepper(_:value:in:step:onEditingChanged:)` (iOS 13, macOS 10.15) | label and a −/+ control (iOS) or up/down arrows (macOS); no value |
| `Stepper(_:onIncrement:onDecrement:onEditingChanged:)` | the same, without a binding |
| `Stepper(_:value:in:step:format:)` and `Stepper(value:step:format:label:)` (iOS 16, macOS 13) | adds the value, formatted by a `FormatStyle` |

SwiftOpenUI implements only the first initializer. UIKit's stepper disables
its decrement half at the lower bound and its increment half at the upper
bound. What macOS does with its arrows at the bounds has not been checked.

## Considerations

These are listed, not ranked. How much each one weighs is the decision this
RFC asks for.

- **SwiftUI parity:** does the same code look and behave the same as on
  Apple platforms?
- **Native widgets:** does each platform use its own idiom for a number
  control?
- **Value visibility:** can a user see the value without the app putting it
  in the label?
- **Typed input:** can a user type a value?
- **Formatting ownership:** is the readout's format decided once, in core,
  or by each backend?
- **App impact:** do existing SwiftOpenUI apps need to change?
- **Cost:** how much core and backend work is needed?

## Options

### A. Label and −/+ only

Every backend drops its readout. Win32 removes the value STATIC, Web the
value span. GTK4 replaces `GtkSpinButton` with two buttons in a `linked` box.

- **For:** same as SwiftUI's default stepper. No readout, so no formatting
  to agree on and no doubled value. No core change.
- **Against:** the value is visible only if the app puts it in its label.
  Apps that relied on the readout need changing. GTK4 stops using its native
  number widget, and GTK4 users can no longer type a value.
- **Work:** three render changes and their tests.

### B. Keep the readout; core supplies the precision

Core records whether a stepper is integral, or its step's precision. Win32
and Web format the readout from it, as GTK4 already does.

- **For:** value always visible, with no app changes. Each backend keeps its
  current widgets. Small change.
- **Against:** differs from SwiftUI's default stepper, and a label with the
  value still shows it twice. Adds state to core that SwiftUI's API doesn't
  expose. Formatting rules still live in each backend.
- **Work:** a small core addition and the Win32 and Web formatting.

### C. Label and −/+ now; readout through `format:` later

Option A for the existing initializer. Later, add the `format:`
initializers, with a format type in core that produces the string every
backend shows.

- **For:** both initializers behave as in SwiftUI. When a readout exists, its
  formatting is decided once, in core.
- **Against:** everything listed against A applies until `format:` lands.
  Core has no `FormatStyle` yet; designing one is larger work, and
  `TextField(value:format:)` would want the same type.
- **Work:** A now, then a separate design for formats.

### D. Editable value field everywhere

Every backend shows an editable number field with −/+, as GTK4 does now: a
Win32 EDIT with an up-down control, a Web `<input type="number">`.

- **For:** value visible and typeable on every platform. Uses a native
  number widget on each. One model across backends.
- **Against:** differs most from SwiftUI's default stepper, and a label with
  the value still shows it twice. Typed input brings parsing, validation and
  focus handling. Formatting still has to be shared, as in B.
- **Work:** the largest of the four.

### Side by side

| | A | B | C | D |
| --- | --- | --- | --- | --- |
| SwiftUI parity (default initializer) | same | differs | same | differs |
| Native number widget | no | as today | no, until `format:` | yes |
| Value visible without the label | no | yes | no, until `format:` | yes |
| Typed input | no | GTK4 only | no, until `format:` | yes |
| Formatting decided in | — | each backend, from core's precision | core, once `format:` lands | each backend, from core's precision |
| Doubled value with `"Count: \(n)"` | no | yes | no | yes |
| Existing apps change | if they relied on the readout | no | if they relied on the readout | no |
| Core change | none | precision flag | format type, later | precision flag |
| Backends changed | GTK4, Win32, Web | Win32, Web | GTK4, Win32, Web | Win32, Web |

## Separate question: the range ends

Independently of the option chosen, should the button that can't move be
disabled at a range end?

- **Disable:** matches UIKit and GTK4's spin button, and shows the user why
  a press does nothing.
- **Keep enabled and clamp (Win32 and Web today):** simpler. Whether it
  matches macOS is unknown until the macOS check is done.

## Work under any option

- Win32's `testStepperCreatesContainer` asserts a child count; A and C
  change the count.
- GTK4 and Web have no Stepper tests.
- The `Stepper` rows in `docs/architecture/swiftui-parity-matrix.md` and
  `docs/api/implementation-tracker/views.md` describe the current renders.
- No example uses `Stepper`, so no capture covers it.

## Questions for reviewers

1. How should the considerations above be weighted, SwiftUI parity against
   native widgets in particular?
2. Which option: A, B, C, D, or another?
3. Should the button that can't move be disabled at a range end?
4. If a readout exists, should core or each backend decide its formatting?
5. Should `Stepper(_:onIncrement:onDecrement:)` be part of this work?
6. Does macOS SwiftUI disable the stepper arrows at the range ends?
