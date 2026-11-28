import Foundation

/// A command for the running app, from the `skey://` URL scheme or the `skeyctl` command line tool.
/// Behavior in docs/ARCHITECTURE.md ("Commands").
///
/// Words (case-insensitive):
/// - `hints`, `scroll`, `grid`, `free`, `search`, `windows` (also `hint`, `window`), optionally followed by `on`,
///   `off` or `toggle` (default);
/// - `exit`; `toggle` / `toggle-enabled`; `enable`; `disable`; `settings` (also `preferences`); `reload`;
///   `status` (skeyctl only: there is no `skey://status`).
/// Anything else, including extra words, is rejected (nil).
public enum SkeyCommand: Equatable, Sendable {
    public enum ModeSwitch: String, Equatable, Sendable, CaseIterable {
        case toggle, on, off
    }

    /// Mode identified by its hotkey action (`HotkeyAction` lives in SkeyCore, `ModeKind` does not).
    case mode(HotkeyAction, ModeSwitch)
    /// Close whatever mode is active.
    case exitMode
    /// nil = toggle.
    case setEnabled(Bool?)
    case settings
    case reloadConfig
    /// Ask for a status reply (`statusNotification`).
    case status

    /// Distributed notification `skeyctl` posts with `userInfo[commandKey]` = `argument`.
    public static let commandNotification = "dev.skey.command"
    /// Distributed notification the app posts in reply to `.status`, `userInfo` = `StatusReply.userInfo`.
    public static let statusNotification = "dev.skey.status"
    public static let commandKey = "command"
    public static let requestIDKey = "requestID"

    /// Parses `skey://<command>[/<on|off|toggle>]`. Scheme and command are case-insensitive;
    /// `skey:hints` and `skey:///hints` work too.
    ///
    /// Details of this implementation: empty path components ("skey://grid/on/"), a query and a fragment are
    /// ignored, percent escapes are decoded, and `status` is rejected (a URL has no way to get the reply).
    public static func parse(url: URL) -> SkeyCommand? {
        guard url.scheme?.lowercased() == "skey" else { return nil }
        let absolute = url.absoluteString
        guard let colon = absolute.firstIndex(of: ":") else { return nil }
        var rest = absolute[absolute.index(after: colon)...]
        if let end = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) { rest = rest[..<end] }
        let words = rest.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard let command = parse(arguments: words), command != .status else { return nil }
        return command
    }

    /// Parses command line arguments (without the program name): `hints [on|off|toggle]`, `exit`, …
    ///
    /// Details of this implementation: each argument is also split on whitespace, so `["grid on"]` and
    /// `["grid", "on"]` are the same command (the command server splits the received string on spaces).
    public static func parse(arguments: [String]) -> SkeyCommand? {
        let words = arguments.flatMap { $0.split(whereSeparator: { $0.isWhitespace }) }.map { $0.lowercased() }
        guard let first = words.first else { return nil }
        if let action = modeNames[first] {
            switch words.count {
            case 1: return .mode(action, .toggle)
            case 2: return ModeSwitch(rawValue: words[1]).map { .mode(action, $0) }
            default: return nil
            }
        }
        guard words.count == 1 else { return nil }
        return commandNames[first]
    }

    /// The canonical argument string ("grid on", "toggle"), accepted by `parse(arguments:)` after splitting
    /// on spaces, and by `parse(url:)` as `skey://grid/on`.
    public var argument: String {
        switch self {
        case let .mode(action, .toggle): return action.rawValue
        case let .mode(action, change): return action.rawValue + " " + change.rawValue
        case .exitMode: return "exit"
        case .setEnabled(nil): return "toggle"
        case .setEnabled(.some(true)): return "enable"
        case .setEnabled(.some(false)): return "disable"
        case .settings: return "settings"
        case .reloadConfig: return "reload"
        case .status: return "status"
        }
    }

    /// `skey://…` URL for this command.
    public var url: URL {
        URL(string: "skey://" + argument.replacingOccurrences(of: " ", with: "/"))!
    }

    /// Help text listing every command (skeyctl --help, README).
    public static var usage: String {
        """
        Usage: skeyctl <command>

        Modes (\(HotkeyAction.allCases.map(\.rawValue).joined(separator: ", "))):
          <mode>              toggle the mode
          <mode> on           activate the mode (switching from the active one)
          <mode> off          close the mode if it is the active one
          <mode> toggle       same as <mode>
          exit                close the active mode

        App:
          toggle              flip the master switch (also: toggle-enabled)
          enable | disable    turn the master switch on or off
          settings            open the settings window
          reload              reload the config file
          status [--json]     print enabled state, active mode, Accessibility access and version

        Options:
          --help              print this text
          --version           print the version

        Exit status: 0 done, 1 no answer from skey, 2 unknown command, 3 skey is not running (status).

        URL scheme: skey://<command>[/on|off|toggle], for example skey://grid/on or skey://toggle
        (every command except status).
        """
    }

    // MARK: Names

    private static let modeNames: [String: HotkeyAction] = {
        var names = Dictionary(uniqueKeysWithValues: HotkeyAction.allCases.map { ($0.rawValue, $0) })
        names["hint"] = .hints
        names["window"] = .windows
        return names
    }()

    private static let commandNames: [String: SkeyCommand] = [
        "exit": .exitMode,
        "toggle": .setEnabled(nil),
        "toggle-enabled": .setEnabled(nil),
        "enable": .setEnabled(true),
        "disable": .setEnabled(false),
        "settings": .settings,
        "preferences": .settings,
        "reload": .reloadConfig,
        "status": .status,
    ]
}

/// Reply to `SkeyCommand.status`.
public struct SkeyStatus: Equatable, Sendable {
    public var enabled: Bool
    /// `HotkeyAction.rawValue` of the active mode, nil when idle.
    public var activeMode: String?
    public var accessibilityTrusted: Bool
    public var version: String

    public init(enabled: Bool, activeMode: String?, accessibilityTrusted: Bool, version: String) {
        self.enabled = enabled
        self.activeMode = activeMode
        self.accessibilityTrusted = accessibilityTrusted
        self.version = version
    }

    /// `userInfo` keys. The app adds `SkeyCommand.requestIDKey` next to them.
    public static let enabledKey = "enabled"
    public static let activeModeKey = "activeMode"
    public static let accessibilityKey = "accessibilityTrusted"
    public static let versionKey = "version"

    /// Property-list-safe dictionary (strings and bools) for the distributed notification.
    /// `activeMode` is left out when idle.
    public var userInfo: [String: Any] {
        var info: [String: Any] = [
            Self.enabledKey: enabled,
            Self.accessibilityKey: accessibilityTrusted,
            Self.versionKey: version,
        ]
        if let activeMode, !activeMode.isEmpty { info[Self.activeModeKey] = activeMode }
        return info
    }

    /// nil when `enabled`, `accessibilityTrusted` or `version` is missing or of the wrong type. Booleans may
    /// arrive as Bool, NSNumber or "yes"/"no"/"true"/"false" strings; an empty or non-string mode means idle.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let enabled = Self.bool(userInfo[Self.enabledKey]),
              let trusted = Self.bool(userInfo[Self.accessibilityKey]),
              let version = userInfo[Self.versionKey] as? String else { return nil }
        self.enabled = enabled
        self.accessibilityTrusted = trusted
        self.version = version
        let mode = userInfo[Self.activeModeKey] as? String
        self.activeMode = mode?.isEmpty == false ? mode : nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String:
            switch s.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }
}
