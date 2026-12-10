# GTK4/Win32: `.textSelection(.enabled)` not available

> **Status (2026-12-09):** implemented on both. GTK4: `gtk_label_set_selectable`
> on subtree labels. Win32: each Text below is a read-only multi-line Edit
> (mouse selection, Ctrl+C, Copy menu), set through the environment so a
> rebuilt child keeps it.

## Summary

`.textSelection(.enabled)` is macOS-only, so shared code that wants
user-selectable label text must guard it with `#if os(macOS)`. On
GTK4, selectable text maps naturally to `gtk_label_set_selectable`;
Win32 needs a read-only selectable control or equivalent.

Unlike the cosmetic-modifier cluster, this one is mildly *functional* —
without it, Linux/Windows users cannot select/copy path and summary
text — so a real implementation (not just a no-op) is the goal, though a
no-op signature would already remove the guards.

## Synca call sites (parity drivers)

- `apple/Synca/Synca/Views/CompareResultView.swift` — L571 (sync summary status line), L1069 (path label)

## Proposed resolution

Declare `.textSelection(_:)` on the shared view protocol. GTK4:
`gtk_label_set_selectable(true)` on `.enabled`. Win32: read-only
selectable static/edit control (or defer to no-op with signature
present).

## Acceptance

- Synca CRV drops both `#if os(macOS)` guards around `.textSelection`.
- GTK4 label text is selectable at runtime (verified on real hardware — Linux-side agent).
- `Examples/Parity` entry with a selectable Text on all backends.

## Resolution (GTK4 implemented, Linux-side)

Implemented `.textSelection(_:)` with a real GTK4 backing (not a no-op):

- **Core** (`Modifiers/TextSelectionModifier.swift`): `TextSelectability`
  enum (`.enabled`/`.disabled`) + `TextSelectionView<Content>` wrapper +
  `View.textSelection(_:)`. Mirrors the `MonospacedDigitView` pattern —
  `body: some View { content }`, so backends without an override pass
  through automatically.
- **GTK4** (`GTKRenderer.swift` + `shim.h`): `TextSelectionView`
  `GTKRenderable` extension renders the wrapped content, then walks the
  subtree with `findAllGtkLabels` (same helper `LineLimitView` uses) and
  calls a new `gtk_swift_label_set_selectable` shim (`GTK_IS_LABEL`-guarded)
  → `gtk_label_set_selectable` on each. Walking the subtree — rather than
  the top widget only — means it stays correct even if a Text's modifiers
  render to a container, and gives subtree-propagating semantics.
- **Win32**: no code needed — falls back to the `body` pass-through
  (same as `MonospacedDigitView`), so the modifier compiles and is inert
  there until a Win32 selectable-control impl lands.

Synca guards removed (CRV status line + path row); GTK4 build green,
SwiftOpenUI test suite green.

**Remaining for full close:** runtime confirmation that a GTK4 label is
actually mouse-selectable (needs an interactive session, not just a
build), plus the macOS-reference `Examples/Parity` entry. When verifying,
drag-select the **truncated** status-line / path text specifically —
that's the ellipsized case, and the only place a container-wrapping
regression could hide. (Structurally de-risked: `LineLimitView` /
`TruncationModeView` set ellipsize as label properties and return the
same `GtkLabel`, and this modifier now walks the subtree for labels
anyway — but the interactive check is the definitive confirmation.)
