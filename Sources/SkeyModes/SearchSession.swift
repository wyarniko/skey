import CoreGraphics
import Foundation
import SkeyCore
import SkeyPlatform

/// Where search mode's typed text comes from: `KeyboardLayouts.TypingSession` (current layout, dead keys);
/// tests use a fake.
protocol SearchTyping: AnyObject {
    /// Text the stroke adds ("" while a dead key is pending); nil when the layout gives no text data.
    func type(_ stroke: KeyboardLayouts.Stroke) -> String?
    /// Spacing form of a pending dead key, nil when none is pending.
    var pendingDeadKey: String? { get }
    func reset()
}

extension KeyboardLayouts.TypingSession: SearchTyping {}

/// The typed query: one entry per keystroke with the text it produced (docs/ARCHITECTURE.md, "Search mode").
/// Strokes are kept so the same keys can be read in the user's other keyboard layouts. Pure.
struct SearchQueryBuffer: Equatable {
    struct Entry: Equatable {
        var stroke: KeyboardLayouts.Stroke
        /// What the stroke typed; "" for a dead key (pending, or composed into the next entry's text).
        var text: String
    }

    private(set) var entries: [Entry] = []

    var text: String { entries.map(\.text).joined() }
    var strokes: [KeyboardLayouts.Stroke] { entries.map(\.stroke) }
    var isEmpty: Bool { entries.isEmpty }

    mutating func append(_ stroke: KeyboardLayouts.Stroke, text: String) {
        entries.append(Entry(stroke: stroke, text: text))
    }

    /// Removes the last typed character: the last stroke, plus the dead-key strokes composed into it (the
    /// empty entries right before it). Returns false when the query was already empty.
    @discardableResult
    mutating func removeLast() -> Bool {
        guard !entries.isEmpty else { return false }
        entries.removeLast()
        dropTrailingDeadKeys()
        return true
    }

    /// ⌥Backspace: trailing spaces, then the word before them.
    @discardableResult
    mutating func removeLastWord() -> Bool {
        let before = entries.count
        while let last = entries.last, Self.isSpace(last) { entries.removeLast() }
        while let last = entries.last, !Self.isSpace(last) { entries.removeLast() }
        return entries.count != before
    }

    /// ⌘Backspace.
    @discardableResult
    mutating func clear() -> Bool {
        guard !entries.isEmpty else { return false }
        entries.removeAll()
        return true
    }

    private mutating func dropTrailingDeadKeys() {
        while let last = entries.last, last.text.isEmpty { entries.removeLast() }
    }

    private static func isSpace(_ entry: Entry) -> Bool {
        !entry.text.isEmpty && entry.text.allSatisfy(\.isWhitespace)
    }
}

/// What a key down means in search mode (docs/ARCHITECTURE.md, "Search mode" key table). Pure.
enum SearchKey: Equatable {
    case exit
    /// A text key: append what it types to the query.
    case text
    case space
    /// ⇧ + a hint-alphabet letter while labels are shown: type that label letter.
    case label(String)
    case backspace
    /// ⌥Backspace
    case deleteWord
    /// ⌘Backspace
    case clear
    case next
    case previous
    /// Return with its modifiers: act on the focused match.
    case activate(PointerAction, Modifiers)
    /// Consumed, ignored.
    case ignore

    /// Keys that only edit the query (they need no matches, so they apply while the scan or a ranking runs).
    var editsQueryOnly: Bool {
        switch self {
        case .text, .space, .backspace, .deleteWord, .clear: return true
        default: return false
        }
    }
}

enum SearchKeyRouter {
    /// - Esc → exit. Backspace (⌥ word, ⌘ all). Tab / ↓ / ⌃N → next, ⇧Tab / ↑ / ⌃P → previous.
    /// - Return → `returnAction`. Space (without ⌘ / ⌃) → space.
    /// - ⇧ + an alphabet letter (no ⌥ ⌘ ⌃) → label, when `labelsShown`.
    /// - Any other key with ⌘ or ⌃, or another non-printing key → ignore.
    /// - A printing key (it has a base character or text) → text.
    static func route(_ event: KeyEvent, alphabet: Set<String>, labelsShown: Bool) -> SearchKey {
        let mods = event.modifiers
        let shortcut = mods.contains(.command) || mods.contains(.control)
        switch event.special {
        case .escape:
            return .exit
        case .backspace:
            if mods.contains(.command) { return .clear }
            if mods.contains(.option) { return .deleteWord }
            return .backspace
        case .tab:
            return mods.contains(.shift) ? .previous : .next
        case .arrowDown:
            return .next
        case .arrowUp:
            return .previous
        case .returnKey:
            if event.isRepeat { return .ignore }
            let (action, clickModifiers) = returnAction(mods)
            return .activate(action, clickModifiers)
        case .space:
            return shortcut ? .ignore : .space
        case .some:
            return .ignore
        case nil:
            break
        }
        if mods.contains(.control), !mods.contains(.command) {
            switch event.character {
            case "n": return .next
            case "p": return .previous
            default: return .ignore
            }
        }
        if shortcut { return .ignore }
        if labelsShown, mods.contains(.shift), !mods.contains(.option), let c = event.character,
           alphabet.contains(c) {
            return event.isRepeat ? .ignore : .label(c)
        }
        guard event.character != nil || event.text != nil else { return .ignore }
        return .text
    }

    /// Return → left click; ⇧ → right click; ⌥ → move (hover); ⌘ → ⌘-click; ⌃ → double click.
    /// With several modifiers the first in the order ⌃ ⌘ ⌥ ⇧ wins.
    static func returnAction(_ modifiers: Modifiers) -> (PointerAction, Modifiers) {
        if modifiers.contains(.control) { return (.doubleClick, []) }
        if modifiers.contains(.command) { return (.leftClick, [.command]) }
        if modifiers.contains(.option) { return (.move, []) }
        if modifiers.contains(.shift) { return (.rightClick, []) }
        return (.leftClick, [])
    }
}

/// Search mode's state machine, without side effects: the query, the ranked matches, their labels, the focused
/// match and the label being typed. `SearchMode` feeds it key downs and applies the outcomes.
///
/// Ranking: with `setRanker` every query edit ranks synchronously. With `beginRanking` (search mode: ranking a big
/// index must not run inside the event tap callback) every query edit leaves a `RankRequest` for the owner, who runs
/// it off the main thread and hands the result to `rankingFinished`; only the newest query is ranked, results of
/// older ones are dropped.
///
/// While the matches are not current (before the scan's results arrive, or while the newest query is being ranked)
/// query edits apply at once, so the bar shows what is typed; keys that need matches (navigation, Return, label
/// letters) are queued, and so is every key after them, so the replay keeps the typed order.
///
/// Auto-repeats of a key whose initial key down the session did not get (the `/` that opened search from hint mode,
/// still held) are ignored.
struct SearchSession {
    enum Outcome: Equatable {
        /// Nothing visible changed.
        case none
        /// Query, matches, labels or focus changed.
        case redraw
        /// Act on target `target` (an index into the reading-ordered targets).
        case perform(target: Int, action: PointerAction, modifiers: Modifiers)
        /// A label letter or Return found nothing to click (feedback sound).
        case noMatch
        case exit
    }

    /// One labeled match.
    struct LabeledMatch: Equatable {
        var label: String
        var target: Int
        var focused: Bool
    }

    /// A ranking for the owner to run (`takeRankRequest`); its result goes to `rankingFinished`.
    struct RankRequest: Equatable {
        /// The query edit it ranks; results for an older one are dropped.
        var generation: Int
        var queries: [SearchQuery]
    }

    let alphabet: String
    let maxLabels: Int
    let autoClickSingleMatch: Bool

    private let alphabetSet: Set<String>
    private let typing: SearchTyping
    private let alternatives: ([KeyboardLayouts.Stroke]) -> [String]
    /// Synchronous ranker (`setRanker`); nil with asynchronous ranking.
    private var ranker: (([SearchQuery]) -> [Int])?
    /// The targets can be ranked (`setRanker` or `beginRanking` was called).
    private var canRank = false
    /// Bumped by every query edit.
    private var generation = 0
    /// The query edit `matches` belong to; nil before the first ranking.
    private var rankedGeneration: Int?
    /// The newest query's ranking, until the owner takes it.
    private var request: RankRequest?
    private var pending: [KeyEvent] = []
    /// Key codes whose initial key down the session got (their auto-repeats count).
    private var keysDown: Set<UInt16> = []

    private(set) var query = SearchQueryBuffer()
    /// Matching target indices, best first (all of them, not only the labeled ones).
    private(set) var matches: [Int] = []
    /// Labels of the first `maxLabels` matches, in rank order.
    private(set) var labels: [String] = []
    /// Index into `labels` of the focused match; nil when nothing matches.
    private(set) var focused: Int?
    private(set) var labelMatcher = LabelMatcher(labels: [])
    /// The last query change appended text (autoClickSingleMatch only reacts to typing, not to deleting).
    private var typedLast = false

    /// Weight of a query read in another keyboard layout.
    static let alternativeWeight = 0.9
    /// Alternative layouts are tried from this many typed characters on.
    static let alternativeMinimumLength = 2

    init(alphabet: String, maxResults: Int, autoClickSingleMatch: Bool, typing: SearchTyping,
         alternatives: @escaping ([KeyboardLayouts.Stroke]) -> [String]) {
        self.alphabet = alphabet
        alphabetSet = Set(alphabet.map { String($0) })
        maxLabels = max(1, maxResults)
        self.autoClickSingleMatch = autoClickSingleMatch
        self.typing = typing
        self.alternatives = alternatives
    }

    /// The matches belong to the current query (no scan or ranking outstanding).
    var isReady: Bool { canRank && rankedGeneration == generation }

    /// The typed text plus a pending dead key as one string (the bar draws the pending key separately, dimmed:
    /// `SearchBarState.pending`).
    var displayQuery: String { query.text + (pendingDeadKey ?? "") }

    /// Spacing form of a dead key waiting for the next stroke ("^"), nil when none is pending.
    var pendingDeadKey: String? { typing.pendingDeadKey }

    var labeledMatches: [LabeledMatch] {
        zip(labels, matches).enumerated().map { i, pair in
            LabeledMatch(label: pair.0, target: pair.1, focused: i == focused)
        }
    }

    // MARK: - Input

    /// The scan finished: `rank` ranks targets for queries, synchronously on every query edit. Computes the
    /// matches, then replays the queued keys, stopping at the first outcome that ends the mode. Returns that
    /// outcome, else `.noMatch` when a replayed key found nothing to click (redraw too), else `.redraw`.
    mutating func setRanker(_ rank: @escaping ([SearchQuery]) -> [Int]) -> Outcome {
        ranker = rank
        canRank = true
        setMatches(rank(queries), generation: generation)
        return matchesArrived()
    }

    /// The scan finished; the targets are ranked asynchronously from now on: the current query's ranking waits in
    /// `takeRankRequest`, queued keys wait for its result.
    mutating func beginRanking() {
        canRank = true
        if !isReady { request = RankRequest(generation: generation, queries: queries) }
    }

    /// The ranking to run now, if any: the newest query's (asynchronous ranking only). Taking it clears it.
    mutating func takeRankRequest() -> RankRequest? {
        defer { request = nil }
        return request
    }

    /// The owner ranked `generation`'s queries. A result for an older query edit changes nothing (`.none`; the
    /// newer one has its own request). Otherwise the matches become current, then as in `setRanker`: a single
    /// match after typing is clicked (`autoClickSingleMatch`), else the queued keys replay in order, stopping at
    /// the first outcome that ends the mode. Returns that outcome, else `.noMatch` when a replayed key found nothing
    /// to click (redraw too), else `.redraw`.
    mutating func rankingFinished(generation finished: Int, matches ranked: [Int]) -> Outcome {
        guard canRank, finished == generation, rankedGeneration != generation else { return .none }
        setMatches(ranked, generation: finished)
        return matchesArrived()
    }

    /// A key down (the mode passes modifier events and key ups through without calling this).
    mutating func handle(_ event: KeyEvent) -> Outcome {
        // While the matches are not current, a shifted alphabet letter may be meant as a label: queue it.
        let key = SearchKeyRouter.route(event, alphabet: alphabetSet, labelsShown: isReady ? !labels.isEmpty : true)
        if key == .exit {
            typing.reset()
            return .exit
        }
        if event.isRepeat {
            guard keysDown.contains(event.keyCode) else { return .none }
        } else {
            keysDown.insert(event.keyCode)
        }
        if !isReady {
            if key == .ignore { return .none }
            if pending.isEmpty && key.editsQueryOnly { return apply(key, event: event) }
            pending.append(event)
            return .none
        }
        return apply(key, event: event)
    }

    /// Drops a pending dead key (mode exit).
    func reset() { typing.reset() }

    // MARK: - Private

    private mutating func apply(_ key: SearchKey, event: KeyEvent) -> Outcome {
        switch key {
        case .exit:
            typing.reset()
            return .exit
        case .ignore:
            return .none
        case .text:
            let stroke = Self.stroke(event)
            guard let text = typing.type(stroke) ?? event.text ?? event.character else { return .none }
            // "" is a dead key waiting for the next stroke; anything else that types nothing is ignored.
            if text.isEmpty && typing.pendingDeadKey == nil { return .none }
            return append(stroke, text: text)
        case .space:
            let stroke = Self.stroke(event)
            let produced = typing.type(stroke) ?? event.text ?? " "
            return append(stroke, text: produced.isEmpty ? " " : produced)
        case .label(let c):
            switch labelMatcher.type(c) {
            case .partial:
                return .redraw
            case .matched(let index):
                guard matches.indices.contains(index) else { return .noMatch }
                return .perform(target: matches[index], action: .leftClick, modifiers: [])
            case .noMatch:
                return .noMatch
            }
        case .backspace:
            if !labelMatcher.typed.isEmpty {
                labelMatcher.backspace()
                return .redraw
            }
            if typing.pendingDeadKey != nil {
                // The pending dead key is the last stroke (its text is still empty): drop both.
                typing.reset()
                return delete { $0.removeLast() } ?? .redraw
            }
            return delete { $0.removeLast() } ?? .none
        case .deleteWord:
            let hadDeadKey = typing.pendingDeadKey != nil
            typing.reset()
            return delete { $0.removeLastWord() } ?? (hadDeadKey ? .redraw : .none)
        case .clear:
            let hadDeadKey = typing.pendingDeadKey != nil
            typing.reset()
            return delete { $0.clear() } ?? (hadDeadKey ? .redraw : .none)
        case .next, .previous:
            guard !labels.isEmpty else { return .none }
            let count = labels.count
            let current = focused ?? 0
            focused = key == .next ? (current + 1) % count : (current - 1 + count) % count
            labelMatcher.reset()
            return .redraw
        case .activate(let action, let modifiers):
            guard let focused, matches.indices.contains(focused) else { return .noMatch }
            return .perform(target: matches[focused], action: action, modifiers: modifiers)
        }
    }

    /// Typing: appends, re-ranks, and clicks a single match when `autoClickSingleMatch` is on (with asynchronous
    /// ranking, once the result arrives).
    private mutating func append(_ stroke: KeyboardLayouts.Stroke, text: String) -> Outcome {
        query.append(stroke, text: text)
        return queryChanged(typed: true)
    }

    /// A deletion that may change nothing; nil when it did not.
    private mutating func delete(_ edit: (inout SearchQueryBuffer) -> Bool) -> Outcome? {
        guard edit(&query) else { return nil }
        return queryChanged(typed: false)
    }

    /// The query changed, so the matches are stale. A synchronous ranker re-ranks now; otherwise the newest query's
    /// ranking waits in `takeRankRequest` (replacing an older one) and the old labels stay until its result.
    private mutating func queryChanged(typed: Bool) -> Outcome {
        typedLast = typed
        generation &+= 1
        labelMatcher = LabelMatcher(labels: labels)
        guard canRank else { return .redraw }
        guard let ranker else {
            request = RankRequest(generation: generation, queries: queries)
            return .redraw
        }
        setMatches(ranker(queries), generation: generation)
        return (typed ? autoClick() : nil) ?? .redraw
    }

    /// Ranked targets of the query edit `generation`: labels go to the best matches; the first one is focused.
    private mutating func setMatches(_ ranked: [Int], generation edit: Int) {
        matches = ranked
        labels = LabelGenerator.labels(count: min(ranked.count, maxLabels), alphabet: alphabet)
        labelMatcher = LabelMatcher(labels: labels)
        focused = labels.isEmpty ? nil : 0
        rankedGeneration = edit
    }

    /// The matches just became current: auto-click after typing, else replay the queued keys (see `setRanker`).
    /// A replayed key that found nothing to click makes the result `.noMatch` (the matches changed too, so the owner
    /// redraws as well), so its feedback sound is not lost.
    private mutating func matchesArrived() -> Outcome {
        if typedLast, let click = autoClick() {
            pending.removeAll()
            return click
        }
        let queued = pending
        pending.removeAll()
        var missed = false
        for event in queued {
            let outcome = handle(event)
            switch outcome {
            case .perform, .exit: return outcome
            case .noMatch: missed = true
            case .none, .redraw: continue
            }
        }
        return missed ? .noMatch : .redraw
    }

    private func autoClick() -> Outcome? {
        guard autoClickSingleMatch, isReady, matches.count == 1 else { return nil }
        return .perform(target: matches[0], action: .leftClick, modifiers: [])
    }

    /// The queries for the current input: the typed text (weight 1) and, from 2 characters on, the same strokes
    /// read in the other enabled layouts (weight 0.9).
    var queries: [SearchQuery] {
        let text = query.text
        var result = [SearchQuery(text: text, weight: 1.0)]
        let length = text.filter { !$0.isWhitespace }.count
        if length >= Self.alternativeMinimumLength {
            var seen: Set<String> = [text]
            for alternative in alternatives(query.strokes) where !alternative.isEmpty {
                guard seen.insert(alternative).inserted else { continue }
                result.append(SearchQuery(text: alternative, weight: Self.alternativeWeight))
            }
        }
        return result
    }

    static func stroke(_ event: KeyEvent) -> KeyboardLayouts.Stroke {
        KeyboardLayouts.Stroke(keyCode: event.keyCode, modifiers: event.modifiers.intersection([.shift, .option]),
                               capsLock: event.capsLock)
    }
}

/// Reading order of targets (like hint mode): rows of `visibleFrame.minY` bucketed by 8 pt, then minX
/// (ties: minY, then scan order). Pure.
enum SearchReadingOrder {
    static let rowBucket: CGFloat = 8

    /// Indices into `frames` in reading order.
    static func order(_ frames: [CGRect]) -> [Int] {
        let keyed = frames.enumerated().map { offset, frame -> (row: Int, x: CGFloat, y: CGFloat, i: Int) in
            let y = frame.minY
            let row = y.isFinite ? Int((y / rowBucket).rounded(.down)) : Int.max
            return (row, frame.minX, y, offset)
        }
        return keyed.sorted { a, b in
            if a.row != b.row { return a.row < b.row }
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            return a.i < b.i
        }.map(\.i)
    }

    /// The fields a target is searched by: its scanned search text, or its title as a name when the scanner
    /// collected none for it.
    static func fields(searchText: [SearchField], title: String?) -> [SearchField] {
        if !searchText.isEmpty { return searchText }
        guard let title, !title.isEmpty else { return [] }
        return [.name(title)]
    }
}
