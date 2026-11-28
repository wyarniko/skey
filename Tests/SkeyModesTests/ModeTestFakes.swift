import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore
import SkeyOverlay
import SkeyPlatform
@testable import SkeyModes

// Recorders standing in for MouseController, OverlayManager and AccessibilityScanner, so the mode state machines
// run without posting events, opening panels or reading the AX tree.

final class ModeFakePointer: ModePointer {
    enum Call: Equatable {
        case move(CGPoint)
        case click(CGPoint, MouseButton, Int, Modifiers)
        case mouseDown(CGPoint, MouseButton, Modifiers)
        case mouseUp(CGPoint, MouseButton)
        case dragMove(CGPoint, MouseButton)
        case park(CGPoint)
    }

    var calls: [Call] = []
    var cursorLocation: CGPoint
    private(set) var isButtonDown = false

    init(cursor: CGPoint = CGPoint(x: 700, y: 450)) {
        cursorLocation = cursor
    }

    var clicks: [Call] { calls.filter { if case .click = $0 { return true } else { return false } } }

    func move(to point: CGPoint) {
        calls.append(.move(point))
        cursorLocation = point
    }

    func click(at point: CGPoint, button: MouseButton, count: Int, modifiers: Modifiers) {
        calls.append(.click(point, button, count, modifiers))
        cursorLocation = point
    }

    func mouseDown(at point: CGPoint, button: MouseButton, clickCount: Int, modifiers: Modifiers) {
        calls.append(.mouseDown(point, button, modifiers))
        cursorLocation = point
        isButtonDown = true
    }

    func mouseUp(at point: CGPoint, button: MouseButton, modifiers: Modifiers) {
        calls.append(.mouseUp(point, button))
        cursorLocation = point
        isButtonDown = false
    }

    /// Arrives at once.
    func dragMove(to point: CGPoint, button: MouseButton, duration: TimeInterval, completion: (() -> Void)?) {
        calls.append(.dragMove(point, button))
        cursorLocation = point
        completion?()
    }

    func parkCursor(near point: CGPoint) {
        calls.append(.park(point))
    }
}

final class ModeFakeOverlay: ModeOverlayDrawing {
    var hints: [HintOverlayState] = []
    var grids: [GridOverlayState] = []
    var huds: [String] = []
    var flashes: [String] = []
    var hideAllCount = 0

    var lastGrid: GridOverlayState? { grids.last }

    func showHints(_ state: HintOverlayState) { hints.append(state) }
    func showGrid(_ state: GridOverlayState) { grids.append(state) }
    func showHUD(_ text: String, screenPoint: CGPoint?) { huds.append(text) }
    func flashHUD(_ text: String, duration: TimeInterval, screenPoint: CGPoint?) { flashes.append(text) }
    func hideHUD() {}
    func hideAll() { hideAllCount += 1 }
}

final class ModeFakeScanner: HintTargetScanning {
    var targets: [UIElementTarget] = []
    /// When false, completions are kept in `pending` until `complete()`.
    var completesImmediately = true
    private(set) var scans: [(pid: pid_t, options: ScanOptions)] = []
    private(set) var cancelCount = 0
    private var pending: [([UIElementTarget]) -> Void] = []

    func scanApplication(pid: pid_t, options: ScanOptions, completion: @escaping ([UIElementTarget]) -> Void) {
        scans.append((pid, options))
        if completesImmediately {
            completion(targets)
        } else {
            pending.append(completion)
        }
    }

    func complete() {
        let calls = pending
        pending.removeAll()
        for completion in calls { completion(targets) }
    }

    func cancel() { cancelCount += 1 }
}

/// Stands in for `MissionControlWatch`: records start / stop; `open()` plays the overview opening.
final class ModeFakeMissionControlWatch {
    private(set) var starts = 0
    private(set) var stops = 0
    private var onOpen: (() -> Void)?

    var isRunning: Bool { onOpen != nil }

    var watch: ModeMissionControlWatch {
        ModeMissionControlWatch(
            start: { [unowned self] onOpen in
                self.starts += 1
                self.onOpen = onOpen
            },
            stop: { [unowned self] in
                self.stops += 1
                self.onOpen = nil
            }
        )
    }

    /// Like the real watch: stops, then calls `onOpen` once (nothing when not running).
    func open() {
        guard let callback = onOpen else { return }
        onOpen = nil
        callback()
    }
}

enum ModeFakeTargets {
    static let element = AXUIElementCreateApplication(getpid())

    static func target(_ frame: CGRect, role: String = "AXButton", isTextInput: Bool = false) -> UIElementTarget {
        UIElementTarget(element: element, role: role, subrole: nil, title: nil, frame: frame, visibleFrame: frame,
                        isTextInput: isTextInput)
    }
}

enum ModeFakeStores {
    /// A store on a throwaway file (never the user's config).
    static func make(_ edit: (inout SkeyConfig) -> Void = { _ in }) -> ConfigStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-modes-tests-\(UUID().uuidString)", isDirectory: true)
        let store = ConfigStore(fileURL: dir.appendingPathComponent("config.json"))
        store.reloadsOnExternalChange = false
        var config = SkeyConfig()
        edit(&config)
        store.config = config
        return store
    }
}

enum ModeKeys {
    /// US-ANSI key code of a character key (0xFF for characters without one).
    static func code(_ character: String) -> UInt16 {
        character.first.flatMap { KeyCode.ansiKeyCode(for: $0) } ?? 0xFF
    }

    static func down(_ character: String, keyCode: UInt16? = nil, modifiers: Modifiers = [], text: String? = nil,
                     isRepeat: Bool = false) -> KeyEvent {
        KeyEvent(keyCode: keyCode ?? code(character), phase: .down, isRepeat: isRepeat, modifiers: modifiers,
                 character: character, text: text ?? character)
    }

    static func up(_ character: String, keyCode: UInt16? = nil) -> KeyEvent {
        KeyEvent(keyCode: keyCode ?? code(character), phase: .up, character: character)
    }

    /// Key down then key up of each character.
    static func tap(_ characters: String, into mode: Mode, modifiers: Modifiers = []) {
        for c in characters.map(String.init) {
            _ = mode.handle(down(c, modifiers: modifiers))
            _ = mode.handle(up(c))
        }
    }

    static func special(_ keyCode: UInt16, modifiers: Modifiers = [], isRepeat: Bool = false) -> KeyEvent {
        KeyEvent(keyCode: keyCode, phase: .down, isRepeat: isRepeat, modifiers: modifiers)
    }
}

/// Lets queued main-queue work (AfterClick's 50 ms delay) run.
func settleModeTests(_ seconds: Double = 0.2) async throws {
    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}
