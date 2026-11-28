import os

/// Unified logging. View with: `log stream --predicate 'subsystem == "dev.skey.app"'`.
public enum Log {
    public static let subsystem = "dev.skey.app"
    public static let general = Logger(subsystem: subsystem, category: "general")
    public static let input = Logger(subsystem: subsystem, category: "input")
    public static let ax = Logger(subsystem: subsystem, category: "ax")
    public static let modes = Logger(subsystem: subsystem, category: "modes")
    public static let overlay = Logger(subsystem: subsystem, category: "overlay")
}
