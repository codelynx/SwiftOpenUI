# Proposal: Sections in lazy stacks, and pinned headers and footers (#287)

> **Status: Accepted (2026-12-09, #337).**
> - **Phase 1 (core): done.** `lazyStackRows` splits sections;
>   `LazyStackRow` has `role`, `section` and `scrollID`. A `ForEach` whose
>   content type is `Section` is split without building any item view.
> - **Win32 phase 2: done.** Header and footer rows in stacks; grids (lazy
>   and eager) break their lines at sections (`Win32LazyLineTable`), a header
>   or footer across every track. `ScrollViewReader` finds a section item by
>   its own id. A grid header's alignment across the line follows the grid's
>   default alignment until open question 1 is measured.
> - **Pinning (phase 3)** and the GTK4, Web and Android phases: not started.
> - **Gap found and fixed:** `Section` had no view-builder footer form;
>   `Section { } footer: { }` and `Section { } header: { } footer: { }` now
>   exist, and Win32 shows view headers and footers.

## Problem

`LazyVStack(pinnedViews:)` and the other lazy containers accept
`pinnedViews`, but no backend applies it (`PinnedScrollableViews`: "not
applied yet"). A section header can't stay at the top while its rows
scroll under it.

A deeper problem comes first. `lazyStackRows(of:)` doesn't know about
`Section`: a `Section` in a lazy stack's content becomes **one row**.

```swift
ScrollView {
    LazyVStack(pinnedViews: [.sectionHeaders]) {
        ForEach(groups) { group in
            Section(group.name) {
                ForEach(group.items) { ItemRow(item: $0) }
            }
        }
    }
}
```

So in this example:
- **Not lazy:** each group is one row, built in full with all its items
  when it scrolls into view. A group of 1,000 items builds 1,000 views at
  once, which is what virtualization was meant to avoid.
- **Nothing to pin:** the header is inside that row, at its top. A row
  can't keep part of itself on screen while the rest scrolls away.
- **Wrong look:** the row renders as an eager `Section`, which on Win32
  draws dividers. SwiftUI draws none in a lazy stack (to be measured; see
  open question 1).

## Design

### Core: a section splits into rows

`lazyStackRows(of:)` splices a `Section` into rows of its own:
1. the header (if any);
2. its content's rows, found the same way as the stack's (a `ForEach`
   stays lazy: its rows are built only when shown);
3. the footer (if any).

Sections nest only one level in SwiftUI's lazy stacks. A `Section` inside
a section's content is treated as content (one row), as today.

`LazyStackRow` gains its role, so a backend can tell the rows apart:

```swift
public struct LazyStackRow: Identifiable {
    public enum Role: Equatable {
        case item
        case sectionHeader
        case sectionFooter
    }
    public let id: AnyHashable
    public let role: Role
    /// The section the row belongs to, counted from 0; nil outside any
    /// section.
    public let section: Int?
    ...
}
```

**Identity:**
- **Header and footer:** each is identified by the section's path plus a
  header or footer component.
- **A section's items:** their ids are taken within the section. An element
  id is prefixed by the section's path, so two sections can both have an
  item with id 1. Outside any section, ids stay exactly as today, so
  existing state keys don't change.

**What doesn't change:**
- `Section` outside a lazy container (in a `VStack` or `Form`).
- A string header (`Section("Title")`) becomes a `Text` row.
- For a `List`, see open question 3.

### Backends: layout (phase 2), then pinning (phase 3)

**Phase 2, layout:**
- **Stacks:** the header and footer are ordinary rows; nothing else
  changes.
- **Grids** (`LazyVGrid`, `LazyHGrid`): a header or footer takes a line of
  its own across all the tracks, and a section's items start a new line.
  Win32's lines model computes a line from an index (`index / perLine`);
  that becomes a line table built from the sections.

**Phase 3, pinning:** with `.sectionHeaders`, the header of the section at
the viewport's start stays at the start:
- **Where:** it sits at `max(its own offset, viewport start)`, pushed back
  by the next section's header as that one arrives.
- **Footers:** with `.sectionFooters`, the same at the viewport's end.
- **Drawn on top:** a pinned header is drawn above the items scrolling
  under it.
- **Kept built:** a pinned row stays built while its section is in view,
  like a focused row does on Win32.

Per backend:

| Backend | Phase 2 | Phase 3 (pinning) |
|---|---|---|
| Win32 | The spliced rows go through the existing lazy stack. Grids get the line table. | `Win32LazyStackState` places the pinned header at the visible start in `layoutRows`, works in virtual and non-virtual mode, and works along either axis (a `LazyHStack`'s headers pin at the leading edge). |
| GTK4 | Its own lazy containers take the spliced rows. | `GtkListView` has section headers since GTK 4.12 (`gtk_list_view_set_header_factory`); otherwise an overlay as on Win32. |
| Web | The rows as DOM children. | CSS `position: sticky` on the header row, which also gives the push-back. |
| Android | With the Mac agent. | With the Mac agent. |

## Phases

| Phase | What | Who |
|---|---|---|
| 1 | Core: `lazyStackRows` splices sections; `LazyStackRow.role` and `section`; tests in `Tests/SwiftOpenUITests` | Coordinator (core) |
| 2 | Layout of the spliced rows, per backend, grids included | Each platform |
| 3 | Pinning per backend | Each platform |

Phase 1 changes what every backend sees, so it lands together with
Win32's phase 2. A backend that doesn't handle roles yet still renders the
header, the items and the footer in order, which is already better than one
eager row.

## Open questions

1. **What SwiftUI draws** (Mac agent measurement), for a `Section` in a
   `LazyVStack`, with and without `pinnedViews`:
   - dividers or not;
   - whether the stack's spacing applies between the header and the first
     item;
   - the pinned header's background (do the items show through it?);
   - how a pinned header is pushed off by the next one;
   - the same for a `LazyVGrid` and a `LazyHStack`.
2. **Item identity in sections:** does SwiftUI keep an item's `@State` when
   the item moves to another section with the same id? The design says no,
   since the section path is part of the id. Measure before phase 1.
3. **`List`:** Win32 renders a `List` through a lazy stack, so a `List`'s
   sections would split into rows too, which helps long sections. But a
   `List` has its own section look (header style, separators), and plain
   lists pin their headers by default in SwiftUI. Should phase 1 include
   `List`, or keep its sections as single rows until a `List` phase of its
   own? Proposed: keep them as single rows at first; `List` gets its own
   phase.

## Tests

- **Core:**
  - a `Section` of a `ForEach` splices into header, items and footer rows,
    with roles and section indices;
  - the item views aren't built by splicing;
  - ids are distinct across sections;
  - the ids outside sections are unchanged.
- **Win32:**
  - only the visible rows of a long section are built;
  - a pinned header stays at the top while its items scroll, and is pushed
    off by the next header;
  - a pinned header stays built while its section is in view;
  - the same along x for a `LazyHStack`;
  - a grid's header takes its own line.
