# Test and debug a shared screen

[Documentation](../index.md) · [Run examples](running-examples.md) · [Contribute](../contributing.md)

Start by writing down one action and its expected effect. For [PocketCounter](standalone-app.md), press Add one twice and Reset once. The label should move from 0 to 1 to 2 to 0. Reset should be disabled at zero. Repeat on the destination backend. On macOS the example uses Apple's SwiftUI.

## Check the framework

Run from the SwiftOpenUI checkout, even if the app lives in a sibling package. These commands exercise the tests selected for the host by [Package.swift](../../Package.swift).

```sh
swift --version
git rev-parse HEAD
swift test --filter ChildStateTests
swift test
```

Read the suite names and executed count. The filter matches multiple suites on some hosts. A final Swift Testing summary of zero tests can follow a successful XCTest run. For Android rendering on a Mac, use `swift test --filter AndroidChildStateTests`. These tests exercise Swift host logic. Check JNI, Compose and the keyboard in the [installed app](android-setup.md#build-and-run-from-the-command-line).

## Find where the behavior diverges

| Symptom | First check | Next experiment |
|---|---|---|
| The button responds twice | Put a breakpoint in the action and count hits for one click. | Compare mouse and keyboard activation. If both call the action once, check where else the model changes. |
| A value resets after editing | Check where the state is owned and whether its view identity changed. | Keep the same item ID across edits and remove conditional wrappers one at a time. See [state lifetime](../architecture/state-management.md). |
| A preview stays stale | Confirm that the editor and preview use the same model instance. | Read the tracked property directly in the preview body as in [Observation](observation.md). |
| The Web page shows an old build | Check the product name and the loaded Wasm URL in the browser Network panel. | Rebuild that product and reload with caching disabled. Inspect the first console error. See [Web setup](web-setup.md). |
| Android shows another screen | Check the `example` extra against the JNI switch. | Rebuild the library, reassemble and reinstall the APK, then force-stop and relaunch with the [registered name](android-setup.md#register-a-screen). |
| The last row disappears | Record window size, scale, content length and scroll position. | Compare a small data set with the full one. Check [backend limits](limitations.md) and [logical coordinates](../architecture/logical-coordinates.md). |

## Make a reproducible report

Include the revision, toolchain, OS, product or session name, exact command, smallest view that fails, and expected and observed behavior. State which destinations you actually ran. For layout issues include the viewport and scale. For state issues include the sequence of edits and navigation steps that causes the reset.
