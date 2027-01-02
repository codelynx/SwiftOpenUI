# Input and Event Modifiers

Summary: 55 total, 9 implemented, 4 partial, 42 missing.

## Input and Event Modifiers (~148)

55 total, 9 implemented, 4 partial, 42 missing.

| Feature | Seen In | SwiftUI Availability | SwiftUI Status | SwiftOpenUI | Evidence | Notes |
|---|---|---|---|---|---|---|
| `allowsHitTesting` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `contentShape` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Partial | `Sources/SwiftOpenUI/Modifiers/GestureModifier.swift` | Public surface exists, but only 1 overload(s) are present vs 2 in the curated reference families. \| Rectangle only. It changes nothing: a view's whole rectangle reacts to gestures anyway, where in SwiftUI the empty parts of a stack don't |
| `copyable` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `cuttable` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `defaultFocus` | Both | iOS 16 / macOS 13 / watchOS 9 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `defaultHoverEffect` | Both | iOS 18 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `defaultScrollAnchor` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `defersSystemGestures` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `disabled` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/DisabledModifier.swift` | Batch A on GTK/Win32/Web: inherited isEnabled environment; main interactive controls disabled. Web fallback: priority controls covered, but non-priority controls like Link/Menu remain enabled. Android: buttons, navigation links, pickers, fields, toggles and sliders. Taps, long presses and drags inside it stop too on Win32, Web and Android; not yet on GTK |
| `draggable` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `dropDestination` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/DropDestinationModifier.swift` | URL payloads only. GTK4: GtkDropTarget (GDK_TYPE_FILE_LIST); Win32: OLE IDropTarget. M3 |
| `focusable` | Both | iOS 17 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `focused` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/FocusModifier.swift` | Focus changes from code and from the user (click, Tab, blur) reach the view on GTK4, Win32 and Web (#276); a rebuild keeps the focused field's state. After a rebuild, Win32 and GTK4 give the focus back to the control of the same view (each text field also gets its selection back), or to none when it's gone, as on macOS (#291); Web still matches by position. Web: DOM focus/blur |
| `focusEffectDisabled` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `focusSection` | Both | iOS 17 / macOS 14 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `gesture` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Partial | `Sources/SwiftOpenUI/Modifiers/GestureModifier.swift` | Public surface exists, but only 1 overload(s) are present vs 3 in the curated reference families. \| Takes a DragGesture only (minimumDistance, onChanged, onEnded); no Gesture protocol, .updating or combined gestures. Web and Win32: as measured in SwiftUI: begins with the press at distance 0, goes on through redraws, leaves a click to a button or tap inside. GTK4: as .onDrag(), so nothing happens at the press itself, and a redraw may end the drag. Android: as .onDrag() |
| `highPriorityGesture` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `hoverEffect` | Both | iOS 13.4 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `hoverEffectGroup` | Both | iOS 18 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `keyboardShortcut` | Both | iOS 14 / macOS 11 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/KeyboardShortcutModifier.swift` | KeyEquivalent + EventModifiers + window-scoped registry. GTK4: GtkEventControllerKey; Win32: ACCEL. M1 |
| `modifierKeyAlternate` | Both | iOS 18 / macOS 15 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `onAppear` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/LifecycleModifier.swift` | GTK4 uses map. Win32, Android and Web track new identities in a host pass (#173). Web schedules the action on the next frame, or runs it on each render outside a pass. |
| `onContinueUserActivity` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `onContinuousHover` | Both | iOS 16 / macOS 13 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `onDisappear` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/LifecycleModifier.swift` | GTK4 uses unmap. Win32, Android and Web track identities removed from a host pass (#173). Web misses removal outside a pass, including closure-pushed pages. |
| `onDrag` | Both | iOS 13.4 / macOS 10.15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/GestureModifier.swift` | Android sends drag updates and the final position. Compose uses its own gesture threshold and does not consume the requested minimumDistance. |
| `onDrop` | Both | iOS 14 / macOS 11 / visionOS 1 | Current | Missing | `-` | - |
| `onGeometryChange` | Both | iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18, modern GeometryReader replacement |
| `onHover` | Both | iOS 13.4 / macOS 10.15 / tvOS 16 / visionOS 1 | Current | Missing | `-` | - |
| `onKeyPress` | Both | iOS 17 / macOS 14 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `onLongPressGesture` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 14 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/GestureModifier.swift` | minimumDuration |
| `onModifierKeysChanged` | Both | iOS 18 / macOS 15 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `onOpenURL` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
| `onReceive` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | Combine |
| `onScrollGeometryChange` | Both | iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `onScrollPhaseChange` | Both | iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `onScrollTargetVisibilityChange` | Both | iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `onScrollVisibilityChange` | Both | iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `onSubmit` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Implemented | `Sources/SwiftOpenUI/Modifiers/OnSubmitModifier.swift` | Environment-based SubmitAction. GTK4: activate signal; Win32: VK_RETURN subclass; Web: keydown Enter. TextField + SecureField wired, TextEditor excluded |
| `onTapGesture` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 16 / visionOS 1 | Current | Partial | `Sources/SwiftOpenUI/Modifiers/GestureModifier.swift` | Public surface exists, but only 1 overload(s) are present vs 2 in the curated reference families. \| count parameter. Android: a single tap waits for a second one only if a double tap is asked for |
| `pasteDestination` | Both | iOS 16 / macOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `pointerStyle` | Curated only | iOS 18 / macOS 15 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `pointerVisibility` | Both | iOS 18 / macOS 15 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `refreshable` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `scrollPosition` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `scrollTargetBehavior` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | New iOS 17 |
| `scrollTargetLayout` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `scrollTransition` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `searchFocused` | Both | iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 | Current | Missing | `-` | New iOS 18 |
| `selectionDisabled` | Both | iOS 17 / macOS 14 / watchOS 10 / tvOS 17 / visionOS 1 | Current | Missing | `-` | - |
| `simultaneousGesture` | Both | iOS 13 / macOS 10.15 / watchOS 6 / tvOS 13 / visionOS 1 | Current | Missing | `-` | - |
| `submitScope` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Missing | `-` | - |
| `swipeActions` | Both | iOS 15 / macOS 12 / watchOS 8 / visionOS 1 | Current | Missing | `-` | - |
| `task` | Both | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 / visionOS 1 | Current | Partial | `Sources/SwiftOpenUI/Modifiers/TaskModifier.swift` | Async \| Public surface exists, but only 1 overload(s) are present vs 2 in the curated reference families. \| Core (#201): starts a Task from onAppear once per appearance and cancels it from onDisappear, so each backend has what its lifecycle gives. Web: a task in a closure-pushed page isn't cancelled (no onDisappear there) |
| `userActivity` | Both | iOS 14 / macOS 11 / watchOS 7 / tvOS 14 / visionOS 1 | Current | Missing | `-` | - |
