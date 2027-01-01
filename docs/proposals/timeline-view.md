# RFC: TimelineView

> **Status: phases 1 (core) and 2 (GTK4, #713) implemented; Win32, Web and Android open (revision 3, 2026-12-30).**
> Written against `develop` @ `b65d102`. Revision 2 applies the SwiftUI
> measurements in report 91 (real SwiftUI, macOS 27.2.1): explicit
> schedules, cadence, hidden windows, and parent rebuilds. Revision 3 records
> what phase 1 settled: `TimelineView` has a real `body` as the render-once
> fallback, and backends walk entries with `TimelineEntryCursor`. Follows the
> decision on [PR #12](https://github.com/codelynx/SwiftOpenUI/pull/12): joshpar's GTK4
> `LiveCanvas` comes into SwiftOpenUI as SwiftUI's `TimelineView`, not as a
> new view type, and its frame-clock code is the basis for the GTK4 driver.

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
    public init(_ schedule: Schedule,
                @ViewBuilder content: @escaping (TimelineViewDefaultContext) -> Content)

    /// Renders the content once, at the current entry: the fallback for a
    /// backend that doesn't drive updates.
    public var body: Content { get }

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
| `ExplicitTimelineSchedule` | `.explicit(_:)` | The given dates in the given order (not sorted); the last one only ends the timeline and is never shown |

Custom schedules conform to `TimelineSchedule`, as in SwiftUI.

Out of scope: `Context.invalidateTimelineContent()` (iOS 17), and the
low-frequency mode as a real mode. Backends always pass `.normal` and report
`cadence == .live`. That matches SwiftUI on macOS, which reported `.live` for
every schedule, in the foreground and the background (report 91, part B).

### Core logic: the next entry

Core owns the rule, in two forms: a pure function, and a cursor for a
backend driving a timeline (`TimelineEntryCursor`), which walks the entries
forward so each tick costs only the entries passed since the last one:

```swift
/// The entry to show at `now`, and the date of the next one; nil when the
/// schedule has no more entries.
func timelineEntry<S: TimelineSchedule>(_ schedule: S, start: Date, now: Date)
    -> (current: Date, next: Date?)

struct TimelineEntryCursor<Schedule: TimelineSchedule> {
    init(_ schedule: Schedule, start: Date, mode: TimelineScheduleMode = .normal)
    mutating func advance(to now: Date) -> (current: Date, next: Date?)
}
```

- **Periodic and every minute:** the current entry is the latest grid
  point at or before `now`, not `start`. `.periodic(from: t0 - 2.5, by: 1)`
  first shows `t0 - 0.5`; `.everyMinute` first shows the start of the
  current minute. After that `context.date` is always the exact entry date,
  never the wall-clock time. Periodic dates are computed as
  `start + n × interval`, not summed, so a long-running timeline doesn't
  drift.
- **Explicit:** SwiftUI treats the last date as the end of the timeline,
  not as an entry to show, and uses the dates in the given order. Measured
  in report 91 (nine cases, which become core tests):
  ```
  entries e0 … en-1, in the given order
  n == 0 → current = now, next = nil       (renders once)
  n == 1 → current = e0,  next = nil       (past or future)
  else   → current = latest of e0 … en-2 that is ≤ now, else e0
           next    = the entry after current, unless it is en-1; else nil
  ```
  So `[t0+2, t0+4, t0+6]` shows `t0+2` at once (a future date), `t0+4` at
  `t0+4`, and never `t0+6`; `[t0-10, t0-5]` shows `t0-10`.
- **Animation:** the backend's frame clock gives the dates (`context.date`
  is the frame time). Core only applies `minimumInterval` and `paused`.
  Pausing stops updates; resuming renders at once with `now` and restarts
  the `minimumInterval` grid from there.
- **A schedule change** (for example `paused` toggled) re-renders once at
  the current entry, then follows the new schedule.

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
   host takes the new closure and re-renders at once, with the current
   entry's date (not a new entry). The next tick stays on schedule.
5. **No tick while hidden.** Ticks stop while the view isn't shown: an
   unmapped widget, a hidden tab, a page navigated away from, a minimized
   window where the platform stops frames. They resume at the current
   entry when it's shown again. This is a deliberate difference: SwiftUI
   on macOS keeps updating a hidden, covered or minimized window. Only side
   effects in the content closure can tell, and skipping saves work on
   every backend.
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

**All backends: resuming after a long gap.** `TimelineEntryCursor.advance(to:)`
steps one entry at a time, so resuming a `.periodic(by: 0.01)` timeline
after an hour would walk about 360,000 entries in one call. The gap may be a
hide, or no gap in visibility at all: the computer waking from sleep with
the window still mapped. So the rule is about the gap, not the hide: when a
tick comes more than one entry interval late, or after the view is shown
again, the driver resets as follows.
- `.periodic` and `.everyMinute`: a new cursor at `now`. It lands on the
  same grid point.
- `.explicit`: keeps its cursor. Its entries are finite, and a new start
  would show the first entry again.
- Custom schedules: keep the cursor (the safe default; a new start could
  show a finite schedule's first entry again). A schedule whose entries
  are a grid can be special-cased later if the walk proves slow.
- `.animation`: there's no cursor. Reset `lastUpdate` to nil, so the first
  frame renders at once.

### Win32

- **`.animation`:** a 16 ms `SetTimer` on the host window, as layered-window
  fades already do. SwiftUI follows the display's refresh rate (30 Hz on
  the measured Mac), so about 60 Hz is a fair stand-in. Other schedules: a
  one-shot timer to the next entry.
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
  at the current entry, and the parity matrix says so. It never fails to
  build.

### Until a backend supports it

A backend that doesn't implement `TimelineView` yet renders its `body`, as
for any composite view: the content once, at the entry current now. That's a
static frame, not a crash or a blank view, and it needs no backend code. A
parent rebuild renders it again at the entry current then. A backend that
drives updates handles `TimelineView` itself, before the fall-through to
`body`, and calls `makeContent(at:)` for each entry.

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
   after entries, with report 91's measured cases as fixtures: explicit
   cases 1 to 5 and S1 to S5 (last date never shown, not sorted, empty
   renders once with `now`), periodic from a past start, and
   `.everyMinute`.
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

1. **Core** (coordinator, done): the types, the four schedules, `timelineEntry`,
   the fallback render once, and core tests 1 to 3.
2. **GTK4** (joshpar, done in #713): host boundary, frame-clock
   and timeout drivers, tests 4 to 12.
3. **Win32**: host boundary and timers, tests 4 to 12 (Canvas updated by a
   full rebuild of the TimelineView's host for now).
4. **Web**: `requestAnimationFrame` and `setTimeout`, tests 4 to 11.
5. **Android**: after the other three; the render-once fallback until then.

Each phase lands on its own, with the parity matrix and tracker updated by
the coordinator.

## Open questions

1. **Heavy content at `.animation`:** is skipping to the current entry
   (rule 6) enough, or should a host whose rebuild takes longer than a
   frame lower its rate on its own?
2. **Win32 Canvas in place:** worth adding before Win32 phase 3, or after
   measuring a Canvas scope with full rebuilds?
3. **GeometryReader:** GTK4's GeometryReader re-renders its content from a
   tick callback (`geometryRenderContent`), outside any pass and without
   restoring the environment. By reading the code, its content would lose
   `@State` and environment values on resize (not yet tested). If a test
   confirms it, should it move to the same host boundary as
   `TimelineView`? (A separate issue either way.)
4. **`.periodic(from:)` with a start in the future:** before `start`, is
   `start` shown or nothing? Not measured yet; core shows `start` until
   then.

Resolved in revision 2 by report 91: what explicit schedules show before
the first and after the last date (see "Core logic"), and cadence (always
`.live`).
