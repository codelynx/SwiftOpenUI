import Foundation
import SwiftOpenUI

// MARK: - Overlay, shadow

extension OverlayView: AndroidRenderable {
    /// The content, which gives the size, then the overlay.
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "overlay")
        node.props["alignment"] = "\(alignment)"
        node.children = [withViewPathComponent(.child(0)) { androidRenderView(content) },
                         withViewPathComponent(.child(1)) { androidRenderView(overlay) }]
        return node
    }
}

extension ShadowView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "shadow")
        node.props["r"] = "\(color.red)"
        node.props["g"] = "\(color.green)"
        node.props["b"] = "\(color.blue)"
        node.props["a"] = "\(color.alpha)"
        node.props["radius"] = "\(radius)"
        node.props["x"] = "\(x)"
        node.props["y"] = "\(y)"
        node.children = [androidRenderView(content)]
        return node
    }
}

// MARK: - Gradient

/// A canvas filled with it.
extension LinearGradient: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(Canvas { context, size in
            func point(_ unit: UnitPoint) -> CGPoint {
                CGPoint(x: size.width * CGFloat(unit.x), y: size.height * CGFloat(unit.y))
            }
            context.fill(Path(CGRect(origin: CGPoint(x: 0, y: 0), size: size)),
                         with: .linearGradient(gradient, startPoint: point(startPoint), endPoint: point(endPoint)))
        })
    }
}

// MARK: - GeometryReader

/// Takes a reader's size from Compose, and says whether it's a new one.
var androidGeometrySetters: [Int64: (GeometrySize) -> Bool] = [:]

/// Kept from pass to pass by the reader's identity.
private struct AndroidMeasuredSize { let size: GeometrySize }

extension GeometryReader: AndroidRenderable {
    /// Without content until Compose has measured it. So the content never
    /// sees a size of zero, and an `.onChange` of it doesn't fire at first.
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "geometry")
        node.id = androidCurrentNodeId()
        guard let lifecycle = AndroidViewHost.currentBuilding?.lifecycle,
              let identity = lifecycle.recorder.record(Self.self) else { return node }
        let known = lifecycle.restorable.value(AndroidMeasuredSize.self, for: identity)
        androidGeometrySetters[node.id] = { size in
            if let known, known.size.width == size.width, known.size.height == size.height { return false }
            lifecycle.restorable.set(AndroidMeasuredSize(size: size), for: identity)
            return true
        }
        if let known { node.children = [androidRenderView(content(GeometryProxy(size: known.size)))] }
        return node
    }
}

// MARK: - onChange

extension OnChangeView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidFireOnChange(Self.self, value) { _, new in action(new) }
        return androidRenderView(content)
    }
}

extension OnChangeTwoArgView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidFireOnChange(Self.self, value, action)
        return androidRenderView(content)
    }
}

private func androidFireOnChange<V, Value: Equatable>(_ type: V.Type, _ value: Value,
                                                      _ action: (Value, Value) -> Void) {
    guard let lifecycle = AndroidViewHost.currentBuilding?.lifecycle else { return }
    lifecycle.restorable.fireOnChange(type, value, recorder: lifecycle.recorder, action)
}

// MARK: - For the controls inside

/// Render `content` in an environment with a change.
private func androidRenderView<V: View>(_ content: V, with change: (inout EnvironmentValues) -> Void) -> RenderNode {
    let previous = getCurrentEnvironment()
    var environment = previous
    change(&environment)
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return androidRenderView(content)
}

extension TextFieldStyleModifier: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderView(content) { $0.textFieldStyle = style } }
}

extension OnSubmitView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(content) { $0.submitAction = SubmitAction(handler: action) }
    }
}

extension LabelsHiddenView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderView(content) { $0.labelsHidden = true } }
}

/// What a text field's and a secure field's nodes have in common.
func androidSetField(_ node: RenderNode, placeholder: String, text: Binding<String>) {
    let id = androidCurrentNodeId()
    let environment = getCurrentEnvironment()
    androidSetEnabled(node)
    node.props["placeholder"] = placeholder
    node.props["text"] = text.wrappedValue
    if environment.textFieldStyle == .plain { node.props["style"] = "plain" }
    androidTextBindings[id] = text
    // Return is a click on the field.
    if let submit = environment.submitAction {
        node.props["submits"] = "true"
        androidButtonActions[id] = androidBindingRenderEnvironment { submit() }
    }
}
