import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Issue #58: the narrow path must refresh a button's label and action, and
/// must do it without recreating the button, which would lose a press in
/// progress, its focus, or a drag beside it.
final class GTK4ButtonRefreshTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        Probe.reset()
    }

    // MARK: - The measured table

    func testTitleOfLoneButtonUpdates() throws {
        let root = try render(LoneButton())
        defer { g_object_unref(gpointer(root)) }
        for n in 1...3 {
            set(n)
            XCTAssertEqual(labels(in: root), ["Count: \(n)"])
            click(try XCTUnwrap(buttons(in: root).first))
            XCTAssertEqual(Probe.tapped, n)
        }
    }

    func testCustomLabelUpdates() throws {
        let root = try render(CustomLabelButton())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        set(1)
        XCTAssertEqual(labels(in: root), ["C1"])
        set(2)
        XCTAssertEqual(labels(in: root), ["C2"])
        XCTAssertEqual(buttons(in: root), [button], "label change recreated the button")
    }

    /// The action captured a body-local value, so it must be replaced too.
    func testActionCapturingBodyLocalIsRefreshedInPlace() throws {
        let root = try render(CapturedActionButton())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        // Held, so a recreated button can't reuse its address.
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        for n in 1...3 {
            set(n)
            XCTAssertEqual(labels(in: root), ["T\(n)", "B\(n)"])
            XCTAssertEqual(buttons(in: root), [button], "button was recreated at \(n)")
            click(button)
            XCTAssertEqual(Probe.tapped, n)
        }
    }

    func testButtonBesideOpaqueViewStillUpdates() throws {
        let root = try render(OpaqueSiblingButton())
        defer { g_object_unref(gpointer(root)) }
        set(1)
        XCTAssertEqual(labels(in: root), ["X1", "B1"])
    }

    // MARK: - Must not regress

    /// A label with an undescribed part doesn't force a rebuild of the host;
    /// its action is still refreshed.
    func testIconButtonIsKeptBesideChangingText() throws {
        let root = try render(IconButton())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        // Held, so a recreated button can't reuse its address.
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        set(4)
        XCTAssertTrue(labels(in: root).contains("T4"))
        XCTAssertEqual(buttons(in: root), [button])
        click(button)
        XCTAssertEqual(Probe.tapped, 4)
    }

    /// A label change that has no in-place update falls back to a rebuild.
    func testLabelBackgroundChangeFallsBack() throws {
        let root = try render(BackgroundLabelButton())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        // Held, so a recreated button can't reuse its address.
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        set(1)
        XCTAssertNotEqual(buttons(in: root), [button])
        XCTAssertEqual(labels(in: root), ["L"])
    }

    /// The refreshed action runs in the environment the button was built in.
    func testRefreshedActionKeepsItsEnvironment() throws {
        let root = try render(EnvironmentParent())
        defer { g_object_unref(gpointer(root)) }
        set(1)
        XCTAssertEqual(labels(in: root), ["E1"])
        click(try XCTUnwrap(buttons(in: root).first))
        XCTAssertEqual(Probe.seenEnvironment, "outer")
        XCTAssertEqual(Probe.tapped, 1)
    }

    /// Describing a nested view copies it with fresh state. A parent's narrow
    /// pass must not give the live button that copy's action.
    func testParentPassDoesNotReplaceNestedStatefulAction() throws {
        let root = try render(StatefulChildParent())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        // Held, so a recreated button can't reuse its address.
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        set(1)
        XCTAssertEqual(buttons(in: root), [button])
        click(button)
        spin()
        XCTAssertTrue(labels(in: root).contains("child 1"), "\(labels(in: root))")
        set(2)
        click(try XCTUnwrap(buttons(in: root).first))
        spin()
        XCTAssertTrue(labels(in: root).contains("child 2"), "\(labels(in: root))")
    }

    // MARK: - Labels the narrow path can't refresh correctly

    /// Describing a stateful view inside a label gives it fresh state, so a
    /// parent pass must not write that description into the live label.
    func testParentPassDoesNotOverwriteStateInsideLabel() throws {
        let root = try render(StatefulLabelParent())
        defer { g_object_unref(gpointer(root)) }
        Probe.childBinding?.wrappedValue = 7
        spin()
        XCTAssertEqual(labels(in: root), ["P0", "parent 0 local 7"])
        set(1)
        XCTAssertEqual(labels(in: root), ["P1", "parent 1 local 7"])
    }

    /// The same, with the state owned by a view around the button.
    func testParentPassDoesNotOverwriteNestedStatefulLabel() throws {
        let root = try render(StatefulButtonParent())
        defer { g_object_unref(gpointer(root)) }
        Probe.childBinding?.wrappedValue = 7
        spin()
        XCTAssertEqual(labels(in: root), ["P0", "parent 0 local 7"])
        set(1)
        XCTAssertEqual(labels(in: root), ["P1", "parent 1 local 7"])
    }

    /// The same for a nested host without `@State`: it keeps its own
    /// description of the label, which a parent's write would make wrong.
    func testParentPassDoesNotWriteNestedObservedLabel() throws {
        let model = LabelModel()
        let root = try render(ObservedLabelParent(model: model))
        defer { g_object_unref(gpointer(root)) }
        model.value = 7
        spin()
        XCTAssertEqual(labels(in: root), ["P0", "parent 0 value 7"])
        set(1)
        XCTAssertEqual(labels(in: root), ["P1", "parent 1 value 7"])
        model.value = 8
        spin()
        XCTAssertEqual(labels(in: root), ["P1", "parent 1 value 8"])
    }

    /// A stateful view replacing plain text in a label must get its host.
    func testStatefulViewAppearingInLabelIsMounted() throws {
        let root = try render(SwappingLabelParent())
        defer { g_object_unref(gpointer(root)) }
        set(1)
        XCTAssertEqual(labels(in: root), ["P1", "parent 1 local 0"])
        XCTAssertEqual(statefulHosts(in: try XCTUnwrap(buttons(in: root).first)), 1)
    }

    /// A described view that leaves out a property (ScrollView's axes).
    func testLabelWithUndescribedPropertyFallsBack() throws {
        let root = try render(ScrollLabelButton())
        defer { g_object_unref(gpointer(root)) }
        XCTAssertEqual(horizontalPolicies(in: root), [GTK_POLICY_NEVER])
        set(1)
        XCTAssertEqual(labels(in: root), ["T1", "L"])
        XCTAssertEqual(horizontalPolicies(in: root), [GTK_POLICY_AUTOMATIC])
    }

    /// Text beside an icon in the same label.
    func testIconAndTextLabelUpdatesBesideChangingText() throws {
        let root = try render(IconTextButton())
        defer { g_object_unref(gpointer(root)) }
        set(1)
        let shown = labels(in: root)
        XCTAssertTrue(shown.contains("T1") && shown.contains("L1"), "\(shown)")
        set(2)
        XCTAssertTrue(labels(in: root).contains("L2"))
    }

    func testLoneIconAndTextLabelUpdates() throws {
        let root = try render(LoneIconTextButton())
        defer { g_object_unref(gpointer(root)) }
        set(1)
        XCTAssertTrue(labels(in: root).contains("L1"), "\(labels(in: root))")
    }

    /// Layouts computed when built aren't recomputed for new text, so a label
    /// whose text changes inside one is rebuilt: inside or around the button.
    func testLabelTextInComputedLayoutFallsBack() throws {
        func check<V: View>(_ name: String, _ view: V, recreated: Bool) throws {
            Probe.reset()
            let root = try render(view)
            defer { g_object_unref(gpointer(root)) }
            let button = try XCTUnwrap(buttons(in: root).first)
            g_object_ref(gpointer(button))
            defer { g_object_unref(gpointer(button)) }
            set(1)
            XCTAssertTrue(labels(in: root).contains("WWWWWWWW"), name)
            XCTAssertEqual(buttons(in: root) != [button], recreated, name)
        }
        try check("HStack", LayoutHost { t in
            Button(action: {}) { HStack { Text(t); Text("END") } } }, recreated: true)
        try check("frame", LayoutHost { t in
            Button(action: {}) { Text(t).frame(width: 250, alignment: .trailing) } }, recreated: true)
        try check("flexible frame", LayoutHost { t in
            Button(action: {}) { Text(t).frame(maxWidth: .infinity) } }, recreated: true)
        try check("frame around expanding content", LayoutHost { t in
            Button(action: {}) { VStack { Text(t); Color.red }.frame(width: 250) } }, recreated: true)
        try check("ZStack", LayoutHost { t in
            Button(action: {}) { ZStack(alignment: .trailing) { Text(t); Text("M") } } }, recreated: true)
        try check("outer HStack", LayoutHost { t in
            HStack { Button(action: {}) { VStack { Text(t) } }; Text("END") } }, recreated: true)
        try check("VStack", LayoutHost { t in
            Button(action: {}) { VStack { Text(t); Text("END") }.padding(2) } }, recreated: false)
        // Only a change inside the label counts.
        try check("plain text in HStack", LayoutHost { t in
            HStack { Text(t); Button("b") {} } }, recreated: false)
        try check("unchanged label", LayoutHost { t in
            VStack { Text(t); Button(action: {}) { HStack { Text("a"); Text("b") } } } }, recreated: false)
    }

    /// A label's neighbour moves when the label's text grows.
    func testLabelGeometryFollowsItsText() throws {
        let root = try render(LayoutHost { t in
            Button(action: {}) { HStack(spacing: 8) { Text(t); Text("END") } } })
        defer { g_object_unref(gpointer(root)) }
        func endX() throws -> Float {
            var natural: gint = 0
            gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
            gtk_widget_allocate(root, max(natural, 400), 100, -1, nil)
            var end: Widget?
            walk(root) {
                if gtk_swift_is_label($0) != 0,
                   let text = gtk_label_get_text(OpaquePointer($0)), String(cString: text) == "END" { end = $0 }
            }
            var bounds = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(try XCTUnwrap(end), root, &bounds), 0)
            return bounds.origin.x
        }
        let before = try endX()
        set(1)
        XCTAssertGreaterThan(try endX(), before + 20)
    }

    /// `.disabled` inside or around the button: the label is described in the
    /// environment it is rendered in.
    func testDisabledLabelKeepsItsEnvironment() throws {
        for outside in [false, true] {
            Probe.reset()
            let root = try render(DisabledLabelParent(outside: outside))
            defer { g_object_unref(gpointer(root)) }
            XCTAssertEqual(labels(in: root), ["L0 enabled:false"])
            set(1)
            XCTAssertEqual(labels(in: root), ["L1 enabled:false"])
        }
    }

    /// An undescribed label that changes to another view is rebuilt.
    func testIconReplacedByStatefulLabelIsMounted() throws {
        let root = try render(IconToStatefulLabel())
        defer { g_object_unref(gpointer(root)) }
        set(1)
        XCTAssertEqual(labels(in: root), ["parent 1 local 0"])
        XCTAssertEqual(statefulHosts(in: try XCTUnwrap(buttons(in: root).first)), 1)
        set(0)
        XCTAssertFalse(labels(in: root).contains { $0.hasPrefix("parent") })
    }

    /// Describing a view with a host runs its body on fresh state, which says
    /// nothing about what the host shows, so it must not rebuild the button.
    func testFreshNestedStateDoesNotRebuildButton() throws {
        let root = try render(SeededIconParent())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        set(1)
        XCTAssertEqual(buttons(in: root), [button])
        click(button)
        XCTAssertEqual(Probe.tapped, 1)
    }

    /// The same image drawn by a view with a host is a different label, also
    /// when it replaces, wraps, or shares its name with another such view.
    func testIconReplacedByStatefulIconIsMounted() throws {
        try checkHosts([0, 1], in: SwappingIcon {
            if $0 == 0 { Image(systemName: "star") } else { ScopeA.StatefulIcon() }
        })
        try checkHosts([1, 2], in: SwappingIcon {
            if $0 == 0 { ScopeA.StatefulIcon() } else { StatefulIconWrapper() }
        })
        try checkHosts([1, 1], in: SwappingIcon {
            if $0 == 0 { ScopeA.StatefulIcon() } else { ScopeB.StatefulIcon() }
        })
    }

    /// `AnyView` hides its content from the description, but not its type.
    func testErasedIconReplacedByStatefulIconIsMounted() throws {
        try checkHosts([0, 1], in: SwappingIcon {
            $0 == 0 ? AnyView(Image(systemName: "star")) : AnyView(ScopeA.StatefulIcon())
        })
    }

    /// Each change replaces the button and leaves the given number of hosts in
    /// its label.
    private func checkHosts<V: View>(_ hosts: [Int], in view: V, line: UInt = #line) throws {
        Probe.reset()
        let root = try render(view)
        defer { g_object_unref(gpointer(root)) }
        XCTAssertEqual(statefulHosts(in: try XCTUnwrap(buttons(in: root).first)), hosts[0], line: line)
        for n in [1, 0] {
            let before = try XCTUnwrap(buttons(in: root).first)
            g_object_ref(gpointer(before))
            defer { g_object_unref(gpointer(before)) }
            set(n)
            let after = try XCTUnwrap(buttons(in: root).first)
            XCTAssertNotEqual(after, before, line: line)
            XCTAssertEqual(statefulHosts(in: after), hosts[n], line: line)
        }
    }

    /// A label's canvas has no descriptor when the label isn't described; its
    /// payload must not be counted against the canvases that have one.
    func testUndescribedLabelContributesNoCanvasPayload() {
        func describe<V: View>(_ view: V) -> (GTK4DescriptorNode, [GTK4CanvasPayload]) {
            gtkDescribeCapturingCanvasPayloads { gtkDescribeView(view) }
        }
        let (_, payloads) = describe(VStack {
            Button(action: {}) {
                HStack { Image(systemName: "star"); Canvas(width: 1, height: 1) { _, _, _ in } }
            }
            Canvas(width: 2, height: 2) { _, _, _ in }
        })
        XCTAssertEqual(payloads.map(\.width), [2])
    }

    /// A destroyed button is never reached through a stale slot.
    func testDestroyedButtonIsUnregistered() throws {
        let root = try render(LoneButton())
        let id = try XCTUnwrap(GTKButtonBox.id(of: try XCTUnwrap(buttons(in: root).first)))
        XCTAssertNotNil(GTKButtonBox.live(id))
        g_object_unref(gpointer(root))
        XCTAssertNil(GTKButtonBox.live(id))
        XCTAssertFalse(gtkSetButtonContent(
            slotID: id, button: GTK4ButtonDescriptor(title: "x", action: {})))
    }
}

// MARK: - Fixtures

private enum Probe {
    nonisolated(unsafe) static var binding: Binding<Int>?
    nonisolated(unsafe) static var childBinding: Binding<Int>?
    nonisolated(unsafe) static var tapped = -1
    nonisolated(unsafe) static var seenEnvironment = ""
    static func reset() { binding = nil; childBinding = nil; tapped = -1; seenEnvironment = "" }
    /// Keeps the first binding: later describe passes may be on copies.
    static func capture(_ b: Binding<Int>) { if binding == nil { binding = b } }
}

private struct LoneButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return Button("Count: \(n)") { Probe.tapped = n }
    }
}

private struct CustomLabelButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return Button(action: {}) { Text("C\(n)").padding(2) }
    }
}

private struct CapturedActionButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        let v = n
        return VStack {
            Text("T\(v)")
            Button("B\(v)") { Probe.tapped = v }
        }
    }
}

private struct OpaqueSiblingButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return HStack {
            Text("X\(n)").bold()
            Button("B\(n)") {}
        }
    }
}

private struct IconButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        let v = n
        return VStack {
            Text("T\(v)")
            Button(action: { Probe.tapped = v }) { Image(systemName: "star") }
        }
    }
}

private struct BackgroundLabelButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return Button(action: {}) { Text("L").background(n == 0 ? Color.red : Color.blue) }
    }
}

private struct ProbeKey: EnvironmentKey { static let defaultValue = "default" }
extension EnvironmentValues {
    fileprivate var refreshProbe: String {
        get { self[ProbeKey.self] }
        set { self[ProbeKey.self] = newValue }
    }
}

private struct EnvironmentParent: View {
    var body: some View { EnvironmentChild().environment(\.refreshProbe, "outer") }
}

private struct EnvironmentChild: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        let v = n
        return Button("E\(v)") {
            Probe.tapped = v
            Probe.seenEnvironment = getCurrentEnvironment().refreshProbe
        }
    }
}

private struct StatefulChildParent: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("P\(n)")
            StatefulChild()
        }
    }
}

private struct StatefulChild: View {
    @SwiftOpenUI.State var taps = 0
    var body: some View {
        VStack {
            Text("child \(taps)")
            Button("tap") { taps += 1 }
        }
    }
}

private struct StatefulLabel: View {
    let parent: Int
    @SwiftOpenUI.State var local = 0
    var body: some View {
        if Probe.childBinding == nil { Probe.childBinding = $local }
        return Text("parent \(parent) local \(local)")
    }
}

private struct StatefulLabelParent: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("P\(n)")
            Button(action: {}) { StatefulLabel(parent: n) }
        }
    }
}

private struct SwappingLabelParent: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("P\(n)")
            Button(action: {}) { if n == 0 { Text("plain") } else { StatefulLabel(parent: n) } }
        }
    }
}

private struct StatefulButton: View {
    let parent: Int
    @SwiftOpenUI.State var local = 0
    var body: some View {
        if Probe.childBinding == nil { Probe.childBinding = $local }
        return Button(action: {}) { HStack { Text("parent \(parent) local \(local)") } }
    }
}

private struct StatefulButtonParent: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("P\(n)")
            StatefulButton(parent: n)
        }
    }
}

private final class LabelModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var value = 0
}

private struct ObservedLabel: View {
    let parent: Int
    @SwiftOpenUI.ObservedObject var model: LabelModel
    var body: some View { Text("parent \(parent) value \(model.value)") }
}

private struct ObservedLabelParent: View {
    @SwiftOpenUI.State var n = 0
    let model: LabelModel
    init(model: LabelModel) { self.model = model }
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("P\(n)")
            Button(action: {}) { ObservedLabel(parent: n, model: model) }
        }
    }
}

private struct ScrollLabelButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("T\(n)")
            Button(action: {}) { ScrollView(n == 0 ? .vertical : .horizontal) { Text("L") } }
        }
    }
}

private struct IconTextButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return VStack {
            Text("T\(n)")
            Button(action: {}) { HStack { Image(systemName: "star"); Text("L\(n)") } }
        }
    }
}

private struct LoneIconTextButton: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return Button(action: {}) { HStack { Image(systemName: "star"); Text("L\(n)") } }
    }
}

private struct LayoutHost<Content: View>: View {
    @SwiftOpenUI.State var n = 0
    let content: (String) -> Content
    init(_ content: @escaping (String) -> Content) { self.content = content }
    var body: some View {
        Probe.capture($n)
        return content(n == 0 ? "i" : "WWWWWWWW")
    }
}

private struct EnvironmentLabel: View {
    let n: Int
    @SwiftOpenUI.Environment(\.isEnabled) var isEnabled
    var body: some View { Text("L\(n) enabled:\(isEnabled)") }
}

private struct DisabledLabelParent: View {
    @SwiftOpenUI.State var n = 0
    let outside: Bool
    init(outside: Bool) { self.outside = outside }
    var body: some View {
        Probe.capture($n)
        return VStack {
            if outside {
                Button(action: {}) { EnvironmentLabel(n: n) }.disabled(true)
            } else {
                Button(action: {}) { EnvironmentLabel(n: n).disabled(true) }
            }
        }
    }
}

private struct IconToStatefulLabel: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        return Button(action: {}) {
            if n == 0 { Image(systemName: "star") } else { StatefulLabel(parent: n) }
        }
    }
}

private struct SeededIconParent: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        Probe.capture($n)
        let v = n
        return Button(action: { Probe.tapped = v }) { SeededIcon(seed: v) }
    }
}

private struct SeededIcon: View {
    @SwiftOpenUI.State var flag: Int
    init(seed: Int) { _flag = SwiftOpenUI.State(wrappedValue: seed) }
    var body: some View {
        if flag == 0 { Image(systemName: "star") } else { Image(systemName: "star").padding(8) }
    }
}

private enum ScopeA {
    struct StatefulIcon: View {
        @SwiftOpenUI.State var local = 0
        var body: some View { Image(systemName: "star") }
    }
}

private enum ScopeB {
    struct StatefulIcon: View {
        @SwiftOpenUI.State var local = 0
        var body: some View { Image(systemName: "star") }
    }
}

private struct StatefulIconWrapper: View {
    @SwiftOpenUI.State var local = 0
    var body: some View { ScopeA.StatefulIcon() }
}

private struct SwappingIcon<Label: View>: View {
    @SwiftOpenUI.State var n = 0
    let label: (Int) -> Label
    init(@ViewBuilder label: @escaping (Int) -> Label) { self.label = label }
    var body: some View {
        Probe.capture($n)
        return Button(action: {}) { label(n) }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

private func set(_ n: Int) {
    Probe.binding?.wrappedValue = n
    spin()
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func labels(in root: Widget) -> [String] {
    var result: [String] = []
    walk(root) {
        if gtk_swift_is_label($0) != 0, let text = gtk_label_get_text(OpaquePointer($0)) {
            result.append(String(cString: text))
        }
    }
    return result
}

private func buttons(in root: Widget) -> [Widget] {
    var result: [Widget] = []
    walk(root) {
        if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkButton" { result.append($0) }
    }
    return result
}

private func statefulHosts(in root: Widget) -> Int {
    var hosts = 0
    walk(root) { if GTKViewHost.owner(ofContainer: $0)?.holdsState == true { hosts += 1 } }
    return hosts
}

private func horizontalPolicies(in root: Widget) -> [GtkPolicyType] {
    var result: [GtkPolicyType] = []
    walk(root) {
        guard String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkScrolledWindow" else { return }
        var h = GTK_POLICY_NEVER
        gtk_scrolled_window_get_policy(OpaquePointer($0), &h, nil)
        result.append(h)
    }
    return result
}

private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}
