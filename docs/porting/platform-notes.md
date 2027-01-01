# Platform Notes

## macOS

- Uses **real SwiftUI** — examples `import SwiftUI` and call `App.main()`
- SwiftOpenUI core library compiles on macOS (for tests) but is not used for rendering
- **Namespace conflict**: `ObservableObject` and `Published` clash with Foundation/Combine — tests use `SwiftOpenUI.ObservableObject` and `@SwiftOpenUI.Published` prefixes (see `docs/issues/observable-namespace-conflict.md`)
- Package minimum: macOS 13 (required by JavaScriptKit dependency)

### Launch and frontmost behavior

SwiftUI example apps launched via `swift run` can start in the background or create their first
window slightly after `App.main()` enters the Cocoa lifecycle. The working rule on macOS is:
front the app only after the app has finished launching and a real `NSWindow` exists.

Mechanism used by `MacExampleSupport`:

1. Call `NSApplication.shared.setActivationPolicy(.regular)` before `App.main()`
2. Do **not** replace `NSApplication.shared.delegate`
3. Install passive observers for app and window notifications
4. Wait for `NSApplication.didFinishLaunchingNotification`
5. Retry briefly on the main queue because SwiftUI may create the first window a moment later
6. When a usable `NSWindow` exists, call:
   - `NSApplication.shared.activate(ignoringOtherApps: true)`
   - `window.makeKeyAndOrderFront(nil)`
   - `window.orderFrontRegardless()`

What we learned:

- Setting focus policy too early is ineffective; there is no real window to front yet
- Owning the global app delegate is too invasive; SwiftUI needs to control its own lifecycle
- A small retry loop is acceptable for example apps because window creation is asynchronous
- Logging app and window notifications is much more informative than guessing from launch timing

### Window sizing semantics

macOS window sizing has a few separate concerns that should not be collapsed into one flag:

- **Default size**: the initial size when the window is first created
- **Minimum size**: the smallest user-resizable size
- **Maximum size**: the largest user-resizable size
- **Resizable or fixed**: whether the user can drag-resize at all
- **Content-driven size**: whether the window should follow its content's ideal size

Practical guidance:

- Treat default size as an initial suggestion, not as a permanent clamp
- Treat min and max as persistent constraints
- For fixed-content examples such as Calculator, content-sized behavior is often the cleanest fit
- If a window should not resize, express that explicitly instead of faking it with `min == max`
- Keep launch/fronting logic separate from sizing logic; they are different responsibilities

On native macOS implementations, typical knobs are:

- SwiftUI: `WindowGroup`, `.windowResizability(...)`, and scene/window sizing modifiers
- AppKit: `setContentSize`, `minSize`, `maxSize`, and the `resizable` style mask

### Example-app quit behavior

For `swift run` showcase apps, "quit when the last window closes" is reasonable and feels native.
That policy belongs in the example-launch helper, not in shared view code. It should remain a thin
example-runner behavior, not a global framework rule.

## Linux (GTK4)

- Backend: `BackendGTK4` → renders to GtkWidgets
- Requires: GTK 4.12 or later, `libgtk-4-dev` (`sudo apt install libgtk-4-dev`)
- CSS styling via `CSSHelper` for fonts, colors, borders
- Thread-local environment via `pthread_key_t`
- GLib flag constants are spelled as raw values (`GApplicationFlags(rawValue: 0)`,
  `GConnectFlags(rawValue: 0)`) — named enumerators such as `G_APPLICATION_DEFAULT_FLAGS`
  are not visible to the Swift importer on every GLib version (Fedora 44 fails; issue #13)
- `.accessibilityIdentifier` reaches UI-test tools only on GTK 4.22+. GTK has no public
  setter for a widget's accessible ID: it's the GtkBuildable ID, which the backend sets with
  `gtk_builder_expose_object` (#446). GTK 4.22+ reports it over AT-SPI (`AccessibleId`). Older
  GTK, such as the 4.14 that CI's Ubuntu 24.04 ships, keeps it only as the buildable ID, which
  GTK Inspector shows

## Windows (Win32)

- Backend: `BackendWin32` → renders to HWNDs with Win32 API + Direct2D
- Requires: Visual Studio with Windows SDK

### Architecture

Three-layer design mirroring the GTK4 backend:

| Layer | Target | Purpose |
|-------|--------|---------|
| `CWin32` | C/C++ shim | Win32 macro expansions + D2D/DirectWrite COM wrappers |
| `CWin32Bridge` | Swift bridge | HWNDRef, SubclassHandler, ClosureBox, MainThread |
| `BackendWin32` | Rendering | Win32Backend, WinRenderer, Win32ViewHost, LayoutEngine, D2DRenderer |

### Rendering Strategy

- **HWND-based controls**: Text→STATIC, Button→BUTTON — native Win32 controls for standard widgets
- **Direct2D**: Color fills, Divider lines, and any custom visual rendering (anti-aliased, alpha-aware)
- **DirectWrite**: Text measurement via `DWriteTextLayout.GetMetrics()` — more accurate than GDI's `GetTextExtentPoint32W`
- **Layout**: Custom flexbox-like engine using `SetWindowPos()` for VStack/HStack/ZStack

### Why the D2D C++ Shim?

Swift's C++ interop (as of Swift 6.2) has a [known bug](https://github.com/swiftlang/swift/issues/62354) where **virtual method calls dispatch statically** instead of through the vtable. COM interfaces like `ID2D1RenderTarget` are pure-virtual — every method must go through vtable dispatch. Calling them directly from Swift invokes the wrong function.

The workaround is `d2d1_shim.cpp`: a C++ file that wraps each COM call in a `extern "C"` function. Swift calls the C function, the C++ compiler dispatches through the vtable correctly. The header (`d2d1_shim.h`) exposes COM objects as opaque struct pointers so Swift gets type-safe distinct types.

**When can the shim be removed?** When [swiftlang/swift#62354](https://github.com/swiftlang/swift/issues/62354) is resolved and Swift can dispatch virtual C++ calls through vtables correctly. At that point, the D2D COM interfaces can be imported directly with `import CxxD2D1` or similar.

### Key Implementation Details

- Coalesced rebuilds via `PostMessage(WM_SWIFTUI_REBUILD)` — Win32 equivalent of GTK's `g_idle_add()`
- Focus save/restore across rebuilds with `suppressNextFocusRestore()` for `@FocusState`
- Owner-draw buttons (`BS_OWNERDRAW` + `WM_DRAWITEM`) for `.foregroundColor()` on Button controls
- Recursive font application via `applyFontRecursively()` to reach controls inside modifier wrappers
- HFONT leak prevention via cleanup subclass on `WM_NCDESTROY`

### Known limits

- **ScrollView content larger than 32,767 px (#292, #435).** Windows keeps a
  child window's position within 16 bits of its parent's origin
  (-32768...32767 px). A non-virtual ScrollView scrolls by moving one content
  window, so content past that point used to stay blank. When the content is
  taller (tall mode) or, in a horizontal ScrollView, wider (wide mode) than
  that, each window's layout position is kept apart from its actual one
  (`Win32TallScrollContent.swift`): a large container far before the visible
  area is shifted in 8,192 px steps and its children moved back by the same
  amount, with a window region clipping it to its real extent. Every
  placement goes through that file's `SetWindowPos` / `DeferWindowPos`, which
  shadow WinSDK's; a test fails on a direct WinSDK or `MoveWindow` call
  elsewhere. Content under the limit takes the plain WinSDK path.
- **ScrollView content larger than 65,535 px (#436).** Windows also caps a
  window's size at 65,535 px, so non-virtual content past that on either axis
  is cut off, even in tall or wide mode. That's about 2,000 text rows. A
  `LazyVStack` or `LazyVGrid` that is the ScrollView's whole content (or a
  `LazyHStack` / `LazyHGrid` in a horizontal one), and `List`, use virtual
  mode and have no limit: use them for long lists. Debug builds print a
  warning once when non-virtual content reaches 65,535 px tall
  (`win32WarnIfTooTallToScroll`).
- Thread-local environment via `TlsAlloc` / `TlsGetValue`
- Delayed callback environment binding for actions, menus, lifecycle hooks, and gestures that may
  read `@Environment(...)` after render scope has ended. See
  [Deferred Callback Environment Binding](../architecture/deferred-callback-environment-binding.md)
- Gesture routing via recursive subclassing (same proc on root + all descendants, not WM_PARENTNOTIFY)
- Navigation via Win32Navigation.swift — show/hide HWND stack with header bar, thread-local context sharing
- Animation: Timer-driven (SetTimer 60fps + easing). `.offset` moves a lifted window; `.opacity`, `.scaleEffect`, `.rotationEffect` and the `.blur` radius animate on Direct2D surfaces (Text, Color, Divider and the modifiers over them), each from the value it had in the last pass, kept by identity; a stack of opacity/scale/rotation folds into one surface. Clocks start in the rebuild that made the change. Easing: linear, easeIn, easeOut, easeInOut, spring. `consumePendingAnimation()` reads animation set by `withAnimation()` after deferred rebuild
- Cursor/selection preservation for all Edit controls via `EM_GETSEL`/`EM_SETSEL` (not just focused control)
- Canvas: D2D-backed `DrawingContext` with path accumulation, deferred stroke/fill, transform state in save/restore, alpha support. Partial arcs via line-segment approximation (stroke-only). See `docs/architecture/canvas-parity.md` for detailed gap analysis
- Visual effects: `.cornerRadius()` via `SetWindowRgn` + `CreateRoundRectRgn`; `.offset`, `.scaleEffect`, `.rotationEffect`, `.blur` and `.shadow` draw past the view's slot through lifted layers (`docs/proposals/win32-visual-overflow.md`); the shadow is a Gaussian blur of the bounds in its color. `.opacity` also fades native controls as layered child windows, and `.blur`, `.scaleEffect` and `.rotationEffect` draw them from live snapshots, moving the real control under the cursor so clicks on the drawing reach it (`docs/proposals/win32-native-control-effects.md`)
- Linker flag for apps: link the executable with `-Xlinker /SUBSYSTEM:CONSOLE,6.02` (as `Package.swift`'s `win32SubsystemLinkerSettings` does for the examples and tests). The PE subsystem version 6.2 turns on layered child windows, which effects on native controls use; SwiftPM's lld writes 6.0 otherwise. Without it the app runs, and those effects fall back (`win32LayeredChildrenSupported`)

### Debugging a hung Win32 test

`swift test` holds the test binary's output until the run ends. When a
test hangs and is killed, nothing it printed survives, not even
`stderr`. Run the test bundle directly instead, with the toolchain's
XCTest, Testing and runtime folders on `PATH`, so output arrives live:

```bash
V=6.4.4
P=$LOCALAPPDATA/Programs/Swift/Platforms/$V/Windows.platform/Developer/Library
PATH="$P/XCTest-$V/usr/bin64a:$P/Testing-$V/usr/bin64a:$LOCALAPPDATA/Programs/Swift/Runtimes/$V/usr/bin:.build/aarch64-unknown-windows-msvc/debug:$PATH"   .build/aarch64-unknown-windows-msvc/debug/SwiftOpenUIPackageTests.xctest   Win32RenderTests.Win32BlurTests/testSpreadsIntoASeeThroughHaloPastTheSlot
```

`V` is the toolchain that built the tests (`.swift-version`). The path
is for a build with `--build-system native`, which needs to be passed to
both `swift build` and `swift test` while more than one toolchain is
installed: 6.4's default engine then fails with "platform 'windows'
already registered". On x64 machines, use `bin64` and the
`x86_64-unknown-windows-msvc` build folder.

- **Kill leftovers:** a hung test process can keep running after
  `swift test` is killed (the bash `timeout` doesn't reach it). Its
  unresponsive windows can then stall the next run, so stop every
  `SwiftOpenUIPackageTests*` process before rerunning.
- **Paint loops:** the usual cause of a hang is one that keeps
  `PeekMessage` busy forever. Count `WM_PAINT` and timer calls with
  `fputs(…, stderr)` to find it.

## Web (WebAssembly) — Experimental

- Backend: `BackendWeb` → renders to DOM elements via JavaScriptKit
- Compiler: requires **open-source Swift toolchain** (not Xcode's — Xcode strips the Wasm backend)
- Setup (macOS): `./configure` installs swiftly + toolchain + Wasm SDK
- Toolchain and Wasm SDK versions must match exactly (6.4.4 ↔ `swift-6.4.4-RELEASE_wasm`)
- Build (per product — a blanket Wasm build fails linking the `BackendAndroid` dynamic library): `swiftly run swift build --swift-sdk swift-6.4.4-RELEASE_wasm --product HelloWorld +6.4.4`
- Package for browser: `swiftly run swift package --swift-sdk swift-6.4.4-RELEASE_wasm js --product HelloWorld +6.4.4`
- Serve: the packaged output has no HTML page; `./web/build-wasm.sh` generates one per example, then `cd web && npx vite`
- Environment: single-threaded global (no TLS needed on Wasm)
- Debug builds are ~59MB; release builds will be significantly smaller
- DOM mapping: VStack → `flex-direction: column`, HStack → `row`, ZStack → CSS grid, etc.

## Android (experimental)

- Backend: `BackendAndroid` → Swift renders view tree to JSON → Kotlin `RenderHost` builds Android Views
- Requires Swift 6.4.4 (the repo default) and the matching Swift Android SDK
- Architecture design: Swift owns state/diff, Kotlin host owns UI (see [Android Backend Design](../architecture/android-backend-design.md))
- Setup: see [Android Setup Guide](../guides/android-setup.md)
- SwiftOpenUI core compiles for `aarch64-unknown-linux-android28` via the official Swift Android SDK
- `pthread` TLS works on Android via `canImport(Glibc)`

### Architecture

- **JSON bridge**: Swift `AndroidRenderer` walks the SwiftOpenUI view tree, produces `RenderNode` graph, serializes to JSON (hand-written, no Foundation JSONSerialization)
- **JNI entry point**: `@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeRenderApp")` — single JNI call returns full JSON render tree
- **Kotlin host**: `RenderHost.renderFromJSON()` recursively maps JSON nodes to Android Views (TextView, Button, LinearLayout, FrameLayout, etc.)
- **Manual JNI**: no swift-java bindings — JNI function table navigated manually (NewStringUTF at index 167, GetStringUTFChars at 169)

### Supported Views and Mapping

| SwiftOpenUI | Android View | Notes |
|-------------|-------------|-------|
| Text | TextView | setTextColor(BLACK), SP units |
| Button | Button | isAllCaps=false |
| VStack | LinearLayout (VERTICAL) | alignment → Gravity, spacing → topMargin |
| HStack | LinearLayout (HORIZONTAL) | alignment → Gravity, spacing → leftMargin |
| ZStack | FrameLayout | Color children → MATCH_PARENT, others → CENTER |
| Spacer | Space | layout weight=1 in HStack/VStack |
| Divider | View (1dp, gray) | |
| Color | View (MATCH_PARENT) | rgba from props |
| .padding() | wrapper LinearLayout | setPadding in dp |
| .frame() | FrameLayout | explicit width/height in dp |
| .font() | setTextSize + setTypeface | recursive into child views |
| .foregroundColor() | setTextColor | recursive into child TextViews |
| .backgroundColor() | setBackgroundColor | |

### Key Quirks

- Symbols are drawn with the Material Symbols fonts, which `build.gradle.kts` packs as assets from `Sources/SwiftOpenUISymbols/Resources`; an app with a project of its own needs the same line
- `Image(filePath:)` looks for a file, then for an asset of that name; `Image(decoded:)` shows a placeholder
- A modifier without a renderer (`.overlay()`, `.cornerRadius()`, `.shadow()`, …) shows its content without the effect, and a view without one (`TabView`, `Menu`, `GeometryReader`, …) shows its name, as `[TabView]`; both ended the app before (#534). So `.fullScreenCover()` and `.popover()` never open
- Debug APK is ~77MB due to unstripped Swift runtime `.so` files
- Theme: `Theme.Material.Light.NoActionBar` for clean rendering
- `fitsSystemWindows=true` on ScrollView to avoid status bar overlap
- Intent extra `--es example "name"` selects which example to render
- Must force-stop app between intent launches (Android reuses existing Activity otherwise)

## Cross-Compilation Notes

- `ViewBuilder` no longer has a fixed child-count ceiling. It now uses incremental `buildPartialBlock` accumulation into a flat `ViewList` (`MultiChildView`) instead of relying only on fixed-arity `buildBlock` overloads.
- This was a **core framework issue, not a Win32-only issue**. Any backend using SwiftOpenUI's custom `ViewBuilder` could hit the old limit when examples or apps exceeded the supported tuple arity. macOS with real SwiftUI is unaffected because it does not use SwiftOpenUI rendering.
- Backend note: renderers that recurse directly through `body` for primitive multi-child results must handle `MultiChildView` / `ViewList` explicitly. GTK4 and Android already do this in their main dispatch; Win32 and Web needed explicit top-level fallbacks.
- `#if os()` in `Package.swift` checks the **host** platform, not the cross-compile target
- Example dependencies always include `SwiftOpenUI` — source-level `#if os(macOS)` selects the import
- Backend targets (GTK4, Win32) are still gated by `#if os()` since they require platform-specific system libraries
- Web backend and JavaScriptKit are always declared in the manifest to support cross-compilation from macOS to Wasm

## Cross-Platform Guidance From macOS

The macOS launch fix is mostly about lifecycle discipline, and that lesson carries well to GTK4,
Win32, and other native backends:

- Do not try to front a window before the platform has created and shown a real top-level window
- Keep the "bring app frontmost" helper passive; avoid taking ownership of the platform's primary app lifecycle if the toolkit already has one
- Separate these concerns in backend design:
  - app activation / focus
  - initial window show timing
  - window sizing policy
  - process termination on last-window-close
- Model size policy as independent fields:
  - default width/height
  - min width/height
  - max width/height
  - resizable enabled/disabled
  - content-sized behavior where the platform supports it
- Expect platform policy limits:
  - macOS may refuse focus changes until the app is eligible
  - Linux window managers may ignore or reinterpret aggressive activation requests
  - Windows generally allows more explicit foreground control, but only after a real HWND exists
- Add platform-native lifecycle logging before changing behavior; notification traces are usually more useful than speculation

Suggestion for Linux and Windows agents:

- Reuse the macOS mental model, not the exact API sequence
- Front only after the first mapped GTK window or shown HWND exists
- Prefer a small, local example-runner helper over embedding launch hacks in core rendering code
- Keep fixed-size and content-sized example windows as explicit backend policy, not accidental side effects
