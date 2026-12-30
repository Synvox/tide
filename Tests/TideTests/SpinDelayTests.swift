import XCTest
import Combine
@testable import Tide

@MainActor
private final class FakeSpinClock {
    final class Timer {
        let deadline: TimeInterval
        let action: @MainActor () -> Void
        var cancelled = false
        var fired = false
        init(deadline: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.deadline = deadline
            self.action = action
        }
    }

    var time: TimeInterval = 0
    var timers: [Timer] = []

    var pendingCount: Int {
        timers.filter { !$0.cancelled && !$0.fired }.count
    }

    func makeSpinDelay() -> SpinDelay {
        SpinDelay(
            now: { [unowned self] in self.time },
            schedule: { [unowned self] after, action in
                let timer = Timer(deadline: self.time + after, action: action)
                self.timers.append(timer)
                return { timer.cancelled = true }
            }
        )
    }

    func advance(to target: TimeInterval) {
        while let next = timers
            .filter({ !$0.cancelled && !$0.fired && $0.deadline <= target + 0.000_000_1 })
            .min(by: { $0.deadline < $1.deadline }) {
            time = max(time, next.deadline)
            next.fired = true
            next.action()
        }
        time = target
    }

    /// Simulates callbacks that were already queued when their timers were cancelled.
    func fireCancelledTimers() {
        for timer in timers where timer.cancelled && !timer.fired {
            timer.fired = true
            timer.action()
        }
    }
}

@MainActor
final class SpinDelayTests: XCTestCase {
    private func makeModel(_ clock: FakeSpinClock) -> NotchOverlayModel {
        NotchOverlayModel(spinDelay: clock.makeSpinDelay())
    }

    func testReadyBeforeDelayNeverShowsIndicator() {
        let clock = FakeSpinClock()
        let model = makeModel(clock)
        var changes: [Bool] = []
        let sub = model.$showsStartingIndicator.dropFirst().sink { changes.append($0) }
        defer { sub.cancel() }

        model.phase = .starting
        clock.advance(to: 0.499)
        XCTAssertFalse(model.showsStartingIndicator)
        model.phase = .listening
        XCTAssertEqual(clock.pendingCount, 0)
        clock.advance(to: 3)
        XCTAssertFalse(model.showsStartingIndicator)
        XCTAssertFalse(changes.contains(true))
    }

    func testReadyShortlyAfterAppearingHoldsForMinimumDuration() {
        let clock = FakeSpinClock()
        let model = makeModel(clock)
        model.phase = .starting
        clock.advance(to: 0.500)
        XCTAssertTrue(model.showsStartingIndicator)

        clock.advance(to: 0.600)
        model.phase = .listening
        XCTAssertEqual(model.phase, .listening)
        model.volatileTranscript = "Hello there"
        XCTAssertTrue(model.showsStartingIndicator)

        clock.advance(to: 1.499)
        XCTAssertTrue(model.showsStartingIndicator)
        clock.advance(to: 1.500)
        XCTAssertFalse(model.showsStartingIndicator)
        XCTAssertEqual(model.volatileTranscript, "Hello there")
        XCTAssertEqual(clock.pendingCount, 0)
    }

    func testLongStartHidesImmediatelyWhenReady() {
        let clock = FakeSpinClock()
        let model = makeModel(clock)
        model.phase = .starting
        // The speech engine also reports starting; this must not restart the delay.
        clock.advance(to: 0.300)
        model.phase = .starting
        clock.advance(to: 0.500)
        XCTAssertTrue(model.showsStartingIndicator)
        clock.advance(to: 2.000)
        XCTAssertTrue(model.showsStartingIndicator)
        model.phase = .listening
        XCTAssertFalse(model.showsStartingIndicator)
        XCTAssertEqual(clock.pendingCount, 0)
    }

    func testCancelBeforeDisplayCancelsTimer() {
        let clock = FakeSpinClock()
        let model = makeModel(clock)
        model.phase = .starting
        clock.advance(to: 0.200)
        model.phase = .hidden
        XCTAssertEqual(clock.pendingCount, 0)
        clock.fireCancelledTimers()
        clock.advance(to: 2)
        XCTAssertFalse(model.showsStartingIndicator)
        XCTAssertEqual(model.phase, .hidden)
    }

    func testEndingDuringDisplayOrHoldHidesImmediately() {
        let endings: [OverlayPhase] = [
            .hidden, .finalizing, .error("Failed"), .permissionRequired(["Microphone"]), .downloadingModel
        ]
        for ending in endings {
            for readyFirst in [false, true] {
                let clock = FakeSpinClock()
                let model = makeModel(clock)
                model.phase = .starting
                clock.advance(to: 0.600)
                XCTAssertTrue(model.showsStartingIndicator)
                if readyFirst {
                    model.phase = .listening
                    XCTAssertTrue(model.showsStartingIndicator)
                }
                model.phase = ending
                XCTAssertFalse(model.showsStartingIndicator, "\(ending)")
                XCTAssertEqual(clock.pendingCount, 0)
                clock.fireCancelledTimers()
                clock.advance(to: 3)
                XCTAssertFalse(model.showsStartingIndicator)
                XCTAssertEqual(model.phase, ending)
            }
        }
    }

    func testQuickSecondSessionIgnoresStaleTimers() {
        let clock = FakeSpinClock()
        let model = makeModel(clock)
        model.phase = .starting
        clock.advance(to: 0.600)
        model.phase = .listening // holds until 1.5 s
        clock.advance(to: 0.700)
        model.phase = .hidden
        XCTAssertFalse(model.showsStartingIndicator)

        clock.advance(to: 0.800)
        model.phase = .starting
        clock.fireCancelledTimers()
        XCTAssertFalse(model.showsStartingIndicator)
        clock.advance(to: 1.299)
        XCTAssertFalse(model.showsStartingIndicator)
        clock.advance(to: 1.300)
        XCTAssertTrue(model.showsStartingIndicator)
        clock.advance(to: 1.500)
        XCTAssertTrue(model.showsStartingIndicator)

        // Restart directly into a new session while the previous indicator is held.
        model.phase = .listening
        model.beginStartingSession()
        XCTAssertFalse(model.showsStartingIndicator)
        clock.advance(to: 1.700)
        model.phase = .listening
        clock.fireCancelledTimers()
        clock.advance(to: 4)
        XCTAssertFalse(model.showsStartingIndicator)
        XCTAssertEqual(clock.pendingCount, 0)
    }

    func testStartingHeightMatchesEmptyListeningHeight() {
        let metrics = NotchMetrics(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            notchWidth: 196, notchHeight: 38, hasPhysicalNotch: true
        )
        let starting = NotchOverlayLayout.pillHeight(phase: .starting, finalized: "", volatile: "", metrics: metrics)
        let listening = NotchOverlayLayout.pillHeight(phase: .listening, finalized: "", volatile: "", metrics: metrics)
        XCTAssertEqual(starting, listening, accuracy: 0.001)
    }
}
