import Foundation

// TimelineView: a view that re-evaluates its content at the dates a schedule
// gives (docs/proposals/timeline-view.md).
//
// Core owns the types, the built-in schedules and the entry logic
// (`TimelineEntryCursor` / `timelineEntry`). A backend that drives updates
// renders `TimelineView` itself; any other backend falls through to `body`,
// which renders the content once at the current entry: a static frame,
// never a crash or a blank view.

// MARK: - Schedule protocol

/// How often a timeline should update. Backends always use `.normal`.
public enum TimelineScheduleMode: Sendable {
    case normal
    case lowFrequency
}

/// A type that gives the dates at which a `TimelineView` updates.
public protocol TimelineSchedule {
    associatedtype Entries: Sequence where Entries.Element == Date

    /// The update dates, starting at or before `startDate`.
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries
}

// MARK: - TimelineView

/// A view that updates its content at the dates its schedule gives.
///
///     TimelineView(.periodic(from: .now, by: 1)) { context in
///         Text("\(context.date)")
///     }
public struct TimelineView<Schedule: TimelineSchedule, Content: View>: View {
    /// What the content is evaluated for: the entry's date and the update rate.
    public struct Context {
        /// How often the content is being updated. Backends always report
        /// `.live`, as SwiftUI on macOS does for every schedule.
        public enum Cadence: Comparable, Sendable {
            case live
            case seconds
            case minutes
        }

        /// The date of the entry being shown. For `.periodic`, `.everyMinute`
        /// and `.explicit` this is the exact scheduled date; for `.animation`
        /// it's the frame time.
        public let date: Date
        public let cadence: Cadence

        public init(date: Date, cadence: Cadence = .live) {
            self.date = date
            self.cadence = cadence
        }
    }

    public let schedule: Schedule
    public let content: (TimelineViewDefaultContext) -> Content

    public init(_ schedule: Schedule,
                @ViewBuilder content: @escaping (TimelineViewDefaultContext) -> Content) {
        self.schedule = schedule
        self.content = content
    }

    /// The content at a given entry. Backends call this on each update.
    public func makeContent(at date: Date, cadence: TimelineViewDefaultContext.Cadence = .live) -> Content {
        content(TimelineViewDefaultContext(date: date, cadence: cadence))
    }

    /// The fallback for a backend that doesn't drive updates: the content
    /// once, at the entry current now.
    public var body: Content {
        let now = Date()
        return makeContent(at: timelineEntry(schedule, start: now, now: now).current)
    }
}

/// The context every `TimelineView` content closure receives, whatever its
/// schedule.
public typealias TimelineViewDefaultContext = TimelineView<EveryMinuteTimelineSchedule, Never>.Context

// MARK: - Entry logic

/// Walks a schedule's entries as time moves forward, for a backend driving a
/// `TimelineView`. Each call to `advance(to:)` costs only the entries passed
/// since the last call.
///
/// The rule, measured in SwiftUI (report 91):
/// - Entries are used in the order the schedule gives them, not sorted.
/// - The last entry of a finite schedule only ends the timeline: it's never
///   shown. A schedule with a single entry shows it, past or future.
/// - The current entry is the latest entry at or before `now` that has a
///   later entry; if there is none yet, the first entry, even a future one.
/// - An empty schedule shows `now`, once.
/// - `next` is the date of the next update, or nil when there are no more.
public struct TimelineEntryCursor<Schedule: TimelineSchedule> {
    private var iterator: Schedule.Entries.Iterator
    private var exhausted = false
    private var started = false
    /// The entry shown now; nil for an empty schedule.
    private var current: Date?
    /// The entry after `current`, and the one after that. `following` can
    /// be shown only when `afterFollowing` exists.
    private var following: Date?
    private var afterFollowing: Date?

    public init(_ schedule: Schedule, start: Date, mode: TimelineScheduleMode = .normal) {
        iterator = schedule.entries(from: start, mode: mode).makeIterator()
    }

    private mutating func pull() -> Date? {
        if exhausted { return nil }
        if let date = iterator.next() { return date }
        exhausted = true
        return nil
    }

    /// The entry to show at `now`, and the date of the next update.
    public mutating func advance(to now: Date) -> (current: Date, next: Date?) {
        if !started {
            started = true
            current = pull()
            following = pull()
            afterFollowing = following == nil ? nil : pull()
        }
        guard let shown = current else { return (now, nil) }
        var result = shown

        // Step forward while the following entry is due and isn't the last.
        while let next = following, next <= now, afterFollowing != nil {
            result = next
            following = afterFollowing
            afterFollowing = pull()
        }
        current = result
        return (result, afterFollowing == nil ? nil : following)
    }
}

/// The entry to show at `now` for a timeline that started at `start`, and the
/// date of the next update (nil when there are none). See
/// `TimelineEntryCursor` for the rule.
public func timelineEntry<S: TimelineSchedule>(_ schedule: S, start: Date, now: Date)
    -> (current: Date, next: Date?)
{
    var cursor = TimelineEntryCursor(schedule, start: start)
    return cursor.advance(to: now)
}

// MARK: - Periodic

/// Entries at `start + n × interval`. Starting from a later date, the first
/// entry is the latest one at or before that date (SwiftUI: a start 2.5 s in
/// the past with a 1 s interval first shows the entry 0.5 s ago).
public struct PeriodicTimelineSchedule: TimelineSchedule, Sendable {
    public let startDate: Date
    public let interval: TimeInterval

    public init(from startDate: Date, by interval: TimeInterval) {
        self.startDate = startDate
        // A non-positive interval would never advance, and an infinite or
        // NaN one gives no valid dates; treat each as one entry per second.
        self.interval = interval.isFinite && interval > 0 ? interval : 1
    }

    public struct Entries: Sequence, IteratorProtocol, Sendable {
        let base: Date
        let interval: TimeInterval
        var index: Double

        /// Each entry is `base + index × interval`, computed rather than
        /// summed, so long-running timelines don't drift.
        public mutating func next() -> Date? {
            let date = base.addingTimeInterval(index * interval)
            index += 1
            return date
        }
    }

    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        var first: Double = 0
        if startDate > self.startDate {
            first = (startDate.timeIntervalSince(self.startDate) / interval).rounded(.down)
            // Guard against rounding: the first entry is at or before startDate.
            if self.startDate.addingTimeInterval(first * interval) > startDate { first -= 1 }
        }
        return Entries(base: self.startDate, interval: interval, index: first)
    }
}

extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    public static func periodic(from startDate: Date, by interval: TimeInterval) -> PeriodicTimelineSchedule {
        PeriodicTimelineSchedule(from: startDate, by: interval)
    }
}

// MARK: - Every minute

/// Entries at the start of each minute, beginning with the start of the
/// minute that contains the start date.
public struct EveryMinuteTimelineSchedule: TimelineSchedule, Sendable {
    public init() {}

    public struct Entries: Sequence, IteratorProtocol, Sendable {
        var upcoming: Date

        public mutating func next() -> Date? {
            let date = upcoming
            upcoming = date.addingTimeInterval(60)
            return date
        }
    }

    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        // Time zones are offset from UTC by whole minutes, so a minute
        // boundary in UTC is one in local time.
        let seconds = startDate.timeIntervalSince1970
        let minuteStart = (seconds / 60).rounded(.down) * 60
        return Entries(upcoming: Date(timeIntervalSince1970: minuteStart))
    }
}

extension TimelineSchedule where Self == EveryMinuteTimelineSchedule {
    public static var everyMinute: EveryMinuteTimelineSchedule { EveryMinuteTimelineSchedule() }
}

// MARK: - Explicit

/// Entries at the given dates, in the given order. The last date ends the
/// timeline and is never shown (see `TimelineEntryCursor`).
public struct ExplicitTimelineSchedule<Dates: Sequence>: TimelineSchedule where Dates.Element == Date {
    public let dates: Dates

    public init(_ dates: Dates) {
        self.dates = dates
    }

    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Dates {
        dates
    }
}

extension TimelineSchedule {
    public static func explicit<S: Sequence>(_ dates: S) -> ExplicitTimelineSchedule<S>
        where Self == ExplicitTimelineSchedule<S>, S.Element == Date
    {
        ExplicitTimelineSchedule(dates)
    }
}

// MARK: - Animation

/// Updates as often as the display refreshes, at least `minimumInterval`
/// apart. A backend drives it from its frame clock and passes the frame time
/// as the date; `entries` is the stand-in for code that walks the schedule
/// without one (and for the render-once fallback).
public struct AnimationTimelineSchedule: TimelineSchedule, Sendable {
    /// The interval `entries` uses when there's no `minimumInterval`: 60 Hz.
    public static let defaultFrameInterval: TimeInterval = 1.0 / 60.0

    public let minimumInterval: Double?
    public let paused: Bool

    public init(minimumInterval: Double? = nil, paused: Bool = false) {
        self.minimumInterval = minimumInterval
        self.paused = paused
    }

    /// How much earlier than `minimumInterval` a frame may come and still
    /// update. When the interval is a whole number of display frames
    /// (1/30 s at 60 Hz), rounding and frame jitter put some frames a
    /// fraction of a millisecond early; an exact comparison skips them and
    /// drops 30 fps to 20. 1 ms is well under a frame even at 240 Hz.
    public static let frameTolerance: TimeInterval = 0.001

    /// Whether a frame at `frameTime` should update, given the last update
    /// at `lastUpdate` (nil before the first, or after a resume, so the
    /// first frame renders at once). Paused schedules never update;
    /// otherwise updates are `minimumInterval` apart, less `frameTolerance`.
    public func shouldUpdate(at frameTime: Date, lastUpdate: Date?) -> Bool {
        if paused { return false }
        guard let lastUpdate, let minimumInterval, minimumInterval > 0 else { return true }
        return frameTime.timeIntervalSince(lastUpdate) >= minimumInterval - Self.frameTolerance
    }

    public struct Entries: Sequence, IteratorProtocol, Sendable {
        var upcoming: Date?
        let interval: TimeInterval
        let paused: Bool

        public mutating func next() -> Date? {
            guard let date = upcoming else { return nil }
            // Paused: the start date only. As a single entry it's shown,
            // and there's no next update.
            upcoming = paused ? nil : date.addingTimeInterval(interval)
            return date
        }
    }

    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        let interval = (minimumInterval ?? 0) > 0 ? minimumInterval! : Self.defaultFrameInterval
        return Entries(upcoming: startDate, interval: interval, paused: paused)
    }
}

extension TimelineSchedule where Self == AnimationTimelineSchedule {
    public static var animation: AnimationTimelineSchedule { AnimationTimelineSchedule() }

    public static func animation(minimumInterval: Double? = nil, paused: Bool = false) -> AnimationTimelineSchedule {
        AnimationTimelineSchedule(minimumInterval: minimumInterval, paused: paused)
    }
}
