import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform

/// What a key down means in the window switcher. Pure.
enum WindowKey: Equatable {
    case exit
    case backspace
    /// A label letter; `shift` inverts `windows.moveCursorToWindow` when it completes a label.
    case letter(String, shift: Bool)
    /// Consumed, ignored.
    case ignore

    /// Esc → exit, Backspace → backspace, an alphabet character (any modifiers, no auto-repeat) → letter;
    /// anything else → ignore.
    static func route(_ event: KeyEvent, alphabet: Set<String>) -> WindowKey {
        switch event.special {
        case .escape: return .exit
        case .backspace: return .backspace
        default: break
        }
        guard !event.isRepeat, let c = event.character, alphabet.contains(c) else { return .ignore }
        return .letter(c, shift: event.modifiers.contains(.shift))
    }
}

/// Label typing of the window switcher, with keys buffered while the window list loads (like hint mode). Pure.
struct WindowLabelSession: Equatable {
    enum Outcome: Equatable {
        case none
        case redraw
        /// Label `index` was typed completely.
        case select(index: Int, shift: Bool)
        /// The letter continues no label (feedback sound).
        case noMatch
        case exit
    }

    private let alphabet: Set<String>
    private(set) var matcher = LabelMatcher(labels: [])
    private(set) var isReady = false
    private var pending: [WindowKey] = []

    init(alphabet: String) {
        self.alphabet = Set(alphabet.map { String($0) })
    }

    var typed: String { matcher.typed }

    /// A key down. Before `setLabels`, letters and Backspace are buffered; Esc exits at once.
    mutating func handle(_ event: KeyEvent) -> Outcome {
        let key = WindowKey.route(event, alphabet: alphabet)
        switch key {
        case .exit:
            return .exit
        case .ignore:
            return .none
        case .backspace, .letter:
            guard isReady else {
                pending.append(key)
                return .none
            }
            return apply(key)
        }
    }

    /// The labels are shown: replays buffered keys, stopping at a selection.
    mutating func setLabels(_ labels: [String]) -> Outcome {
        matcher = LabelMatcher(labels: labels)
        isReady = true
        let queued = pending
        pending.removeAll()
        for key in queued {
            let outcome = apply(key)
            if case .select = outcome { return outcome }
        }
        return .redraw
    }

    private mutating func apply(_ key: WindowKey) -> Outcome {
        switch key {
        case .exit:
            return .exit
        case .ignore:
            return .none
        case .backspace:
            guard !matcher.typed.isEmpty else { return .none }
            matcher.backspace()
            return .redraw
        case .letter(let c, let shift):
            switch matcher.type(c) {
            case .partial: return .redraw
            case .matched(let index): return .select(index: index, shift: shift)
            case .noMatch: return .noMatch
            }
        }
    }
}

/// A Mission Control item as the switcher needs it (`MissionControlTarget` without its AX element).
struct MissionControlEntry: Equatable {
    var kind: MissionControlTarget.Kind
    var title: String
    var frame: CGRect
}

/// Labels and anchors of the window switcher. Pure.
enum WindowSwitcherLayout {
    /// App name shown on Mission Control desktop tiles.
    static let desktopName = "Desktop"

    /// One item per window (front to back): labels from `alphabet` in that order, anchors from
    /// `WindowLabelPlacement` (covered windows are drawn muted).
    static func items(windows: [WindowInfo], screens: [CGRect], alphabet: String) -> [WindowLabelModel] {
        let labels = LabelGenerator.labels(count: windows.count, alphabet: alphabet)
        let anchors = WindowLabelPlacement.anchors(frames: windows.map(\.frame), screens: screens)
        return windows.enumerated().map { i, window in
            let anchor = anchors.indices.contains(i)
                ? anchors[i]
                : WindowAnchor(point: CGPoint(x: window.frame.midX, y: window.frame.midY), covered: false)
            return WindowLabelModel(label: labels[i], frame: window.frame, anchor: anchor.point,
                                    covered: anchor.covered, appName: window.appName, title: window.title,
                                    pid: window.pid)
        }
    }

    /// Mission Control order: window thumbnails first, as listed (front to back), then desktop tiles left to right
    /// (minX, then minY). Indices into `entries`.
    static func missionControlOrder(_ entries: [MissionControlEntry]) -> [Int] {
        let windows = entries.indices.filter { entries[$0].kind == .window }
        let spaces = entries.indices.filter { entries[$0].kind == .space }.sorted { a, b in
            let fa = entries[a].frame, fb = entries[b].frame
            if fa.minX != fb.minX { return fa.minX < fb.minX }
            if fa.minY != fb.minY { return fa.minY < fb.minY }
            return a < b
        }
        return windows + spaces
    }

    /// Items for entries already in `missionControlOrder`: frame = thumbnail, anchor = its center, title = AX
    /// title, app name "Desktop" for desktop tiles.
    static func missionControlItems(_ entries: [MissionControlEntry], alphabet: String) -> [WindowLabelModel] {
        let labels = LabelGenerator.labels(count: entries.count, alphabet: alphabet)
        return entries.enumerated().map { i, entry in
            WindowLabelModel(label: labels[i], frame: entry.frame,
                             anchor: CGPoint(x: entry.frame.midX, y: entry.frame.midY), covered: false,
                             appName: entry.kind == .space ? desktopName : "", title: entry.title, pid: 0)
        }
    }

    /// Whether to move the cursor to the chosen window: the setting, inverted when ⇧ was held on the last letter.
    static func movesCursor(setting: Bool, shift: Bool) -> Bool { setting != shift }

    /// Label font size from the config, kept readable.
    static func fontSize(_ value: Double) -> CGFloat {
        guard value.isFinite else { return CGFloat(WindowsConfig().fontSize) }
        return CGFloat(min(72, max(8, value)))
    }
}
