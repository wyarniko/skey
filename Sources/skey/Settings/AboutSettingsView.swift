import AppKit
import SkeyCore
import SwiftUI

struct AboutSettingsView: View {
    @ObservedObject var store: ConfigStore
    /// The install command was just copied (button feedback).
    @State private var copied = false

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.2.0-dev"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty, info?["CFBundleShortVersionString"] != nil {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("skey").font(.title.weight(.semibold))
                        Text("Version \(Self.version)")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
                Text("Control the mouse from the keyboard. Hint labels and search click any button or link, vim keys scroll the area you want, a grid reaches any point on the screen, free mode moves the pointer with held keys, and the window switcher focuses any window with one letter.")
                    .fixedSize(horizontal: false, vertical: true)
            }

            commandLineSection
            commandsSection

            Section("Troubleshooting") {
                LabeledContent("Logs") {
                    Text("log stream --predicate 'subsystem == \"\(Log.subsystem)\"'")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
                LabeledContent("Config") {
                    Text((store.fileURL.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
                Section {
                    Text(copyright).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: skeyctl

    private var commandLineSection: some View {
        let path = SkeyctlInstall.toolURL()?.path
        return Section {
            LabeledContent {
                Text(path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not found")
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            } label: {
                RowLabel(title: "skeyctl", caption: "Command line tool inside the app, for Raycast, Karabiner-Elements, skhd and scripts.")
            }
            if let path {
                HStack {
                    Text(SkeyctlInstall.command(for: path))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer()
                    Button(copied ? "Copied" : "Copy Install Command") { copyInstallCommand(path) }
                }
                InlineMessage(kind: .info, text: "Paste it in Terminal to put skeyctl on your PATH (prefix it with sudo if /usr/local/bin is not writable). The link follows the app when it is rebuilt in place.")
            } else {
                InlineMessage(kind: .warning, text: "skeyctl is not next to the app. Build the app with scripts/build-app.sh, which puts it into skey.app.")
            }
        } header: {
            Text("Command line")
        }
    }

    private var commandsSection: some View {
        let usage = SkeyCommand.usage.trimmingCharacters(in: .whitespacesAndNewlines)
        return Section {
            if usage.isEmpty {
                Text("Run skeyctl --help for the list of commands.")
                    .foregroundStyle(.secondary)
            } else {
                Text(usage)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Commands")
        } footer: {
            Text("Every command also works as a URL: `skeyctl grid on` is `open -g skey://grid/on` (-g keeps the app you are in frontmost). Mode commands work even when hotkeys are turned off.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func copyInstallCommand(_ path: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(SkeyctlInstall.command(for: path), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}

/// Where `skeyctl` is and how to link it into PATH.
enum SkeyctlInstall {
    static let linkPath = "/usr/local/bin/skeyctl"

    /// `skey.app/Contents/MacOS/skeyctl` when running from the bundle, else `skeyctl` next to the skey executable
    /// (`swift build` puts both into `.build/<config>`). nil when no executable file is there.
    static func toolURL(bundle: Bundle = .main, fileManager: FileManager = .default) -> URL? {
        let candidates: [URL?] = [
            bundle.url(forAuxiliaryExecutable: "skeyctl"),
            bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("skeyctl"),
        ]
        return candidates.compactMap { $0 }.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    /// `ln -sf '<path>' /usr/local/bin/skeyctl`, the path quoted for the shell (it may contain spaces).
    static func command(for path: String) -> String {
        "ln -sf \(shellQuoted(path)) \(linkPath)"
    }

    /// Single-quoted for sh/zsh: `it's` → `'it'\''s'`.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
