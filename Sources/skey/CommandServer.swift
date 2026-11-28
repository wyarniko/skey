import Foundation
import SkeyCore

/// Receives `SkeyCommand`s from `skeyctl` (docs/ARCHITECTURE.md, "Commands: URL scheme and skeyctl").
///
/// Observes the distributed notification `SkeyCommand.commandNotification` with `.deliverImmediately` (skey is an
/// accessory app that is almost never active, and NSApplication suspends delivery to inactive apps otherwise),
/// parses `userInfo[commandKey]` with `SkeyCommand.parse(arguments:)` and hands the command to `execute` on the main
/// thread, exactly like the URL handler. `status`, and any command that carries a `requestID`, are answered with
/// `SkeyCommand.statusNotification` (`SkeyStatus.userInfo` plus that `requestID`). Any other command is acknowledged
/// before it runs (`Request.steps`), so a slow one (the first settings window) never exceeds skeyctl's 1 s wait and
/// looks like a failure; skeyctl only reads the fields of the `status` reply.
///
/// While it listens it holds the commands lock (`InstanceLock.commandsURL`): skeyctl waits for it when skey is still
/// launching, so a command sent then is not lost.
///
/// Any local process can post these notifications, like it can open `skey://` URLs; the commands themselves never
/// change settings beyond the master switch.
@MainActor
final class CommandServer: NSObject {
    /// One received command. Pure parsing of the notification's `userInfo`.
    struct Request: Equatable {
        /// Longer `command` strings are rejected (no command is anywhere near this long).
        static let maxCommandLength = 256
        /// Longer request IDs are dropped (skeyctl sends a UUID).
        static let maxRequestIDLength = 128

        var command: SkeyCommand
        var requestID: String?

        /// nil when `userInfo[commandKey]` is missing, not a string, too long or not a command.
        /// The text is split on whitespace like a command line.
        init?(userInfo: [AnyHashable: Any]?) {
            guard let text = userInfo?[SkeyCommand.commandKey] as? String,
                  text.count <= Self.maxCommandLength else { return nil }
            let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !words.isEmpty, let command = SkeyCommand.parse(arguments: words) else { return nil }
            self.command = command
            if let id = userInfo?[SkeyCommand.requestIDKey] as? String, !id.isEmpty, id.count <= Self.maxRequestIDLength {
                requestID = id
            } else {
                requestID = nil
            }
        }

        init(command: SkeyCommand, requestID: String?) {
            self.command = command
            self.requestID = requestID
        }

        /// Whether the app answers this request with a status notification.
        var wantsReply: Bool {
            command == .status || requestID != nil
        }

        /// What handling this request does, in order. Pure.
        enum Step: Equatable {
            /// Post the status reply.
            case reply
            /// Run the command (`execute`).
            case execute
        }

        /// `status`: reply only. Other commands: acknowledge first (when a reply is wanted), then run.
        var steps: [Step] {
            if command == .status { return [.reply] }
            return wantsReply ? [.reply, .execute] : [.execute]
        }
    }

    /// The reply's `userInfo`: the status fields plus `requestID` when there is one. Pure.
    nonisolated static func replyUserInfo(status: SkeyStatus, requestID: String?) -> [String: Any] {
        var info = status.userInfo
        if let requestID { info[SkeyCommand.requestIDKey] = requestID }
        return info
    }

    /// Runs a command (main thread). Set by the app delegate.
    var execute: (SkeyCommand) -> Void = { _ in }
    /// The current status for a reply (read before a non-status command runs).
    var status: () -> SkeyStatus = {
        SkeyStatus(enabled: true, activeMode: nil, accessibilityTrusted: false, version: SkeyAppInfo.version)
    }

    private var isObserving = false
    private var listeningLock: InstanceLock?

    func start() {
        guard !isObserving else { return }
        isObserving = true
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(commandReceived(_:)),
            name: Notification.Name(SkeyCommand.commandNotification),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        // After the observer is in place: skeyctl posts as soon as it sees the lock.
        listeningLock = InstanceLock.acquireShared(at: InstanceLock.commandsURL)
        Log.general.info("Command server listening for \(SkeyCommand.commandNotification, privacy: .public)")
    }

    func stop() {
        guard isObserving else { return }
        isObserving = false
        listeningLock?.release()
        listeningLock = nil
        DistributedNotificationCenter.default().removeObserver(
            self, name: Notification.Name(SkeyCommand.commandNotification), object: nil
        )
    }

    // MARK: - Receiving

    @objc private func commandReceived(_ notification: Notification) {
        // Delivered on the run loop of the thread that registered (main); stay defensive anyway.
        let userInfo = notification.userInfo
        guard Thread.isMainThread else {
            nonisolated(unsafe) let info = userInfo
            DispatchQueue.main.async { [weak self] in self?.handle(userInfo: info) }
            return
        }
        handle(userInfo: userInfo)
    }

    private func handle(userInfo: [AnyHashable: Any]?) {
        guard isObserving else { return }
        guard let request = Request(userInfo: userInfo) else {
            let raw = (userInfo?[SkeyCommand.commandKey] as? String).map { String($0.prefix(80)) } ?? "<none>"
            Log.general.error("Ignored an unknown skeyctl command: \(raw, privacy: .public)")
            return
        }
        // `execute` logs the command; status requests (scripts may poll) are not logged.
        for step in request.steps {
            switch step {
            case .reply: reply(to: request)
            case .execute: execute(request.command)
            }
        }
    }

    private func reply(to request: Request) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(SkeyCommand.statusNotification),
            object: nil,
            userInfo: Self.replyUserInfo(status: status(), requestID: request.requestID),
            deliverImmediately: true
        )
    }
}
