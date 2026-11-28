import Carbon
import Foundation
import SkeyCore

/// The user's enabled keyboard layouts, for reading a typed key sequence as text in each of them (search mode:
/// "ghbdtn" typed in U.S. also means "привет" in Russian). Behavior in docs/ARCHITECTURE.md ("Search text").
///
/// Reads the Unicode key layout data ('uchr', `kTISPropertyUnicodeKeyLayoutData`) of the input sources with
/// UCKeyTranslate. The current layout is `TISCopyCurrentKeyboardLayoutInputSource` (for an input method, the layout
/// it types with). Layout data is cached and rebuilt when the selected or the enabled input sources change.
/// Main thread only.
public final class KeyboardLayouts {
    public static let shared = KeyboardLayouts()

    /// One typed key: what search mode remembers per keystroke.
    public struct Stroke: Equatable, Sendable {
        public var keyCode: UInt16
        /// Shift and Option matter for the produced character; Caps Lock is `capsLock`.
        public var modifiers: Modifiers
        public var capsLock: Bool

        public init(keyCode: UInt16, modifiers: Modifiers, capsLock: Bool = false) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.capsLock = capsLock
        }
    }

    /// A keyboard layout skey can read: its input source ID ("com.apple.keylayout.French") and localized name.
    public struct LayoutInfo: Equatable, Hashable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    private struct Cache {
        var current: Layout?
        /// Enabled, select-capable layouts with layout data, in the order the system lists them; current included.
        var enabled: [Layout]
    }

    private var cache: Cache?
    private var observer: InputSourceObserver?

    public init() {
        observer = InputSourceObserver(names: [InputSourceObserver.selectedChanged,
                                               InputSourceObserver.enabledChanged]) { [weak self] in
            self?.reload()
        }
    }

    /// Text typed in the CURRENT keyboard layout, with dead keys composed across strokes ("^" then "e" → "ê").
    /// One session per search; main thread.
    ///
    /// The dead-key state (UCKeyTranslate's) lives in the session. A layout change between two strokes drops a
    /// pending dead key. Shift, Option and Caps Lock of a stroke count; ⌘ and ⌃ are ignored.
    public final class TypingSession {
        /// nil: the current layout of `KeyboardLayouts.shared`, looked up per stroke.
        private let fixedLayout: Layout?
        private var deadKeyState: UInt32 = 0
        private var pending: String?
        /// Layout of the previous stroke, to notice a layout change.
        private var layoutID: String?

        public init() {
            fixedLayout = nil
        }

        /// A session that always types in `layout` (tests).
        init(layout: Layout) {
            fixedLayout = layout
        }

        /// The text this stroke adds: "" while a dead key is pending, the composed text after it. nil when the
        /// layout has no Unicode key layout data (input methods); the caller then uses `KeyEvent.text`.
        ///
        /// Control characters (Return, Tab, Backspace…) give "". A dead key followed by a key it does not combine
        /// with gives both ("^" then "w" → "^w"); followed by Space, its spacing form.
        public func type(_ stroke: Stroke) -> String? {
            guard let layout = fixedLayout ?? KeyboardLayouts.shared.currentLayoutData else {
                reset()
                layoutID = nil
                return nil
            }
            if layout.id != layoutID {
                reset()
                layoutID = layout.id
            }
            let modifierState = KeyboardLayouts.modifierState(for: stroke)
            let keyboardType = KeyboardLayouts.currentKeyboardType()
            var state = deadKeyState
            guard let raw = layout.translate(stroke.keyCode, modifierState: modifierState,
                                             keyboardType: keyboardType, deadKeyState: &state,
                                             composeDeadKeys: true) else {
                reset()
                return ""
            }
            deadKeyState = state
            if KeyboardLayouts.isDeadKeyPending(state) {
                pending = layout.spacingForm(of: stroke.keyCode, modifierState: modifierState,
                                             keyboardType: keyboardType) ?? KeyboardLayouts.deadKeyPlaceholder
            } else {
                pending = nil
            }
            return KeyboardLayouts.cleanText(raw)
        }

        /// Spacing form of a pending dead key ("^"), shown dimmed after the query; nil when none is pending.
        public var pendingDeadKey: String? {
            pending
        }

        /// Drops a pending dead key (Backspace, Esc, layout change).
        public func reset() {
            deadKeyState = 0
            pending = nil
        }
    }

    /// The strokes read in every enabled, select-capable keyboard layout other than the current one (layouts
    /// without Unicode key layout data, such as input methods, are skipped). Distinct, non-empty texts only.
    /// Main thread; cached layout data, rebuilt when the selected input source changes.
    ///
    /// Each layout reads the strokes from a clean dead-key state; a dead key still pending at the end is dropped.
    /// A text equal to what the current layout reads is left out too (it is the typed text itself).
    public func alternativeTexts(for strokes: [Stroke]) -> [String] {
        guard !strokes.isEmpty else { return [] }
        let cache = loadedCache()
        return Self.alternativeTexts(for: strokes, current: cache.current, layouts: cache.enabled,
                                     keyboardType: Self.currentKeyboardType())
    }

    /// `alternativeTexts(for:)` over explicit layout data: `strokes` read in each of `layouts` except `current`,
    /// without empty texts, duplicates and the text `current` reads.
    static func alternativeTexts(for strokes: [Stroke], current: Layout?, layouts: [Layout],
                                 keyboardType: UInt32) -> [String] {
        guard !strokes.isEmpty else { return [] }
        var seen = Set<String>()
        if let current {
            seen.insert(current.read(strokes, keyboardType: keyboardType))
        }
        var result: [String] = []
        for layout in layouts where layout.id != current?.id {
            let text = layout.read(strokes, keyboardType: keyboardType)
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            result.append(text)
        }
        return result
    }

    /// The layout the current input source types with; nil when it has no Unicode key layout data.
    public var currentLayout: LayoutInfo? {
        loadedCache().current?.info
    }

    /// The layouts `alternativeTexts` reads, plus the current one: enabled, select-capable input sources with
    /// Unicode key layout data.
    public var enabledLayouts: [LayoutInfo] {
        loadedCache().enabled.map(\.info)
    }

    /// Drops the cached layout data (called automatically when the selected or enabled input sources change).
    public func reload() {
        cache = nil
    }

    /// Loads the layout data now, so the first key event in the tap callback does not pay for it.
    public func preload() {
        _ = loadedCache()
    }

    // MARK: - Key event text (KeyboardInterceptor)

    /// The text a key down types in the current layout with Shift / Option / Caps Lock, without dead-key state:
    /// a dead key gives its spacing form ("^"). nil when the current layout has no layout data (`hasLayoutData`
    /// is false), when the key types nothing, and for control characters. `keyboardType` 0 = the current one.
    func text(forKeyCode keyCode: UInt16, modifiers: Modifiers, capsLock: Bool, keyboardType: UInt32,
              isRepeat: Bool) -> String? {
        guard let layout = loadedCache().current else { return nil }
        let state = Self.modifierState(modifiers: modifiers, capsLock: capsLock)
        var deadKeyState: UInt32 = 0
        let action = UInt16(isRepeat ? kUCKeyActionAutoKey : kUCKeyActionDown)
        guard let raw = layout.translate(keyCode, modifierState: state,
                                         keyboardType: keyboardType == 0 ? Self.currentKeyboardType() : keyboardType,
                                         action: action, deadKeyState: &deadKeyState, composeDeadKeys: false) else {
            return nil
        }
        let text = Self.cleanText(raw)
        return text.isEmpty ? nil : text
    }

    /// Whether the current layout has Unicode key layout data (`text(forKeyCode:…)` can answer).
    var hasLayoutData: Bool {
        loadedCache().current != nil
    }

    // MARK: - Layout data

    fileprivate var currentLayoutData: Layout? {
        loadedCache().current
    }

    private func loadedCache() -> Cache {
        if let cache { return cache }
        var current: Layout?
        if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() {
            current = Layout(source: source)
        }
        if current == nil {
            Log.input.notice("KeyboardLayouts: the current input source has no Unicode key layout data")
        }
        let built = Cache(current: current, enabled: Self.enabledLayoutData())
        cache = built
        return built
    }

    private static func enabledLayoutData() -> [Layout] {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsSelectCapable: true,
        ]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue()
                as? [TISInputSource] else {
            return []
        }
        var seen = Set<String>()
        var layouts: [Layout] = []
        for source in list {
            guard let layout = Layout(source: source), seen.insert(layout.id).inserted else { continue }
            layouts.append(layout)
        }
        return layouts
    }

    /// One input source's Unicode key layout data.
    struct Layout {
        let id: String
        let name: String
        /// The 'uchr' data (retained here, so it outlives the input source object).
        let data: CFData

        var info: LayoutInfo { LayoutInfo(id: id, name: name) }

        /// nil when the source has no Unicode key layout data (input methods, KCHR-only layouts).
        init?(source: TISInputSource) {
            guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
            guard CFDataGetLength(data) > 0 else { return nil }
            let id = KeyboardLayouts.stringProperty(source, kTISPropertyInputSourceID) ?? ""
            self.id = id
            name = KeyboardLayouts.stringProperty(source, kTISPropertyLocalizedName) ?? id
            self.data = data
        }

        /// An installed layout by input source ID, enabled or not ("com.apple.keylayout.French").
        static func load(inputSourceID: String) -> Layout? {
            let filter = [kTISPropertyInputSourceID: inputSourceID] as CFDictionary
            guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] else {
                return nil
            }
            return list.lazy.compactMap(Layout.init(source:)).first
        }

        /// UCKeyTranslate for one key down (or `action`). Returns what it typed, "" when a dead key is now pending
        /// (or the key types nothing), nil on error. `composeDeadKeys` false = a dead key gives its spacing form.
        func translate(_ keyCode: UInt16, modifierState: UInt32, keyboardType: UInt32,
                       action: UInt16 = UInt16(kUCKeyActionDown), deadKeyState: inout UInt32,
                       composeDeadKeys: Bool) -> String? {
            guard let bytes = CFDataGetBytePtr(data) else { return nil }
            let options = composeDeadKeys ? OptionBits(0) : OptionBits(1 << kUCKeyTranslateNoDeadKeysBit)
            return withExtendedLifetime(data) { () -> String? in
                withUnsafeTemporaryAllocation(of: UniChar.self, capacity: 16) { buffer -> String? in
                    guard let chars = buffer.baseAddress else { return nil }
                    var length = 0
                    let status = UnsafeRawPointer(bytes).withMemoryRebound(to: UCKeyboardLayout.self,
                                                                         capacity: 1) { layout in
                        UCKeyTranslate(layout, keyCode, action, modifierState, keyboardType, options,
                                       &deadKeyState, buffer.count, &length, chars)
                    }
                    guard status == noErr else { return nil }
                    return String(utf16CodeUnits: chars, count: max(0, min(length, buffer.count)))
                }
            }
        }

        /// What the key types with dead keys off (a dead key's spacing form: "^", "¨", "`"); nil when nothing.
        func spacingForm(of keyCode: UInt16, modifierState: UInt32, keyboardType: UInt32) -> String? {
            var state: UInt32 = 0
            guard let raw = translate(keyCode, modifierState: modifierState, keyboardType: keyboardType,
                                      deadKeyState: &state, composeDeadKeys: false) else { return nil }
            let text = KeyboardLayouts.cleanText(raw)
            return text.isEmpty ? nil : text
        }

        /// `strokes` typed one after another from a clean state, dead keys composed; a trailing pending dead key
        /// is dropped.
        func read(_ strokes: [Stroke], keyboardType: UInt32) -> String {
            var state: UInt32 = 0
            var text = ""
            for stroke in strokes {
                let modifierState = KeyboardLayouts.modifierState(for: stroke)
                guard let raw = translate(stroke.keyCode, modifierState: modifierState, keyboardType: keyboardType,
                                          deadKeyState: &state, composeDeadKeys: true) else {
                    state = 0
                    continue
                }
                text += KeyboardLayouts.cleanText(raw)
            }
            return text
        }
    }

    // MARK: - Helpers

    /// Shown for a pending dead key whose spacing form the layout does not give.
    static let deadKeyPlaceholder = "\u{25CC}"

    /// Whether UCKeyTranslate's dead-key state has a dead key waiting. The low 16 bits are the pending state; after
    /// a composition the state keeps the previous one in the high bits ("^" then "e" leaves 0x10000), which is
    /// passed back unchanged but means nothing is pending.
    static func isDeadKeyPending(_ state: UInt32) -> Bool {
        state & 0xFFFF != 0
    }

    /// UCKeyTranslate modifier state (Carbon modifier bits >> 8): Shift 0x02, Caps Lock 0x04, Option 0x08.
    static func modifierState(modifiers: Modifiers, capsLock: Bool) -> UInt32 {
        var state = 0
        if modifiers.contains(.shift) { state |= shiftKey }
        if capsLock { state |= alphaLock }
        if modifiers.contains(.option) { state |= optionKey }
        return UInt32((state >> 8) & 0xFF)
    }

    static func modifierState(for stroke: Stroke) -> UInt32 {
        modifierState(modifiers: stroke.modifiers, capsLock: stroke.capsLock)
    }

    /// The physical keyboard type of the last keyboard used (ANSI / ISO / JIS matters for some keys).
    static func currentKeyboardType() -> UInt32 {
        UInt32(LMGetKbdType())
    }

    /// `text` without control characters (C0, DEL, C1) and private-use scalars (function keys).
    static func cleanText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where isTextScalar(scalar) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    static func isTextScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) { return false }
        if (0xE000...0xF8FF).contains(v) { return false }
        return true
    }

    /// A CFString property of an input source (Get rule: owned by the source).
    static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }
}
