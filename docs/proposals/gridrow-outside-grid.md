# Proposal: A GridRow Outside a Grid Acts Like a Group

> **Status: Implemented, for issue #261, rule 2:** core and Win32 #268, GTK4 #269; Android and Web already behaved this way. Rule 1 (a Grid
> child that isn't a GridRow spans every column) is done on every backend:
> Android #260, Win32 #262, Web #264, GTK4 #265.

## Problem

In SwiftUI, a `GridRow` used outside a `Grid` acts like a `Group`: its cells
join the enclosing container's layout.

```swift
VStack {
    GridRow { Text("a"); Text("b") }   // SwiftUI: a above b
}
HStack {
    GridRow { Text("a"); Text("b") }   // SwiftUI: a beside b
}
```

| Backend | Today |
|---|---|
| Android | Group (#260) |
| Web | `display: contents`, which already behaves like a Group (checked in Chrome, report 56) |
| GTK4 | an HStack (`GTKRenderer.swift`, `extension GridRow`) |
| Win32 | an HStack (`extension GridRow: WinRenderable`) |

It's rare in practice, so this is low priority.

## Why GridRow can't simply be transparent

`Group`, `ForEach` and conditionals are `TransparentMultiChildView`, and
`listElements(of:)` reports them as list content. `ViewBuilder` splices list
content into the enclosing block when it builds it (`statementChildren` in
`ViewBuilder.swift`). The builder doesn't know which container it builds for.
So if `GridRow` were transparent, the builder would splice each row's cells
into the Grid's content:

```swift
Grid {
    GridRow { A; B }   // spliced: the Grid would see A, B, C, D,
    GridRow { C; D }   // with no rows left
}
```

The same applies to `listElements` anywhere a Grid collects its rows,
including `ForEach { GridRow … }`.

## Design: transparent at render time, in stacks only

- **Core** keeps `GridRow` as it is (a `MultiChildView`, not transparent) and
  adds one helper next to `listElements`:

  ```swift
  /// The views a STACK lays out for `view`: list content's elements
  /// (`listElements`), or a loose GridRow's cells at their own paths, or nil.
  public func stackElements(of view: any View) -> [(path: ViewPath, view: any View)]?
  ```

  A GridRow's cells come from `identifiedChildren(of:)`, so each keeps its own
  path and state.

- **Backends** call `stackElements` where their stacks (VStack, HStack, ZStack,
  and the generic multi-child fallback) collect children today with
  `listElements` / `isDistributedList`. A GridRow there then contributes its
  cells to the stack's axis, like a Group.

- **Grids are unaffected.** Each Grid renderer collects its rows with its own
  code (`gtkCollectGridRows`, Win32's `rowChildren`, Web's explicit-row branch,
  Android's `grid` node), which stops at GridRow and never calls
  `stackElements`.

- **A GridRow rendered on its own** (a root, or a single child that isn't in a
  stack) renders as a Group does on that backend.

## Plan

1. Core: `stackElements(of:)` and tests (a GridRow's cells with their paths;
   list content unchanged; a GridRow inside a Grid's content is still one row).
2. GTK4 and Win32: use it in the stack child collection; the GridRow renderer's
   HStack fallback becomes Group-like. Tests: a GridRow in a VStack stacks, in
   an HStack it sits in a row.
3. Web and Android: nothing visible should change. Check that a GridRow in a
   stack still matches SwiftUI.

## Out of scope

- How a flexible child (a `Divider`) sizes a whole Grid (#266).
