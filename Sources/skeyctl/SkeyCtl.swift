import Foundation
import SkeyCore

/// One skeyctl run. Behavior in docs/ARCHITECTURE.md ("Commands: URL scheme and skeyctl"):
/// - skey running (its locks, `AppLink.appState()`): while it is still launching, wait up to `launchTimeout` for its
///   command server; then post `SkeyCommand.commandNotification` with a request ID and wait up to `replyTimeout`
///   for the app's status reply (`status` prints it; other commands only use it as the acknowledgement, which the
///   app sends before running them). No reply: exit 1.
/// - skey not running: `status` prints "skey is not running" (exit 3); commands that need the app open their
///   `skey://` URL without activating, which launches skey; closing a mode and reloading have nothing to do.
enum SkeyCtl {
    /// Version printed by `--version` when skeyctl does not run from inside skey.app (a copy, not a link).
    static let builtInVersion = "0.2.0"
    static let replyTimeout: TimeInterval = 1
    static let launchTimeout: TimeInterval = 15

    static func run(arguments: [String]) -> ExitCode {
        switch Invocation(arguments: arguments) {
        case .help:
            print(Output.help())
            return .success
        case .version:
            print(AppLink.enclosingAppVersion() ?? builtInVersion)
            return .success
        case .usageError(let message):
            printError("skeyctl: \(message)")
            printError(Output.help())
            return .usage
        case .send(let command, let json):
            return send(command, json: json)
        }
    }

    private static func send(_ command: SkeyCommand, json: Bool) -> ExitCode {
        // Still `.starting` after the wait (a command server that could not take its lock): post anyway, the
        // reply tells whether it listens.
        guard AppLink.waitWhileStarting(timeout: launchTimeout) != .notRunning else {
            switch NotRunningPolicy(command) {
            case .reportNotRunning:
                print(json ? Output.notRunningJSON : Output.notRunning)
                return .notRunning
            case .nothingToDo:
                printError("skeyctl: skey is not running; nothing to do")
                return .success
            case .launch:
                return launch(command)
            }
        }

        switch AppLink.request(command, timeout: replyTimeout) {
        case .reply(let status):
            if command == .status {
                print(json ? Output.statusJSON(status) : Output.statusText(status))
            }
            return .success
        case .unreadableReply:
            // The command was delivered (the reply carries our request ID); only `status` needs its contents.
            guard command == .status else { return .success }
            printError("skeyctl: skey sent a status reply this version cannot read")
            return .failure
        case .noReply:
            printError("skeyctl: skey did not answer within \(Int(replyTimeout)) s")
            return .failure
        }
    }

    private static func launch(_ command: SkeyCommand) -> ExitCode {
        let url = command.url
        switch AppLink.open(url, timeout: launchTimeout) {
        case .success:
            return .success
        case .failure(let error):
            printError("skeyctl: could not open \(url.absoluteString): \(error.message)")
            return .failure
        }
    }

    static func printError(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
