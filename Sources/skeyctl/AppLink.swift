import AppKit
import Foundation
import SkeyCore

/// skeyctl's side of the channel to the app: running check, distributed notifications, launching by URL.
enum AppLink {
    static let bundleID = "dev.skey.app"

    // MARK: - Running app

    /// Where skey is, from its locks (`AppLock`).
    enum AppState: Equatable {
        /// The command server listens: commands can be posted.
        case listening
        /// skey runs but does not listen: it is still launching (or already quitting).
        case starting
        /// No main skey instance runs for this user (the Hyperkey crash guardian does not count).
        case notRunning
    }

    /// The current state. skeyctl itself and the crash guardian hold no lock, so they are never counted.
    static func appState() -> AppState {
        if AppLock.isHeld(at: AppLock.commandsURL) { return .listening }
        if AppLock.isHeld(at: AppLock.instanceURL) { return .starting }
        return .notRunning
    }

    /// Polls `state` every `interval` while it is `.starting`, at most until `timeout` passed; returns the last state
    /// (`.starting` after the timeout). A command sent right after skey was launched waits for its command server
    /// instead of being posted before anyone listens (distributed notifications are not queued).
    static func waitWhileStarting(timeout: TimeInterval, interval: TimeInterval = 0.05,
                                  state: () -> AppState = appState,
                                  sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                                  now: () -> Date = { Date() }) -> AppState {
        let deadline = now().addingTimeInterval(timeout)
        while true {
            let current = state()
            guard current == .starting, now() < deadline else { return current }
            sleep(interval)
        }
    }

    // MARK: - Notifications

    /// Posts `SkeyCommand.commandNotification` (delivered immediately, also to the inactive accessory app).
    static func post(_ command: SkeyCommand, requestID: String?) {
        var userInfo: [String: Any] = [SkeyCommand.commandKey: command.argument]
        if let requestID { userInfo[SkeyCommand.requestIDKey] = requestID }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(SkeyCommand.commandNotification),
            object: nil,
            userInfo: userInfo,
            deliverImmediately: true
        )
    }

    enum StatusResult: Equatable {
        case reply(SkeyStatus)
        /// A reply with our request ID arrived but `SkeyStatus(userInfo:)` could not read it.
        case unreadableReply
        case noReply
    }

    /// Sends `command` with a fresh request ID and waits (running the main run loop) for the status reply that
    /// carries it. The app answers every command that has a request ID as soon as it receives it, before running it
    /// (`status` after reading the state), so the reply confirms delivery (a process that exits right after posting
    /// can lose the notification).
    static func request(_ command: SkeyCommand, timeout: TimeInterval) -> StatusResult {
        let waiter = StatusWaiter(requestID: UUID().uuidString)
        let center = DistributedNotificationCenter.default()
        // Observe before posting so a fast reply is not missed.
        center.addObserver(waiter, selector: #selector(StatusWaiter.received(_:)),
                           name: Notification.Name(SkeyCommand.statusNotification), object: nil,
                           suspensionBehavior: .deliverImmediately)
        defer { center.removeObserver(waiter) }

        post(command, requestID: waiter.requestID)
        spinMainRunLoop(until: Date().addingTimeInterval(timeout)) { waiter.result != nil }
        return waiter.result ?? .noReply
    }

    // MARK: - Launching

    struct LaunchError: Error, Equatable {
        var message: String
    }

    /// Opens `url` in skey without activating it (launching skey if needed) and waits for LaunchServices to
    /// confirm. Prefers the skey.app that contains this skeyctl, then the app registered for the bundle id, then
    /// whatever handles the `skey` scheme.
    static func open(_ url: URL, timeout: TimeInterval) -> Result<Void, LaunchError> {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false

        let completion = LaunchCompletion()
        let workspace = NSWorkspace.shared
        if let appURL = enclosingAppURL() ?? workspace.urlForApplication(withBundleIdentifier: bundleID) {
            workspace.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
                completion.finish(error)
            }
        } else if workspace.urlForApplication(toOpen: url) != nil {
            workspace.open(url, configuration: configuration) { _, error in
                completion.finish(error)
            }
        } else {
            return .failure(LaunchError(message: "skey.app was not found (open it once, or keep skeyctl inside it)"))
        }

        spinMainRunLoop(until: Date().addingTimeInterval(timeout)) { completion.isFinished }
        guard completion.isFinished else {
            return .failure(LaunchError(message: "skey did not start within \(Int(timeout)) s"))
        }
        if let error = completion.error {
            return .failure(LaunchError(message: error.localizedDescription))
        }
        return .success(())
    }

    // MARK: - Enclosing app

    /// skey.app when this skeyctl runs from its `Contents/MacOS` (directly or through a symbolic link such as
    /// `/usr/local/bin/skeyctl`) and that bundle is skey; nil otherwise.
    static func enclosingAppURL() -> URL? {
        guard let executable = Bundle.main.executableURL
                ?? CommandLine.arguments.first.map({ URL(fileURLWithPath: $0) }),
              let appURL = appBundleURL(containing: executable.resolvingSymlinksInPath()),
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID else { return nil }
        return appURL
    }

    /// `CFBundleShortVersionString` of the enclosing skey.app.
    static func enclosingAppVersion() -> String? {
        guard let appURL = enclosingAppURL(),
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else { return nil }
        return version
    }

    /// `/x/skey.app` for `/x/skey.app/Contents/MacOS/<tool>`; nil for any other layout. Pure.
    static func appBundleURL(containing executable: URL) -> URL? {
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              app.pathExtension.lowercased() == "app" else { return nil }
        return app
    }

    // MARK: - Run loop

    /// Runs the main run loop (distributed notifications and LaunchServices callbacks are delivered through it)
    /// until `done()` or `deadline`.
    private static func spinMainRunLoop(until deadline: Date, done: () -> Bool) {
        while !done() {
            let now = Date()
            guard now < deadline else { return }
            let slice = min(deadline, now.addingTimeInterval(0.05))
            if !RunLoop.current.run(mode: .default, before: slice) {
                // No input sources yet: do not spin.
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }
}

/// Receives `SkeyCommand.statusNotification` and keeps the reply that carries our request ID.
private final class StatusWaiter: NSObject {
    let requestID: String
    private(set) var result: AppLink.StatusResult?

    init(requestID: String) {
        self.requestID = requestID
    }

    @objc func received(_ notification: Notification) {
        guard result == nil,
              let userInfo = notification.userInfo,
              userInfo[SkeyCommand.requestIDKey] as? String == requestID else { return }
        result = SkeyStatus(userInfo: userInfo).map(AppLink.StatusResult.reply) ?? .unreadableReply
    }
}

/// The NSWorkspace completion runs on a background queue; the main thread polls it.
private final class LaunchCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var storedError: Error?

    func finish(_ error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        storedError = error
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }
}
