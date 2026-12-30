import XCTest
@testable import SwiftOpenUI

/// Core TimelineView: schedules and the entry rule. Explicit and periodic
/// fixtures are the cases measured in real SwiftUI on macOS 27.2.1
/// (report 91, docs/proposals/timeline-view.md).
final class TimelineViewTests: XCTestCase {

    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func t(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func entry<S: TimelineSchedule>(_ s: S, at now: TimeInterval) -> (current: Date, next: Date?) {
        timelineEntry(s, start: t0, now: t(now))
    }

    // MARK: - Explicit (report 91, part A)

    /// Case 1: [t0+2, t0+4, t0+6]. Shows the first entry at once (a future
    /// date), +4 at +4, and never +6.
    func testExplicitFutureShowsFirstAtOnceAndNeverTheLast() {
        let s = ExplicitTimelineSchedule([t(2), t(4), t(6)])
        XCTAssertEqual(entry(s, at: 0).current, t(2))
        XCTAssertEqual(entry(s, at: 0).next, t(4))
        XCTAssertEqual(entry(s, at: 3).current, t(2))
        XCTAssertEqual(entry(s, at: 4).current, t(4))
        XCTAssertNil(entry(s, at: 4).next)
        XCTAssertEqual(entry(s, at: 7).current, t(4))
        XCTAssertNil(entry(s, at: 7).next)
    }

    /// S4: [t0+1 … t0+5] shows +1, +2, +3, +4, never +5.
    func testExplicitFiveEntriesShowFour() {
        let s = ExplicitTimelineSchedule((1...5).map { t(Double($0)) })
        var cursor = TimelineEntryCursor(s, start: t0)
        var shown: [Date] = []
        for now in stride(from: 0.0, through: 8.0, by: 0.5) {
            let e = cursor.advance(to: t(now))
            if shown.last != e.current { shown.append(e.current) }
        }
        XCTAssertEqual(shown, [t(1), t(2), t(3), t(4)])
        XCTAssertNil(cursor.advance(to: t(9)).next)
    }

    /// S2: a single future entry is shown at once, with no update.
    func testExplicitSingleFutureEntry() {
        let e = entry(ExplicitTimelineSchedule([t(2)]), at: 0)
        XCTAssertEqual(e.current, t(2))
        XCTAssertNil(e.next)
    }

    /// S3: a single past entry is shown.
    func testExplicitSinglePastEntry() {
        let e = entry(ExplicitTimelineSchedule([t(-3)]), at: 0)
        XCTAssertEqual(e.current, t(-3))
        XCTAssertNil(e.next)
    }

    /// Case 2: [t0−10, t0−5] shows −10, not −5.
    func testExplicitAllPastShowsFirstNotLast() {
        let e = entry(ExplicitTimelineSchedule([t(-10), t(-5)]), at: 0)
        XCTAssertEqual(e.current, t(-10))
        XCTAssertNil(e.next)
    }

    /// Case 3: [t0−5, t0+3] shows −5; +3 is never shown.
    func testExplicitPastThenFutureNeverShowsTheFuture() {
        let s = ExplicitTimelineSchedule([t(-5), t(3)])
        XCTAssertEqual(entry(s, at: 0).current, t(-5))
        XCTAssertNil(entry(s, at: 0).next)
        XCTAssertEqual(entry(s, at: 10).current, t(-5))
    }

    /// S5: [t0−10, t0−5, t0+3] shows −5, with no update.
    func testExplicitTwoPastOneFuture() {
        let e = entry(ExplicitTimelineSchedule([t(-10), t(-5), t(3)]), at: 0)
        XCTAssertEqual(e.current, t(-5))
        XCTAssertNil(e.next)
    }

    /// Case 4: an empty schedule renders once, with now.
    func testExplicitEmptyShowsNow() {
        let e = entry(ExplicitTimelineSchedule([Date]()), at: 1.5)
        XCTAssertEqual(e.current, t(1.5))
        XCTAssertNil(e.next)
    }

    /// Case 5: [t0+4, t0+2] isn't sorted: +4 is shown, with no update.
    func testExplicitIsNotSorted() {
        let s = ExplicitTimelineSchedule([t(4), t(2)])
        XCTAssertEqual(entry(s, at: 0).current, t(4))
        XCTAssertNil(entry(s, at: 0).next)
        XCTAssertEqual(entry(s, at: 5).current, t(4))
    }

    func testExplicitStaticMember() {
        let s: ExplicitTimelineSchedule<[Date]> = .explicit([t(1), t(2)])
        XCTAssertEqual(Array(s.entries(from: t0, mode: .normal)), [t(1), t(2)])
    }

    // MARK: - Periodic (report 91, cases 6–8)

    /// Case 6: entries are exact dates on the grid.
    func testPeriodicFromNow() {
        let s = PeriodicTimelineSchedule(from: t0, by: 1)
        XCTAssertEqual(entry(s, at: 0).current, t0)
        XCTAssertEqual(entry(s, at: 0).next, t(1))
        XCTAssertEqual(entry(s, at: 2.4).current, t(2))
        XCTAssertEqual(entry(s, at: 2.4).next, t(3))
    }

    /// Case 7: a start 2.5 s in the past first shows −0.5, then +0.5, +1.5.
    func testPeriodicFromPastStartAlignsToGrid() {
        let s = PeriodicTimelineSchedule(from: t(-2.5), by: 1)
        XCTAssertEqual(entry(s, at: 0).current, t(-0.5))
        XCTAssertEqual(entry(s, at: 0).next, t(0.5))
        XCTAssertEqual(entry(s, at: 1.6).current, t(1.5))
    }

    /// Case 8: a 0.1 s interval is honored.
    func testPeriodicShortInterval() {
        let s = PeriodicTimelineSchedule(from: t0, by: 0.1)
        var cursor = TimelineEntryCursor(s, start: t0)
        var updates = 0
        var next: Date? = t0
        while let date = next, date <= t(6) {
            updates += 1
            next = cursor.advance(to: date).next
        }
        XCTAssertEqual(updates, 61, "t0 plus 60 updates in 6 s")
    }

    /// Not measured: a future start shows the start until it arrives.
    func testPeriodicFromFutureStartShowsStart() {
        let s = PeriodicTimelineSchedule(from: t(5), by: 1)
        XCTAssertEqual(entry(s, at: 0).current, t(5))
        XCTAssertEqual(entry(s, at: 0).next, t(6))
    }

    func testPeriodicNonPositiveIntervalStillAdvances() {
        let s = PeriodicTimelineSchedule(from: t0, by: 0)
        XCTAssertEqual(entry(s, at: 0).next, t(1))
    }

    func testPeriodicNonFiniteIntervalStillAdvances() {
        for interval in [TimeInterval.infinity, .nan] {
            let s = PeriodicTimelineSchedule(from: t0, by: interval)
            XCTAssertEqual(s.interval, 1)
            XCTAssertEqual(entry(s, at: 0).current, t0)
            XCTAssertEqual(entry(s, at: 0).next, t(1))
        }
    }

    func testPeriodicStaticMember() {
        let s: PeriodicTimelineSchedule = .periodic(from: t0, by: 2)
        XCTAssertEqual(s.interval, 2)
        XCTAssertEqual(s.startDate, t0)
    }

    // MARK: - Every minute (report 91, case 9)

    func testEveryMinuteStartsAtTheStartOfTheMinute() {
        // 12:34:56.5 UTC on some day.
        let base = Date(timeIntervalSince1970: 1_800_000_000) // a minute boundary
        XCTAssertEqual(1_800_000_000.0.truncatingRemainder(dividingBy: 60), 0)
        let now = base.addingTimeInterval(36.5)
        let e = timelineEntry(EveryMinuteTimelineSchedule.everyMinute, start: now, now: now)
        XCTAssertEqual(e.current, base)
        XCTAssertEqual(e.next, base.addingTimeInterval(60))

        let later = timelineEntry(EveryMinuteTimelineSchedule(), start: now, now: base.addingTimeInterval(130))
        XCTAssertEqual(later.current, base.addingTimeInterval(120))
        XCTAssertEqual(later.next, base.addingTimeInterval(180))
    }

    // MARK: - Animation

    func testAnimationMinimumIntervalAndPause() {
        let s = AnimationTimelineSchedule(minimumInterval: 0.5)
        XCTAssertTrue(s.shouldUpdate(at: t0, lastUpdate: nil))
        XCTAssertFalse(s.shouldUpdate(at: t(0.3), lastUpdate: t0))
        XCTAssertTrue(s.shouldUpdate(at: t(0.5), lastUpdate: t0))

        let everyFrame = AnimationTimelineSchedule()
        XCTAssertTrue(everyFrame.shouldUpdate(at: t(0.001), lastUpdate: t0))

        let paused = AnimationTimelineSchedule(minimumInterval: 0.5, paused: true)
        XCTAssertFalse(paused.shouldUpdate(at: t(10), lastUpdate: t0))
    }

    func testAnimationMinimumIntervalToleratesFrameJitter() {
        // A 60 Hz frame clock with microsecond timestamps and up to
        // ±0.4 ms of jitter must keep minimumInterval 1/30 at 30 fps
        // and 1/60 at 60 fps over one second.
        let frame = 1.0 / 60
        let jitter: [TimeInterval] = [0, 0.0004, -0.0004, 0.0001, -0.0003, 0.0002]
        for (interval, expected) in [(1.0 / 30, 30), (1.0 / 60, 60)] {
            let s = AnimationTimelineSchedule(minimumInterval: interval)
            var lastUpdate: Date?
            var updates = 0
            for n in 0..<60 {
                let raw = Double(n) * frame + jitter[n % jitter.count]
                let time = t((raw * 1_000_000).rounded() / 1_000_000)
                if s.shouldUpdate(at: time, lastUpdate: lastUpdate) {
                    updates += 1
                    lastUpdate = time
                }
            }
            XCTAssertEqual(updates, expected, "minimumInterval \(interval)")
        }
        // Still throttles: a frame well short of the interval doesn't update.
        let s = AnimationTimelineSchedule(minimumInterval: 1.0 / 30)
        XCTAssertFalse(s.shouldUpdate(at: t(frame), lastUpdate: t0))
    }

    func testAnimationEntries() {
        let s = AnimationTimelineSchedule(minimumInterval: 0.5)
        XCTAssertEqual(Array(s.entries(from: t0, mode: .normal).prefix(3)), [t0, t(0.5), t(1)])
        XCTAssertEqual(Array(AnimationTimelineSchedule().entries(from: t0, mode: .normal).prefix(2)),
                       [t0, t(AnimationTimelineSchedule.defaultFrameInterval)])
    }

    /// Paused: the start date is shown, with no next update. Resuming starts
    /// a new timeline at the resume time (report 91, case 11).
    func testAnimationPausedShowsStartWithNoUpdate() {
        let e = timelineEntry(AnimationTimelineSchedule(paused: true), start: t(3), now: t(4))
        XCTAssertEqual(e.current, t(3))
        XCTAssertNil(e.next)

        let resumed = timelineEntry(AnimationTimelineSchedule(minimumInterval: 0.5), start: t(6), now: t(6))
        XCTAssertEqual(resumed.current, t(6))
        XCTAssertEqual(resumed.next, t(6.5))
    }

    func testAnimationStaticMembers() {
        let a: AnimationTimelineSchedule = .animation
        XCTAssertNil(a.minimumInterval)
        XCTAssertFalse(a.paused)
        let b: AnimationTimelineSchedule = .animation(minimumInterval: 0.25, paused: true)
        XCTAssertEqual(b.minimumInterval, 0.25)
        XCTAssertTrue(b.paused)
    }

    // MARK: - Cursor

    /// The cursor walks forward from where it was, so a long-running
    /// timeline doesn't rescan from the start.
    func testCursorAdvancesIncrementally() {
        var cursor = TimelineEntryCursor(PeriodicTimelineSchedule(from: t0, by: 1), start: t0)
        XCTAssertEqual(cursor.advance(to: t(0)).current, t0)
        XCTAssertEqual(cursor.advance(to: t(3.2)).current, t(3))
        // Time doesn't move the shown entry backward.
        XCTAssertEqual(cursor.advance(to: t(1)).current, t(3))
        XCTAssertEqual(cursor.advance(to: t(100)).next, t(101))
    }

    /// A custom schedule follows the same rule.
    func testCustomSchedule() {
        struct EveryTwo: TimelineSchedule {
            let base: Date
            func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
                (0..<4).map { base.addingTimeInterval(Double($0) * 2) }
            }
        }
        let s = EveryTwo(base: t0)
        XCTAssertEqual(entry(s, at: 3).current, t(2))
        XCTAssertEqual(entry(s, at: 3).next, t(4))
        // t0+6 is the last entry: never shown.
        XCTAssertEqual(entry(s, at: 7).current, t(4))
        XCTAssertNil(entry(s, at: 7).next)
    }

    // MARK: - View

    func testContextDefaultsToLive() {
        let context = TimelineViewDefaultContext(date: t0)
        XCTAssertEqual(context.date, t0)
        XCTAssertEqual(context.cadence, .live)
        XCTAssertTrue(TimelineViewDefaultContext.Cadence.live < .seconds)
        XCTAssertTrue(TimelineViewDefaultContext.Cadence.seconds < .minutes)
    }

    func testMakeContentPassesTheDate() {
        var seen: [Date] = []
        let view = TimelineView(.periodic(from: t0, by: 1)) { context -> Text in
            seen.append(context.date)
            return Text("tick")
        }
        _ = view.makeContent(at: t(2))
        XCTAssertEqual(seen, [t(2)])
    }

    /// A backend that doesn't drive updates renders `body`: the content once,
    /// at the entry current now (here, an explicit schedule's first date).
    func testBodyRendersOnceAtTheCurrentEntry() {
        var seen: [Date] = []
        let future = Date().addingTimeInterval(3600)
        let view = TimelineView(.explicit([future, future.addingTimeInterval(60)])) { context -> Text in
            seen.append(context.date)
            return Text("x")
        }
        _ = view.body
        XCTAssertEqual(seen, [future])
    }

    func testBodyWithEmptyScheduleUsesNow() {
        var seen: [Date] = []
        let before = Date()
        let view = TimelineView(.explicit([Date]())) { context -> Text in
            seen.append(context.date)
            return Text("x")
        }
        _ = view.body
        XCTAssertEqual(seen.count, 1)
        XCTAssertGreaterThanOrEqual(seen[0], before)
        XCTAssertLessThanOrEqual(seen[0], Date())
    }

    /// The SwiftUI call shapes compile.
    func testSwiftUICallShapes() {
        _ = TimelineView(.animation) { context in Text("\(context.date)") }
        _ = TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { _ in EmptyView() }
        _ = TimelineView(.everyMinute) { context in
            VStack {
                Text("\(context.date)")
                Text(context.cadence == .live ? "live" : "slow")
            }
        }
        _ = TimelineView(.periodic(from: .now, by: 1)) { _ in Text("t") }
    }
}
