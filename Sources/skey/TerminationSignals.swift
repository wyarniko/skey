import Foundation
import SkeyCore

/// Turns SIGTERM, SIGINT and SIGHUP into a normal quit, so `applicationWillTerminate` cleanup also runs for `kill`,
/// `pkill` (`scripts/run.sh`), logout and Ctrl-C in a terminal: the Caps Lock remap would otherwise outlive skey,
/// and web accessibility would stay switched on.
///
/// The signal sources run on a private queue, so a signal is seen even while the main thread hangs. When the main
/// thread has not started the quit `watchdogDelay` after the first signal, or a second signal arrives, the
/// `emergencyCleanup` runs on that queue (it removes skey's Caps Lock remap without the main thread) and the
/// process ends with `_exit`. The crash guardian (`HyperkeyGuardian`) would remove the remap 2 s later as well.
final class TerminationSignals: @unchecked Sendable {
    static let signals: [Int32] = [SIGTERM, SIGINT, SIGHUP]
    /// How long the main thread has to start quitting after the first signal.
    static let watchdogDelay: TimeInterval = 3

    /// What happens on each event. Pure.
    struct State: Equatable {
        enum Step: Equatable {
            /// Ask the main thread to quit and start the watchdog.
            case quit
            /// Clean up off main and `_exit`.
            case emergencyExit
            case nothing
        }

        private(set) var received = false
        private(set) var quitStarted = false
        private(set) var exiting = false

        mutating func signalReceived() -> Step {
            if exiting { return .nothing }
            if received {
                exiting = true
                return .emergencyExit
            }
            received = true
            return .quit
        }

        /// The main thread runs the quit (a slow quit is not cut short by the watchdog).
        mutating func quitDidStart() {
            quitStarted = true
        }

        mutating func watchdogFired() -> Step {
            guard received, !quitStarted, !exiting else { return .nothing }
            exiting = true
            return .emergencyExit
        }
    }

    private let queue = DispatchQueue(label: "dev.skey.termination-signals", qos: .userInitiated)
    private let lock = NSLock()
    private var state = State()
    private var sources: [DispatchSourceSignal] = []

    /// Installs the handlers once (main thread). `quit` runs on the main thread for the first signal;
    /// `emergencyCleanup` runs on the private queue right before `_exit` and must not need the main thread.
    func install(quit: @escaping @MainActor () -> Void, emergencyCleanup: @escaping () -> Void) {
        guard sources.isEmpty else { return }
        for signalNumber in Self.signals {
            // The dispatch source sees the signal only while its default action is ignored.
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
            source.setEventHandler { [weak self] in
                self?.received(signalNumber, quit: quit, emergencyCleanup: emergencyCleanup)
            }
            source.resume()
            sources.append(source)
        }
    }

    private func update<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    /// On the private queue.
    private func received(_ signalNumber: Int32, quit: @escaping @MainActor () -> Void,
                          emergencyCleanup: @escaping () -> Void) {
        switch update({ $0.signalReceived() }) {
        case .quit:
            Log.general.info("Signal \(signalNumber): quitting")
            DispatchQueue.main.async { [weak self] in
                self?.update { $0.quitDidStart() }
                MainActor.assumeIsolated { quit() }
            }
            queue.asyncAfter(deadline: .now() + Self.watchdogDelay) { [weak self] in
                guard let self, self.update({ $0.watchdogFired() }) == .emergencyExit else { return }
                Log.general.error("The main thread did not start quitting within \(Int(Self.watchdogDelay)) s of signal \(signalNumber); exiting now")
                Self.emergencyExit(signalNumber, cleanup: emergencyCleanup)
            }
        case .emergencyExit:
            Log.general.error("Signal \(signalNumber) while quitting; exiting now")
            Self.emergencyExit(signalNumber, cleanup: emergencyCleanup)
        case .nothing:
            break
        }
    }

    private static func emergencyExit(_ signalNumber: Int32, cleanup: () -> Void) -> Never {
        cleanup()
        _exit(128 + signalNumber)
    }
}
