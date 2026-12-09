# Proposal: Text wrapping on Win32 (#342)

> **Status: Implemented (2026-12-09), all four phases.** Win32 only. No core API change.
>
> Phase 1 has no "contains wrapping text" flag yet: containers always ask their children, and a text label answers at once when it gets its natural width. The full Windows suite ran in about the same time; the flag can follow if a large tree shows the cost.

## Problem

On Win32, a `Text` never wraps on its own:
- it is a Static control created with `SS_LEFTNOWORDWRAP`;
- it is measured as one line;
- given less width than that line needs, it stays one line and is cut off.

For example, a 60-character sentence given 300 px is 300 × 23 px and cut off. SwiftUI wraps it onto two lines and grows taller.

Only `.lineLimit(_:)` turns wrapping on today. `winApplyLineLimit` switches the style to `SS_LEFT` and measures the wrapped height at the label's width at that moment, which is before layout has given it its final width.

`.lineSpacing()` is a pass-through for the same reason: it only matters once text has several lines.

## Why the existing size propagation isn't enough

Every Win32 view has one natural size (`naturalSizes` in a stack's layout info, `Win32NaturalSizer`). Containers place children from it:
- a `VStack` gives a child `min(natural width, its width)`, and the child's natural height along the axis;
- when a child's size changes, `winPropagateNaturalSize` records the new natural size up the tree and resizes each node to it before its parent places it.

A wrapping text has no single natural height: its height depends on the width it gets. If it reported its wrapped height through propagation, propagation would first resize it to its natural (single-line) width, where it is one line tall again. Each report would undo the last.

## Design

### Height for width

A new function, used by layout code:

```swift
/// How tall `hwnd` is when it is `width` px wide.
func win32HeightForWidth(_ hwnd: HWND, _ width: Int32) -> Int32
```

What it returns depends on the view:
- **Text label:** `DrawTextW` with `DT_WORDBREAK | DT_CALCRECT` at `width`, capped by its line limit, plus line spacing (phase 3).
- **VStack:** each child's height at the width the stack gives it (`min(natural width, width)`, or `width` if it expands), summed with the gaps.
- **HStack:** the tallest child at the width the stack's main-axis layout gives it.
- **ZStack:** the tallest child at `width`.
- **Padding, frame and the other wrappers:** the child's height at `width` minus the insets, plus the insets. A fixed `.frame(height:)` keeps its height.
- **Anything else:** its natural height, as today.

Natural widths don't change: a text's natural width stays its single line. A window that sizes itself to its content is still as wide as the longest line, and it wraps when made narrower, as on macOS.

**Fast path:** only subtrees with a wrapping text need this. A flag set when a text label is created, and passed up as expand flags are, lets the function return the natural height right away everywhere else. That keeps layout as fast as today for views without text.

### Using it in layout

Layout code that sets a child's height from its natural height asks `win32HeightForWidth` instead, at the width it is giving the child:
- **VStack:** works out each child's width first (it already does, for alignment), then the heights along the axis. A wrapped text grows the stack.
- **The root host and `ScrollView` content:** height at the visible width.
- **Padding, frame, ZStack:** the same for their child.
- **HStack:** heights across the axis.

When a stack's height at its width changes, its parent must lay out again. That goes through the existing natural-size report, but the reported height is the height at the stack's current width, and the stack isn't resized to its natural width first. Because widths never depend on heights, this settles in one pass down the tree.

### The label

- **Style:** `SS_LEFT` (wrapping), or `SS_CENTER`/`SS_RIGHT` for `.multilineTextAlignment`. `SS_CENTERIMAGE` stays only while the text fits on one line; it is a single-line style.
- **Line limit:** `.lineLimit(n)` caps the lines in its height for width, and `.lineLimit(1)` keeps today's single line. `winApplyLineLimit` folds into this.
- **`.fixedSize()`:** a fixed-size subtree doesn't wrap. Its height for width is its natural height, and its width is its natural width, so it isn't compressed. Today `FixedSizeView` is a pass-through.

## Phases

| Phase | What |
|---|---|
| 1 (done) | `win32HeightForWidth`; text labels wrap; VStack, wrappers, ZStack, root host and `ScrollView` content use it; `.lineLimit` and `.fixedSize` folded in |
| 2 (done) | HStack compression: a text in an HStack that doesn't fit gets less than its natural width, down to its longest word, by `layoutPriority`, and wraps. Today an HStack never shrinks a text. |
| 3 (done) | `.lineSpacing()`: wrapped text is drawn by the label's own paint handler, line by line with the extra spacing, and its height for width includes it |
| 4 (done) | Lazy stacks and grids: a row's height is its height at the row's width (`Win32LazyStackState.buildRow` measures the window today) |

## Tests

- **Wrapping:** a long text in a 300 px `VStack` wraps to two lines, its label grows, and the stack grows by as much.
- **Frame:** `.frame(width: 120)` wraps the text inside to its width.
- **Growing back:** widening the window unwraps it, with the natural width unchanged.
- **Limits and sizing:**
  - `.lineLimit(1)` stays one line; `.lineLimit(2)` caps at two lines;
  - `.fixedSize()` doesn't wrap;
  - `.multilineTextAlignment(.center)` centers each line.
- **No change elsewhere:** a view without text lays out exactly as today (the fast path).
- **ScrollView:** a vertical `ScrollView` of long texts wraps them at its visible width, and its content height includes the wrapped lines.

## Open questions

1. **Width at first layout.** A new tree is laid out at its natural size before its parent sizes it, so the first pass sees no wrapping. The heights settle when the parent gives the real width. Does that cause visible flicker? It shouldn't: both passes happen before the window paints.
2. **Natural height reported up.** A stack inside an `HStack` reports its height at its current width. Is a cached height per width enough, or does it need recomputing per layout? Proposed: cache the last width and height per label.
