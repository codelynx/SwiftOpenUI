# Layout and sizing

[Documentation](../index.md) · [View reference](views.md) · [Coordinates and scaling](../architecture/logical-coordinates.md)

A parent offers space. Each child has an ideal size and constraints. A stack divides its axis among children and aligns them on the other axis. Native text measurement and platform controls can change the result. Use logical points and let the renderer handle device scale.

## Make room for a label

```swift
struct DownloadRow: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("Preparing the project archive")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("75%")
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(8)
        .frame(width: 220)
    }
}
```

Run this at widths 220 and 140. Remove the last two modifiers on the percentage and compare which text wraps. Horizontal fixed sizing asks to preserve its ideal width. Priority influences competition for space. A longer label can still overflow when minimum sizes exceed the available width. Applying padding inside the fixed frame leaves less room for content than padding outside it.

The [shared stack calculation](../../Sources/SwiftOpenUI/Layout/StackSpaceDistribution.swift) starts with fixed sizes and minimums. Flexible children share the remaining length by priority, respecting caps. Spacers share any surplus. With 200 points after gaps, a fixed child of 40 and two equal flexible children receive 40, 80 and 80. Cap the first flexible child at 50 and the result becomes 40, 50 and 110.

GTK4 and Win32 use stack priorities, Web applies flex sizing, and Android compresses lower-priority row children first. Win32 and Android have limited vertical fixed sizing. Check [backend differences](../architecture/swiftui-parity-matrix.md#modifiers) before relying on a specific wrap point.

## Align columns

```swift
struct Receipt: View {
    var body: some View {
        Grid {
            GridRow {
                Text("Tea")
                Text("$3")
            }
            Divider()
            GridRow {
                Text("Paid in full").gridCellColumns(2)
            }
        }
    }
}
```

A regular cell contributes to its column's width. The last cell spans two columns. A child directly inside the grid, such as this divider, spans the whole grid. An explicit-row grid uses 8 points of default spacing. SwiftOpenUI also provides `Grid(columns:spacing:)` for auto-wrapping, with zero default spacing. Prefer explicit rows when sharing with Apple SwiftUI.

## Choose a container

- Use `VStack` or `HStack` for one axis, `ZStack` for overlapping children and `Grid` when columns must align across rows.
- For long data sets, check virtualization per [lazy container](../architecture/swiftui-parity-matrix.md#views). Android can lay out fallback content eagerly.
- `ViewThatFits` has platform limits. Android uses the first candidate and Web selects on initial mount. The public SwiftUI custom `Layout` protocol is unavailable.

Try [LayoutStress](../../Examples/Showcase/LayoutStress/main.swift) and [Calculator](../../Examples/Showcase/Calculator/main.swift) for real combinations.
