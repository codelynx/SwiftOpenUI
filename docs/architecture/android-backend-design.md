# Android rendering with Jetpack Compose

[Documentation](../index.md) · [Build the renderer](../guides/android-setup.md#running-the-full-renderer-on-android) · [Port a screen](../porting/from-swiftui.md)

The Android Activity starts a Swift session over JNI. Swift owns the application's state and creates a complete JSON render tree. Kotlin turns it into Compose UI. **Do not call `AndroidBackend.run`.** That desktop-style entry point traps on Android.

## Follow an interaction

1. [MainActivity](../../android/renderer/app/app/src/main/java/com/example/swiftopenui/MainActivity.kt) selects an example from the intent and connects callbacks. For an interactive counter, select `StateDemo`.
2. [JNIBridge](../../Sources/Backend/Android/Rendering/JNIBridge.swift) selects the session. [AndroidViewHost](../../Sources/Backend/Android/Rendering/AndroidViewHost.swift) renders the root view and tracks the lifetime of child state. During a pass the renderer registers control actions.
3. [ComposeRenderHost](../../android/renderer/app/app/src/main/java/com/example/swiftopenui/ComposeRenderHost.kt) reads node properties and children. A button tap sends the node ID back to Swift.
4. The bridge looks up the current action. State changes mark work pending. After the action, the bridge can return replacement JSON to Kotlin. Compose decides which UI to recompose.

This boundary carries a complete tree on a rebuild. Batched mutations and a retained graph of native widgets were [design explorations](../archive/snapshots/android-backend-design.md). Do not assume a patch protocol, automatic persistence across process death or a desktop window registry.

## Wire format

[RenderNode](../../Sources/Backend/Android/Rendering/RenderNode.swift) serializes a required `type`, an optional nonzero `id`, string properties, optional numeric layout values and child nodes. Empty collections can be absent. A button might look like this.

```json
{"type":"button","id":"9007199254740993","props":{"label":"Save"}}
```

Keep IDs as strings in JSON and convert directly to Kotlin `Long` and Swift `Int64` at the event boundary. A floating-point conversion can silently route a click to the wrong node. See the [precision regression](../issues/android-json-int64-precision.md).

## Adding a control

- Implement the Swift renderer in [Android rendering](../../Sources/Backend/Android/Rendering). Preserve paths for stateful children and bind callbacks to the rendering environment. Use the enabled state for interactive controls.
- Add a matching Compose branch. Decide which dimensions Swift supplies and which Compose measures. Check long labels, density, row compression and disabled input. A property in JSON has no effect until Kotlin consumes it.
- Cover node serialization and the action in [Android tests](../../Tests/BackendTests/AndroidTests). Then verify focus, selection, event dispatch and layout on a device or emulator. A passing Swift node test alone cannot establish the Compose result.

## Fallbacks

An unsupported modifier can pass its content through. An unsupported primitive can display a placeholder. [AndroidFallbacks](../../Sources/Backend/Android/Rendering/AndroidFallbacks.swift) renders lazy containers eagerly, picks the first `ViewThatFits` candidate and supplies a reader with no scroll action. For images, package the symbol assets with Gradle. See [platform notes](../porting/platform-notes.md) for resource and presentation limits.
