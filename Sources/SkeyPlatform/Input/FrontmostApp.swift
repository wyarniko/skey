import AppKit

/// Frontmost application (NSWorkspace.shared.frontmostApplication).
public enum FrontmostApp {
    public static var current: NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication
    }

    public static var bundleIdentifier: String? { current?.bundleIdentifier }
    public static var processIdentifier: pid_t? { current?.processIdentifier }
    public static var name: String? { current?.localizedName }

    /// True when the frontmost app's bundle id is in `ignored`.
    public static func isIgnored(_ ignored: [String]) -> Bool {
        guard let id = bundleIdentifier else { return false }
        return ignored.contains(id)
    }
}
