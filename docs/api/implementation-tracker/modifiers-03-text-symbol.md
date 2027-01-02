# Text and Symbol Modifiers

Summary: 37 total, 14 implemented, 1 partial, 22 missing.

## Text and Symbol Modifiers (~50)

37 total, 14 implemented, 1 partial, 22 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `allowsTightening` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `autocorrectionDisabled` | Both | iOS 16.4 / macOS 13.3 / watchOS 9.4 / tvOS 16.4 / visionOS 1 | Current | Missing | `-` | - |
| `baselineOffset` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `bold` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextDecorationModifiers.swift` | GTK4/Web: CSS font-weight bold; Win32: LOGFONTW FW_BOLD. Android: Compose text style, the inner one of two wins |
| `dynamicTypeSize` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `findDisabled` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `findNavigator` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `font` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/StyleModifiers.swift` | Preset + custom |
| `fontDesign` | Both | iOS 16.1 / macOS 13 / watchOS 9.1 / tvOS 16.1 / visionOS 1 | Current | Missing | `-` | - |
| `fontWeight` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextDecorationModifiers.swift` | GTK4/Web: CSS font-weight 100-900; Win32: LOGFONTW lfWeight. Android: Compose text style, the inner one of two wins |
| `fontWidth` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `imageScale` | Both | iOS 13 / macOS 11 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Views/Image.swift` | Win32: sizes symbol images, Material Symbols glyphs and stock icons alike (small < medium < large). Small and large are 0.8 and 1.3 of medium (16 / 20 / 26), close to SwiftUI's 0.79 / 1.28 (#428). Core: a View modifier setting \.imageScale for the images below, as in SwiftUI; an image's own .imageScale wins. Web sizes Material Symbols relative to the current font (#426). |
| `italic` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextDecorationModifiers.swift` | GTK4/Web: CSS font-style italic; Win32: LOGFONTW lfItalic. Android: Compose text style, the inner one of two wins |
| `kerning` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `keyboardType` | Both | iOS 13 / visionOS 1 | Current | Missing | `-` | iOS/visionOS-only |
| `lineLimit` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Partial | `Sources/SwiftOpenUI/Modifiers/TextModifiers.swift` | Public surface exists, but only 1 overload(s) are present vs 2 in the curated reference families. \| GTK: GtkLabel wrap/lines; Win32: wraps by height for width (#342), caps lines; Web: -webkit-line-clamp |
| `lineSpacing` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextModifiers.swift` | GTK/Web: CSS line-height; Win32: through the environment (\.lineSpacing, core); a wrapped label paints its spaced lines itself |
| `minimumScaleFactor` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TypographyModifiers.swift` | - |
| `monospaced` | Both | iOS 15.4 / macOS 12.3 / watchOS 8.5 / tvOS 15.4 / visionOS 1 | Current | Missing | `-` | - |
| `monospacedDigit` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TypographyModifiers.swift` | - |
| `multilineTextAlignment` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextModifiers.swift` | GTK: justify + xalign; Win32: SS_LEFT/CENTER/RIGHT; Web: text-align |
| `replaceDisabled` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `scrollDismissesKeyboard` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `strikethrough` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextDecorationModifiers.swift` | GTK4: Pango strikethrough; Web: CSS line-through; Win32: LOGFONTW lfStrikeOut. Android: Compose text style, the inner one of two wins |
| `submitLabel` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `symbolRenderingMode` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `symbolVariant` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `textCase` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextDecorationModifiers.swift` | GTK4: string transform (markup no-op); Web: CSS text-transform; Win32: through the environment (\.textCase, core), each Text cased before it's measured |
| `textContentType` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `textInputAutocapitalization` | Both | iOS 15 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `textInputSuggestions` | Both | iOS 18 / macOS 15 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `textScale` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `textSelection` | Both | iOS 15 / macOS 12 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextSelectionModifier.swift` | GTK4: gtk_label_set_selectable on subtree labels; Win32: through the environment, each Text below is a read-only multi-line Edit (mouse selection, Ctrl+C, Copy menu; .truncationMode and .lineSpacing don't apply to it); Web/Android: body pass-through (deferred) |
| `tracking` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `truncationMode` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextModifiers.swift` | GTK: Pango ellipsize (all 3 modes); Win32: SS_ENDELLIPSIS/PATHELLIPSIS (head→tail fallback); Web: text-overflow ellipsis; .middle cuts single-line text in the middle (#130), multi-line text at the end |
| `typesettingLanguage` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `underline` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/TextDecorationModifiers.swift` | GTK4: Pango underline; Web: CSS underline; Win32: LOGFONTW lfUnderline. Android: Compose text style, the inner one of two wins |
