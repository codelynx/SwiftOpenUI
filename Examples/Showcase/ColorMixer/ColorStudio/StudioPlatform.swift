// What Color Studio does on macOS only so far. Elsewhere these leave the view as
// it is: SwiftOpenUI has no arrow key handling, clipboard, or spoken values yet.
#if os(macOS)
import AppKit
import SwiftUI
#else
import SwiftOpenUI
// What a Canvas draws with comes from the backend.
#if canImport(BackendGTK4)
import BackendGTK4
#endif
#if canImport(BackendWin32)
import BackendWin32
#endif
#if canImport(BackendWeb)
import BackendWeb
#endif
#if os(Android)
import BackendAndroid
#endif
#endif

enum ArrowKey { case left, right, up, down }

#if os(macOS)
/// Copies `text` and shows a check mark for a moment.
struct CopyButton: View {
    let text: String
    @State private var copied: String?

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) { copied = text }
        } label: {
            Image(systemName: copied == text ? "checkmark" : "doc.on.doc")
                .frame(width: 18, height: 22)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy hex color")
        .help("Copy \(text)")
        .task(id: copied) {
            guard copied != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.2))
                copied = nil
            } catch { return }
        }
    }
}

func studioBeep() { NSSound.beep() }

extension View {
    func onArrowKeys(_ action: @escaping (ArrowKey) -> Void) -> some View {
        focusable()
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                let keys: [KeyEquivalent: ArrowKey] = [
                    .leftArrow: .left, .rightArrow: .right, .upArrow: .up, .downArrow: .down,
                ]
                guard let key = keys[press.key] else { return .ignored }
                action(key)
                return .handled
            }
    }

    func adjustable(label: String, value: String, step: @escaping (Double) -> Void) -> some View {
        accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(value)
            .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }

    func spokenValue(_ value: String) -> some View { accessibilityValue(value) }
    func spokenHint(_ hint: String) -> some View { accessibilityHint(hint) }
    func lettingClicksThrough() -> some View { allowsHitTesting(false) }
    /// For the native controls; the view's own colors are explicit.
    func darkAppearance() -> some View { preferredColorScheme(.dark) }
}
#else
/// Without a clipboard there is no button.
struct CopyButton: View {
    let text: String
    var body: some View { EmptyView() }
}

func studioBeep() {}

extension View {
    func onArrowKeys(_ action: @escaping (ArrowKey) -> Void) -> Self { self }
    func adjustable(label: String, value: String, step: @escaping (Double) -> Void) -> some View {
        accessibilityLabel(label)
    }
    func spokenValue(_ value: String) -> Self { self }
    func spokenHint(_ hint: String) -> Self { self }
    func lettingClicksThrough() -> Self { self }
    func darkAppearance() -> Self { self }
}
#endif
