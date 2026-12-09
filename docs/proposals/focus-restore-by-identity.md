# Proposal: Restore focus by view identity after a rebuild (#291)

> **Status: Accepted (2026-12-09, #327).**
> - **Win32: done.** Text inputs in #328; the other focusable controls in
>   #329 (phase 1b).
> - **GTK4: done** (#332, phase 2). It also fixed #330 on GTK4, and
>   unfocused fields now keep their selections there.
> - **Web** (phase 3) and **Android** (phase 4): with the Mac agent.
> - **Open question 1 answered** by the Mac agent's measurement (report 69,
>   macOS 27.2.1, Xcode 27.2): when the focused view is removed, nothing is
>   focused, as Win32 and GTK4 do.
>
> Phase 1 notes:
> - **Keyed:** Win32 keys its text inputs (`TextField`, `SecureField`,
>   `TextEditor`, the `.searchable` field) with `win32KeyInput`, and, in
>   phase 1b, `Button`, `Link`, `Toggle`, `Slider`, `Stepper`, `Picker` and
>   `DatePicker` with `win32KeyControl` (`Win32InputKeys.swift`). A
>   control's windows below it (a stepper's buttons, a picker's combo box)
>   get its identity plus their index below it. Open question 2 is answered
>   yes.
> - **Narrow path:** Win32's narrow path used to apply a reorder of
>   same-describing rows (same-label buttons in a reordered `ForEach`) in
>   place, so the focus stayed with the slot. Since #330, the rows' element
>   paths are part of its identity: a reorder takes the full rebuild, and
>   the focus follows the element.
> - **Collisions:** two new inputs with one key are detected at restore,
>   not at recording. Such a key falls back to the index match.
> - **Stale handles:** a dead window's key is dropped after each rebuild.
>   A keyed kind of control sets or clears its handle's entry when it is
>   created, so a reused handle doesn't inherit a key.

## Problem

After a full rebuild, every backend gives focus back to a text input by its
**position** among similar inputs, not by the view it belongs to. If the
rebuild adds or removes an input before the focused one, focus lands on
the wrong input or is lost. Each backend finds the input again its own way:

| Backend | How it finds the input again | What goes wrong |
|---|---|---|
| Win32 | `FocusSnapshot.classIndex`: the index among controls of the window class (`Win32ViewHost.swift`). Buttons first by label (#81). A window the rebuild kept keeps the focus (#323). | An input added or removed above moves focus to a neighbour. The other Edits' selections (`EditControlSnapshot.index`) shift the same way. |
| GTK4 | `FocusInfo.editableIndex`: the depth-first index among focusable inputs (`GTKViewHost.swift`). | Same as Win32. |
| Web | `WebFocusSnapshot.typeIndex`: the index among elements with the same tag and type. It gives up if the count changed (`WebViewHost.swift`). | Removing a field loses focus. Removing one field and adding another in the same rebuild, or reordering, moves focus. |
| Android | No focus snapshot was found in `AndroidViewHost.swift`, only `suppressFocusRestore`. | To be checked (open question 3). |

SwiftUI keeps focus on the same view. If that view is gone, nothing in the
window has focus. The caret and selection go with the view.

The issue's repro:

```swift
@State var showFirst = true
@State var a = "", b = ""
VStack {
    if showFirst { TextField("A", text: $a) }
    TextField("B", text: $b)
        .onChange(of: b) { _ in if b == "x" { showFirst = false } }
}
```

Focus B and type `x`. A goes away, so B becomes input 0. Win32 and GTK4
put focus on whatever input is now at B's old index. Web restores nothing,
because the count changed.

## The rule

1. **Key:** a focusable input rendered in a pass is keyed by an
   **`InputKey`**. The key is the lifecycle whose pass rendered it plus the
   input's `ViewIdentity` in that pass. A lifecycle is a host, a stateful
   child, or a lazy row or tab page. Lifecycles outlive their parents'
   rebuilds (RFC #37 keeps them by identity), so the pair is stable across
   rebuilds. This is the same keying `RestorableStateStore` uses for
   scroll offsets and expansion.
2. **Save:** before tearing down the old tree, the backend reads the
   focused input's key and selection. It also reads each text input's key
   and selection; those other selections are restored by key too.
3. **Restore:**
   - The input the rebuild kept (Win32 #323, the same window or widget)
     keeps focus and its own selection, as today.
   - Otherwise, the input rendered with the same key gets focus and the
     saved selection.
   - If nothing has that key, **nothing is focused**. The view is gone, as
     in SwiftUI.
   - **Fallback:** if the focused input had no key (rendered outside any
     pass), the backend uses the position match it has today.
4. **Order with `@FocusState`:** unchanged. A programmatic focus change
   (#276) and `suppressNextFocusRestore` win, as today. This only replaces
   *how* the target is found.
5. **IME:** unchanged. A composing input is never moved or re-selected
   (#249).

### Which views get a key

Every control the backend can focus:
- `TextField`, `SecureField`, `TextEditor`;
- `Slider`, `Stepper`, `Toggle`, `Picker`, `DatePicker`;
- `Button`, `Link`, `Menu`.

Text inputs matter most, because they carry a caret and selection. Win32's
button-by-label match (#81) stays as the fallback for buttons without a key.

### Recording the identity

The renderer records the input's identity once per pass, with
`win32CurrentPassLifecycle()?.recorder.record(Self.self)` on Win32 and the
backend's equivalent elsewhere. It stores the resulting key on the native
input.

- **Once:** recording the same identity twice in one pass marks a
  *collision* (`ViewPassResult.collisions`). Both claimants are then
  skipped by restorable state. A view that records for another purpose
  (none of the inputs do today; `ScrollView`, `DisclosureGroup`,
  `TabView`, `PopoverView` and `NavigationStack` do) must share one
  record. A small backend helper returns the input's identity, recording
  it the first time.
- **Collisions:** an input whose identity collided gets no key. Two
  same-type inputs at one path can't be told apart, so it falls back to
  position (rule 3).
- **The key's owner is held weakly.** A key whose lifecycle is gone never
  matches, even if a new lifecycle reuses the address.

### Where each backend stores the key

| Backend | On the native input | Lookup after the rebuild |
|---|---|---|
| Win32 | A map `[HWND: InputKey]`, entry removed in the control's `WM_NCDESTROY` (its subclass already exists for cleanup). | Walk the new tree's focusable controls and pick the one whose key equals the saved key. |
| GTK4 | `g_object_set_data` on the widget, with a boxed key freed on destroy. | Walk the new tree, as `findNthEditable` does now, matching the key instead of counting. |
| Web | A Swift map keyed by a per-element token kept in a `data-` attribute. | `querySelector` on the token, or walk and match. |
| Android | Carried on the render node. | Open question 3. |

Core adds only the `InputKey` type, its equality (`owner === owner &&
identity == identity`), and this rule in the docs. The rest is per-backend
code.

## Test plan (each backend)

1. **Issue repro:** remove the input above the focused one. Focus stays on
   B, with its caret.
2. **Insert above:** an input inserted above the focused one. Focus stays.
3. **Reorder:** reorder a `ForEach` of fields by id. Focus follows the
   element, not the position.
4. **Removed:** remove the focused input. Nothing is focused (the old code
   focused a neighbour).
5. **Selection:** a non-focused field's selection is restored on the same
   field after an insert above it.
   This goes beyond SwiftUI: on macOS a field that loses focus doesn't keep
   its selection, and focusing it again selects all its text (report 69).
   Keeping it does no harm, so the backends keep it.
6. **Nested lifecycles:** a field in a stateful child, and a field in a lazy
   row (Win32/GTK4), keep focus across the parent's rebuild.
7. **Fallback:** a field rendered outside any pass still gets the position
   match.
8. **Unchanged:** `@FocusState` programmatic focus and IME composition
   tests still pass.

## Phasing

1. **Core + Win32** (coordinator): `InputKey` and core tests; Win32 keys,
   save and restore, with tests 1 to 8.
2. **GTK4** (Linux agent): same rule and tests.
3. **Web** (Mac agent): same rule. This also removes the count bail-out,
   which identity makes unnecessary.
4. **Android** (Mac agent): first find out whether it restores focus at all
   (open question 3).

Each backend lands on its own. Until one does, it keeps the position match.

## Open questions

1. **When the focused view is gone:** *answered.* On macOS 27.2.1, removing
   the focused field (in the middle, last, or the only one) leaves nothing
   focused; typing goes nowhere. Focus, caret and selection follow the view
   for test-plan items 1 to 4. SwiftUI's `@FocusState` still reads the
   removed field when it was in the middle (nil when it was the last or
   only one); that looks like a SwiftUI bug, and the backends don't copy it.
2. **Non-text controls:** should a focused `Button` or `Toggle` that moved
   keep focus by key too? Yes by this rule. It costs one record per
   control per pass.
3. **Android:** is there any focus restore across a rebuild (the Kotlin
   side may keep focus on the reused `View`)? Check before designing.
