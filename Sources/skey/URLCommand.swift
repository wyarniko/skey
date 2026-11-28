import Foundation

/// Documentation rows for the `skey://` URL scheme (About tab).
///
/// Parsing moved to `SkeyCommand.parse(url:)` (SkeyCore) in v0.2, shared with `skeyctl`; the app runs parsed
/// commands with `CommandRunner`. The v0.1 forms (`skey://hints`, `skey://toggle-enabled`, `skey:hints`,
/// `skey:///hints`) still parse.
enum URLCommand {
    static let scheme = "skey"

    static let reference: [(url: String, summary: String)] = [
        ("skey://hints", "Toggle hint mode"),
        ("skey://scroll", "Toggle scroll mode"),
        ("skey://grid", "Toggle grid mode"),
        ("skey://free", "Toggle free mode"),
        ("skey://search", "Toggle search mode"),
        ("skey://windows", "Toggle the window switcher"),
        ("skey://grid/on", "Open a mode (also /off, /toggle)"),
        ("skey://exit", "Close the active mode"),
        ("skey://toggle", "Turn hotkeys on or off (also skey://toggle-enabled)"),
        ("skey://enable", "Turn hotkeys on (skey://disable: off)"),
        ("skey://reload", "Reload the config file"),
        ("skey://settings", "Open this window"),
    ]
}
