# Input-State Preservation — Phase 2 Item 4

**Status: Done and verified on Win32, GTK4, Web and Android. IME composition: done on Win32, GTK4 and Web; Android keeps it without a change (#249).**

## Goal

Cursor position, text selection, and focus survive full rebuilds on all platforms.

## Verification at #249

This table records how input was tested then. Later GTK4 and Win32 implementations restore by [view identity](../proposals/focus-restore-by-identity.md).

| Platform | Focus | Cursor | Selection | Tests | Status |
|----------|-------|--------|-----------|-------|--------|
| Win32 | Save by class+index | EM_GETSEL/EM_SETSEL | All Edit controls | 7 tests | **Done, validated** |
| GTK4 | Save by DFS index | gtk_text_iter offsets | GtkTextView/Editable | 12 tests | **Done, aligned** |
| Web | Save by tag+type+index | selectionStart/End | Text-selectable only | 15 tests | **Done, verified in Chrome (#249)** |
| Android | Delegated to Compose | Delegated to Compose | Delegated to Compose | 0 tests | **Verified on emulator (#249)** |

All three implemented backends share consistent suppress semantics: `suppressNextFocusRestore` skips focus but still restores cursor/selection.

---

## Web — Implementation

### Problem

`WebViewHost.rebuild()` does `innerHTML = ""`, destroying all DOM elements. Any focused input loses cursor position, selection, and focus.

### Approach

Save/restore around rebuild, narrowed to text-selectable controls only.

### Input type classification

Not all `<input>` types support `selectionStart`/`selectionEnd`/`setSelectionRange()`. The save/restore must distinguish:

| Element / type | Focus restorable | Selection restorable |
|----------------|-----------------|---------------------|
| `<input type="text">` | Yes | Yes |
| `<input type="password">` | Yes | Yes |
| `<input type="search">` | Yes | Yes |
| `<textarea>` | Yes | Yes |
| `<input type="checkbox">` | Yes | No |
| `<input type="range">` | Yes | No |
| `<input type="date">` | Yes | No |

**Rule:** Only call `setSelectionRange()` on text/password/search/textarea. For other focused controls, restore `focus()` only.

**Error tolerance:** If `selectionStart`/`selectionEnd`/`selectionDirection` cannot be read during save, or if `focus()`/`setSelectionRange()` fails during restore (e.g., element not visible, type mismatch), fall back silently to focus-only or skip entirely. Never treat a restore failure as an error — conservative skip is correct behavior, same principle as the animation batch.

### Identity matching

DFS index alone is not robust — if rebuild changes the number or order of earlier controls, the index shifts. Use a composite identity signal with a bail-out guard:

1. Record the focused element's **tag** (`input`/`textarea`), **type attribute** (`text`/`password`/`range`/etc.), and **DFS index** among elements of the same tag+type.
2. After rebuild, find elements matching the same tag+type, locate the Nth one.
3. **Bail-out guard**: If the total count of that tag+type changed between old and new DOM, skip restoration entirely. Structural change means we can't match confidently.

```swift
struct WebFocusSnapshot {
    let tag: String          // "input" or "textarea"
    let inputType: String    // "text", "password", "range", etc.
    let typeIndex: Int       // Nth element of this tag+type
    let typeCount: Int       // Total count of this tag+type (for bail guard)
    let selectionStart: Int? // Only for text-selectable types
    let selectionEnd: Int?
    let selectionDirection: String?
}
```

### Files

- `Sources/Backend/Web/Rendering/WebViewHost.swift`
  - Add `WebFocusSnapshot` struct
  - Add `webSaveFocusState(in:)` → reads `document.activeElement`, classifies type, captures selection if applicable
  - Add `webRestoreFocusState(_:in:)` → finds matching element, applies `focus()` + `setSelectionRange()` if applicable
  - In `rebuild()`: save before `innerHTML = ""`, restore after `container.appendChild(element)`
  - Bail guard: if `typeCount` changed, skip restore

### Tests

- `Tests/BackendTests/WebTests/WebInputStateTests.swift`
  - `WebFocusSnapshot` construction for text input, textarea, checkbox, range
  - Selection fields nil for non-text types
  - Bail guard logic: count mismatch → skip
  - Tag+type+index matching logic

**Residual risk:** DOM-runtime behavior (`document.activeElement`, `setSelectionRange()` timing after `appendChild`) cannot be unit tested without a browser. Browser verification is **required**, not optional.

### Manual verification — done (#249)

Verified in Chrome on 2026-12-06: cursor, selection (direction included) and focus survive rebuilds from typing and from a timer, for TextField, SecureField, TextEditor and Slider, with each rebuild producing new DOM elements. No console errors from `focus()` / `setSelectionRange()`.

The original steps: run the ParityFocus example in the browser:
1. Type in a TextField, place cursor in the middle
2. Trigger a state change (e.g., toggle a boolean)
3. Verify cursor position is preserved
4. Repeat with text selection active
5. Repeat with a non-text control (Slider) focused
6. Verify no console errors from failed `focus()`/`setSelectionRange()` calls

---

## GTK4 — Done

Implementation complete with suppress semantics aligned to Win32/Web. 12 tests in `GTK4FocusTests.swift` covering focusable input classification, DFS ordering stability, cursor position read/write, and API accessibility. Suppress fix: always saves state, skips only `gtk_widget_grab_focus` when suppressed.

---

## Win32 — Done

7 tests covering focus binding, cursor preservation, multi-field selection, and suppress-focus-with-edit-state. No work needed.

---

## Android — Verified (#249)

`AndroidViewHost.rebuild()` re-renders the full JSON tree. Cursor/selection preservation depends on the Kotlin/Compose layer's diff algorithm, which is not verified by any test in this repo.

**Verified on an emulator (Pixel 9, API 36) on 2026-12-06:** cursor, selection and focus survive rebuilds from typing and from a timer, for TextField, SecureField and TextEditor; Slider keeps focus and value. Compose keeps each field's `TextFieldValue` in `remember`, and a new JSON tree recomposes in place.
- **Caveat:** state is matched by position, and children aren't keyed. A field whose position among its siblings changes during a rebuild (a conditional view appearing above it) would lose its state. Not tested.
- Slider arrow keys didn't move it at all on this harness, which looks like a Slider key-handling gap, not a rebuild problem.

The original manual steps:
1. Type in a TextField, place cursor
2. Trigger state change
3. Check if cursor survives

If Compose handles it, no code change needed. If not, add explicit state preservation to the JSON protocol (e.g., `focusedNodeId`, `selectionStart`, `selectionEnd` fields in the render diff).

---

## IME Composition

IME composition survival (CJK input mid-composition) was not preserved on any platform: a full rebuild recreates the text input, which drops the text being composed.

**Rule (#249):** a rebuild keeps the composition, as SwiftUI does.

**Win32 — Done.** A full rebuild recreates every Edit control, which loses the composition. Each Edit (TextField, SecureField, TextEditor, the `.searchable` field) gets an IME guard subclass (`Win32IMEComposition.swift`): `WM_IME_STARTCOMPOSITION` begins an interactive update on the containing hosts, as a slider drag does, so a full rebuild is deferred; `WM_IME_ENDCOMPOSITION`, `WM_KILLFOCUS` or the Edit's destruction ends it, and the deferred rebuild runs once. Selection restore skips a composing Edit. 6 tests in `Win32IMECompositionTests.swift`. Trade-off: other state shown in the same host (a ticking timer) holds still until the composition ends. Verified with the real Microsoft Japanese IME: on develop the composition vanished on the next tick; with the fix it stayed, with its candidate list, and committed.

**GTK4 — Done (#274).** Same design. Each text input's IME widget (an entry's `GtkText` delegate, or the `GtkTextView`) gets a guard (`GTKIMEComposition.swift`): non-empty `preedit-changed` begins an interactive update on the containing hosts; empty preedit, focus leave or destroy ends it. The host's deferral moved from `scheduleRebuild()` into `rebuild()`, after the in-place attempt, as on Win32, so in-place updates keep applying during an interaction (drop hover included) and only a full rebuild waits. Focus restore skips a composing input. The `.searchable` field keeps its composition even without waiting, since the in-place path replaces only the content below it. 6 tests in `GTK4IMECompositionTests.swift`. Verified with ibus Cangjie: on develop the preedit 我 vanished on the next tick; with the fix it survived 8 ticks and committed.

**Web — Done (#277).** Same design. Web was worse than the other platforms: each composing keystroke writes the binding and rebuilds the host, which replaces the `<input>`, so Japanese input broke even without a timer (`nihongo` came out as `nいhおngお`). Each text input (TextField, SecureField, TextEditor, the `.searchable` field) gets a guard (`WebIMEComposition.swift`): `compositionstart` begins an interactive update on the containing hosts, found by walking up from the field to each host's tagged container; `compositionend`, `blur` or removal ends it, and the deferred rebuild runs once. A field removed without a `blur` (Chrome sends none) ends its composition at the host's next rebuild request. Focus restore skips a composing field. 7 tests in `WebIMECompositionTests.swift`. Difference from Win32 and GTK4: the deferral is still in `scheduleRebuild()`, so in-place text/color updates also wait during a composition; with a text input in the host, the others already do a full rebuild, so the visible result is the same. Verified in Chrome with the macOS Japanese IME for TextField, TextEditor, `.searchable` and a nested stateful view, plus Escape (cancel) and focus moving away (commit). SecureField does not apply: macOS turns the IME off in password fields.

**Android — Verified, no change.** Gboard Japanese on the emulator keeps the composition across timer rebuilds: Compose's `TextFieldValue` carries the composition range and a new JSON tree recomposes the field in place.

---

## Remaining Work

1. Android: key children so a field keeps its state when its position among siblings changes
2. Web: `@FocusState` changes don't reach the view (found during #249 verification; #276)
3. Web (optional): move the interaction deferral from `scheduleRebuild()` into `rebuild()`, after the in-place attempt, to match Win32 and GTK4
