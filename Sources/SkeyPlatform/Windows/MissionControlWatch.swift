import Foundation
import SkeyCore

/// Watches for the Mission Control overview opening while a mode shows labels, so labels drawn for the desktop never
/// stay on top of the overview (the overlay panels are `.stationary` and are drawn above it). Polls
/// `MissionControl.snapshot()` (about a millisecond) on a background queue every `interval`; docs/ARCHITECTURE.md,
/// "Mission Control". Main thread API.
public final class MissionControlWatch {
    private let interval: TimeInterval
    private let queue = DispatchQueue(label: "dev.skey.mission-control-watch", qos: .userInitiated)
    private var timer: Timer?
    private var generation = 0
    private var pollInFlight = false
    private var onOpen: (() -> Void)?

    public init(interval: TimeInterval = 0.25) {
        self.interval = interval
    }

    deinit {
        timer?.invalidate()
    }

    public var isRunning: Bool { timer != nil }

    /// Starts polling. `onOpen` runs once, on the main queue, the first time the overview is showing; the watch is
    /// stopped before it runs. Starting again replaces the callback and restarts the watch.
    public func start(onOpen: @escaping () -> Void) {
        stop()
        self.onOpen = onOpen
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops polling; a poll already running is ignored when it returns.
    public func stop() {
        timer?.invalidate()
        timer = nil
        onOpen = nil
        generation &+= 1
        pollInFlight = false
    }

    private func poll() {
        guard timer != nil, !pollInFlight else { return }
        pollInFlight = true
        let token = generation
        queue.async { [weak self] in
            let open = MissionControl.snapshot() != nil
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.pollInFlight = false
                guard open, let callback = self.onOpen else { return }
                Log.modes.info("Mission Control opened while a mode was showing labels")
                self.stop()
                callback()
            }
        }
    }
}
