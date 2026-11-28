import Foundation
import SkeyCore
import SkeyPlatform

/// The Hyperkey crash guard (docs/ARCHITECTURE.md, "Hyperkey"). While skey's Caps Lock → F18 entry is installed,
/// the app runs a guardian: its own executable started as `skey --hyperkey-guardian <app pid>` (`GuardianProcess`).
/// main.swift hands that argument to `run(parent:)` before NSApplication starts, so the guardian is a plain
/// Foundation process with no UI, no AppKit app and no LaunchServices check-in.
///
/// The guardian waits for the app to exit (`DispatchSource.makeProcessSource(.exit)`). When it does, the guardian
/// waits `removalDelay` and then, unless another main skey instance is running (`InstanceLock.instanceURL` is held;
/// the guardian never takes that lock, so it never counts itself) and as long as the ownership record says skey
/// installed the entry in this boot (`RemapOwnership`), removes skey's exact entry (`HyperkeyRemapper.uninstall`)
/// and exits. A crash, Force Quit or `kill -9` therefore leaves a working Caps Lock instead of a dead F18.
///
/// The app dismisses the guardian after a clean uninstall by writing `dismissByte` to its stdin (a pipe); the
/// guardian then exits at once. SIGTERM, SIGINT and SIGHUP are caught and ignored (a `pkill -x skey` or Ctrl-C in a
/// terminal reaches it too), so it always outlives the app; its life ends with the app's plus `removalDelay`.
enum HyperkeyGuardian {
    static let flag = "--hyperkey-guardian"
    /// How long after the app's exit the guardian checks for another instance (a relaunch, `scripts/run.sh`).
    static let removalDelay: TimeInterval = 2
    /// Written by the app to the guardian's stdin: exit without touching the mapping.
    static let dismissByte = UInt8(ascii: "q")
    /// Removal attempts after the app exits, `retryPause` apart.
    static let removalAttempts = 3
    static let retryPause: TimeInterval = 1

    /// How the skey executable was started. Pure.
    enum Launch: Equatable {
        /// The menu bar app.
        case app
        /// A crash guardian for the app with this pid.
        case guardian(parent: pid_t)
        /// `--hyperkey-guardian` with a missing or bad pid: print this and exit.
        case invalid(String)
    }

    /// `CommandLine.arguments` (program name first). Only exactly `skey --hyperkey-guardian <pid>` is a guardian.
    static func launch(arguments: [String]) -> Launch {
        guard arguments.count >= 2, arguments[1] == flag else { return .app }
        guard arguments.count == 3, let pid = pid_t(arguments[2]), pid > 1 else {
            return .invalid("usage: skey \(flag) <parent pid>")
        }
        return .guardian(parent: pid)
    }

    /// The guardian's arguments (without the program name). Pure.
    static func arguments(parent: pid_t) -> [String] {
        [flag, String(parent)]
    }

    /// What the guardian did once the app was gone.
    enum Cleanup: Equatable {
        /// skey's entry is gone (removed, or it was not there) and the ownership record is cleared.
        case removed
        /// Another main skey instance runs: it owns the mapping now.
        case otherInstanceRunning
        /// No record of skey installing the entry in this boot: the mapping is not skey's to touch.
        case notOwned
        /// The mapping could not be read or written.
        case removalFailed
    }

    /// The decision after the app's exit and `removalDelay`, with the system calls passed in (tests use fakes).
    /// Another instance is looked for again before every attempt; `pause` runs between attempts.
    static func cleanUp(isMainInstanceRunning: () -> Bool, ownership: RemapOwnership, uninstall: () -> Bool,
                        attempts: Int = removalAttempts, pause: () -> Void = {}) -> Cleanup {
        for attempt in 0..<max(1, attempts) {
            if attempt > 0 { pause() }
            if isMainInstanceRunning() { return .otherInstanceRunning }
            guard ownership.isOwned else { return .notOwned }
            if uninstall() {
                ownership.clear()
                return .removed
            }
        }
        return .removalFailed
    }

    /// The guardian process. Never returns. Foundation and Dispatch only.
    static func run(parent: pid_t) -> Never {
        ignoreTerminationSignals()
        let queue = DispatchQueue(label: "dev.skey.hyperkey-guardian")
        var checking = false // queue-confined

        func parentGone(_ how: String) {
            guard !checking else { return }
            checking = true
            Log.input.info("Hyperkey guardian: skey (pid \(parent)) \(how, privacy: .public); checking the Caps Lock remap in \(Int(removalDelay)) s")
            queue.asyncAfter(deadline: .now() + removalDelay) {
                let result = cleanUp(
                    isMainInstanceRunning: { InstanceLock.isHeld(at: InstanceLock.instanceURL) },
                    ownership: .standard,
                    uninstall: { HyperkeyRemapper.uninstall() },
                    pause: { Thread.sleep(forTimeInterval: retryPause) }
                )
                switch result {
                case .removed:
                    Log.input.notice("Hyperkey guardian: skey ended without removing its Caps Lock remap; removed it")
                case .otherInstanceRunning:
                    Log.input.info("Hyperkey guardian: another skey is running; leaving the Caps Lock remap to it")
                case .notOwned:
                    Log.input.info("Hyperkey guardian: no Caps Lock remap of skey's to remove")
                case .removalFailed:
                    Log.input.error("Hyperkey guardian: could not remove the Caps Lock remap (a restart clears it)")
                }
                // The record was cleared through cfprefsd; make sure it is written before the process ends.
                UserDefaults.standard.synchronize()
                exit(0)
            }
        }

        let exitSource = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { parentGone("exited") }
        exitSource.resume()

        // stdin is a pipe from the app: the dismiss byte ends the guardian. End of file (the app closed it, or the
        // app is gone) only stops reading; the process source reports the app's exit.
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: queue)
        input.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 64)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count > 0 {
                if buffer[..<count].contains(dismissByte) {
                    Log.input.debug("Hyperkey guardian: dismissed by skey")
                    exit(0)
                }
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                input.cancel()
            }
        }
        input.resume()

        // The app may be gone already (this process was then handed to launchd).
        queue.async {
            if getppid() != parent || (kill(parent, 0) != 0 && errno == ESRCH) {
                parentGone("was already gone")
            }
        }
        Log.input.debug("Hyperkey guardian started for skey (pid \(parent))")
        withExtendedLifetime((exitSource, input)) {
            dispatchMain()
        }
    }

    /// Catches SIGTERM, SIGINT and SIGHUP with a handler that does nothing. A caught signal (unlike an ignored one)
    /// is reset to its default action in the hidutil processes the guardian starts.
    private static func ignoreTerminationSignals() {
        for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = { _ in }
            action.sa_flags = SA_RESTART
            sigemptyset(&action.sa_mask)
            sigaction(signalNumber, &action, nil)
        }
    }
}

/// The app's side of the crash guardian: starts at most one `HyperkeyGuardian` process and dismisses it.
@MainActor
final class GuardianProcess {
    private var process: Process?
    /// Write end of the guardian's stdin.
    private var input: FileHandle?
    private var lastRestart: Date?
    /// `start()` was called and `dismiss()` not since: a guardian that ends on its own is started again.
    private var wanted = false
    private var restartPending = false
    nonisolated static let restartInterval: TimeInterval = 10

    /// Whether a guardian started by this object still runs.
    var isRunning: Bool { process?.isRunning == true }

    /// Starts the guardian unless one runs already (logged when it cannot start).
    func start() {
        wanted = true
        if isRunning { return }
        closeInput()
        process = nil
        guard let executable = Bundle.main.executableURL else {
            Log.input.error("Hyperkey guardian not started: the skey executable path is unknown")
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = HyperkeyGuardian.arguments(parent: getpid())
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        // A write after the guardian ended must fail with EPIPE, not kill skey with SIGPIPE; and other children
        // (hidutil) must not inherit the write end, or the guardian would never see the end of its stdin.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = fcntl(writer.fileDescriptor, F_SETFD, FD_CLOEXEC)
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.ended(ended) }
            }
        }
        do {
            try process.run()
        } catch {
            Log.input.error("Hyperkey guardian not started: \(error.localizedDescription, privacy: .public)")
            try? writer.close()
            return
        }
        self.process = process
        input = writer
        Log.input.info("Hyperkey crash guardian started (pid \(process.processIdentifier))")
    }

    /// Ends the guardian without letting it touch the mapping (after a clean uninstall). No-op when none runs.
    func dismiss() {
        wanted = false
        guard process != nil else { return }
        if let input {
            var byte = HyperkeyGuardian.dismissByte
            _ = write(input.fileDescriptor, &byte, 1)
        }
        closeInput()
        process = nil
        Log.input.debug("Hyperkey crash guardian dismissed")
    }

    /// A guardian that ends on its own (it was killed) is started again while one is wanted, at most once per
    /// `restartInterval`: a second end soon after the first delays the restart instead of leaving skey unguarded.
    private func ended(_ ended: Process) {
        guard ended === process else { return }
        closeInput()
        process = nil
        let delay = Self.restartDelay(lastRestart: lastRestart, now: Date())
        Log.input.error("Hyperkey crash guardian ended unexpectedly (status \(ended.terminationStatus)); starting it again in \(Int(delay.rounded(.up))) s")
        guard !restartPending else { return }
        restartPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restartPending = false
                guard self.wanted, !self.isRunning else { return }
                self.lastRestart = Date()
                self.start()
            }
        }
    }

    /// How long to wait before starting again a guardian that ended on its own: at once, or until `interval` has
    /// passed since the last restart. Pure.
    nonisolated static func restartDelay(lastRestart: Date?, now: Date,
                                         interval: TimeInterval = restartInterval) -> TimeInterval {
        guard let lastRestart else { return 0 }
        return min(interval, max(0, interval - now.timeIntervalSince(lastRestart)))
    }

    private func closeInput() {
        try? input?.close()
        input = nil
    }
}
