# Drawing with Canvas

[Documentation](../index.md) · [SimplePaint](../../Examples/Showcase/SimplePaint/main.swift) · [Logical coordinates](logical-coordinates.md)

Use a `Canvas` when one view needs to draw a collection of paths. Use a shape view for a single declarative fill, stroke or clipping boundary. Canvas and shape support are separate capabilities.

## Draw in logical points

```swift
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#else
import SwiftOpenUI
#if canImport(BackendGTK4)
import BackendGTK4
#elseif canImport(BackendWin32)
import BackendWin32
#elseif canImport(BackendWeb)
import BackendWeb
#endif
#endif

struct RoutePreview: View {
    var body: some View {
        Canvas { context, size in
            var route = Path()
            route.move(to: .init(x: 8, y: size.height / 2))
            route.addLine(to: .init(x: size.width - 8, y: 8))
            context.stroke(route, with: .color(.blue),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
        .frame(width: 180, height: 60)
    }
}
```

The [layout-sized initializer](../../Sources/SwiftOpenUI/Views/Canvas.swift) gives the drawing closure the current size. The older three-argument closure receives explicit integer dimensions. Use the size passed to the closure for responsive drawing. The backend handles display scaling.

**Backend imports.** The drawing operations are extensions in the renderer. In a standalone target import the matching backend alongside SwiftOpenUI. See SimplePaint for conditional imports and Apple SwiftUI equivalents.

| Backend | Drawing path | What to verify |
|---|---|---|
| [GTK4](../../Sources/Backend/GTK4/Rendering/GTKRenderer.swift) | Cairo fills and strokes. Shared path conversion handles lines, curves and arcs. | Check clipping after resize. Custom shape clips use the path on GTK 4.14+ and a rectangle on older versions. |
| [Win32](../../Sources/Backend/Win32/Rendering/WinRenderer.swift) | Direct2D geometry. Stroke styles translate dash lengths from points to multiples of line width. | Check thin strokes and custom paths at multiple display scales. Some drawing operations are limited. |
| [Web](../../Sources/Backend/Web/Rendering/WebRenderer.swift) | Canvas 2D path operations include cubic curves, arcs, ellipses, fills and dashed strokes. | Resize the canvas and draw a solid line after a dashed one to check stroke state. |
| Android | The core's `DrawingRecorder` lists what the closure draws, and Compose plays it back. | A scale counts for the whole of a path, also for points added before it. |

The shared [Path](../../Sources/SwiftOpenUI/Views/Path.swift) exposes cubic curves via `addCurve(to:control1:control2:)`. For a quadratic curve with endpoints A and B and control Q, use cubic controls A + ⅔(Q − A) and B + ⅔(Q − B). Check the actual backend before depending on transforms, filters, text or image drawing.

Keep application geometry in model state. Recreate the paths during drawing and handle gestures on the surrounding view. Compare the [original design](../proposals/unified-canvas-api.md) and [historical comparison](../archive/snapshots/canvas-parity.md) for context.
