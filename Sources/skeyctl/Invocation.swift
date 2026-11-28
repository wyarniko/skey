import Foundation
import SkeyCore

/// skeyctl exit codes (docs/ARCHITECTURE.md, "Commands").
enum ExitCode: Int32, Equatable {
    case success = 0
    /// skey did not answer `status`, sent an unreadable reply, or could not be launched.
    case failure = 1
    /// Unknown command or option, or no command at all.
    case usage = 2
    /// `status` while skey is not running.
    case notRunning = 3
}

/// What one skeyctl run does, parsed from its arguments (without the program name). Pure.
///
/// Grammar: `skeyctl [--json] <command> [on|off|toggle]`, plus `--help` / `-h` / `help` and `--version`.
/// Options may appear anywhere; `--` ends them. The command words go to `SkeyCommand.parse(arguments:)`.
/// `--json` only changes the output of `status` and is accepted (and ignored) with other commands.
enum Invocation: Equatable {
    case help
    case version
    case send(SkeyCommand, json: Bool)
    /// Bad arguments: `message` and the usage go to stderr, exit code 2.
    case usageError(String)

    init(arguments: [String]) {
        var json = false
        var words: [String] = []
        var optionsEnded = false
        for argument in arguments {
            if optionsEnded || !argument.hasPrefix("-") || argument == "-" {
                words.append(argument)
                continue
            }
            switch argument.lowercased() {
            case "--":
                optionsEnded = true
            case "-h", "--help":
                self = .help
                return
            case "--version":
                self = .version
                return
            case "--json":
                json = true
            default:
                self = .usageError("unknown option '\(argument)'")
                return
            }
        }
        // Empty words ("" from a script) are not commands.
        words = words.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !words.isEmpty else {
            self = .usageError("missing command")
            return
        }
        if let command = SkeyCommand.parse(arguments: words) {
            self = .send(command, json: json)
        } else if words.count == 1, words[0].lowercased() == "help" {
            self = .help
        } else {
            self = .usageError("unknown command '\(words.joined(separator: " "))'")
        }
    }
}

/// What skeyctl does with a command while skey is not running.
enum NotRunningPolicy: Equatable {
    /// `status`: print "skey is not running", exit 3.
    case reportNotRunning
    /// Open `command.url` without activating: it launches skey, which runs the command through the URL scheme.
    case launch
    /// Nothing to do in an app that is not running (close a mode, reload the config): say so, exit 0.
    case nothingToDo

    init(_ command: SkeyCommand) {
        switch command {
        case .status:
            self = .reportNotRunning
        case .mode(_, .off), .exitMode, .reloadConfig:
            self = .nothingToDo
        case .mode(_, .toggle), .mode(_, .on), .setEnabled, .settings:
            self = .launch
        }
    }
}

/// skeyctl's text and JSON output. Pure.
enum Output {
    static let notRunning = "skey is not running"

    /// `enabled: yes`, `mode: grid|none`, `accessibility: granted|missing`, `version: 0.2.0`.
    static func statusText(_ status: SkeyStatus) -> String {
        [
            "enabled: \(status.enabled ? "yes" : "no")",
            "mode: \(status.activeMode ?? "none")",
            "accessibility: \(status.accessibilityTrusted ? "granted" : "missing")",
            "version: \(status.version)",
        ].joined(separator: "\n")
    }

    /// One line of JSON with sorted keys: the same fields as the text form (`mode` is null when idle) plus
    /// `"running": true`.
    static func statusJSON(_ status: SkeyStatus) -> String {
        json([
            "running": true,
            "enabled": status.enabled,
            "mode": status.activeMode.map { $0 as Any } ?? NSNull(),
            "accessibility": status.accessibilityTrusted ? "granted" : "missing",
            "version": status.version,
        ])
    }

    /// `{"running":false}` for `status --json` while skey is not running.
    static var notRunningJSON: String {
        json(["running": false])
    }

    /// The help text: `SkeyCommand.usage`, plus the skeyctl options when the usage text does not list them.
    static func help(usage: String = SkeyCommand.usage) -> String {
        var text = usage.trimmingCharacters(in: .newlines)
        if text.isEmpty {
            text = "usage: skeyctl <command> [on|off|toggle]"
        }
        if !text.contains("--json") {
            text += """


            Options:
              --json       status: print JSON
              --version    print the version
              -h, --help   print this help
            """
        }
        return text
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
