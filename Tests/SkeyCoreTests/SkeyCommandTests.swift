import Foundation
import Testing
@testable import SkeyCore

private func url(_ string: String) -> SkeyCommand? {
    guard let u = URL(string: string) else {
        Issue.record("not a URL: \(string)")
        return nil
    }
    return SkeyCommand.parse(url: u)
}

private func args(_ words: String...) -> SkeyCommand? {
    SkeyCommand.parse(arguments: words)
}

/// Every command there is.
private let allCommands: [SkeyCommand] =
    HotkeyAction.allCases.flatMap { action in SkeyCommand.ModeSwitch.allCases.map { SkeyCommand.mode(action, $0) } }
    + [.exitMode, .setEnabled(nil), .setEnabled(true), .setEnabled(false), .settings, .reloadConfig, .status]

@Suite("Commands")
struct SkeyCommandTests {
    @Test func modeURLs() {
        #expect(url("skey://hints") == .mode(.hints, .toggle))
        #expect(url("skey://scroll") == .mode(.scroll, .toggle))
        #expect(url("skey://grid") == .mode(.grid, .toggle))
        #expect(url("skey://free") == .mode(.free, .toggle))
        #expect(url("skey://search") == .mode(.search, .toggle))
        #expect(url("skey://windows") == .mode(.windows, .toggle))
        #expect(url("skey://hints/on") == .mode(.hints, .on))
        #expect(url("skey://grid/off") == .mode(.grid, .off))
        #expect(url("skey://free/toggle") == .mode(.free, .toggle))
    }

    @Test func otherURLs() {
        #expect(url("skey://exit") == .exitMode)
        #expect(url("skey://toggle") == .setEnabled(nil))
        #expect(url("skey://toggle-enabled") == .setEnabled(nil))
        #expect(url("skey://enable") == .setEnabled(true))
        #expect(url("skey://disable") == .setEnabled(false))
        #expect(url("skey://settings") == .settings)
        #expect(url("skey://reload") == .reloadConfig)
    }

    @Test func urlSpellings() {
        #expect(url("skey:hints") == .mode(.hints, .toggle))
        #expect(url("skey:///hints") == .mode(.hints, .toggle))
        #expect(url("skey:grid/on") == .mode(.grid, .on))
        #expect(url("skey://grid/on/") == .mode(.grid, .on))
        #expect(url("skey://grid//on") == .mode(.grid, .on))
        #expect(url("skey://grid/on?source=raycast") == .mode(.grid, .on))
        #expect(url("skey://grid#x") == .mode(.grid, .toggle))
        #expect(url("skey://grid%20on") == .mode(.grid, .on))
    }

    @Test func caseInsensitive() {
        #expect(url("SKEY://HINTS") == .mode(.hints, .toggle))
        #expect(url("Skey://Grid/On") == .mode(.grid, .on))
        #expect(url("skey://Toggle-Enabled") == .setEnabled(nil))
        #expect(args("GRID", "OFF") == .mode(.grid, .off))
        #expect(args("Reload") == .reloadConfig)
    }

    @Test func badURLs() {
        #expect(url("skey://") == nil)
        #expect(url("skey:") == nil)
        #expect(url("skey://bogus") == nil)
        #expect(url("skey://grid/maybe") == nil)
        #expect(url("skey://grid/on/now") == nil)
        #expect(url("skey://exit/now") == nil)
        #expect(url("skey://on") == nil)
        #expect(url("http://grid") == nil)
        #expect(url("skeys://grid") == nil)
        #expect(url("file:///hints") == nil)
        // A URL cannot receive the status reply.
        #expect(url("skey://status") == nil)
    }

    @Test func arguments() {
        #expect(args("hints") == .mode(.hints, .toggle))
        #expect(args("windows", "on") == .mode(.windows, .on))
        #expect(args("search", "toggle") == .mode(.search, .toggle))
        #expect(args("exit") == .exitMode)
        #expect(args("toggle") == .setEnabled(nil))
        #expect(args("toggle-enabled") == .setEnabled(nil))
        #expect(args("enable") == .setEnabled(true))
        #expect(args("disable") == .setEnabled(false))
        #expect(args("settings") == .settings)
        #expect(args("reload") == .reloadConfig)
        #expect(args("status") == .status)
        // One argument with spaces (the command server splits the received string on spaces).
        #expect(args("grid on") == .mode(.grid, .on))
        #expect(args("  grid   off ") == .mode(.grid, .off))
    }

    @Test func aliases() {
        #expect(args("hint") == .mode(.hints, .toggle))
        #expect(args("window", "off") == .mode(.windows, .off))
        #expect(args("preferences") == .settings)
        #expect(url("skey://hint/on") == .mode(.hints, .on))
    }

    @Test func badArguments() {
        #expect(SkeyCommand.parse(arguments: []) == nil)
        #expect(args("") == nil)
        #expect(args("bogus") == nil)
        #expect(args("on") == nil)
        #expect(args("grid", "maybe") == nil)
        #expect(args("grid", "on", "now") == nil)
        #expect(args("exit", "now") == nil)
        #expect(args("toggle", "on") == nil)
        #expect(args("status", "--json") == nil)   // flags belong to skeyctl
        #expect(args("--help") == nil)
    }

    @Test func canonicalArguments() {
        #expect(SkeyCommand.mode(.grid, .on).argument == "grid on")
        #expect(SkeyCommand.mode(.grid, .off).argument == "grid off")
        #expect(SkeyCommand.mode(.hints, .toggle).argument == "hints")
        #expect(SkeyCommand.exitMode.argument == "exit")
        #expect(SkeyCommand.setEnabled(nil).argument == "toggle")
        #expect(SkeyCommand.setEnabled(true).argument == "enable")
        #expect(SkeyCommand.setEnabled(false).argument == "disable")
        #expect(SkeyCommand.settings.argument == "settings")
        #expect(SkeyCommand.reloadConfig.argument == "reload")
        #expect(SkeyCommand.status.argument == "status")
        #expect(SkeyCommand.mode(.windows, .on).url.absoluteString == "skey://windows/on")
        #expect(SkeyCommand.setEnabled(nil).url.absoluteString == "skey://toggle")
    }

    @Test func everyCommandRoundTrips() {
        #expect(allCommands.count == 6 * 3 + 7)
        for command in allCommands {
            let words = command.argument.split(separator: " ").map(String.init)
            #expect(SkeyCommand.parse(arguments: words) == command, "\(command)")
            #expect(SkeyCommand.parse(arguments: [command.argument]) == command, "\(command)")
            if command == .status {
                #expect(SkeyCommand.parse(url: command.url) == nil)
            } else {
                #expect(SkeyCommand.parse(url: command.url) == command, "\(command.url)")
            }
        }
    }

    @Test func usageListsEveryCommand() {
        let usage = SkeyCommand.usage
        for action in HotkeyAction.allCases { #expect(usage.contains(action.rawValue)) }
        for word in ["on", "off", "toggle", "exit", "toggle-enabled", "enable", "disable", "settings", "reload",
                     "status", "--json", "--help", "--version", "skey://"] {
            #expect(usage.contains(word), "\(word)")
        }
    }

    @Test func notificationNames() {
        #expect(SkeyCommand.commandNotification == "dev.skey.command")
        #expect(SkeyCommand.statusNotification == "dev.skey.status")
        #expect(SkeyCommand.commandKey == "command")
        #expect(SkeyCommand.requestIDKey == "requestID")
    }
}

@Suite("Status reply")
struct SkeyStatusTests {
    @Test func roundTrip() {
        for status in [SkeyStatus(enabled: true, activeMode: "grid", accessibilityTrusted: true, version: "0.2.0"),
                       SkeyStatus(enabled: false, activeMode: nil, accessibilityTrusted: false, version: "0.2.0")] {
            let info = status.userInfo
            #expect(SkeyStatus(userInfo: info) == status)
            // Like a distributed notification: through an NSDictionary with an extra request ID.
            var withID = info
            withID[SkeyCommand.requestIDKey] = "42"
            let bridged = NSDictionary(dictionary: withID) as! [AnyHashable: Any]
            #expect(SkeyStatus(userInfo: bridged) == status)
        }
    }

    @Test func userInfoIsPropertyListSafe() throws {
        let status = SkeyStatus(enabled: true, activeMode: "search", accessibilityTrusted: false, version: "0.2.0")
        let data = try PropertyListSerialization.data(fromPropertyList: status.userInfo, format: .binary, options: 0)
        let back = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(back.flatMap(SkeyStatus.init(userInfo:)) == status)
        // Idle: no mode key at all (a plist cannot hold nil).
        let idle = SkeyStatus(enabled: true, activeMode: nil, accessibilityTrusted: true, version: "0.2.0")
        #expect(idle.userInfo[SkeyStatus.activeModeKey] == nil)
        #expect(idle.userInfo.count == 3)
    }

    @Test func tolerantValues() {
        let numbers: [AnyHashable: Any] = ["enabled": NSNumber(value: 1), "accessibilityTrusted": NSNumber(value: false),
                                           "version": "0.2.0", "activeMode": ""]
        #expect(SkeyStatus(userInfo: numbers)
                == SkeyStatus(enabled: true, activeMode: nil, accessibilityTrusted: false, version: "0.2.0"))
        let strings: [AnyHashable: Any] = ["enabled": "no", "accessibilityTrusted": "YES", "version": "1",
                                           "activeMode": 3]
        #expect(SkeyStatus(userInfo: strings)
                == SkeyStatus(enabled: false, activeMode: nil, accessibilityTrusted: true, version: "1"))
    }

    @Test func missingOrBrokenValues() {
        let full: [AnyHashable: Any] = ["enabled": true, "accessibilityTrusted": true, "version": "0.2.0"]
        #expect(SkeyStatus(userInfo: full) != nil)
        for key in ["enabled", "accessibilityTrusted", "version"] {
            var broken = full
            broken[key] = nil
            #expect(SkeyStatus(userInfo: broken) == nil, "\(key) missing")
            broken[key] = ["nested"]
            #expect(SkeyStatus(userInfo: broken) == nil, "\(key) wrong type")
        }
        #expect(SkeyStatus(userInfo: ["enabled": "maybe", "accessibilityTrusted": true, "version": "0.2.0"]) == nil)
        #expect(SkeyStatus(userInfo: [:]) == nil)
    }
}
