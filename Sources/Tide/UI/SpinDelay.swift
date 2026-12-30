import Foundation

/// Delays a loading indicator and keeps it on screen for a minimum time, like npm's spin-delay.
/// Presentation only: nothing in the dictation session waits for these timers.
@MainActor
final class SpinDelay {
    static let delay: TimeInterval = 0.500
    static let minDuration: TimeInterval = 1.000

    typealias Cancel = () -> Void
    typealias Scheduler = (_ after: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancel

    private enum State: Equatable {
        case idle
        case waiting
        case showing(since: TimeInterval)
        case holding
    }

    private(set) var isVisible = false
    var onChange: ((Bool) -> Void)?

    private var state: State = .idle
    private var cancelTimer: Cancel?
    private var generation = 0
    private let now: () -> TimeInterval
    private let schedule: Scheduler

    init(
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: Scheduler? = nil
    ) {
        self.now = now
        self.schedule = schedule ?? { after, action in
            SpinDelay.mainScheduler(after, action)
        }
    }

    static func mainScheduler(_ after: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancel {
        let work = DispatchWorkItem {
            MainActor.assumeIsolated { action() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work)
        return { work.cancel() }
    }

    /// Begins a fresh cycle, discarding any timers from the previous one.
    func begin() {
        cancel()
        state = .waiting
        arm(after: Self.delay) { [weak self] in
            guard let self, self.state == .waiting else { return }
            self.state = .showing(since: self.now())
            self.setVisible(true)
        }
    }

    /// The work finished. Hide now if the indicator never appeared or has been visible long enough.
    func finish() {
        switch state {
        case .idle, .holding:
            return
        case .waiting:
            cancel()
        case .showing(let since):
            let remaining = Self.minDuration - (now() - since)
            if remaining <= 0 {
                cancel()
            } else {
                state = .holding
                arm(after: remaining) { [weak self] in
                    guard let self, self.state == .holding else { return }
                    self.cancelTimer = nil
                    self.state = .idle
                    self.setVisible(false)
                }
            }
        }
    }

    /// Hides the indicator immediately and invalidates pending timers.
    func cancel() {
        generation += 1
        cancelTimer?()
        cancelTimer = nil
        state = .idle
        setVisible(false)
    }

    private func arm(after interval: TimeInterval, action: @escaping @MainActor () -> Void) {
        generation += 1
        cancelTimer?()
        let token = generation
        cancelTimer = schedule(interval) { [weak self] in
            guard let self, self.generation == token else { return }
            self.cancelTimer = nil
            action()
        }
    }

    private func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        onChange?(visible)
    }

    deinit {
        cancelTimer?()
    }
}
