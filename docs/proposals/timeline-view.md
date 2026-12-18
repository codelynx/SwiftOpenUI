# RFC: TimelineView

> **Status: draft, request for comment (revision 1, 2026-12-18).**
> Written against `develop` @ `b65d102`. Follows the decision on
> [PR #12](https://github.com/codelynx/SwiftOpenUI/pull/12): joshpar's GTK4
> `LiveCanvas` comes into SwiftOpenUI as SwiftUI's `TimelineView`, not as a
> new view type, and its frame-clock code is the basis for the GTK4 driver.
> SwiftUI facts marked *to measure* need a Mac capture before they are
> used as parity arguments.

## Problem

Nothing in SwiftOpenUI updates a view on a schedule. A clock, a progress
readout or an oscilloscope has to drive `@State` from a timer, and every
tick then rebuilds the host that owns the state, which is often the whole
window. On GTK4 that makes the views next to it flicker, and can move focus
or the caret away from a text field.

joshpar built `LiveCanvas` (PR #12) to avoid this on GTK4. It's a canvas
that redraws itself from the GTK frame clock and keeps its widget across
rebuilds, and it works well: a 60 fps scope keeps running smoothly while the
rest of the window rebuilds. But it isn't SwiftUI API, so code using it
doesn't compile against SwiftUI on macOS, and other backends show nothing.

SwiftUI's answer is `TimelineView`:

```swift
TimelineView(.animation) { context in
    Canvas { gc, size in
        let t = context.date.timeIntervalSinceReferenceDate
        // draw a frame for time t
    }
}
```

`TimelineView` re-evaluates only its own content, at the dates its schedule
gives. The rest of the window is not rebuilt.

## API (core)

The SwiftUI surface, unchanged. Core adds the types; backends render.

```swift
public struct TimelineView<Schedule: TimelineSchedule, Content: View>: View {
    public typealias Body = Never
    public init(_ schedule: Schedule,
                @ViewBuilder content: @escaping (Context) -> Content)

    public struct Context {
        public enum Cadence: Comparable, Sendable { case live, seconds, minutes }
        public let date: Date
        public let cadence: Cadence
    }
}

public typealias TimelineViewDefaultContext = TimelineView<EveryMinuteTimelineSchedule, Never>.Context

public enum TimelineScheduleMode: Sendable { case normal, lowFrequency }

public protocol TimelineSchedule {
    associatedtype Entries: Sequence where Entries.Element == Date
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries
}
```

Built-in schedules, with SwiftUI's static members:

| Schedule | Static member | Entries |
|---|---|---|
| `AnimationTimelineSchedule` | `.animation`, `.animation(minimumInterval:paused:)` | As often as the display refreshes, at least `minimumInterval` apart; none while `paused` |
| `PeriodicTimelineSchedule` | `.periodic(from:by:)` | `start`, `start + interval`, … |
| `EveryMinuteTimelineSchedule` | `.everyMinute` | The start of each minute |
| `ExplicitTimelineSchedule` | `.explicit(_:)` | The given dates, then no more updates |

Custom schedules conform to `TimelineSchedule`, as in SwiftUI.

Out of scope for revision 1: `Context.invalidateTimelineContent()`
(iOS 17), and the low-frequency mode as a real mode. Backends always pass
`.normal` and report `cadence == .live`.

### Core logic: the next entry

Core owns one pure function that every backend uses:

```swift
/// The entry to show at `now`, and the date of the next one; nil when the
/// schedule has no more entries.
func timelineEntry<S: TimelineSchedule>(_ schedule: S, start: Date, now: Date)
    -> (current: Date, next: Date?)
```

- **Current entry:** the latest entry at or before `now`. If there is none
  yet, `start` is used. This matches SwiftUI, which renders right away
  (*to measure*: what `context.date` is before the first explicit date).
- **Animation:** the backend's frame clock gives the dates. Core only
  applies `minimumInterval` and `paused`.

Keeping this in core means schedule behavior is tested once, without
backends or real time, and every backend agrees on it.

## How a backend renders it

### The rule

1. **A TimelineView is a host boundary.** It renders its content in a host
   of its own, the same way a stateful child does: a `GTKViewHost` /
   `Win32ViewHost` / `WebViewHost` adopted from the parent's pass by
   identity (RFC #37). So its content keeps `@State`, appearance and
   focus across ticks, and the parent's rebuild adopts the existing host
   instead of starting over.
2. **A tick rebuilds only that host.** At each entry the backend sets the
   context's date and calls the host's rebuild. The parent and siblings
   are not touched.
3. **The rebuild is the normal one.** The host's in-place update path
   applies what it can (on GTK4 today: Text, colors, Canvas content,
   sliders and padding), so the common cases, a `Canvas` or a `Text`
   showing the time, update without creating widgets. Anything else is a
   full rebuild of that host only.
4. **The parent's rebuild replaces the closure.** If the parent rebuilds
   with a new content closure (it captured new values), the TimelineView
   host takes the new closure and re-renders at the current entry.
5. **No tick while hidden.** Ticks stop while the view isn't shown: an
   unmapped widget, a hidden tab, a page navigated away from, a minimized
   window where the platform stops frames. They resume at the current
   entry when it's shown again.
6. **No queueing.** If a rebuild takes longer than the interval, the next
   tick shows the entry current at that time. Missed entries aren't
   replayed.

### GTK4 (from LiveCanvas)

- **`.animation`:** a tick callback on the host's container
  (`gtk_widget_add_tick_callback`), as in `LiveCanvasGTK.swift`. GTK runs
  tick callbacks only while the widget is mapped, so rule 5 comes for free.
  The callback applies `minimumInterval` with `g_get_monotonic_time()`, as
  LiveCanvas throttles to `framesPerSecond`, and rebuilds the host inside
  the frame rather than from an idle callback, so the redraw lands in the
  same frame.
- **Other schedules:** a one-shot `g_timeout_add` to the next entry's date,
  re-armed after each tick and removed when the widget is unmapped or
  destroyed.
- **Lifetime:** the callback's data is retained once per owner and released
  by GTK's destroy notify, as LiveCanvas does for its draw func and tick
  callback.
- **Drag:** a full rebuild during a drag inside the TimelineView would
  cancel the drag. The host defers a full rebuild while a drag is in flight
  inside it (the existing `hasDragInFlight` / interaction deferral) and
  keeps applying in-place updates.

### Win32

- **`.animation`:** a 16 ms `SetTimer` on the host window, as layered-window
  fades already do. Other schedules: a one-shot timer to the next entry.
- **In-place updates:** the Win32 in-place update path has no Canvas
  update yet, so a Canvas inside a TimelineView redraws by a full rebuild of
  the TimelineView's host. That's correct, but slower than GTK4. A Canvas
  in-place update for Win32 is a follow-up, measured first.

### Web

- **`.animation`:** `requestAnimationFrame`, which browsers already pause in
  background tabs. Other schedules: `setTimeout` to the next entry.
- **Updates:** the `WebViewHost` rebuild of the TimelineView's subtree.

### Android

- Not in the first phases. Until it lands, Android renders the content once,
  at the current date, and the parity matrix says so. It never fails to
  build.

### Until a backend supports it

A backend that doesn't implement `TimelineView` yet renders the content once
with `context.date = Date()`. That's a static frame, not a crash or a blank
view.

## What happens to LiveCanvas

LiveCanvas isn't added to SwiftOpenUI. Its GTK4 code becomes the
`.animation` driver above:

| LiveCanvas | TimelineView |
|---|---|
| `framesPerSecond` | `.animation(minimumInterval: 1 / fps)` |
| `renderer` closure that reads live data from a reference | `Canvas` inside the content, reading `context.date`, and the live data from a reference or `@State` |
| `signature` decides when the widget is recreated | The view's identity and the in-place update path decide that, as for any view |
| GTK only | All backends with a host (GTK4, Win32, Web) |

joshpar's app can keep LiveCanvas until GTK4 `TimelineView` lands, then
switch with a small change at each use.

## Test plan

Core (no backend, no real time):
1. Each built-in schedule's entries, including `.explicit` running out and
   `.periodic` with a start in the past.
2. `timelineEntry`: the current entry and the next date at, between and
   after entries.
3. `.animation(minimumInterval:)` and `paused: true`.

Each backend (with an injected clock, so tests don't sleep):
4. **Ticks re-render the content:** a `Text(context.date)` shows each entry.
5. **Only the TimelineView rebuilds:** a sibling counts its body
   evaluations; ticks don't evaluate it.
6. **State survives ticks:** a `@State` counter inside the content keeps its
   value across ticks and across a parent rebuild.
7. **No onAppear per tick:** a view inside the content runs `onAppear` once.
8. **A Canvas updates in place (GTK4):** the same drawing widget across
   ticks, with a new draw closure each time.
9. **Hidden stops ticks:** in a hidden tab or an unmapped widget, nothing
   renders; when shown, the current entry renders.
10. **Explicit schedule ends:** no rebuild after the last date.
11. **Parent rebuild replaces the closure:** a value captured from the
    parent shows on the next frame, not the old one.
12. **Focus (GTK4, Win32):** a text field inside the content keeps focus
    and caret across full rebuilds (focus restore by identity, #291).

Parity example: `ParityAnimation` gets a `TimelineView(.periodic(from:by: 1))`
clock and a `TimelineView(.animation) { Canvas { … } }` scope, labeled with
each backend's limits.

## Phasing

1. **Core** (coordinator): the types, the four schedules, `timelineEntry`,
   the fallback render once, and core tests 1 to 3.
2. **GTK4** (offered to joshpar, from LiveCanvas): host boundary, frame-clock
   and timeout drivers, tests 4 to 12.
3. **Win32**: host boundary and timers, tests 4 to 12 (Canvas updated by a
   full rebuild of the TimelineView's host for now).
4. **Web**: `requestAnimationFrame` and `setTimeout`, tests 4 to 11.
5. **Android**: after the other three; the render-once fallback until then.

Each phase lands on its own, with the parity matrix and tracker updated by
the coordinator.

## Open questions

1. **Explicit dates in the past, and before the first one** (*to measure*
   on a Mac): what does `context.date` show before the first entry, and
   after the last one?
2. **Cadence:** always `.live`, or report `.seconds` / `.minutes` for
   `.periodic` and `.everyMinute` schedules? SwiftUI sets cadence from the
   system's update mode, not the schedule (*to measure*).
3. **Heavy content at `.animation`:** is skipping to the current entry
   (rule 6) enough, or should a host whose rebuild takes longer than a
   frame lower its rate on its own?
4. **Win32 Canvas in place:** worth adding before Win32 phase 3, or after
   measuring a Canvas scope with full rebuilds?
5. **GeometryReader:** GTK4's GeometryReader re-renders its content from a
   tick callback (`geometryRenderContent`), outside any pass and without
   restoring the environment. By reading the code, its content would lose
   `@State` and environment values on resize (not yet tested). If a test
   confirms it, should it move to the same host boundary as
   `TimelineView`? (A separate issue either way.)
