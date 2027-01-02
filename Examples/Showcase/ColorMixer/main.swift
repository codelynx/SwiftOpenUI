// The view is a library, so that the Android app shows the same one. The Xcode
// project in apple/ compiles all of it as one module.
#if canImport(ColorStudio)
import ColorStudio
#endif
#if os(macOS)
import SwiftUI
import MacExampleSupport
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

// MARK: - App

struct ColorMixerApp: App {
    var body: some Scene {
        #if os(macOS)
        WindowGroup("Color Studio") {
            ColorStudioView()
        }
        .windowResizability(.contentSize)
        #else
        WindowGroup("Color Studio") {
            ColorStudioView()
        }
        .defaultWindowSize(
            width: ColorStudioView.windowWidth,
            height: ColorStudioView.windowHeight
        )
        .windowSizing(.contentFixed)
        #endif
    }
}

#if os(macOS)
MacAppLauncher.run(ColorMixerApp.self)
#elseif canImport(BackendGTK4)
GTK4Backend().run(ColorMixerApp.self)
#elseif canImport(BackendWin32)
Win32Backend().run(ColorMixerApp.self)
#elseif canImport(BackendWeb)
WebBackend().run(ColorMixerApp.self)
#else
print("Color Studio app defined. No backend available on this platform.")
#endif
