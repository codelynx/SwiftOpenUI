import SwiftOpenUI

// MARK: - Session state (Application-scoped, survives Activity recreation)

/// The global session — holds the ViewHost and root view reference.
/// Owned at module scope (equivalent to Application singleton on Kotlin side).
private var currentSession: AndroidSession?

private struct AndroidSession {
    let host: AndroidViewHost
    let exampleName: String
}

// MARK: - JNI entry points

/// Create a session and return the initial render tree as JSON.
/// Called from Kotlin: `RenderBridge.nativeCreateSession(name)`
///
/// JNI naming: Java_com_example_swiftopenui_RenderBridge_nativeCreateSession
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeCreateSession")
public func jniCreateSession(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    jName: UnsafeMutableRawPointer?
) -> UnsafeMutableRawPointer? {
    guard let env = env, let jName = jName else { return nil }

    let name = jniGetString(env: env, jstring: jName)

    // Reuse existing session if it matches — preserves @State across Activity recreation
    if let existing = currentSession, existing.exampleName == name {
        // Re-render current state (e.g. after Activity recreation)
        let json = existing.host.render()
        existing.host.pendingJSON = nil
        return jniNewString(env: env, string: json)
    }

    Clipboard.backendCopy = androidCopy
    // Create a new session
    let host = createSessionForExample(name: name)
    currentSession = AndroidSession(host: host, exampleName: name)

    // Initial render, as the host's first pass
    let json = host.render()
    host.pendingJSON = nil  // consumed immediately

    return jniNewString(env: env, string: json)
}

/// Run what an event from Kotlin does. If that changed a state, render again
/// and return the new JSON, or else null: then Kotlin does nothing. Rendering
/// waits until `event` is done, which keeps the call stack flat.
private func jniHandleEvent(_ env: UnsafeMutableRawPointer?, _ event: () -> Void) -> UnsafeMutableRawPointer? {
    guard let env, let host = currentSession?.host else { return nil }
    host.pendingJSON = nil
    host.needsRebuild = false
    eventEnv = env
    event()
    eventEnv = nil
    if host.needsRebuild {
        host.needsRebuild = false
        host.rebuild()
    }
    defer { host.pendingJSON = nil }
    return host.pendingJSON.flatMap { jniNewString(env: env, string: $0) }
}

/// Java's side of the event being handled: it's valid only during the event.
private var eventEnv: UnsafeMutableRawPointer?

/// `Clipboard.copy`, during an event: calls `RenderBridge.copy(text)` in Kotlin.
private func androidCopy(_ text: String) {
    guard let env = eventEnv else { return }
    jniCallStatic(env: env, class: "com/example/swiftopenui/RenderBridge", method: "copy", text)
}

/// Handle a button click event. Invokes the button's action closure,
/// which may mutate @State and trigger a rebuild.
/// Returns new JSON if the tree was rebuilt, or null if no state changed.
///
/// Called from Kotlin: `RenderBridge.nativeOnButtonClick(nodeId)`
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnButtonClick")
public func jniOnButtonClick(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64
) -> UnsafeMutableRawPointer? {
    jniHandleEvent(env) { androidButtonActions[nodeId]?() }
}

/// Handle a text input change. Updates the TextField's @Binding<String>,
/// which may mutate @State and trigger a rebuild.
/// Returns new JSON if the tree was rebuilt, or null if no state changed.
///
/// Called from Kotlin: `RenderBridge.nativeOnTextInput(nodeId, text)`
///
/// Kotlin sends text changes immediately (not debounced) so the Binding
/// stays in sync. Rebuild coalescing happens on the Swift side.
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnTextInput")
public func jniOnTextInput(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64,
    jText: UnsafeMutableRawPointer?
) -> UnsafeMutableRawPointer? {
    guard let env = env, let jText = jText else { return nil }
    let text = jniGetString(env: env, jstring: jText)
    return jniHandleEvent(env) { androidTextBindings[nodeId]?.wrappedValue = text }
}

/// Handle a toggle change event. Updates the Toggle's @Binding<Bool>.
/// Returns new JSON if the tree was rebuilt, or null if no state changed.
///
/// Called from Kotlin: `RenderBridge.nativeOnToggleChange(nodeId, isOn)`
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnToggleChange")
public func jniOnToggleChange(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64,
    isOn: UInt8
) -> UnsafeMutableRawPointer? {
    jniHandleEvent(env) { androidToggleBindings[nodeId]?.wrappedValue = isOn != 0 }
}

/// Handle a slider change event. Updates the Slider's @Binding<Double>.
/// Returns new JSON if the tree was rebuilt, or null if no state changed.
///
/// Called from Kotlin: `RenderBridge.nativeOnSliderChange(nodeId, value)`
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnSliderChange")
public func jniOnSliderChange(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64,
    value: Double
) -> UnsafeMutableRawPointer? {
    jniHandleEvent(env) { androidSliderBindings[nodeId]?.wrappedValue = value }
}

/// The finger on the screen and a drag under it: see `AndroidDrag`.
/// Returns new JSON if a handler changed a state, or null.
///
/// Called from Kotlin: `RenderBridge.nativeOnDrag(event, nodeId, x, y, originX, originY, hasClickInside)`
/// `event`: 0 = the first drag of a press, 1 = one more, 2 = moved,
/// 3 = released, 4 = canceled. The last four only count for 0 and 1.
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnDrag")
public func jniOnDrag(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    event: Int32,
    nodeId: Int64,
    x: Double, y: Double,
    originX: Double, originY: Double,
    hasClickInside: UInt8
) -> UnsafeMutableRawPointer? {
    jniHandleEvent(env) {
        switch event {
        case 0, 1:
            AndroidDrag.add(nodeId, isFirst: event == 0, at: (x, y), origin: (originX, originY),
                            hasClickInside: hasClickInside != 0)
        case 2: AndroidDrag.move(to: (x, y))
        case 3: AndroidDrag.release(at: (x, y))
        default: AndroidDrag.cancel()
        }
    }
}

/// What the last drag event means for the views around: 1 = a drag took the
/// press, so it's no tap and scrolls nothing; 2 = it isn't to scroll; 0.
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeDragState")
public func jniDragState(env: UnsafeMutableRawPointer?, thisObj: UnsafeMutableRawPointer?) -> Int32 {
    AndroidDrag.tookPress ? 1 : AndroidDrag.holdsScrolling ? 2 : 0
}

/// Draw the canvas `nodeId` at a size in logical points: the numbers of
/// `androidEncode`, or null if it's gone.
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeDrawCanvas")
public func jniDrawCanvas(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64,
    width: Double, height: Double
) -> UnsafeMutableRawPointer? {
    guard let env = env, let draw = androidCanvasDrawings[nodeId] else { return nil }
    return jniNewDoubleArray(env: env, draw(width, height))
}

/// Compose measured a GeometryReader. Returns new JSON if it's a new size.
///
/// Called from Kotlin: `RenderBridge.nativeOnGeometry(nodeId, width, height)`, in logical points
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnGeometry")
public func jniOnGeometry(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64,
    width: Double, height: Double
) -> UnsafeMutableRawPointer? {
    jniHandleEvent(env) {
        let isNew = androidGeometrySetters[nodeId]?(GeometrySize(width: width, height: height)) ?? false
        if isNew { currentSession?.host.scheduleRebuild() }
    }
}

/// Handle a focus change event from Kotlin: updates @FocusState via the
/// registered handler, and renders again for the views that read it. Compose
/// keeps its fields through that.
///
/// Called from Kotlin: `RenderBridge.nativeOnFocusChange(nodeId, hasFocus)`
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeOnFocusChange")
public func jniOnFocusChange(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    nodeId: Int64,
    hasFocus: UInt8 // JNI jboolean is UInt8
) -> UnsafeMutableRawPointer? {
    jniHandleEvent(env) {
        guard let handler = androidFocusHandlers[nodeId] else { return }
        handler(hasFocus != 0)
        currentSession?.host.scheduleRebuild()
    }
}

/// Legacy one-shot render for backward compatibility.
/// Called from Kotlin: `RenderBridge.nativeRenderApp(name)`
@_cdecl("Java_com_example_swiftopenui_RenderBridge_nativeRenderApp")
public func jniRenderApp(
    env: UnsafeMutableRawPointer?,
    thisObj: UnsafeMutableRawPointer?,
    jName: UnsafeMutableRawPointer?
) -> UnsafeMutableRawPointer? {
    guard let env = env, let jName = jName else { return nil }

    let name = jniGetString(env: env, jstring: jName)
    androidBeginRenderPass()
    let json: String

    switch name {
    case "HelloWorld":
        json = renderStaticExample {
            Text("Hello, SwiftOpenUI!")
                .padding()
        }
    case "TextStyles":
        json = renderTextStylesExample()
    case "Buttons":
        json = renderButtonsExample()
    case "Layout":
        json = renderLayoutExample()
    default:
        json = renderStaticExample {
            Text("Unknown example: \(name)")
        }
    }

    return jniNewString(env: env, string: json)
}

// MARK: - Session creation for interactive examples

func createSessionForExample(name: String) -> AndroidViewHost {
    if let create = registeredSessions[name] { return create() }
    switch name {
    case "StateDemo":
        return createStateDemoSession()
    case "NavigationDemo":
        return createNavigationDemoSession()
    case "TextFieldDemo":
        return createTextFieldDemoSession()
    case "CanvasDemo":
        return createSession(AndroidCanvasDemo())
    default:
        // Non-interactive examples: wrap in a host that just re-renders statically
        return AndroidViewHost {
            renderStaticExample(name: name)
        }
    }
}

private var registeredSessions: [String: () -> AndroidViewHost] = [:]

/// Offer a view to the Kotlin app, which starts it by this name. Call it when
/// the library is loaded: see Examples/Android/AndroidExamples.swift.
public func androidRegister<V: View>(_ name: String, _ view: @escaping () -> V) {
    registeredSessions[name] = { createSession(view()) }
}

/// A session that shows `view` and keeps its state.
private func createSession<V: View>(_ view: V) -> AndroidViewHost {
    let host = AndroidViewHost {
        let window = RenderNode(type: "window")
        window.props["title"] = "SwiftOpenUI"
        window.children = [androidRenderView(view)]
        return renderNodeToJSON(window)
    }
    installState(view, host: host)
    return host
}

/// Create an interactive StateDemo with real @State.
/// Uses a flat view with all @State on one struct because Android
/// doesn't yet persist @State in nested composed child views.
private func createStateDemoSession() -> AndroidViewHost {
    var view = AndroidStateDemoView() // swiftlint:disable:this redundant_var

    let host = AndroidViewHost { [view] in
        let rootNode = androidRenderView(view)
        let wrapper = RenderNode(type: "window")
        wrapper.props["title"] = "SwiftOpenUI"
        wrapper.children = [rootNode]
        return renderNodeToJSON(wrapper)
    }

    installState(view, host: host)
    return host
}

/// State demo — uses nested child views with their own @State.
/// The structural state cache preserves child @State across rebuilds.
private struct AndroidStateDemoView: View {
    @State var shared: Int = 0

    var body: some View {
        VStack(spacing: 12) {
            Text("State Management").font(.title)
            Divider()
            NestedCounterSection()
            Divider()
            NestedToggleSection()
            Divider()
            VStack(spacing: 4) {
                Text("@Binding").font(.headline)
                Text("Parent value: \(shared)")
                Button("Parent +1") { shared += 1 }
                HStack(spacing: 8) {
                    Text("Child sees: \(shared)")
                    Button("Child +1") { shared += 1 }
                }.padding(4)
            }
            Divider()
            NestedMultiSection()
        }.padding()
    }
}

/// Nested child view with its own @State — tests structural state cache.
private struct NestedCounterSection: View {
    @State var count: Int = 0

    var body: some View {
        VStack(spacing: 4) {
            Text("Counter (nested @State)").font(.headline)
            Text("Count: \(count)")
            HStack(spacing: 8) {
                Button("−") { count -= 1 }
                Button("+") { count += 1 }
                Button("Reset") { count = 0 }
            }
        }
    }
}

/// Nested child view with its own @State.
private struct NestedToggleSection: View {
    @State var message: String = "Hello"
    @State var showDetail: Bool = false

    var body: some View {
        VStack(spacing: 4) {
            Text("Toggle (nested @State)").font(.headline)
            Text(message).foregroundColor(.blue)
            Button("Toggle") { message = message == "Hello" ? "World" : "Hello" }
            Button(showDetail ? "Hide Detail" : "Show Detail") { showDetail = !showDetail }
            if showDetail {
                Text("Here is the detail!").foregroundColor(.green).padding(4)
            }
        }
    }
}

/// Nested child view with multiple @State properties.
private struct NestedMultiSection: View {
    @State var a: Int = 0
    @State var b: Int = 0

    var body: some View {
        VStack(spacing: 4) {
            Text("Multiple @State (nested)").font(.headline)
            HStack(spacing: 16) {
                VStack { Text("A: \(a)"); Button("A+") { a += 1 } }
                VStack { Text("B: \(b)"); Button("B+") { b += 1 } }
            }
            Text("A + B = \(a + b)")
        }
    }
}

// MARK: - Navigation demo

private func createNavigationDemoSession() -> AndroidViewHost {
    var view = AndroidNavigationDemo() // swiftlint:disable:this redundant_var

    let host = AndroidViewHost { [view] in
        androidBeginRenderPass()
        let rootNode = androidRenderView(view)
        let wrapper = RenderNode(type: "window")
        wrapper.props["title"] = "SwiftOpenUI"
        wrapper.children = [rootNode]
        return renderNodeToJSON(wrapper)
    }

    installState(view, host: host)
    return host
}

/// Flat navigation demo — all @State on one struct for Android.
/// Demonstrates NavigationPath binding with programmatic push/pop.
private struct AndroidNavigationDemo: View {
    @State var path: NavigationPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 12) {
                Text("Navigation Path Demo").font(.title)
                Divider()
                Text("Path depth: \(path.count)")
                NavigationLink("Go to Page A", title: "Page A") {
                    VStack(spacing: 8) {
                        Text("Detail: Page A").font(.title)
                        Text("You navigated here via NavigationLink.")
                    }
                    .padding()
                }
                NavigationLink("Go to Page B", title: "Page B") {
                    VStack(spacing: 8) {
                        Text("Detail: Page B").font(.title)
                        Text("You navigated here via NavigationLink.")
                    }
                    .padding()
                }
                Divider()
                Text("Programmatic Navigation").font(.headline)
                Button("Push 'Settings'") { path.append("Settings") }
                Button("Push 'Profile'") { path.append("Profile") }
                if !path.isEmpty {
                    Button("Pop") { path.removeLast() }
                    Button("Pop to Root") { path.removeLast(path.count) }
                }
            }
            .padding()
            .navigationDestination(for: String.self) { value in
                VStack(spacing: 8) {
                    Text("Detail: \(value)").font(.title)
                    Text("Pushed via NavigationPath")
                    Text("Path depth: \(path.count)")
                    Button("Push 'Sub-page'") { path.append("Sub-\(value)") }
                    Button("Pop") { path.removeLast() }
                    Button("Pop to Root") { path.removeLast(path.count) }
                }
                .padding()
            }
            .navigationTitle("Home")
        }
    }
}

// MARK: - TextField demo

private func createTextFieldDemoSession() -> AndroidViewHost {
    var view = AndroidTextFieldDemo() // swiftlint:disable:this redundant_var

    let host = AndroidViewHost { [view] in
        let rootNode = androidRenderView(view)
        let wrapper = RenderNode(type: "window")
        wrapper.props["title"] = "SwiftOpenUI"
        wrapper.children = [rootNode]
        return renderNodeToJSON(wrapper)
    }

    installState(view, host: host)
    return host
}

/// TextField + FocusState demo — demonstrates TextField binding and @FocusState on Android.
private struct AndroidTextFieldDemo: View {
    enum Field { case name, email }

    @State var name: String = ""
    @State var email: String = ""
    @State var counter: Int = 0
    @FocusState var focusedField: Field?

    var body: some View {
        VStack(spacing: 12) {
            Text("TextField + Focus Demo").font(.title)
            Divider()
            VStack(spacing: 4) {
                Text("Name").font(.headline)
                TextField("Enter your name", text: $name)
                    .focused($focusedField, equals: .name)
                Text("Hello, \(name.isEmpty ? "stranger" : name)!")
                    .foregroundColor(.blue)
            }
            Divider()
            VStack(spacing: 4) {
                Text("Email").font(.headline)
                TextField("Enter your email", text: $email)
                    .focused($focusedField, equals: .email)
                if !email.isEmpty {
                    Text("Email: \(email)")
                        .foregroundColor(.green)
                }
            }
            Divider()
            VStack(spacing: 4) {
                Text("Programmatic Focus").font(.headline)
                // Two rows: three Material buttons don't fit one row on a
                // phone (#246).
                HStack(spacing: 8) {
                    Button("Focus Name") { focusedField = .name }
                    Button("Focus Email") { focusedField = .email }
                }
                Button("Clear Focus") { focusedField = nil }
            }
            Divider()
            VStack(spacing: 4) {
                Text("Combined").font(.headline)
                if !name.isEmpty && !email.isEmpty {
                    Text("\(name) <\(email)>")
                }
                Button("Clear All") {
                    name = ""
                    email = ""
                }
            }
            Divider()
            VStack(spacing: 4) {
                Text("Rebuild Test").font(.headline)
                Text("Counter: \(counter)")
                Button("Increment (triggers rebuild)") { counter += 1 }
            }
        }
        .padding()
    }
}

// MARK: - Static example renderers (no @State)

private func renderStaticExample(name: String) -> String {
    switch name {
    case "HelloWorld":
        return renderStaticExample {
            Text("Hello, SwiftOpenUI!")
                .padding()
        }
    case "TextStyles":
        return renderTextStylesExample()
    case "Buttons":
        return renderButtonsExample()
    case "Layout":
        return renderLayoutExample()
    default:
        return renderStaticExample {
            Text("Unknown example: \(name)")
        }
    }
}

/// Helper: render a simple view to JSON (no state).
private func renderStaticExample<V: View>(@ViewBuilder content: () -> V) -> String {
    let rootNode = androidRenderView(content())
    let wrapper = RenderNode(type: "window")
    wrapper.props["title"] = "SwiftOpenUI"
    wrapper.children = [rootNode]
    return renderNodeToJSON(wrapper)
}

private func renderTextStylesExample() -> String {
    renderStaticExample {
        VStack(spacing: 4) {
            Text("Large Title").font(.largeTitle)
            Text("Title").font(.title)
            Text("Title 2").font(.title2)
            Text("Title 3").font(.title3)
            Text("Headline").font(.headline)
            Text("Subheadline").font(.subheadline)
            Text("Body").font(.body)
            Text("Callout").font(.callout)
            Text("Footnote").font(.footnote)
            Text("Caption").font(.caption)
        }
    }
}

private func renderButtonsExample() -> String {
    renderStaticExample {
        VStack(spacing: 8) {
            Text("Buttons").font(.largeTitle)
            Button("Tap Me") { }
            Button("Red Button") { }
            Button("Green Button") { }
        }
        .padding()
    }
}

private func renderLayoutExample() -> String {
    renderStaticExample {
        VStack(spacing: 8) {
            Text("Layout").font(.largeTitle)
            HStack(spacing: 16) {
                Text("Left")
                Spacer()
                Text("Right")
            }
            ZStack {
                Color.blue.opacity(0.2)
                Text("Centered on blue")
            }
            .frame(width: 200, height: 100)
        }
        .padding()
    }
}

// MARK: - JNI string helpers

/// Read a Java String from JNI.
func jniGetString(env: UnsafeMutableRawPointer, jstring: UnsafeMutableRawPointer) -> String {
    let envPtr = env.assumingMemoryBound(to: UnsafeMutablePointer<UnsafeMutableRawPointer?>.self)
    let functions = envPtr.pointee

    // GetStringUTFChars is function #169
    let getStringUTFChars = functions.advanced(by: 169).pointee!
    let fn = unsafeBitCast(getStringUTFChars, to: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt8>?) -> UnsafePointer<CChar>?).self)

    guard let chars = fn(env, jstring, nil) else { return "" }
    let str = String(cString: chars)

    // ReleaseStringUTFChars is function #170
    let releaseStringUTFChars = functions.advanced(by: 170).pointee!
    let releaseFn = unsafeBitCast(releaseStringUTFChars, to: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void).self)
    releaseFn(env, jstring, chars)

    return str
}

/// Create a Java String via JNI.
func jniNewString(env: UnsafeMutableRawPointer, string: String) -> UnsafeMutableRawPointer? {
    let envPtr = env.assumingMemoryBound(to: UnsafeMutablePointer<UnsafeMutableRawPointer?>.self)
    let functions = envPtr.pointee

    // NewStringUTF is function #167
    let newStringUTF = functions.advanced(by: 167).pointee!
    let fn = unsafeBitCast(newStringUTF, to: (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?).self)

    return string.withCString { cStr in
        fn(env, cStr)
    }
}

/// Create a Java `double[]` via JNI.
func jniNewDoubleArray(env: UnsafeMutableRawPointer, _ values: [Double]) -> UnsafeMutableRawPointer? {
    let functions = env.assumingMemoryBound(to: UnsafeMutablePointer<UnsafeMutableRawPointer?>.self).pointee

    // NewDoubleArray is function #182, SetDoubleArrayRegion #214
    let newArray = unsafeBitCast(functions[182]!, to: (@convention(c) (UnsafeMutableRawPointer?, Int32) -> UnsafeMutableRawPointer?).self)
    let setRegion = unsafeBitCast(functions[214]!, to: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Int32, UnsafePointer<Double>?) -> Void).self)

    guard let array = newArray(env, Int32(values.count)) else { return nil }
    values.withUnsafeBufferPointer { setRegion(env, array, 0, Int32(values.count), $0.baseAddress) }
    return array
}

/// Call a static Java method that takes one String and returns nothing.
private func jniCallStatic(env: UnsafeMutableRawPointer, class className: String, method: String, _ argument: String) {
    typealias Pointer = UnsafeMutableRawPointer
    let functions = env.assumingMemoryBound(to: UnsafeMutablePointer<Pointer?>.self).pointee

    // FindClass is function #6, GetStaticMethodID #113, CallStaticVoidMethodA #143
    let findClass = unsafeBitCast(functions[6]!, to: (@convention(c) (Pointer?, UnsafePointer<CChar>?) -> Pointer?).self)
    let getMethod = unsafeBitCast(functions[113]!, to: (@convention(c) (Pointer?, Pointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Pointer?).self)
    let call = unsafeBitCast(functions[143]!, to: (@convention(c) (Pointer?, Pointer?, Pointer?, UnsafePointer<Int64>?) -> Void).self)

    guard let javaClass = findClass(env, className),
          let methodID = getMethod(env, javaClass, method, "(Ljava/lang/String;)V"),
          let string = jniNewString(env: env, string: argument) else { return }
    // A jvalue is 8 bytes; a reference fills all of them in a 64-bit process.
    var value = Int64(Int(bitPattern: string))
    call(env, javaClass, methodID, &value)
}
