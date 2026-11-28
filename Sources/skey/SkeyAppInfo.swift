import Foundation

/// Facts about the running app bundle: version (status replies, About tab) and the bundled `skeyctl`.
enum SkeyAppInfo {
    /// Used when the app runs without its Info.plist (`swift run skey`).
    static let fallbackVersion = "0.2.0"

    /// `CFBundleShortVersionString` ("0.2.0").
    static var version: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return version.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackVersion
    }

    /// `skey.app/Contents/MacOS/skeyctl`, put there by `scripts/build-app.sh`. Not checked for existence.
    static var skeyctlURL: URL {
        let macOS = Bundle.main.executableURL?.deletingLastPathComponent()
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        return macOS.appendingPathComponent("skeyctl", isDirectory: false)
    }

    /// Where the install command links `skeyctl`.
    static let skeyctlLinkPath = "/usr/local/bin/skeyctl"

    /// `ln -sf '<skeyctl in the bundle>' /usr/local/bin/skeyctl` (About tab "Copy install command").
    static var skeyctlInstallCommand: String {
        installCommand(skeyctlPath: skeyctlURL.path)
    }

    /// The install command for `skeyctlPath`, quoted for sh/zsh (paths with spaces or quotes work). Pure.
    static func installCommand(skeyctlPath: String, linkPath: String = skeyctlLinkPath) -> String {
        "ln -sf \(shellQuoted(skeyctlPath)) \(shellQuoted(linkPath))"
    }

    /// Single-quotes `text` unless it only has characters that need no quoting. Pure.
    static func shellQuoted(_ text: String) -> String {
        let plain = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+:@%=,")
        if !text.isEmpty, text.unicodeScalars.allSatisfy(plain.contains) {
            return text
        }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
