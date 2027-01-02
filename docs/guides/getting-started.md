# Getting Started

[Documentation](../index.md) · [macOS](#macos) · [Linux](#linux-gtk4) · [Windows](#windows-win32) · [Web](#web-wasm) · [Android](#android-compose) · [Your first app](#your-first-app)

Clone the integration branch once. Run the commands for your platform from the repository root. Close a running example before starting the next one in the same terminal.

```sh
git clone --branch develop https://github.com/codelynx/SwiftOpenUI.git
cd SwiftOpenUI
```

## macOS

macOS is the primary development platform. Examples compile against real SwiftUI on macOS, validating API compatibility.

### Prerequisites

- **Xcode** (or Xcode Command Line Tools): `xcode-select --install`. Its Swift must be 6.3
  or later (`swift --version`), as the Web backend's JavaScriptKit dependency needs Swift
  tools 6.3; Xcode 26.6 (Swift 6.3.3) and 27.2 (Swift 6.4.2) work.

### Build and Run

```bash
swift build
swift test
swift run HelloWorld
swift run ColorMixer

# Package as a .app bundle
swift package create-bundle HelloWorld --allow-writing-to-package-directory
# Output: .build/bundles/HelloWorld.app
```

See [App Bundle Packaging](app-bundle-packaging.md) for full bundle structure and platform details.

### Xcode Project

Open the root `Package.swift` in Xcode and choose the HelloWorld scheme with My Mac as the destination. See [Running examples](running-examples.md) for details.

## Linux (GTK4)

SwiftOpenUI uses GTK4 for native Linux rendering.

### Prerequisites

1. **Swift toolchain** (6.0+)

   Install via [swiftly](https://github.com/swiftlang/swiftly) (recommended):
   ```bash
   curl -L https://swift.org/install.sh | bash
   ```

   Or download from [swift.org/download](https://www.swift.org/download/).

2. **GTK4 development libraries**, 4.12 or later (Ubuntu 24.04 has 4.14)

   Ubuntu / Debian:
   ```bash
   sudo apt update
   sudo apt install libgtk-4-dev pkg-config
   ```

   Fedora:
   ```bash
   sudo dnf install gtk4-devel pkg-config
   ```

   Arch Linux:
   ```bash
   sudo pacman -S gtk4 pkg-config
   ```

3. **Verify GTK4 is installed**
   ```bash
   pkg-config --modversion gtk4
   # Requires 4.12 or newer. Custom path clipping needs 4.14 at build time.
   ```

4. **If you already ran a build before installing GTK4**

   SwiftPM caches the build plan, so a build attempted before the development
   headers were present keeps failing with `'gtk/gtk.h' file not found` even
   after `pkg-config --modversion gtk4` succeeds. Clear the stale plan:
   ```bash
   swift package clean
   ```

### Build and Run

```bash
swift build
swift test
swift run HelloWorld
swift run ColorMixer
swift run ParityViewsBasic
```

See the [example list](running-examples.md#example-list) for more GTK4 targets.

### Notes

- Font rendering uses the system sans-serif font (not SF Pro).
- For `Image(systemName:)`, check the [symbol mapping and fallbacks](../architecture/icon-symbols.md).
- Timer-based apps (Stopwatch) work via Foundation RunLoop pumped from a GLib timeout source.
- In Docker on a Mac, use Swift 6.4 or later. Docker Desktop's `CLOCK_MONOTONIC` has a 1 ms
  resolution, and up to Swift 6.3 Foundation derives a wrong time base from it
  ([swift-corelibs-foundation#5485](https://github.com/swiftlang/swift-corelibs-foundation/pull/5485)):
  timers never fire and `RunLoop.run(mode:before:)` on the main thread doesn't return. As the
  GLib timeout source pumps that run loop, windows open but stay empty, even HelloWorld's.

---

## Windows (Win32)

SwiftOpenUI uses Win32 and Direct2D for native Windows rendering.

### Prerequisites

1. **Swift toolchain for Windows** (6.0+)

   Download from [swift.org/download](https://www.swift.org/download/) — choose the Windows installer.

2. **Visual Studio** (2022 recommended)

   Install with these workloads:
   - **Desktop development with C++** (includes Windows SDK)
   - **Individual components**: Windows 10/11 SDK

   Or install just the Build Tools:
   ```powershell
   winget install Microsoft.VisualStudio.2022.BuildTools
   ```

3. **Verify Swift is on PATH**
   ```powershell
   swift --version
   # Should print Swift 6.x.x
   ```

### Build and Run

Open **Developer Command Prompt for VS 2022** (or any shell with the Visual Studio environment loaded):

```powershell
swift build
swift test
swift run HelloWorld
swift run ColorMixer
swift run ParityViewsBasic
```

See the [example list](running-examples.md#example-list) for more Win32 targets.

### Notes

- Rendering uses native Win32 controls (HWND) for text fields, toggles, etc.
- Buttons use D2D flat rendering with rounded corners, hover/press states.
- Borders use flat 1px GDI rendering (no 3D bezel).
- Direct2D is used for Canvas, Slider, opacity, scale, and rotation effects.
- Image rendering uses Windows Imaging Component (WIC) — supports PNG, JPEG, BMP, GIF.
- Timer-based apps (Stopwatch) work via a hybrid RunLoop + Win32 message pump.
- With more than one Swift toolchain installed, Swift 6.4's default build engine can fail
  with `platform 'windows' already registered`. Add `--build-system native` to `swift build`
  and `swift test`.

---

## Web (Wasm)

Use a macOS host and follow [Web setup](web-setup.md#quick-start-macos) for the open-source Swift toolchain, matching Wasm SDK and Node dependencies. To build and serve just HelloWorld after setup, run the following and open the URL printed by the script. Stop the server with Control-C.

```sh
./web/run.sh HelloWorld
```

## Android (Compose)

Follow [Android setup](android-setup.md) through step 5 on macOS. Build the Swift library first.

```sh
./android/renderer/build-so.sh
```

Then [assemble and install the APK](android-setup.md#build-and-run-from-the-command-line). Start StateDemo on an ARM64 emulator or device and check that its controls update the display. To add a screen, [register a session](android-setup.md#register-a-screen).

## Toolchain Switching

Use `swift --version` to check what runs in your current shell. The Web and Android build scripts select a matching toolchain for their SDK. To inspect a specific installed version without changing your default, run `swiftly run swift --version +6.4.4`.

## Your First App

For a separate package, follow [Build a standalone desktop app](standalone-app.md). To add an example inside this checkout, create a new file `Examples/Showcase/MyApp/main.swift`:

```swift
#if os(macOS)
import SwiftUI
import AppKit
#else
import SwiftOpenUI
#if canImport(BackendGTK4)
import BackendGTK4
#endif
#if canImport(BackendWin32)
import BackendWin32
#endif
#if canImport(BackendWeb)
import BackendWeb
#endif
#endif

struct ContentView: View {
    @State private var count = 0

    var body: some View {
        VStack(spacing: 12) {
            Text("Count: \(count)")
                .font(.title)
            Button("Increment") { count += 1 }
        }
        .padding()
    }
}

struct MyApp: App {
    var body: some Scene {
        WindowGroup("My App") {
            ContentView()
        }
    }
}

#if os(macOS)
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.activate(ignoringOtherApps: true)
MyApp.main()
#elseif canImport(BackendGTK4)
GTK4Backend().run(MyApp.self)
#elseif canImport(BackendWin32)
Win32Backend().run(MyApp.self)
#elseif canImport(BackendWeb)
WebBackend().run(MyApp.self)
#else
print("No backend available on this platform.")
#endif
```

In the root `Package.swift`, insert this entry immediately before the HelloWorld executable target in the examples array.

```swift
.executableTarget(
    name: "MyApp",
    dependencies: exampleDeps,
    path: "Examples/Showcase/MyApp",
    linkerSettings: exampleLinkerSettings
),
```

The shared linker settings reserve Wasm memory and enable layered child windows on Windows. From the repository root on a desktop host, run the new target.

```bash
swift run MyApp
```

For Android, register a renderer session instead of launching this executable. The [porting guide](../porting/from-swiftui.md) shows how to share the view.

---

## Next Steps

- [Running Examples](running-examples.md) — Showcase and Parity targets by platform
- [Feature Parity Matrix](../architecture/swiftui-parity-matrix.md) — what's implemented on each backend
- [Adding a Backend](adding-a-backend.md) — how to implement a new backend
- [Web Setup Details](web-setup.md) — Wasm build pipeline, DOM mapping, Puppeteer screenshots
