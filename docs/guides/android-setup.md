# Android Build Setup

Run shell commands from the repository root. For the working Compose app, complete setup steps 1–5 and skip to [Running the full renderer](#running-the-full-renderer-on-android). The Hello World library is an optional toolchain exercise with its own package.

This documents how to cross-compile Swift for Android and run it on a device/emulator. Verified on macOS with ARM64 Android emulator (Pixel 8/9, API 36).

## Requirements

| Component | Version | Notes |
|-----------|---------|-------|
| Swift toolchain | 6.4.4 (via swiftly) | The version in `.swift-version`. |
| Swift Android SDK | swift-6.4.4-RELEASE_android | Must match the toolchain version exactly. |
| Android NDK | r27 or later (tested with r29) | Install via Android Studio SDK Manager → SDK Tools → NDK. |
| Android Studio | Any recent version | For NDK, emulator, and Kotlin host app. |
| Xcode (macOS SDK) | 26.6 or later | Xcode 27 works as is. |
| JDK | 17+ | Android Studio bundles one, or install via Homebrew. |

## Step-by-Step Setup

### 1. Install Swift 6.4.4

```bash
source ~/.swiftly/env.sh
swiftly install 6.4.4
swiftly run swift --version +6.4.4
# Expected: Apple Swift version 6.4.4 (swift-6.4.4-RELEASE)
```

`swiftly run ... +6.4.4` picks the toolchain for one command, without changing your
default. The Android SDK needs this toolchain, not Xcode's Swift.

### 2. Install Android NDK

Via Android Studio: Settings → Languages & Frameworks → Android SDK → SDK Tools → check "NDK (Side by side)" → Apply.

Or via command line:
```bash
~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager "ndk;29.0.14206865"
```

### 3. Install Swift Android SDK

```bash
swiftly run swift sdk install \
  https://download.swift.org/swift-6.4.4-release/android-sdk/swift-6.4.4-RELEASE/swift-6.4.4-RELEASE_android.artifactbundle.tar.gz \
  --checksum 02cbb6152920de71709c135d21e4b6797ee136825f834ed68396246f4a20f770 +6.4.4
```

An older Android SDK can stay installed; the commands here name the one they use.

### 4. Link NDK sysroot into the Swift Android SDK

**This step is required** — without it, the SDK cannot find C headers (`semaphore.h`, etc.) and Foundation modules:

```bash
ANDROID_NDK_HOME=~/Library/Android/sdk/ndk/29.0.14206865 \
  ~/Library/org.swift.swiftpm/swift-sdks/swift-6.4.4-RELEASE_android.artifactbundle/swift-android/scripts/setup-android-sdk.sh
```

Expected output: `setup-android-sdk.sh: success: ndk-sysroot linked to Android NDK at ...`

### 5. Verify: build SwiftOpenUI core for Android

```bash
swiftly run swift build --swift-sdk swift-6.4.4-RELEASE_android \
  --triple aarch64-unknown-linux-android28 --target SwiftOpenUI +6.4.4
```

Expected output: `Build complete!`

## Running the Hello World POC on Android

The `android/hello/` directory contains a minimal proof-of-concept: Swift function called from Kotlin via JNI, displayed in a `TextView`.

### Build the Swift shared library

```bash
(cd android/hello/swift-lib && swiftly run swift build --swift-sdk swift-6.4.4-RELEASE_android --triple aarch64-unknown-linux-android28 -c release +6.4.4)
BIN_PATH=$(cd android/hello/swift-lib && swiftly run swift build --swift-sdk swift-6.4.4-RELEASE_android --triple aarch64-unknown-linux-android28 -c release --show-bin-path +6.4.4 | tail -1)
```

Keep this shell open for the copy step.

### Copy .so files to the Android project

The Swift `.so` needs the Swift runtime libraries and `libc++_shared.so` from the NDK:

```bash
SWIFT_LIBS=~/Library/org.swift.swiftpm/swift-sdks/swift-6.4.4-RELEASE_android.artifactbundle/swift-android/swift-resources/usr/lib/swift-aarch64/android
NDK_LIBS=~/Library/Android/sdk/ndk/29.0.14206865/toolchains/llvm/prebuilt/darwin-x86_64/sysroot/usr/lib/aarch64-linux-android
JNILIBS=android/hello/app/app/src/main/jniLibs/arm64-v8a

# Swift library
mkdir -p "$JNILIBS"
cp "$BIN_PATH/libSwiftHello.so" "$JNILIBS/"

# Swift runtime (all .so files)
cp "$SWIFT_LIBS"/*.so "$JNILIBS/"

# NDK C++ runtime
cp "$NDK_LIBS/libc++_shared.so" "$JNILIBS/"
```

### Run in Android Studio

1. Open `android/hello/app/` in Android Studio
2. Sync Gradle (should succeed with no errors)
3. Device Manager → launch Pixel_8 or Pixel_9 emulator
4. Wait for emulator to boot to home screen
5. Click Run → the app displays "Hello from SwiftOpenUI on Android!"

## Lessons Learned (Trial and Error)

### NDK sysroot must be linked first

Without running `setup-android-sdk.sh`, the SDK fails with `'semaphore.h' file not found` or `could not find module 'Foundation'`. The script creates symlinks from the SDK's `ndk-sysroot/` to the NDK's headers and libraries.

### Name both the SDK and the target

`--swift-sdk swift-6.4.4-RELEASE_android --triple aarch64-unknown-linux-android28` always
builds arm64 with that SDK. `--swift-sdk aarch64-unknown-linux-android28` alone fails with
`matched multiple SDKs` when another Android SDK is installed too.

### All Swift runtime .so files must be bundled

The Swift `.so` depends on `libswiftCore.so`, which depends on `libc++_shared.so`, `libswift_Concurrency.so`, `libFoundation.so`, etc. Missing any one causes `dlopen failed: library "..." not found` at runtime.

The safest approach: copy **all** `.so` files from the SDK's `swift-aarch64/android/` directory plus `libc++_shared.so` from the NDK. This adds ~77MB to the APK (debug). Release builds with stripping would be smaller.

### Emulator must be authorized for ADB

If `adb devices` shows `unauthorized`, the emulator hasn't accepted the debugging prompt. Fix: restart ADB server (`adb kill-server && adb start-server`) or cold-boot the emulator.

### Gradle configuration

- `dependencyResolutionManagement` (not `dependencyResolution`) in `settings.gradle.kts`
- `android.useAndroidX=true` in `gradle.properties`
- Remove the `foojay-resolver-convention` plugin if Android Studio auto-adds it (causes `--jvm-vendor` error)
- `compileSdk` / `targetSdk` should match or exceed the emulator's API level

### JNI function naming

JNI functions must follow the naming convention `Java_<package>_<class>_<method>` with dots replaced by underscores. In Swift, use `@_cdecl` to export with the exact name:

```swift
@_cdecl("Java_com_example_swifthello_MainActivity_helloFromSwift")
public func helloFromSwift(env: UnsafeMutableRawPointer?, thisObj: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    // ...
}
```

### JNI string creation is manual

There's no Swift wrapper for JNI — you must navigate the JNI function table manually. `NewStringUTF` is at index 167 in the `JNINativeInterface` function table. The `swift-java` project aims to automate this but is pre-1.0.

## What "Compiles for Android" Means

The SwiftOpenUI core has no dependency on Android UI widgets. Its platform support includes
- `Foundation` (available on Android via the Swift Android SDK)
- `pthread` for thread-local storage on Linux/Android (via `#if canImport(Glibc)`)

This is the same core that compiles for macOS, Linux, Windows, and WebAssembly.

## Known Issues

- Android's Swift build uses the **root** `Package.swift` with `--triple aarch64-unknown-linux-android28`. Building from a separate package caused a state wiring regression — see `docs/issues/android-package-split-regression.md`.
- Debug APK is large (~77MB) due to unstripped Swift runtime libraries.

## Running the Full Renderer on Android

The `android/renderer/` directory contains the full SwiftOpenUI renderer: Swift renders view trees to JSON, Kotlin `ComposeRenderHost` builds Jetpack Compose UI.

### Build the Swift shared library

```bash
./android/renderer/build-so.sh
```

This builds a **release** `libBackendAndroid.so` (`-c release`) and copies it along with all Swift runtime `.so` files to the Kotlin project's `jniLibs/arm64-v8a/`.

The script **never changes your global toolchain** (no `swiftly use`): it runs the toolchain
with `swiftly run ... +<toolchain>` or from a bin dir. It prints what it chose before
building, and stops with a message listing what's installed if something is missing.

| What | Default | Override |
|------|---------|----------|
| Swift SDK | `swift-6.4.4-RELEASE_android` | `SWIFTOPENUI_ANDROID_SDK=<SDK id>` (6.4 or later) |
| Toolchain | The installed swiftly toolchain matching the SDK's version (`swift-6.4.4-RELEASE_android` → `6.4.4`) | `SWIFTOPENUI_ANDROID_TOOLCHAIN=<swiftly name or bin dir>` |
| NDK | The newest r27+ NDK under `~/Library/Android/sdk/ndk/` | `ANDROID_NDK_HOME` or `ANDROID_NDK_ROOT` |

The Swift runtime `.so` files come from the chosen SDK's artifact bundle
(`swift-aarch64/android/`), and `libc++_shared.so` from the NDK's darwin prebuilt sysroot.
The build log is in `.build/build-so.log`.

### Run in Android Studio

1. Open `android/renderer/app/` in Android Studio (not `android/hello/app/`)
2. Sync Gradle
3. Select an ARM64 emulator (e.g. Pixel 9, API 36)
4. Click Run

The app launches with the HelloWorld example by default. To switch examples, launch via `adb`:

```bash
adb shell am start -n com.example.swiftopenui/.MainActivity --es example "TextStyles"
```

Available examples (`JNIBridge.swift`):

| Example | Has state that taps change |
|---------|----------------------------|
| `HelloWorld` | No (no buttons) |
| `TextStyles` | No |
| `Buttons` | No: its buttons do nothing (`Button("Tap Me") { }`), so a tap changes nothing and the click call returns null |
| `Layout` | No |
| `StateDemo` | Yes: counter, toggle, show/hide, `@Binding`, computed sum |
| `NavigationDemo` | Yes: pushes pages |
| `TextFieldDemo` | Yes: counter and text input, which survives rebuilds |
| `CanvasDemo` | Yes: a hue ring to turn and a sheet to draw on |

To check that taps reach `@State`, use `StateDemo`, not `Buttons`.

### Build and run from the command line

Android Studio isn't needed after the first setup. A stock Mac has no Java, so use
Android Studio's bundled JDK:

```bash
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$ANDROID_HOME/platform-tools:$PATH"
(cd android/renderer/app && ./gradlew assembleDebug)
adb install -r android/renderer/app/app/build/outputs/apk/debug/app-debug.apk
adb shell am force-stop com.example.swiftopenui
adb shell am start -n com.example.swiftopenui/.MainActivity --es example "StateDemo"
```

Run `./android/renderer/build-so.sh` first, so the APK includes the current Swift library.

### Capturing Screenshots

```bash
./screenshots/capture-android.sh
```

The script auto-detects the emulator with the app installed, force-stops between captures, and scales to 50% on high-density displays. See `screenshots/README.md` for details.

## Register a screen

Start from the repository root. Copy the `NameEditor` struct from [Port a SwiftUI screen](../porting/from-swiftui.md#1-share-the-screen) into `Sources/Backend/Android/Rendering/NameEditor.swift`. Use **only** `import SwiftOpenUI` above the struct. Host tests on a Mac can import SwiftUI, but the renderer needs SwiftOpenUI types there too.

In [JNIBridge.swift](../../Sources/Backend/Android/Rendering/JNIBridge.swift), insert this case immediately before `case "StateDemo":` inside `createSessionForExample(name:)`.

```swift
case "NameEditor":
    let view = NameEditor()
    let host = AndroidViewHost { [view] in
        let window = RenderNode(type: "window")
        window.props["title"] = "Profile"
        window.children = [androidRenderView(view)]
        return renderNodeToJSON(window)
    }
    installState(view, host: host)
    return host
```

Keep the same view for each render so the host can observe its state. Rebuild the [shared library](#running-the-full-renderer-on-android), then follow the [command-line steps](#build-and-run-from-the-command-line) through `am force-stop`. Replace the final launch command with this one.

```sh
adb shell am start -n com.example.swiftopenui/.MainActivity --es example "NameEditor"
```

Enter a name, tap Save and change the draft. The saved label should retain the first name. If the default screen appears, check the spelling of the extra and reinstall the APK after rebuilding both layers.
