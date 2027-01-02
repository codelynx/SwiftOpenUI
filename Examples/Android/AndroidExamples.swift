// The shared examples in the Android app. They are views of SwiftOpenUI only when
// built for Android: on a Mac they use Apple's SwiftUI.
#if os(Android)
import BackendAndroid
import ColorStudio

/// Called when Kotlin loads the library.
@_cdecl("JNI_OnLoad")
public func registerExamples(vm: UnsafeMutableRawPointer?, reserved: UnsafeMutableRawPointer?) -> Int32 {
    androidRegister("ColorStudio") { ColorStudioView() }
    return 0x0001_0006 // JNI 1.6
}
#endif
