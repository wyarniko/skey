import AppKit
import ApplicationServices
import Carbon.HIToolbox

public enum Permissions {
    /// AXIsProcessTrusted(). Needed both for the event tap and for Accessibility scanning.
    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// AXIsProcessTrustedWithOptions with kAXTrustedCheckOptionPrompt = `prompt`.
    @discardableResult
    public static func requestAccessibility(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Deep link to System Settings → Privacy & Security → Accessibility.
    public static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Opens System Settings → Privacy & Security → Accessibility.
    public static func openAccessibilitySettings() {
        NSWorkspace.shared.open(accessibilitySettingsURL)
    }

    /// Secure keyboard entry (a password field or Terminal's "Secure Keyboard Entry") blocks event taps.
    public static var isSecureInputEnabled: Bool {
        IsSecureEventInputEnabled()
    }
}
