# Adjacent APIs

Items mentioned in the curated reference that do not fit cleanly into the direct `View` or `View`-modifier inventories.

## View-Adjacent

9 total, 4 implemented, 0 partial, 5 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `ActionSheet` | Curated only | iOS, tvOS 13 | Deprecated | Missing | `-` | Yes (iOS 15) — use .confirmationDialog |
| `DocumentGroup` | Curated only | iOS, macOS 11, visionOS 1 | Current | Missing | `-` | - |
| `ImmersiveSpace` | Curated only | visionOS | Current | Missing | `-` | - |
| `NavigationPath` | Curated only | iOS, macOS 13, watchOS 9, tvOS 16, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Navigation/NavigationPath.swift` | A bound path drives stack content. GTK4, Win32 and Web recreate pushed pages from path values. Android handles push, pop and back with a host and uses path values as fallback titles. |
| `Path` | Curated only | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Path.swift` | - |
| `Settings` | Curated only | macOS | Current | Missing | `-` | macOS only in SwiftUI |
| `Volume` | Curated only | visionOS | Current | Missing | `-` | - |
| `Window` | Curated only | macOS | Current | Implemented | `Sources/SwiftOpenUI/App/Window.swift` | Single-instance identified scene; GTK4 + Win32 render it and support openWindow(id:) (OpenWindowAction). As in SwiftUI, only the app's first scene opens at launch, or the windows with .defaultLaunchBehavior(.presented) instead. Where SwiftUI opens nothing (the first scene is a MenuBarExtra or is suppressed), the first WindowGroup without an id opens, as nothing else can open it |
| `WindowGroup` | Curated only | iOS, macOS 11, watchOS 7, tvOS 14, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/App/App.swift` | Title + content, and an optional id: as in SwiftUI, each openWindow(id:) opens a new window with its own state (GTK4, Win32). No WindowGroup(for:). Centers its root view on each axis where the view doesn't expand (Win32; GTK4 #137; Web #147) |

## Modifier-Adjacent

1 total, 0 implemented, 1 partial, 0 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `withAnimation` | Curated only | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Partial | `Sources/SwiftOpenUI/Modifiers/AnimationModifier.swift` | Top-level function \| Public surface exists, but only 1 overload(s) are present vs 2 in the curated reference families. \| GTK4 interpolates opacity, offset, scale and rotation. Win32 and Web support selected transitions. Android applies the state change without animation. |
