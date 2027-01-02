/// One of the scenes an app is made of, and whether its window opens when the
/// app starts.
public struct AppScene {
    /// A scene that isn't made of others: a `WindowGroup`, a `Window`, a
    /// `MenuBarExtra`.
    public let scene: any Scene
    /// Its place in the app's scene tree: "0", or "0.1" for the second of two.
    public let path: String
    public let opensAtLaunch: Bool
}

/// The scenes `root`, an app's body, is made of, in the order written.
///
/// As in SwiftUI (measured on macOS 27.3.1), only the first scene opens at
/// launch. `.defaultLaunchBehavior(.presented)` changes that: every window
/// that has it opens, and no other.
///
/// One difference: where SwiftUI opens nothing, because the first scene is a
/// `MenuBarExtra` or a suppressed `Window`, the first `WindowGroup` without
/// an id opens: `openWindow(id:)` can't open it, so it could never be reached.
public func appScenes(in root: some Scene) -> [AppScene] {
    let leaves = leafScenes(of: root, path: "0")
    let opening = scenesOpenedAtLaunch(leaves.map(\.scene))
    return leaves.enumerated().map { index, leaf in
        AppScene(scene: leaf.scene, path: leaf.path, opensAtLaunch: opening.contains(index))
    }
}

private func scenesOpenedAtLaunch(_ scenes: [any Scene]) -> Set<Int> {
    let behaviors = scenes.map { ($0 as? LaunchBehaviorScene)?.launchBehavior }
    let presented = behaviors.indices.filter { behaviors[$0] == .presented }
    if !presented.isEmpty { return Set(presented) }
    if behaviors.first == .automatic { return [0] }
    return Set(scenes.firstIndex { ($0 as? WindowGroupScene)?.hasID == false }.map { [$0] } ?? [])
}

private func leafScenes<S: Scene>(of scene: S, path: String) -> [(scene: any Scene, path: String)] {
    if let composite = scene as? CompositeScene {
        return composite.childScenes.enumerated().flatMap { index, child in
            leafScenes(of: child, path: "\(path).\(index)")
        }
    }
    return S.Body.self == Never.self ? [(scene, path)] : leafScenes(of: scene.body, path: path)
}

private protocol CompositeScene {
    var childScenes: [any Scene] { get }
}

extension TupleScene: CompositeScene {
    fileprivate var childScenes: [any Scene] { [scene0, scene1] }
}

private protocol LaunchBehaviorScene {
    var launchBehavior: WindowLaunchBehavior { get }
}

extension Window: LaunchBehaviorScene {}

private protocol WindowGroupScene: LaunchBehaviorScene {
    var hasID: Bool { get }
}

extension WindowGroup: WindowGroupScene {
    fileprivate var launchBehavior: WindowLaunchBehavior { .automatic }
    fileprivate var hasID: Bool { id != nil }
}
