# RFC: When GTK4 may update widgets in place

> **Status: Accepted; partly implemented (merged 2026-12-05 as the design
> record).** Rollout steps 1 and 2 are done. Descriptor nodes already carry a
> completeness flag (`isComplete` in `GTK4DescriptorTree.swift`), part of
> step 4. RFC #37, which step 5 builds on, is implemented (#190). Steps 3–6
> stay open here until each lands. Win32's counterpart is
> `docs/proposals/win32-narrow-path-contract.md`.
>
> **Revision 6:** file-backed labels are compared by path (#69, closing #67).
> A file edited on disk under the same path isn't noticed.
>
> **Revision 5:** open question 1 is answered by #66 and #68: an undescribed
> button label is compared by its recorded values. File-backed labels remain
> (#67).
>
> **Revision 4:** rollout steps 1 and 2 are merged (#60, #61), and the layouts
> that weren't recomputed are fixed (#64, closing #62). The remaining button
> label gaps are tracked in #63. The proposal itself is unchanged.
>
> **Revision 3:** rejects alternative B, which the earlier revisions recommended
> as the bug fix, and refreshes controls in place before requiring rebuilds.
>
> **Revision 2** (after external review): separates safe reuse from observation,
> makes the drag exception explicit, narrows alternative B, requires input
> delivery at child host boundaries, and changes the test target.

## Summary

`GTKViewHost.rebuild()` tries a *narrow path* before a full rebuild: it describes
the new body, compares it with the old description, and updates text, color,
canvas, slider, and padding in place. It assumes that an equal description means
nothing on screen or in a callback needs to change. That is false today, so some
views go stale.

This RFC proposes two separate requirements, and one bounded exception:

- **Safe reuse:** a kept widget shows and does what the correct update would.
- **Live dependencies:** after any update, the host is still subscribed to
  everything its content depends on.
- **Drag exception:** during a drag, safe reuse may be relaxed temporarily.

Neither requirement implies the other.

## The bug today (#58)

Measured on `develop` @ `881aea9` (GTK 4.22.4, Linux), before the fix in #61. Each view has
`@State var n = 0`; the test sets it to 1, runs the main loop, then emits
"clicked" on the button. No `@Observable` is involved.

| Body | On screen | Action |
| --- | --- | --- |
| `Button("Count: \(n)") { tapped = n }` | stays "Count: 0" | reads `n` = 1 (storage) |
| `Button(action: {}) { Text("C\(n)") }` | stays "C0" | n/a |
| `let v = n; Text("T\(n)"); Button("B\(n)") { tapped = v }` | text "T1", button stays "B0" | runs with `v` = 0 |
| `Text("X\(n)").bold(); Button("B\(n)")` | both correct | n/a |

The last row is correct because `.bold()` is an opaque node, which forces a full
rebuild. Adding or removing an unrelated modifier changes whether a button works.

Cause: `Button.gtkDescribeNode()` returns a `.button` leaf with no properties,
so a changed button plans as "reuse".

## Related gaps

From reading the source, except where marked † (tested).

1. **Callbacks and bindings.** `Button`, tap, and drag descriptors carry no
   closures, and `Slider` describes its value but not its binding. A kept widget
   keeps the old ones († Button action).
2. **Identity.** `gtkCanReuseNode` compares position, kind, and child count, not
   `typeName`, `ForEach` ids, or `.id()`.
3. **Nested state.** Describing a nested view evaluates a fresh copy with its
   initial `@State`; a parent's narrow pass can write those values over the
   child's († with the drag fix's guard removed).
4. **Observation.** `withObservationTracking` is one-shot. A pass that reads less
   than the content depends on drops subscriptions. This is why `@Observable`
   changes normally take the full rebuild.

## Goals and non-goals

**Goals**
1. Outside a drag, every narrow update meets both requirements.
2. `@State` and `@Observable` follow the same rules.
3. A drag survives updates that can be applied in place.

**Non-goals**
- Keyed diffing, or reusing child hosts across structural changes (RFC #37,
  Alternative C).
- Widening narrow-path coverage for speed alone.
- App-wide rebuild deferral during a drag, as in PR #12.

## The contract

### Requirement A: safe reuse
A node may be kept only if everything its widget shows and does is either in its
descriptor and equal, or refreshed in place. This covers properties, children,
callbacks, bindings, and the environment it was built with. Otherwise the host
takes a full rebuild.

"The correct update" means one that preserves live state: nested `@State`,
focus, and selection. A fresh render is not the reference, because it can start
nested state over.

### Requirement B: live dependencies
A descriptor can carry a new callback or Canvas payload without running it, so
tracking the describe pass does not necessarily capture what rendering reads. A
pass that consumed the one-shot subscription must re-register every dependency
the last render had and the new content needs, or fall back to a full rebuild.
Requirement A being met says nothing about this.

### The drag exception
While a drag is in flight on a widget inside a host:

- A node that is *incomplete* but structurally unchanged (type, position, child
  count) may be kept. Its label, callbacks, and any subscriptions the pass did
  not re-register may be stale.
- A structural change, or a change to a property with no in-place update, still
  falls back to a full rebuild, which cancels the drag.
- A host with a nested stateful host is excluded until section 4 is done.
- A drag starts on press, before `minimumDistance`, so press-and-hold counts.
- **Reconciliation:** once no active drag remains in that host, whether by end,
  cancel, or gesture destruction, the host gets one full rebuild, which restores
  both requirements. A drag in another host must not delay it.

PR #60 (extracted from PR #12; merged) does this for `@Observable` changes.
With injected mouse and touch input, drags that stopped at 10pt on `develop`
reached 200pt. Physical devices, a real system cancel, and X11 were not tested.
It does not depend on this RFC.

## Proposal

### 1. Completeness is declared per node
A node is *complete* if it meets requirement A. The default is incomplete, and
an incomplete node rejects the narrow path outside the drag exception.

Rejecting has a cost beyond speed: a full rebuild destroys a control the user is
pressing, dragging, or focused on. So an interactive control that is kept today
must get an in-place refresh (section 3) **before** it is marked incomplete.

| Node | Today | Proposed |
| --- | --- | --- |
| Text, Color, Spacer, Divider | kept or updated | complete |
| Canvas | draw payload replaced every pass | complete (reuse only; see 5) |
| Slider | value updates in place | refresh its binding in place, then complete |
| Button | refreshed in place since #61; undescribed labels compared by value since #66 | complete except decoded images and files edited under the same path |
| Tap and drag gestures | always kept | refresh callbacks in place, then complete |
| Stacks, frame, padding | props compared; layout follows a child's size since #64 | complete if their children are |
| ScrollView | axes not described | incomplete until they are |

This table is from reading. It needs an audit, including environment values such
as button style, before code.

### 2. Identity includes type and ids
`gtkCanReuseNode` also compares `typeName`, and explicit ids where present, using
RFC #37's identity rules.

### 3. Refresh callbacks and bindings in place
Give these widgets a replaceable closure box, as `Canvas` has for drawing. A
narrow pass collects new closures and bindings and swaps them in. `Button` also
describes its label: text as a property, custom labels as children.

**Button is implemented** for #58 in PR #61 (merged). The title and action are
refreshed on every narrow pass, and the button widget is kept.
- **Nested stateful views:** a described copy holds fresh state, so that view's
  buttons are skipped (see 4).
- **Custom labels** are refreshed in place only if fully described and no view
  in them has its own host.
- **Undescribed labels** (PR #66 for #63, PR #68 for #65, PR #69 for #67):
  - **Signature:** the label's structure and the values of its described nodes,
    plus an `Image`'s symbol or file path, and a `Label`'s title and icon.
  - **Changes:** a changed signature forces a full rebuild. An unchanged label
    is kept with its action refreshed; its widgets are left out of slot
    matching.
  - **Fallback:** labels with a canvas, slider, nested button, nested host, a
    node that leaves out what it shows, or a leaf without a recorded value keep
    the old rule. They rebuild when something updatable in them changes.
  - **Still stale:** a file edited on disk under the same path, since a file is
    recorded by its path (#69). A padded file image, which used to reload on
    every update, now keeps a held press but also misses such an edit. Decoded
    pixel buffers record nothing, so they keep the old rule.
- **Layouts:** #61 also rebuilt labels whose text changed inside an `HStack`,
  `ZStack`, or frame, because those layouts kept their old geometry (#62). PR #64
  makes them recompute when a child changes size, and removes that fallback.
- **Environment:** the action runs in the environment the button was created
  in; a changed environment is not refreshed.

### 4. Child host boundaries
A child host rebuilds itself when its own dependencies change, but it captured
its view value when created. It cannot see new stored inputs or callbacks passed
by the parent. The describe pass must therefore do one of these:

- **Deliver inputs:** stop at the boundary and hand the child host the new view
  value, keeping its live state, then let it update itself.
- **Rebuild:** if inputs may have changed and can't be delivered, the parent
  takes a full rebuild.

Stopping at the boundary without delivering inputs is not allowed. Native slot
matching must skip the child's widgets.

### 5. Allow `@Observable` outside drags
This needs both requirements, so completeness is not enough. Dependencies can
also be read where describing does not run code:

- **Callbacks** read at call time and need no subscription, but must be current.
- **Content built lazily or by a closure** (lazy rows, geometry closures) reads
  outside the describe pass. Reject the narrow path, or keep those reads
  subscribed separately.
- **Canvas draw closures** run at paint time, and neither rendering nor
  describing runs them. Replacing the payload makes *reuse* correct; it does not
  make those reads *reactive*. Values read in `body` and captured by the closure
  work today. Paint-time reads are a separate, existing gap that this RFC does
  not fix.

## Alternatives

- **A. Leave it.** Buttons stay stale in ordinary `@State` views. Not acceptable.
- **B. Mark only `Button` incomplete, with a drag exception for it.** Recommended
  in revisions 1 and 2; **rejected**. A host containing a button would take a full
  rebuild on every change, which destroys the button:
  - A press held across an update is lost. Measured with injected mouse input on a
    custom-label button beside text that ticks every 0.1s: 0 of 3 presses
    registered on `develop` @ `881aea9`, where such a label appears to force full
    rebuilds already. With PR #61, 3 of 3 registered for a `Text.padding(...)`
    label, but still 0 of 3 for the original `Text.frame(...)` label, which was
    rebuilt because of #62. With PR #64, the `Text.frame(...)` label also
    registered 3 of 3.
  - From reading, not tested: a button activated by keyboard would lose focus, and
    a slider dragged beside a button would be destroyed when the drag pauses.
- **C. Remove the narrow path outside drags.** Simplest, but it has B's problems
  in every host, and costs speed on every change (not measured).
- **D. This proposal, in steps.** Preferred, starting with the in-place button
  refresh as the bug fix.

## Rollout

1. **Done:** merge the drag fix (PR #60) on its own.
2. **Done:** fix the button bug (#58) by refreshing buttons in place, with the
   table as tests (PR #61). Layouts that follow a child's size, which this
   needed for labels in an `HStack`, `ZStack`, or frame, came with PR #64.
   Undescribed labels are compared by value (PRs #66, #68, #69).
3. Refresh tap and drag callbacks and slider bindings in place (3).
4. Audit safe reuse and observation **separately**. Then add the completeness
   flag (1) and identity (2).
5. Child host boundaries (4), aligned with RFC #37.
6. Allow `@Observable` outside drags (5). The drag exception stays only for
   nodes that are still incomplete.

## Testing

- **Interaction:** for each control, a press, drag, or keyboard focus survives an
  update elsewhere in the host.
- **Reuse:** for each complete node, change each input and compare with the
  correct update, live state preserved: text, properties, and callback effect.
- **Observation:** after a narrow update, change each dependency in turn,
  including conditional ones, and check the host updates.
- **Boundary:** a parent changes a child's stored input and callback; the child
  shows and uses them, and keeps its `@State`.
- **Drag:** incomplete nodes kept, structural change falls back, and
  reconciliation on end, cancel, and destruction, with another host mid-drag.
- Each guard has a test that fails without it. Rerun injected mouse and touch
  input at steps 2 and 6.

## Open questions

1. ~~Should an undescribed button label force a rebuild, or stay as it is until
   `Image` and similar views can be described?~~ **Answered by #66 and #68:**
   neither. Its recorded values are compared, and it is rebuilt only when they
   change. Files are compared by path (#69), so an edit under the same path
   isn't noticed.
2. Should completeness be a required protocol member, so that new descriptors
   must decide, or a default of `false`?
3. Deliver inputs to child hosts, or rebuild the parent? Can delivery be done
   without RFC #37's store?
4. Is requirement B provable by construction, or is a conservative fallback
   needed (for example, only nodes whose content is fully evaluated)?
5. ~~Do Win32 and Web have the same bug?~~ **Win32:** checked and handled
   under its own contract, `docs/proposals/win32-narrow-path-contract.md`
   (see `docs/issues/win32-narrow-path-checks-from-gtk4.md`). **Web:** not
   checked.
6. Should paint-time Canvas reads become reactive? If so, in which RFC?
