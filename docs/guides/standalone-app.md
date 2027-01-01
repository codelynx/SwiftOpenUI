# Build a standalone desktop app

[Documentation](../index.md) · [Platform prerequisites](getting-started.md) · [Port a SwiftUI screen](../porting/from-swiftui.md)

Create a small app called **PocketCounter** in its own Swift package. You can edit, test and version it without changing the framework. The same screen uses Apple SwiftUI on macOS, GTK4 on Linux and Win32 on Windows.

## 1. Start alongside the framework

Follow [Getting started](getting-started.md) through the platform setup. Start from the SwiftOpenUI checkout root. The commands below create a new sibling directory. Use a different name if PocketCounter already exists.

```sh
cd ..
mkdir PocketCounter
cd PocketCounter
mkdir Sources
mkdir Sources/PocketCounter
```

Keep the checkout named `SwiftOpenUI` or adjust the local dependency path below. The remaining commands run from PocketCounter.

## 2. Create Package.swift

```swift
// swift-tools-version: 5.10
import PackageDescription

var libraries: [Target.Dependency] = []
var packages: [Package.Dependency] = []
var flags: [LinkerSetting] = []

#if os(Linux) || os(Windows)
packages.append(.package(path: "../SwiftOpenUI"))
libraries.append(.product(name: "SwiftOpenUI", package: "SwiftOpenUI"))
#if os(Linux)
libraries.append(.product(name: "BackendGTK4", package: "SwiftOpenUI"))
#else
libraries.append(.product(name: "BackendWin32", package: "SwiftOpenUI"))
flags.append(.unsafeFlags(["-Xlinker", "/SUBSYSTEM:CONSOLE,6.02"]))
#endif
#endif

let package = Package(
    name: "PocketCounter",
    platforms: [.macOS(.v14)],
    dependencies: packages,
    targets: [
        .executableTarget(name: "PocketCounter",
                          dependencies: libraries,
                          linkerSettings: flags)
    ]
)
```

The manifest selects dependencies on the **build host**. Build on each desktop OS directly. The Windows linker setting enables layered child windows for native control effects. macOS uses system SwiftUI and needs no framework checkout for this app. A successful Apple build therefore exercises only the reference implementation.

## 3. Create Sources/PocketCounter/main.swift

```swift
#if os(macOS)
import SwiftUI
import AppKit
#else
import SwiftOpenUI
#if os(Linux)
import BackendGTK4
#elseif os(Windows)
import BackendWin32
#endif
#endif

struct CounterScreen: View {
    @State private var count = 0

    var body: some View {
        VStack(spacing: 12) {
            Text("Count: \(count)")
            Button("Add one") { count += 1 }
            Button("Reset") { count = 0 }
                .disabled(count == 0)
        }
        .padding()
    }
}

struct PocketCounter: App {
    var body: some Scene {
        WindowGroup("PocketCounter") { CounterScreen() }
    }
}

#if os(macOS)
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.activate(ignoringOtherApps: true)
PocketCounter.main()
#elseif os(Linux)
GTK4Backend().run(PocketCounter.self)
#elseif os(Windows)
Win32Backend().run(PocketCounter.self)
#endif
```

## 4. Build and check the result

```sh
swift build
swift run PocketCounter
```

The counter starts at zero with Reset disabled. Press Add one twice. The count should read 2 and Reset should enable. Press Reset and check both the value and the disabled state. Quit the app before running another command in this terminal.

On Linux, check `pkg-config --modversion gtk4` if SwiftPM cannot find GTK headers. On Windows, use a developer shell with the Windows SDK available. If SwiftPM cannot find a product, verify the sibling directory and the [products exported on this host](../../Package.swift).

The local dependency follows the checkout on disk. For reproducible builds, record the framework revision with your app. The repository's `create-bundle` plugin and `exampleDeps` helper are local to its manifest. For your own package use the [manual packaging steps](app-bundle-packaging.md).

## Try another screen

In `main.swift`, keep the platform imports and launch code. Paste one of the [screen examples](../index.md#build-your-first-screen) above `struct PocketCounter` and replace `CounterScreen()` inside `WindowGroup` with the new screen. Run `swift run PocketCounter` again.

## Beyond desktop

The root manifest does not export BackendWeb as a standalone product. Use the [Wasm example runner](web-setup.md#adding-a-new-example). Android loads a shared library through JNI. See [registering a screen](android-setup.md#register-a-screen) for a working session.
