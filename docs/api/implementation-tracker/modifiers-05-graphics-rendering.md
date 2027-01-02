# Graphics and Rendering Modifiers

Summary: 38 total, 10 implemented, 0 partial, 28 missing.

## Graphics and Rendering Modifiers (~53)

38 total, 10 implemented, 0 partial, 28 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `aspectRatio` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AspectRatioModifier.swift` | GTK4/Web: CSS aspect-ratio + object-fit; Win32: SetWindowPos; Android: only on a resizable Image of a file |
| `blendMode` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `blur` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AppearanceModifiers.swift` | GTK/Web: CSS filter blur; Win32: content drawn with Direct2D (Text, Color, Divider, .padding/.background/.foregroundColor/.font and the effects over them, and a fixed centered .frame(width:height:) around them) is blurred on the CPU and spreads 3 radii past its bounds (with layered child windows, subsystem 6.2: drawn with alpha into a see-through halo window, so views beside it show through; otherwise over a copy of the background in a lifted layer, docs/proposals/win32-visual-overflow.md), clicks in the spread passing through, and a changed radius animates; native controls and other content (with layered child windows) stay live in a nearly invisible window and are drawn blurred from WM_PRINT snapshots refreshed when they repaint, otherwise shown unblurred |
| `brightness` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `clipped` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ClipModifiers.swift` | GTK/Web: overflow hidden; Win32: CreateRectRgn |
| `clipShape` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ClipModifiers.swift` | GTK: CSS border-radius + overflow; Win32: SetWindowRgn, made again on every resize; Web: CSS clip-path. Custom shapes: GTK, Win32 and Web clip to the path, also after a resize; GTK needs 4.14 when building (a rectangle before that), and clipped-away parts inside the view still take clicks. Android describes supported shapes for Compose |
| `colorEffect` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `colorInvert` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `colorMultiply` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `compositingGroup` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `containerShape` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `contentTransition` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `contrast` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `distortionEffect` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `drawingGroup` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `geometryGroup` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `grayscale` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `hueRotation` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `keyframeAnimator` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `layerEffect` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `luminanceToAlpha` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `matchedGeometryEffect` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `opacity` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AnimationModifier.swift` | Win32: content drawn with Direct2D fades on its surface; other content, native controls included, fades as a layered child window (needs the executable linked at subsystem 6.2, see docs/porting/platform-notes.md; otherwise shown unfaded) |
| `perspectiveRotationEffect` | Curated only | visionOS 1 | Current | Missing | `-` | visionOS-only |
| `phaseAnimator` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `projectionEffect` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `rotation3DEffect` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `rotationEffect` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/RotationModifier.swift` | GTK/Web: CSS transform; Win32: D2D SetTransform for content drawn with Direct2D, keeping the unrotated size in layout and drawing past it through a lifted layer, and animating a changed angle; native controls (with layered child windows) are drawn rotated from WM_PRINT snapshots and stay usable, clicks on the drawing reaching them |
| `saturation` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `scaledToFill` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AspectRatioModifier.swift` | Convenience for .aspectRatio(nil, contentMode: .fill) |
| `scaledToFit` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AspectRatioModifier.swift` | Convenience for .aspectRatio(nil, contentMode: .fit) |
| `scaleEffect` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AnimationModifier.swift` | Win32: scales content drawn on a D2D surface (Text, Color, shapes, and .padding/.background/.foregroundColor/.font/.opacity over them) with a transform about the center, keeping the unscaled size in layout and drawing past it through a lifted layer (docs/proposals/win32-visual-overflow.md); native controls (with layered child windows) stay live in a nearly invisible window and are drawn scaled from WM_PRINT snapshots, clicks on the drawing reaching them |
| `shadow` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ShadowModifier.swift` | Offsets default to 0 (centered), as in SwiftUI. The radius is the blur's standard deviation (σ), as measured on macOS; every backend matches within about 10%. GTK/Web: CSS box-shadow with a blur of 2 × radius (a CSS blur length is 2σ); GTK draws it past the view with no margin, so layout is unchanged, as in SwiftUI (#395); Win32: the shadow color Gaussian-blurred (sigma = radius) and moved by the offset, drawn past the view through a lifted layer (docs/proposals/win32-visual-overflow.md), so layout is unchanged; with layered child windows (subsystem 6.2) the shadow is a per-pixel see-through halo window, so views beside it show through it, otherwise neighbors' windows are left out of the halo; follows the bounds, not the shape. Android: of what the view draws, blurred, from version 12 (API 31); none before |
| `transaction` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `transform3DEffect` | Curated only | visionOS 1 | Current | Missing | `-` | visionOS-only |
| `transformEffect` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `transition` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `visualEffect` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
