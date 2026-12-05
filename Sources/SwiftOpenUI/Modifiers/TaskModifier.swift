/// SwiftUI's `.task`: start an async task when the view appears, and cancel
/// it when the view disappears (#201).
///
/// - Runs once per appearance. Since RFC #37 a stateful view keeps its
///   state across its parent's rebuilds on every backend, and since #173
///   `onAppear` fires only when the view's identity is new, so a rebuild
///   doesn't start it again. The run-once flag also covers views rendered
///   outside a host's pass, where `onAppear` fires on every render.
/// - Cancelled from `onDisappear`, so `Task.isCancelled` becomes true and
///   `Task.sleep` throws. Where `onDisappear` doesn't fire (content built
///   outside a host's pass, such as a closure-pushed page on Web), the task
///   isn't cancelled.
/// - Appearing again after disappearing starts a new task.
public struct TaskModifierView<Content: View>: View {
    let content: Content
    let priority: TaskPriority
    let action: @Sendable () async -> Void

    /// The running task, in a box so starting and cancelling it doesn't
    /// trigger a rebuild.
    @State private var running = TaskModifierHandle()

    public var body: some View {
        content
            .onAppear {
                guard running.task == nil else { return }
                running.task = Task(priority: priority) { await action() }
            }
            .onDisappear {
                running.task?.cancel()
                running.task = nil
            }
    }
}

/// The task a `.task` modifier started, if any. Render thread only.
final class TaskModifierHandle {
    var task: Task<Void, Never>?
}

extension View {
    public func task(
        priority: TaskPriority = .userInitiated,
        _ action: @escaping @Sendable () async -> Void
    ) -> TaskModifierView<Self> {
        TaskModifierView(content: self, priority: priority, action: action)
    }
}
