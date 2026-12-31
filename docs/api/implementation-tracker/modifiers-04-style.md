# Style Modifiers

Summary: 20 total, 6 implemented, 0 partial, 14 missing.

## Style Modifiers (~21)

20 total, 6 implemented, 0 partial, 14 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `buttonStyle` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ControlStyleModifiers.swift` | Environment-based: automatic, plain, bordered, borderedProminent, borderless. GTK4 and Win32 only leave out the border of .borderless: its label isn't dimmed, and a long title stays on one line (#583) |
| `controlGroupStyle` | Both | iOS 15 / macOS 12 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `datePickerStyle` | Both | iOS 13 / macOS 10.15 / watchOS 10 / visionOS 1 | Current | Missing | `-` | - |
| `disclosureGroupStyle` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `formStyle` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `gaugeStyle` | Both | iOS 16 / macOS 13 / watchOS 7 / visionOS 1 | Current | Missing | `-` | - |
| `groupBoxStyle` | Both | iOS 14 / macOS 11 / visionOS 1 | Current | Missing | `-` | - |
| `indexViewStyle` | Both | iOS 14 / watchOS 8 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `labelStyle` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `listStyle` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ListStyleModifier.swift` | - |
| `menuStyle` | Both | iOS 16 / macOS 13 / tvOS 17 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ControlStyleModifiers.swift` | .automatic/.borderlessButton environment value; GTK4: menu-button has-frame; Win32: read by the menu trigger |
| `navigationSplitViewStyle` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `pickerStyle` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Picker.swift` | .automatic (select), .segmented (button row), .palette (alias) |
| `presentedWindowStyle` | Both | macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `progressViewStyle` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `tableStyle` | Both | iOS 16 / macOS 12 / visionOS 1 | Current | Missing | `-` | - |
| `tabViewStyle` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `textEditorStyle` | Both | iOS 17 / macOS 14 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `textFieldStyle` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ControlStyleModifiers.swift` | Environment-based: automatic, plain, roundedBorder |
| `toggleStyle` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/ControlStyleModifiers.swift` | Environment-based: automatic, checkbox, switch. GTK: GtkSwitch |
