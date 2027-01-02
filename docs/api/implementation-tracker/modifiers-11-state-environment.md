# State, Environment, and Deprecated Modifiers

Summary: 34 total, 11 implemented, 0 partial, 23 missing.

## State and Environment Modifiers (~20)

12 total, 4 implemented, 0 partial, 8 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `anchorPreference` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `environment` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/EnvironmentModifiers.swift` | KeyPath + Value |
| `environmentObject` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/EnvironmentModifiers.swift` | ObservableObject |
| `equatable` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `id` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/ScrollViewReader.swift` | Explicit identity and a scroll target within the surrounding reader (#599). Android uses identity for state but cannot scroll to the ID. |
| `modelContainer` | Curated only | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `modelContext` | Curated only | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `onPreferenceChange` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `preference` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `tag` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TagModifier.swift` | Thread-local tag propagation for selection controls |
| `transformEnvironment` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `transformPreference` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |

## Deprecated Modifiers and Replacements (~52)

22 total, 7 implemented, 0 partial, 15 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `accentColor` | Both | - | Deprecated | Missing | `-` | iOS 17 |
| `accessibility` | Both | - | Deprecated | Missing | `-` | iOS 14 |
| `actionSheet` | Both | - | Deprecated | Missing | `-` | iOS 15 |
| `alert` | Both | iOS, macOS 10.15, watchOS 6, tvOS 13, visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AlertModifier.swift` | Batch B: title + isPresented + actions/message + error families via simplified AlertButton[] + String API. The view-builder forms (actions: / message:, also with presenting:) are built in core into that API: each Button's title, role and action, and the message's Texts, so every backend shows them. A TextField or SecureField in actions becomes one of AlertModifierView.textFields, shown by GTK4 only so far (entries above the buttons); Win32, Web and Android leave them out. A custom view in actions is read through its body, as in SwiftUI; other views are left out. GTK: modal dialog; Win32: task dialog; Web: modal overlay; all three with the buttons and the Return and Escape keys as SwiftUI has them (core's DialogButtons). Without a cancel button the dialog stays open on Escape, and a window's close button does what Escape does. Win32 defaults to Cancel when a default is required and no other button qualifies. Android uses supplied buttons or OK. Outside dismissal clears the binding without running a cancel action. |
| `animation` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/AnimationModifier.swift` | Preferred \| GTK4 uses a frame clock for four effects with withAnimation. The value argument alone does not trigger interpolation. Win32: .offset, and .opacity/.scaleEffect/.rotationEffect/.blur radius on content drawn with Direct2D, animating from the value they had in the last pass, a stack of opacity/scale/rotation animating as one; Web: CSS transition with two-phase rebuild; Android renders the content directly without interpolating the change. |
| `autocapitalization` | Both | - | Deprecated | Missing | `-` | iOS 15 |
| `background` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ShapeStyles.swift` | Modern API \| Color and arbitrary view overloads |
| `colorScheme` | Both | - | Deprecated | Missing | `-` | iOS 15 |
| `coordinateSpace` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | Replaces deprecated coordinateSpace(name:) |
| `cornerRadius` | Both | - | Deprecated | Implemented | `Sources/SwiftOpenUI/Modifiers/CornerRadiusModifier.swift` | iOS 17 \| GTK/Web: CSS; Win32: SetWindowRgn rounded region |
| `disableAutocorrection` | Both | - | Deprecated | Missing | `-` | iOS 16.4 |
| `edgesIgnoringSafeArea` | Both | - | Deprecated | Missing | `-` | iOS 14 |
| `foregroundColor` | Both | - | Deprecated | Implemented | `Sources/SwiftOpenUI/Modifiers/StyleModifiers.swift` | iOS 17 |
| `mask` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `menuButtonStyle` | Both | - | Deprecated | Missing | `-` | macOS 13 |
| `navigationBarHidden` | Both | - | Deprecated | Missing | `-` | iOS 16 |
| `navigationBarItems` | Both | - | Deprecated | Missing | `-` | iOS 14 |
| `navigationBarTitle` | Both | - | Deprecated | Missing | `-` | iOS 14 |
| `navigationViewStyle` | Both | - | Deprecated | Missing | `-` | iOS 16 |
| `onChange` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/OnChangeModifier.swift` | Replaces deprecated onChange(of:perform:) \| GTK4, Win32 and Web track previous values by identity during host passes. Android lacks a renderer. |
| `overlay` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/OverlayModifier.swift` | Modern API \| GTK: GtkOverlay; Win32: container; Web: absolute positioning |
| `statusBar` | Both | - | Deprecated | Missing | `-` | iOS 16 |
