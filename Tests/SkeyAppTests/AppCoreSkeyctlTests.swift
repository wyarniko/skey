import Foundation
import Testing
import SkeyCore
@testable import skeyctl

/// skeyctl's argument handling and output. Commands are parsed by `SkeyCommand.parse(arguments:)`; these tests
/// compare against what it returns, so they only pin skeyctl's own rules (options, help, exit policy).
@Suite("skeyctl")
struct AppCoreSkeyctlTests {
    private static let status = SkeyCommand.parse(arguments: ["status"])
    private static let gridOn = SkeyCommand.parse(arguments: ["grid", "on"])

    // MARK: - Invocation

    @Test func helpFlagsWinAnywhere() {
        #expect(Invocation(arguments: ["--help"]) == .help)
        #expect(Invocation(arguments: ["-h"]) == .help)
        #expect(Invocation(arguments: ["grid", "--help"]) == .help)
        #expect(Invocation(arguments: ["--HELP"]) == .help)
        #expect(Invocation(arguments: ["help"]) == .help)
    }

    @Test func versionFlag() {
        #expect(Invocation(arguments: ["--version"]) == .version)
        #expect(Invocation(arguments: ["status", "--version"]) == .version)
    }

    @Test func missingCommandIsAUsageError() {
        #expect(Invocation(arguments: []) == .usageError("missing command"))
        #expect(Invocation(arguments: ["--json"]) == .usageError("missing command"))
        #expect(Invocation(arguments: ["", "  "]) == .usageError("missing command"))
    }

    @Test func unknownOptionIsAUsageError() {
        #expect(Invocation(arguments: ["--frobnicate", "status"]) == .usageError("unknown option '--frobnicate'"))
        #expect(Invocation(arguments: ["-x"]) == .usageError("unknown option '-x'"))
    }

    @Test func unknownCommandIsAUsageError() {
        #expect(Invocation(arguments: ["frobnicate"]) == .usageError("unknown command 'frobnicate'"))
        #expect(Invocation(arguments: ["grid", "sideways"]) == .usageError("unknown command 'grid sideways'"))
    }

    @Test func commandsAreSentWithTheJSONFlag() throws {
        let status = try #require(Self.status)
        #expect(status == .status)
        #expect(Invocation(arguments: ["status"]) == .send(status, json: false))
        #expect(Invocation(arguments: ["--json", "status"]) == .send(status, json: true))
        #expect(Invocation(arguments: ["status", "--json"]) == .send(status, json: true))
        let gridOn = try #require(Self.gridOn)
        #expect(Invocation(arguments: ["grid", "on"]) == .send(gridOn, json: false))
    }

    @Test func doubleDashEndsOptions() throws {
        let status = try #require(Self.status)
        #expect(Invocation(arguments: ["--json", "--", "status"]) == .send(status, json: true))
        #expect(Invocation(arguments: ["--", "--help"]) == .usageError("unknown command '--help'"))
    }

    // MARK: - Not running

    @Test func notRunningPolicy() {
        #expect(NotRunningPolicy(.status) == .reportNotRunning)
        for action in HotkeyAction.allCases {
            #expect(NotRunningPolicy(.mode(action, .toggle)) == .launch)
            #expect(NotRunningPolicy(.mode(action, .on)) == .launch)
            #expect(NotRunningPolicy(.mode(action, .off)) == .nothingToDo)
        }
        #expect(NotRunningPolicy(.setEnabled(nil)) == .launch)
        #expect(NotRunningPolicy(.setEnabled(true)) == .launch)
        #expect(NotRunningPolicy(.setEnabled(false)) == .launch)
        #expect(NotRunningPolicy(.settings) == .launch)
        #expect(NotRunningPolicy(.exitMode) == .nothingToDo)
        #expect(NotRunningPolicy(.reloadConfig) == .nothingToDo)
    }

    @Test func exitCodes() {
        #expect(ExitCode.success.rawValue == 0)
        #expect(ExitCode.failure.rawValue == 1)
        #expect(ExitCode.usage.rawValue == 2)
        #expect(ExitCode.notRunning.rawValue == 3)
    }

    // MARK: - Output

    @Test func statusText() {
        let idle = SkeyStatus(enabled: true, activeMode: nil, accessibilityTrusted: true, version: "0.2.0")
        #expect(Output.statusText(idle) == "enabled: yes\nmode: none\naccessibility: granted\nversion: 0.2.0")
        let grid = SkeyStatus(enabled: false, activeMode: "grid", accessibilityTrusted: false, version: "0.2.0")
        #expect(Output.statusText(grid) == "enabled: no\nmode: grid\naccessibility: missing\nversion: 0.2.0")
    }

    @Test func statusJSON() throws {
        let grid = SkeyStatus(enabled: true, activeMode: "grid", accessibilityTrusted: false, version: "0.2.0")
        #expect(Output.statusJSON(grid)
            == #"{"accessibility":"missing","enabled":true,"mode":"grid","running":true,"version":"0.2.0"}"#)
        let idle = SkeyStatus(enabled: false, activeMode: nil, accessibilityTrusted: true, version: "0.2.0")
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(Output.statusJSON(idle).utf8)) as? [String: Any]
        )
        #expect(object["mode"] is NSNull)
        #expect(object["enabled"] as? Bool == false)
        #expect(object["accessibility"] as? String == "granted")
        #expect(Output.notRunningJSON == #"{"running":false}"#)
        #expect(Output.notRunning == "skey is not running")
    }

    @Test func helpAddsOptionsOnlyWhenMissing() {
        let plain = Output.help(usage: "usage: skeyctl <command>\n")
        #expect(plain.hasPrefix("usage: skeyctl <command>\n\nOptions:"))
        #expect(plain.contains("--json"))
        #expect(plain.contains("--version"))

        let complete = "usage: skeyctl [--json] <command>"
        #expect(Output.help(usage: complete) == complete)

        #expect(Output.help(usage: "").hasPrefix("usage: skeyctl"))
    }

    // MARK: - Waiting for a launching app

    /// A fake clock and app state for `AppLink.waitWhileStarting`.
    private final class Launch {
        var states: [AppLink.AppState]
        var now = Date(timeIntervalSince1970: 0)
        private(set) var polls = 0

        init(_ states: [AppLink.AppState]) {
            self.states = states
        }

        func wait(timeout: TimeInterval) -> AppLink.AppState {
            AppLink.waitWhileStarting(
                timeout: timeout, interval: 0.25, // exact in binary: no rounding in the fake clock
                state: {
                    self.polls += 1
                    return self.states.count > 1 ? self.states.removeFirst() : self.states[0]
                },
                sleep: { self.now = self.now.addingTimeInterval($0) },
                now: { self.now }
            )
        }
    }

    @Test func waitsForTheCommandServerOfALaunchingApp() {
        // app-commands#4: a command right after launch waits for the listener instead of being lost.
        let launch = Launch([.starting, .starting, .starting, .listening])
        #expect(launch.wait(timeout: 15) == .listening)
        #expect(launch.polls == 4)
    }

    @Test func doesNotWaitForAListeningOrAbsentApp() {
        let listening = Launch([.listening])
        #expect(listening.wait(timeout: 15) == .listening)
        #expect(listening.polls == 1)
        let absent = Launch([.notRunning])
        #expect(absent.wait(timeout: 15) == .notRunning)
        #expect(absent.polls == 1)
        // An app that quits while we wait is not running.
        let quitting = Launch([.starting, .notRunning])
        #expect(quitting.wait(timeout: 15) == .notRunning)
    }

    @Test func givesUpWaitingAfterTheTimeout() {
        let stuck = Launch([.starting])
        #expect(stuck.wait(timeout: 1) == .starting)
        #expect(stuck.polls == 5) // every 0.25 s for 1 s, plus the first look
    }

    // MARK: - Enclosing app

    @Test func appBundleURL() {
        let inside = URL(fileURLWithPath: "/Applications/skey.app/Contents/MacOS/skeyctl")
        #expect(AppLink.appBundleURL(containing: inside)?.path == "/Applications/skey.app")
        let spaced = URL(fileURLWithPath: "/Users/me/My Apps/build/skey.app/Contents/MacOS/skeyctl")
        #expect(AppLink.appBundleURL(containing: spaced)?.path == "/Users/me/My Apps/build/skey.app")
        #expect(AppLink.appBundleURL(containing: URL(fileURLWithPath: "/usr/local/bin/skeyctl")) == nil)
        #expect(AppLink.appBundleURL(containing: URL(fileURLWithPath: "/x/skey/Contents/MacOS/skeyctl")) == nil)
        #expect(AppLink.appBundleURL(containing: URL(fileURLWithPath: "/x/skey.app/Contents/Tools/skeyctl")) == nil)
    }
}
