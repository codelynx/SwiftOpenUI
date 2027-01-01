import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Two visual effects of one kind on a view both apply (#645)
//
// An effect modifier styles the widget its content has already, and CSS set
// later replaces what is there. So each widget keeps the effects it has, and
// a modifier further out sets both together.

/// The effects on one widget. Of each list, the innermost is first.
private final class GTKEffects {
    var opacity: Double?
    var transforms: [GTKTransform] = []
    /// The view of the outermost effect modifier (`gtkKeyEffects`).
    var key: GTKEffectKey?
    /// On the way to `opacity`, and to each of `transforms`.
    var opacityChanges = GTKChanges()
    var transformChanges: [GTKChanges] = []
    /// What `transforms` show during an animation, for this widget only: a
    /// provider for the display costs more the more widgets there are.
    private var provider: UnsafeMutablePointer<GtkCssProvider>?
    var shadows: [String] = []
    var blurs: [String] = []
    var borders: [(color: String, width: Double)] = []
    var cornerRadius: Double?
    var background: Color?
    /// Something since `background` that a background further out isn't
    /// subject to, such as a corner radius.
    var isBackgroundEnclosed = false
    /// The widget is a box for a second background (`gtkAddBackground`).
    var isBox = false

    private static let key = "swiftopenui-effects"

    static func of(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKEffects {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if let raw = g_object_get_data(object, key) {
            return Unmanaged<GTKEffects>.fromOpaque(raw).takeUnretainedValue()
        }
        let effects = GTKEffects()
        g_object_set_data_full(object, key, Unmanaged.passRetained(effects).toOpaque()) { raw in
            Unmanaged<GTKEffects>.fromOpaque(raw!).release()
        }
        return effects
    }

    /// The effects of `widget`, if it has any.
    static func existing(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKEffects? {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        return g_object_get_data(object, key).map { Unmanaged<GTKEffects>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Show `transforms` on `widget` in place of its own. They stay at the
    /// end of an animation, when they are the same.
    func show(_ transforms: [GTKTransform], on widget: UnsafeMutablePointer<GtkWidget>) {
        if provider == nil {
            provider = gtk_css_provider_new()
            gtk_swift_add_css_provider_to_widget(widget, provider, UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER) + 1)
        }
        // `.animation(_:)` sets a transition, which would lag behind.
        gtk_css_provider_load_from_string(provider, "* { \(gtkTransformCSS(transforms)) transition: none; }")
    }

    deinit { if let provider { g_object_unref(gpointer(provider)) } }
}

/// `.opacity(_:)`: two multiply.
func gtkAddOpacity(_ opacity: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    // GTK keeps an opacity in 8 bits. Without one set here it is 1, or 0 for `.hidden()`.
    let product = (effects.opacity ?? gtk_widget_get_opacity(widget)) * min(max(opacity, 0), 1)
    effects.opacity = product
    effects.isBackgroundEnclosed = true
    gtk_widget_set_opacity(widget, product)
}

/// `.shadow(...)`: both are drawn, the inner one on top.
func gtkAddShadow(_ shadow: String, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    effects.shadows.append(shadow)
    // Unlike in CSS, GTK draws the last one on top.
    applyCSSToWidget(widget, properties: "box-shadow: \(effects.shadows.reversed().joined(separator: ", "));")
}

/// `.blur(radius:)`: the second blurs the blurred view.
func gtkAddBlur(radius: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    // Also for 0, so that a background further out has its box for any radius.
    effects.isBackgroundEnclosed = true
    guard radius > 0 else { return }
    effects.blurs.append("blur(\(radius)px)")
    applyCSSToWidget(widget, properties: "filter: \(effects.blurs.joined(separator: " "));")
}

/// `.border(_:width:)`: each is drawn inside the edge, the outer one on top,
/// so a wider one further in shows inside it.
func gtkAddBorder(color: String, width: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    let hadOutline = effects.borders.count > 1
    effects.borders.removeAll { $0.width <= width }
    effects.borders.append((color, width))
    let widest = effects.borders[0]
    var css = "border: \(widest.width)px solid \(widest.color);"
    if effects.borders.count > 1 {
        css += " outline: \(width)px solid \(color); outline-offset: -\(width)px;"
    } else if hadOutline {
        css += " outline: none;"
    }
    applyCSSToWidget(widget, properties: css)
}

/// `.cornerRadius(_:)`: both clip, so the larger one shows.
func gtkAddCornerRadius(_ radius: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    let larger = max(effects.cornerRadius ?? radius, radius)
    effects.cornerRadius = larger
    effects.isBackgroundEnclosed = true
    applyCSSToWidget(widget, properties: "border-radius: \(Int(larger))px;")
    gtk_swift_clip_box_keep_inside(widget)
    // The background of the view in the box has corners of its own.
    if effects.isBox { gtk_widget_set_overflow(widget, GTK_OVERFLOW_HIDDEN) }
}

/// One transform modifier.
enum GTKTransform: Equatable {
    case offset(x: Double, y: Double)
    case scale(x: Double, y: Double)
    case rotation(degrees: Double)

    fileprivate var css: String {
        switch self {
        case .offset(let x, let y): "translate(\(x)px, \(y)px)"
        case .scale(let x, let y): "scale(\(x), \(y))"
        case .rotation(let degrees): "rotate(\(degrees)deg)"
        }
    }

    /// This one and `outer` in one, if they are of a kind.
    fileprivate func merged(with outer: GTKTransform) -> GTKTransform? {
        switch (self, outer) {
        case (.offset(let x, let y), .offset(let dx, let dy)): .offset(x: x + dx, y: y + dy)
        case (.scale(let x, let y), .scale(let fx, let fy)): .scale(x: x * fx, y: y * fy)
        case (.rotation(let a), .rotation(let b)): .rotation(degrees: a + b)
        default: nil
        }
    }

    fileprivate var values: SIMD2<Double> {
        switch self {
        case .offset(let x, let y), .scale(let x, let y): [x, y]
        case .rotation(let degrees): [degrees, 0]
        }
    }

    /// One of this kind with other values.
    fileprivate func with(_ values: SIMD2<Double>) -> GTKTransform {
        switch self {
        case .offset: .offset(x: values.x, y: values.y)
        case .scale: .scale(x: values.x, y: values.y)
        case .rotation: .rotation(degrees: values.x)
        }
    }
}

/// `.offset`, `.rotationEffect` and `.scaleEffect`: each applies to the result
/// of those further in.
func gtkAddTransform(_ transform: GTKTransform, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    effects.isBackgroundEnclosed = true
    if let merged = effects.transforms.last?.merged(with: transform) {
        effects.transforms[effects.transforms.count - 1] = merged
    } else {
        effects.transforms.append(transform)
    }
    applyCSSToWidget(widget, properties: gtkTransformCSS(effects.transforms))
}

/// The transforms of `widget`, the innermost first.
func gtkTransforms(of widget: UnsafeMutablePointer<GtkWidget>) -> [GTKTransform] { GTKEffects.of(widget).transforms }

/// In CSS the outermost is first. They are around the middle of the widget's
/// own place, as in SwiftUI. One that changes nothing is there too: an
/// animation goes from each to the one in its position.
func gtkTransformCSS(_ transforms: [GTKTransform]) -> String {
    "transform: \(transforms.reversed().map(\.css).joined(separator: " "));"
}

/// `.background(_:)` with a color: the inner one covers the outer one. Returns
/// the widget that has it: a box around `widget` if the inner background
/// doesn't fill the outer one's place, as with a corner radius between them.
func gtkAddBackground(_ color: Color, to widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget> {
    var (result, shown) = (widget, color)
    let effects = GTKEffects.of(widget)
    if let inner = effects.background {
        if effects.isBackgroundEnclosed {
            result = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
            if gtk_widget_get_hexpand(widget) != 0 { gtk_widget_set_hexpand(result, 1) }
            if gtk_widget_get_vexpand(widget) != 0 { gtk_widget_set_vexpand(result, 1) }
            gtk_widget_set_halign(result, gtk_widget_get_halign(widget))
            gtk_widget_set_valign(result, gtk_widget_get_valign(widget))
            gtkMarkLayoutTraitsPassthrough(result)
            gtkMarkSpacingEdge(result, .passthrough)
            gtk_box_append(boxPointer(result), widget)
            GTKEffects.of(result).isBox = true
        } else {
            shown = inner.gtkOver(color)
        }
    }
    let outer = GTKEffects.of(result)
    outer.background = shown
    outer.isBackgroundEnclosed = false
    applyCSSToWidget(result, properties: "background-color: \(shown.hex);")
    return result
}

/// Record a background that `widget` is made with: a filled shape.
func gtkRecordBackground(_ color: Color, rounded: Bool, of widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    effects.background = color
    effects.isBackgroundEnclosed = rounded
}

private extension Color {
    /// This color drawn over `other`.
    func gtkOver(_ other: Color) -> Color {
        let rest = other.alpha * (1 - alpha), sum = alpha + rest
        guard alpha < 1, sum > 0 else { return self }
        func mix(_ a: Double, _ b: Double) -> Double { (a * alpha + b * rest) / sum }
        return Color(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue), opacity: sum)
    }
}

// MARK: - Animations

/// Whether an animation goes from `old` to `new`, each to the one in its
/// position. Other modifiers, or none, aren't the same view.
func gtkAreAlike(_ old: [GTKTransform], _ new: [GTKTransform]) -> Bool {
    old.count == new.count && zip(old, new).allSatisfy { $0.merged(with: $1) != nil }
}

/// The animated changes of a value that are running, the oldest first. One in
/// the middle of another goes from the value that has at each moment to its
/// own target, while the older one runs on underneath, as in SwiftUI
/// (measured, #673). So a value that changes all the time keeps moving. CSS
/// transitions start anew instead, and end with their widget.
struct GTKChanges {
    private struct Change {
        let target: SIMD2<Double>
        /// In µs, as the time of a frame clock.
        let start, duration: gint64
        let curve: Animation.Curve
    }

    /// The value the oldest one starts from.
    private var from: SIMD2<Double> = .zero
    private var changes: [Change] = []

    var isEmpty: Bool { changes.isEmpty }

    /// Go from `old`, or from what the running ones show, to `target`.
    mutating func add(from old: SIMD2<Double>, to target: SIMD2<Double>, start: gint64, animation: Animation) {
        if changes.isEmpty { from = old }
        // Not a number is no time; a day is for ever.
        let duration = animation.duration > 0 ? gint64(min(animation.duration, 86_400) * 1_000_000) : 0
        changes.append(Change(target: target, start: start, duration: duration, curve: animation.curve))
    }

    /// The value at `time`, or nil if the newest one has ended. One that has
    /// ended takes the older ones with it.
    mutating func value(at time: gint64) -> SIMD2<Double>? {
        if let ended = changes.lastIndex(where: { time - $0.start >= $0.duration }) {
            from = changes[ended].target
            changes.removeSubrange(...ended)
        }
        if changes.isEmpty { return nil }
        return changes.reduce(from) { old, change in
            let passed = Double(max(time - change.start, 0)) / Double(change.duration)
            return old + (change.target - old) * gtkCurveValue(change.curve, at: passed)
        }
    }

    /// These, after a rebuild that changes the value they go to.
    func changing(from old: SIMD2<Double>, to new: SIMD2<Double>, at time: gint64, _ animation: Animation?) -> GTKChanges {
        if old == new { return self }
        guard let animation else { return GTKChanges() }
        var changes = self
        changes.add(from: old, to: new, start: time, animation: animation)
        return changes
    }
}

/// How far an animation is when `time`, from 0 to 1, has passed.
func gtkCurveValue(_ curve: Animation.Curve, at time: Double) -> Double {
    // The points of the CSS timing functions of the same names.
    let (x1, y1, x2, y2): (Double, Double, Double, Double)
    switch curve {
    case .linear: return time
    case .easeIn: (x1, y1, x2, y2) = (0.42, 0, 1, 1)
    case .easeOut: (x1, y1, x2, y2) = (0, 0, 0.58, 1)
    case .easeInOut: (x1, y1, x2, y2) = (0.42, 0, 0.58, 1)
    case .spring: (x1, y1, x2, y2) = (0.5, 1.8, 0.3, 0.8)
    }
    func bezier(_ a: Double, _ b: Double, _ t: Double) -> Double {
        3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t
    }
    var low = 0.0, high = 1.0
    for _ in 0..<20 {
        let middle = (low + high) / 2
        if bezier(x1, x2, middle) < time { low = middle } else { high = middle }
    }
    return bezier(y1, y2, low)
}

/// The views whose effects are animated, from widget to widget by identity.
protocol GTKAnimatedEffect {}

extension OpacityView: GTKAnimatedEffect {}
extension OffsetView: GTKAnimatedEffect {}
extension ScaleEffectView: GTKAnimatedEffect {}
extension RotationView: GTKAnimatedEffect {}

/// Key `widget`, just made for an effect modifier of `type`, by the view's
/// identity. Of several on one widget the outermost counts: its type has the
/// others in it.
func gtkKeyEffects(_ widget: UnsafeMutablePointer<GtkWidget>, _ type: Any.Type) {
    guard let lifecycle = gtkCurrentPassLifecycle(), lifecycle.recorder.isInPass else { return }
    GTKEffects.of(widget).key = GTKEffectKey(
        owner: lifecycle, place: .init(path: currentViewPath, type: ObjectIdentifier(type)))
}

/// Which view an effect is on. Not a recorded identity (`InputKey`): nothing
/// needs to know when it goes, and there can be many.
struct GTKEffectKey {
    struct Place: Hashable {
        let path: ViewPath
        let type: ObjectIdentifier
    }

    /// Held weakly, as another can get the address of one that is gone.
    weak var owner: GTKLifecycle?
    let place: Place
}

/// The effects of the views in a host: what a rebuild takes over from the
/// widgets it removes for those it puts in their place (#677).
struct GTKEffectStates {
    /// Where an effect is among those of one owner.
    struct Spot: Hashable {
        let place: GTKEffectKey.Place
        /// How many of the same place it is in: type-erased views in each
        /// other can have one path.
        let depth: Int
    }

    private struct Key: Hashable {
        let owner: ObjectIdentifier
        let spot: Spot
    }

    /// What one view showed when a rebuild removed its widget.
    struct State {
        fileprivate weak var owner: GTKLifecycle?
        fileprivate let opacity: Double?
        fileprivate let opacityChanges: GTKChanges
        fileprivate let transforms: [GTKTransform]
        fileprivate let transformChanges: [GTKChanges]
        fileprivate let animation: Animation?
        fileprivate let time: gint64

        fileprivate var isAnimated: Bool {
            animation != nil || !opacityChanges.isEmpty || transformChanges.contains { !$0.isEmpty }
        }
    }

    private typealias Found = (widget: UnsafeMutablePointer<GtkWidget>, effects: GTKEffects, owner: GTKLifecycle,
                               animation: Animation?)

    /// More than one: which is which isn't known.
    private var states: [Key: [State]] = [:]

    init(of host: GTKViewHost, _ animation: Animation?) {
        let time = g_get_monotonic_time()
        Self.forEach(below: host.container, animation) { key, found in
            let effects = found.effects
            if !found.owner.effectsLeft.isEmpty { found.owner.effectsLeft[key.spot] = nil }
            states[key, default: []].append(State(
                owner: found.owner, opacity: effects.opacity, opacityChanges: effects.opacityChanges,
                transforms: effects.transforms, transformChanges: effects.transformChanges,
                animation: found.animation, time: time))
        }
    }

    /// Not `container` itself: it stays, with the effects around its view.
    private static func forEach(below container: UnsafeMutablePointer<GtkWidget>, _ animation: Animation? = nil,
                                in around: [Key] = [], _ body: (Key, Found) -> Void) {
        var child = gtk_widget_get_first_child(container)
        while let current = child {
            forEach(from: current, animation, in: around, body)
            child = gtk_widget_get_next_sibling(current)
        }
    }

    /// `animation` is the one of the rebuild. A host inside that waits for a
    /// rebuild of its own, which this one is instead, has its own.
    private static func forEach(from widget: UnsafeMutablePointer<GtkWidget>, _ animation: Animation? = nil,
                                in around: [Key] = [], _ body: (Key, Found) -> Void) {
        var around = around
        if let effects = GTKEffects.existing(widget), let place = effects.key?.place, let owner = effects.key?.owner {
            let id = ObjectIdentifier(owner)
            let depth = around.reduce(0) { $0 + ($1.owner == id && $1.spot.place == place ? 1 : 0) }
            around.append(Key(owner: id, spot: Spot(place: place, depth: depth)))
            body(around[around.count - 1], (widget, effects, owner, animation))
        }
        forEach(below: widget, GTKViewHost.owner(ofContainer: widget)?.waitingAnimation ?? animation, in: around, body)
    }

    /// Animate the views now in `container` from these to what they have. A
    /// view that is new is in its place at once. Animations on their way go
    /// on, unless their value changes without one.
    func animate(in container: UnsafeMutablePointer<GtkWidget>) {
        guard !states.isEmpty, gtkAnimationsAreEnabled(container) else { return }
        var new: [Key: [Found]] = [:]
        Self.forEach(below: container) { key, found in
            if states[key] != nil { new[key, default: []].append(found) }
        }
        for (key, same) in states where same.count == 1 {
            guard let owner = same[0].owner else { continue }
            if let found = new[key] {
                if found.count == 1, gtk_widget_get_mapped(found[0].widget) != 0 { Self.animate(found[0], from: same[0]) }
            } else if owner.rowAppearance != nil, same[0].isAnimated {
                owner.effectsLeft[key.spot] = same[0]
            }
        }
    }

    /// Animate the views in a lazy row that was just built as the last rebuild
    /// would have: those far down a list are built after it, when the list
    /// scrolls back there.
    static func animateLate(row: UnsafeMutablePointer<GtkWidget>) {
        forEach(from: row) { key, found in
            guard let old = found.owner.effectsLeft[key.spot] else { return }
            if !animate(found, from: old) { found.owner.effectsLeft[key.spot] = nil }
        }
    }

    /// False if nothing is changing, or not any more.
    @discardableResult
    private static func animate(_ new: Found, from old: State) -> Bool {
        let effects = new.effects
        if let from = old.opacity, let to = effects.opacity {
            effects.opacityChanges = old.opacityChanges.changing(from: [from, 0], to: [to, 0], at: old.time, old.animation)
        }
        if gtkAreAlike(old.transforms, effects.transforms) {
            let changes = effects.transforms.indices.map { i in
                (i < old.transformChanges.count ? old.transformChanges[i] : GTKChanges())
                    .changing(from: old.transforms[i].values, to: effects.transforms[i].values, at: old.time, old.animation)
            }
            if changes.contains(where: { !$0.isEmpty }) { effects.transformChanges = changes }
        }
        if effects.opacityChanges.isEmpty, effects.transformChanges.isEmpty { return false }
        guard gtkShowEffects(of: new.widget, at: g_get_monotonic_time()) else { return false }
        gtk_widget_add_tick_callback(new.widget, { widget, clock, _ in
            gtkShowEffects(of: widget!, at: gdk_frame_clock_get_frame_time(clock)) ? 1 : 0 // G_SOURCE_REMOVE
        }, nil, nil)
        return true
    }
}

/// Show what `widget` has at `time` of the effects that are changing. False
/// if none is any more.
private func gtkShowEffects(of widget: UnsafeMutablePointer<GtkWidget>, at time: gint64) -> Bool {
    let effects = GTKEffects.of(widget)
    let opacity = effects.opacityChanges.value(at: time)
    if let target = effects.opacity {
        gtk_widget_set_opacity(widget, min(max(opacity?.x ?? target, 0), 1))
    }
    if effects.transformChanges.isEmpty { return opacity != nil }
    var isMoving = false
    let shown = effects.transforms.indices.map { i in
        guard let values = effects.transformChanges[i].value(at: time) else { return effects.transforms[i] }
        isMoving = true
        return effects.transforms[i].with(values)
    }
    effects.show(shown, on: widget)
    if !isMoving { effects.transformChanges = [] }
    return opacity != nil || isMoving
}

/// The desktop's setting, which CSS transitions follow too.
private func gtkAnimationsAreEnabled(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    guard let settings = gtk_widget_get_settings(widget) else { return true }
    var value = GValue()
    g_value_init(&value, GType(5 << 2)) // G_TYPE_BOOLEAN
    defer { g_value_unset(&value) }
    g_object_get_property(UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self), "gtk-enable-animations", &value)
    return g_value_get_boolean(&value) != 0
}
