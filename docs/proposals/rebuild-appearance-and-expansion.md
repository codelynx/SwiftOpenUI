# Design note: `onAppear` and expansion across rebuilds (#173, #175)

> **Status: implemented (2026-12-04).** #173 (appearance by identity:
> #177–#180, #185, #204), #175 (restorable widget state: #186–#188) and
> #181 (bound-path navigation: #182, #183, #185) are fixed on every backend
> they affected; see `child-state-reconciliation.md` for RFC #37.
>
> Originally: **accepted (2026-12-04).** Coordinator design note, docs only. It
> maps two cross-backend bugs onto designs that already exist, and sets the
> order of work. It does not add a new API.

## Summary

Every backend gets two things wrong when a view host rebuilds its body:

| Issue | Web | Win32 | GTK4 | SwiftUI |
|---|---|---|---|---|
| #173: `.onAppear` on a rebuild | fires again every rebuild | fires again every rebuild | doesn't fire again (pass) | fires once |
| #173: `.onAppear` on a view first shown in a later rebuild | fires (then again every rebuild) | fires (then again every rebuild) | **never fires** | fires once |
| #175: `DisclosureGroup` without a binding, expanded by the user | collapses | — (not checked) | collapses | stays expanded |
| #175: `OutlineGroup` row expanded by the user | collapses | **stays expanded** (`Win32OutlineModel`) | collapses | stays expanded |

Both come from the same root cause. The backends throw away the native tree
and build a new one, but nothing remembers which views existed before or
what the user did to them. Each backend has improvised its own fix:
- Web fires `onAppear` on every render.
- Win32 fires it whenever it creates the widget, and keeps its own expanded
  set for `OutlineGroup`.
- GTK4 skips `onAppear` when the host is already mapped.

None of these matches SwiftUI.

**Recommendation:**
- **#175:** build `docs/proposals/restorable-widget-state.md`. It's already
  signed off and covers exactly this, but was never implemented.
- **#173:** implement it on top of RFC #37's view identity and its
  definition of a render pass.

No third mechanism is needed.

## Evidence

All on develop `591c7b7`:

- **Web:** found while testing #172 and #174 in Chrome (Mac agent reports
  34 and 35).
  - `OnAppearView.webCreateElement` calls `action()` on every render.
  - `DisclosureGroup` opens `<details>` only from `isExpanded`.
- **Win32:** probe test `Win32OnAppearRebuildTests` (local branch
  `probe/win32-onappear-rebuild`).
  - `onAppear` count: 1 after the first render, 3 after two rebuilds.
  - The cause: `OnAppearView.winCreateWidget` queues the action every time
    the widget is created.
- **GTK4:** probe tests `GTK4AppearExpansionProbeTests` (branch
  `probe/gtk4-onappear-expansion`, `49d5715`).
  - **A and C pass:** a rebuild doesn't fire `onAppear` again.
  - **B fails:** a view that first appears in a later rebuild never gets
    `onAppear`.
  - **D fails:** both expanders collapse, even on a text-only update.
  - A control case shows that `.onAppear` alone forces the full-rebuild
    path.
- **Core:** `_OutlineRow` (`Views/OutlineGroup.swift`) builds
  `DisclosureGroup(isExpanded: false)`. That's a constant: no binding, no
  `onExpandedChange`. `DisclosureGroup` is a primitive (`Body = Never`), so
  there's no `@State` anywhere to hold the expansion.

## #175: expansion is restorable widget state

The user's expansion of a `DisclosureGroup` or `OutlineGroup` row that has
no binding is **UI-only state**. It never enters a `StateStorage`. That's
exactly what `restorable-widget-state.md` covers:
- save an opaque token keyed by view identity before teardown;
- restore it into the matching new widget after the rebuild;
- on a collision, skip the restore rather than restore into the wrong
  widget.

GTK4 and Win32 signed it off in July 2026 ("Core lifecycle is cleared to
build"), but nothing in `Sources/` uses it yet.

What this adds to that proposal:

1. **Scope.** Add a standalone `DisclosureGroup` without a binding as a
   restorable host, next to `OutlineGroup`. On Web and GTK4 it's a native
   widget with an open flag (`<details open>`, `GtkExpander`). The token is
   one `Bool`.
2. **Existing ad-hoc instances to fold in later, not blockers:**
   - Win32's `Win32OutlineModel.expanded` (already survives re-renders);
   - Web's scroll-offset restore from #172 (by position);
   - Web's focus restore.
   Each was written to the same save/restore shape. Once the shared contract
   lands, they move onto it and get identity keys instead of position.
3. **Bound groups are unaffected.** `DisclosureGroup(_:isExpanded: Binding)`
   keeps its state in the app's `@State`, and a rebuild re-reads it. Only
   groups without a binding need the token.

**Rejected:** giving `DisclosureGroup` core `@State`. It would need
`DisclosureGroup` to become a composite view with a body, so that RFC #37's
store could carry its state. That changes a primitive that every backend
renders natively, for state the native widget already holds. The
restorable-state path keeps it native.

## #173: appearance needs identity and a render pass

`onAppear` means "this view's identity is present now and wasn't before".
`onDisappear` is the reverse. Both need two things no backend has today:

1. **A per-view identity that is stable across renders.** RFC #37 defines
   one: an explicit id (`.id()`, `ForEach` element), otherwise the
   view-tree path. The path records container index and `if`/`switch`
   branch, not a counter.
2. **A definition of when a render is complete.** RFC #37's section 3:
   - only a **full structural rebuild** of a host's body is a pass;
   - narrow in-place updates are not passes;
   - children that are alive but not on screen (unselected tabs, pushed
     destinations, lazy rows out of range) are pinned.

With those two, appearance is a set difference per host:

- During a pass, each `OnAppearView` / `OnDisappearView` the backend
  renders reports its identity to the host's tracker (core).
- At the end of the pass, core compares the set with the previous pass:
  - **new identities:** schedule `onAppear`, after the native tree is in
    place, through each backend's existing deferral (Win32
    `runOnMainThread`, GTK4 `map`/idle, Web next frame);
  - **identities that are gone:** schedule `onDisappear`;
  - **identities in both:** nothing.
- A narrow update isn't a pass, so it never fires either one. That lets
  GTK4 drop the "`.onAppear` forces a full rebuild" behavior the probe found.
- The first render of a host is a pass against an empty set, so everything
  appears once, as today.

This replaces all three improvisations:
- Web's fire-on-render;
- Win32's fire-on-create;
- GTK4's skip-when-mapped, which is why GTK4 misses a view shown later.

It also gives `onDisappear` correct semantics on Win32, whose comment says
it fires only when the whole host is destroyed.

**Dependency.** This needs RFC #37's identity type and pass boundary. It
doesn't need RFC #37's state store, so it can land as soon as those two
pieces exist in core, even before Win32 and Web adopt the store.

**Interim option, rejected as the end state:** a per-host "already
rendered once" flag (`web-parity-plan.md` option 1). It fixes "fires again
every rebuild" on Web and Win32, but copies GTK4's bug: a view shown later
by an `if` never fires. It's acceptable only as a stopgap if RFC #37 slips.

## Shared identity

`restorable-widget-state.md` (Q3) and RFC #37 (section 5) already agree to
key by explicit id first. RFC #37 adds the view-tree path as a fallback.
This note uses the same identity for appearance tracking. That's one
identity type in core, used three ways:
- the child state store (RFC #37);
- restorable widget tokens;
- the appearance tracker.

Building it once, with its collision rule (skip, never misattribute), is
the shared first step.

## Order of work

1. **Core: identity + pass boundary.** These are RFC #37's sections 1 and 3.
   Track the view-tree path during body evaluation, and give hosts a
   begin/end-pass hook. Unit tests cover:
   - structural paths;
   - an `if` sibling not shifting identity;
   - explicit ids across reorder;
   - collisions.
   **Found while building step 1:** the compiler builds every
   multi-statement body with `ViewBuilder.buildPartialBlock`, which
   flattened `if` branches and `ForEach` rows into one `ViewList` before
   any backend saw them. So a flat `children` index can't be the
   structural path: it shifts when an `if` above a view shows or hides. Step 1
   therefore keeps each child's path in `ViewList` (statement index, branch,
   `ForEach` element id) next to the flat `children`, which is unchanged for
   layout. Backends get the paths from `identifiedChildren(of:)`.
2. **Core: appearance tracker (#173).** Unit tests for the set difference
   and for "a narrow update is not a pass".
3. **Backends adopt the tracker (#173).** Win32 first: its probe is ready.
   Then GTK4: probes A–C must pass, B included. Then Web.
4. **Core: restorable-widget-state lifecycle (#175).** As already signed
   off, keyed by the shared identity.
5. **Backends adopt restorable state (#175).** `DisclosureGroup` and
   `OutlineGroup` on GTK4 (probe D) and Web, then scroll. Fold in Win32's
   outline model and Web's #172 scroll restore.
6. **RFC #37's state store** proceeds on its own track, reusing step 1.

The probe branches are the acceptance tests:
- `probe/win32-onappear-rebuild` for Win32;
- `probe/gtk4-onappear-expansion` for GTK4.

They stay off develop until the step that makes them pass, so the suite
stays green.

## Implementation decision: write-through, not a capture walk (#175)

`restorable-widget-state.md` sketched a capture walk: before teardown,
walk the outgoing widget tree for `RestorableStateHost`s and stash each
one's token; after the rebuild, walk again and restore. With the shared
identity from step 1, a simpler shape gives the same result:

- `RestorableStateStore` (core) keeps UI-only state per `ViewIdentity`,
  one store per host lifecycle, next to the `ViewPassRecorder`.
- **Write-through:** when the user changes a widget's UI state (expands
  a group, scrolls), the widget writes it under the identity it was
  rendered with. No walk of the outgoing tree, so backends don't need to
  attach an identity to every native widget.
- **Restore at render:** a widget rendered in a pass reads its state from
  the store.
- **Release:** after each pass the store keeps only the identities still
  present (pinned views included) and drops collisions. A view that goes
  away loses its state, as in SwiftUI.
- A stateful child's store moves with its lifecycle, so its widgets keep
  their state when the parent rebuilds.

Win32 also needed a way to rebuild when only such state changed:
`scheduleFullRebuild()` skips the unchanged-inputs check and the narrow
text/color path. On Win32, a `DisclosureGroup` without a binding
previously couldn't be expanded at all.

## Decisions (2026-12-04, project owner)

1. **RFC #37 is accepted in full** (PR #37), including the child-state
   store. Step 1 starts from its sections 1 and 3.
2. **No interim per-host flag for #173.** Web and Win32 keep their
   current behavior until the core tracker lands (steps 1 to 3).
3. **Web's #172 scroll restore moves to identity keys in step 5**, when it
   folds into the restorable-widget-state contract.
