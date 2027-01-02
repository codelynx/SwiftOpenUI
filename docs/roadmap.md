# Roadmap and open work

[Documentation](index.md) · [Current backend behavior](architecture/swiftui-parity-matrix.md) · [Shared changes](cross-platform-changelog.md)

This page groups outstanding work by user impact. It sets no delivery dates or worker assignments. Check current issues and the [task board](guides/agent-task-board.md) before starting a change.

## Portability gaps

| Area | Current constraint | Useful acceptance check |
|---|---|---|
| Android input and state | `.onSubmit` and `.onChange` lack renderer support. Drag detection uses the Compose threshold. | Exercise Return, model-driven edits and two different drag thresholds in the same screen. |
| Android presentation | Alerts use the supplied buttons. Confirmation dialogs and interactive dismissal control are missing. | Test Cancel, back navigation and a destructive action against [desktop behavior](guides/desktop-integration.md). |
| Android lists | Lazy fallbacks build eagerly and `scrollTo` has no effect. | Reach an off-screen element by ID, then insert a preceding row and verify state. |
| Web | Some lifecycle hooks only run inside a host pass. `ViewThatFits` has limited resize behavior. | Push a closure page, resize the viewport and check task cancellation on removal. |
| Windows | Some native control effects differ from Direct2D surfaces. | Compare mixed controls and drawn content at multiple scales using the [effects decision](proposals/win32-native-control-effects.md). |
| Linux | Content-sized window behavior depends on initial measurement and the window manager. | Recheck the [GTK4 sizing case](issues/gtk-window-resizability-content-size-gap.md) with both fixed and growing content. |
| Shared scheduling | GTK4 drives `TimelineView` schedules. Win32, Web and Android render a static entry until the parent rebuilds. | Verify repeated updates, disappearance and cancellation against the [timeline design](proposals/timeline-view.md). |

## Shared API candidates

[`@AppStorage`](api/state.md#property-wrappers) supports persistent preferences. On Web the default store survives reloads through `localStorage`.

Scene storage, custom `Layout` and alignment guides remain outside the current core surface. A proposal should specify ownership, lifetime, a minimal app and a test on each relevant platform. The [design records](engineering.md) distinguish accepted decisions from investigations.

## Verification still worth doing

- Move a real Windows window between monitors of different scales. Keep that result separate from synthetic DPI change tests. See [logical coordinates](architecture/logical-coordinates.md).
- Repeat input and IME checks when changing focus restoration. The [input report](plans/input-state-preservation.md) records prior browser and emulator verification.
- Check the current platform workflow scope in [Linux CI](../.github/workflows/linux-gtk4.yml) and [tracker CI](../.github/workflows/docs-tracker.yml). Record platform tests with the change that required them.

For earlier milestones see the [historical roadmap](archive/snapshots/roadmap.md) and [archive](archive/index.md).
