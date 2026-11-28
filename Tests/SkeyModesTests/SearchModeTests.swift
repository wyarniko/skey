import CoreGraphics
import Foundation
import Testing
@testable import SkeyCore
@testable import SkeyModes
import SkeyOverlay
@testable import SkeyPlatform

// Pure parts of search mode only: no scan, no overlay, no posted events.

private func key(_ code: UInt16, _ character: String? = nil, mods: Modifiers = [], isRepeat: Bool = false,
                 text: String? = nil) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .down, isRepeat: isRepeat, modifiers: mods, character: character, text: text)
}

/// Letter key for `c` (ANSI position), as the interceptor reports it.
private func letter(_ c: Character, mods: Modifiers = []) -> KeyEvent {
    let s = String(c)
    let code = KeyCode.ansiKeyCode(for: c) ?? 0
    return key(code, s, mods: mods, text: mods.contains(.shift) ? s.uppercased() : s)
}

private func stroke(_ code: UInt16) -> KeyboardLayouts.Stroke {
    KeyboardLayouts.Stroke(keyCode: code, modifiers: [])
}

/// Typing session double: types the event's base character, except that `deadKeyCode` is a "^" dead key that
/// composes with "e" into "ê" (and with anything else into "^" + it). `available == false` mimics an input method.
private final class FakeTyping: SearchTyping {
    var deadKeyCode: UInt16 = KeyCode.six
    var available = true
    var characters: [UInt16: String] = [:]
    private(set) var pendingDeadKey: String?
    private(set) var resets = 0

    func type(_ stroke: KeyboardLayouts.Stroke) -> String? {
        guard available else { return nil }
        if stroke.keyCode == deadKeyCode {
            pendingDeadKey = "^"
            return ""
        }
        var text = characters[stroke.keyCode] ?? ""
        if stroke.modifiers.contains(.shift) { text = text.uppercased() }
        if pendingDeadKey != nil {
            pendingDeadKey = nil
            return text == "e" ? "ê" : "^" + text
        }
        return text
    }

    func reset() {
        pendingDeadKey = nil
        resets += 1
    }

    init() {
        for c in "abcdefghijklmnopqrstuvwxyz" {
            if let code = KeyCode.ansiKeyCode(for: c) { characters[code] = String(c) }
        }
        characters[KeyCode.space] = " "
        characters[KeyCode.slash] = "/"
    }
}

extension KeyCode {
    /// ANSI "6" (kVK_ANSI_6), the fake dead key.
    fileprivate static let six: UInt16 = 0x16
}

/// Ranks like a tiny search index: targets whose name contains any query (case-insensitive), in name order of
/// appearance; records the queries it was asked.
private final class FakeRanker {
    let names: [String]
    private(set) var asked: [[SearchQuery]] = []

    init(_ names: [String]) { self.names = names }

    func rank(_ queries: [SearchQuery]) -> [Int] {
        asked.append(queries)
        let needles = queries.map { $0.text.lowercased().filter { !$0.isWhitespace } }.filter { !$0.isEmpty }
        guard !needles.isEmpty else { return [] }
        return names.indices.filter { i in needles.contains { names[i].lowercased().contains($0) } }
    }
}

private func session(maxResults: Int = 40, autoClick: Bool = false, typing: FakeTyping = FakeTyping(),
                     alternatives: @escaping ([KeyboardLayouts.Stroke]) -> [String] = { _ in [] }) -> SearchSession {
    SearchSession(alphabet: "sadfjkl", maxResults: maxResults, autoClickSingleMatch: autoClick, typing: typing,
                  alternatives: alternatives)
}

private func type(_ text: String, into s: inout SearchSession) -> SearchSession.Outcome {
    var last = SearchSession.Outcome.none
    for c in text {
        last = c == " " ? s.handle(key(KeyCode.space, text: " ")) : s.handle(letter(c))
    }
    return last
}

@Suite struct SearchQueryBufferTests {
    @Test func appendAndRemove() {
        var q = SearchQueryBuffer()
        q.append(stroke(KeyCode.a), text: "a")
        q.append(stroke(KeyCode.b), text: "b")
        #expect(q.text == "ab")
        #expect(q.strokes.map(\.keyCode) == [KeyCode.a, KeyCode.b])
        #expect(q.removeLast() == true)
        #expect(q.text == "a")
        #expect(q.removeLast() == true)
        #expect(q.removeLast() == false)
        #expect(q.isEmpty)
    }

    @Test func removingAComposedCharacterDropsItsDeadKey() {
        var q = SearchQueryBuffer()
        q.append(stroke(KeyCode.a), text: "a")
        q.append(stroke(KeyCode.six), text: "") // dead key
        q.append(stroke(KeyCode.e), text: "ê")
        #expect(q.text == "aê")
        q.removeLast()
        #expect(q.text == "a")
        #expect(q.entries.count == 1)
    }

    @Test func removeLastWordAndClear() {
        var q = SearchQueryBuffer()
        for (code, t) in [(KeyCode.a, "a"), (KeyCode.b, "b"), (KeyCode.space, " "), (KeyCode.c, "c"),
                          (KeyCode.space, " "), (KeyCode.space, " ")] {
            q.append(stroke(code), text: t)
        }
        #expect(q.removeLastWord() == true)
        #expect(q.text == "ab ")
        #expect(q.removeLastWord() == true)
        #expect(q.text == "")
        #expect(q.removeLastWord() == false)
        q.append(stroke(KeyCode.a), text: "a")
        #expect(q.clear() == true)
        #expect(q.clear() == false)
    }
}

@Suite struct SearchKeyRouterTests {
    let alphabet: Set<String> = ["s", "a", "d", "f"]

    func route(_ e: KeyEvent, labels: Bool = true) -> SearchKey {
        SearchKeyRouter.route(e, alphabet: alphabet, labelsShown: labels)
    }

    @Test func editingKeys() {
        #expect(route(key(KeyCode.escape)) == .exit)
        #expect(route(key(KeyCode.backspace)) == .backspace)
        #expect(route(key(KeyCode.backspace, mods: [.option])) == .deleteWord)
        #expect(route(key(KeyCode.backspace, mods: [.command])) == .clear)
        #expect(route(key(KeyCode.space, text: " ")) == .space)
        #expect(route(key(KeyCode.space, mods: [.control])) == .ignore)
    }

    @Test func navigation() {
        #expect(route(key(KeyCode.tab)) == .next)
        #expect(route(key(KeyCode.tab, mods: [.shift])) == .previous)
        #expect(route(key(KeyCode.arrowDown)) == .next)
        #expect(route(key(KeyCode.arrowUp)) == .previous)
        #expect(route(key(KeyCode.n, "n", mods: [.control])) == .next)
        #expect(route(key(KeyCode.p, "p", mods: [.control])) == .previous)
        #expect(route(key(KeyCode.x, "x", mods: [.control])) == .ignore)
        #expect(route(key(KeyCode.arrowLeft)) == .ignore)
        #expect(route(key(KeyCode.pageDown)) == .ignore)
    }

    @Test func returnVariants() {
        #expect(route(key(KeyCode.returnKey)) == .activate(.leftClick, []))
        #expect(route(key(KeyCode.returnKey, mods: [.shift])) == .activate(.rightClick, []))
        #expect(route(key(KeyCode.returnKey, mods: [.option])) == .activate(.move, []))
        #expect(route(key(KeyCode.returnKey, mods: [.command])) == .activate(.leftClick, [.command]))
        #expect(route(key(KeyCode.returnKey, mods: [.control])) == .activate(.doubleClick, []))
        #expect(route(key(KeyCode.keypadEnter)) == .activate(.leftClick, []))
        #expect(route(key(KeyCode.returnKey, isRepeat: true)) == .ignore)
        #expect(SearchKeyRouter.returnAction([.control, .command, .shift]).0 == .doubleClick)
        #expect(SearchKeyRouter.returnAction([.option, .shift]).0 == .move)
    }

    @Test func textAndLabels() {
        #expect(route(letter("s")) == .text)
        #expect(route(letter("s", mods: [.shift])) == .label("s"))
        #expect(route(letter("s", mods: [.shift]), labels: false) == .text)
        #expect(route(letter("x", mods: [.shift])) == .text) // not in the alphabet
        #expect(route(letter("s", mods: [.shift, .option])) == .text)
        #expect(route(letter("s", mods: [.option])) == .text)
        #expect(route(letter("s", mods: [.command])) == .ignore)
        #expect(route(key(0x60)) == .ignore) // F5: no character, no text
        #expect(route(key(KeyCode.semicolon, ";")) == .text)
        #expect(route(key(KeyCode.a, nil, text: "ф")) == .text)
    }
}

@Suite struct SearchSessionTests {
    let names = ["Save", "Save As…", "Open", "Close Window", "Settings"]

    @Test func typingRanksAndLabelsMatches() {
        let ranker = FakeRanker(names)
        var s = session()
        _ = s.setRanker(ranker.rank)
        #expect(s.matches.isEmpty) // empty query matches nothing
        #expect(type("sav", into: &s) == .redraw)
        #expect(s.displayQuery == "sav")
        #expect(s.matches == [0, 1])
        #expect(s.labels == ["s", "a"])
        #expect(s.focused == 0)
        #expect(s.labeledMatches == [SearchSession.LabeledMatch(label: "s", target: 0, focused: true),
                                     SearchSession.LabeledMatch(label: "a", target: 1, focused: false)])
    }

    @Test func maxResultsLimitsLabelsNotMatches() {
        let ranker = FakeRanker(names)
        var s = session(maxResults: 1)
        _ = s.setRanker(ranker.rank)
        _ = type("s", into: &s)
        #expect(s.matches == [0, 1, 3, 4])
        #expect(s.labels == ["s"])
        // Navigation only walks the labeled matches.
        #expect(s.handle(key(KeyCode.tab)) == .redraw)
        #expect(s.focused == 0)
    }

    @Test func focusWrapsBothWays() {
        let ranker = FakeRanker(names)
        var s = session()
        _ = s.setRanker(ranker.rank)
        _ = type("s", into: &s) // Save, Save As…, Close Window, Settings
        #expect(s.handle(key(KeyCode.tab, mods: [.shift])) == .redraw)
        #expect(s.focused == 3)
        _ = s.handle(key(KeyCode.arrowDown))
        #expect(s.focused == 0)
        _ = s.handle(key(KeyCode.n, "n", mods: [.control]))
        _ = s.handle(key(KeyCode.n, "n", mods: [.control]))
        #expect(s.focused == 2)
        #expect(s.handle(key(KeyCode.returnKey, mods: [.shift])) == .perform(target: 3, action: .rightClick,
                                                                              modifiers: []))
    }

    @Test func shiftLettersTypeLabels() {
        let ranker = FakeRanker(names)
        var s = session()
        _ = s.setRanker(ranker.rank)
        _ = type("s", into: &s)
        #expect(s.handle(letter("a", mods: [.shift])) == .perform(target: 1, action: .leftClick, modifiers: []))
        #expect(s.handle(letter("k", mods: [.shift])) == .noMatch) // only 4 labels: s a d f
    }

    @Test func backspaceRemovesLabelLetterFirst() {
        let ranker = FakeRanker((0 ..< 30).map { "item \($0)" })
        var s = session()
        _ = s.setRanker(ranker.rank)
        _ = type("item", into: &s)
        #expect(s.labels.count == 30) // 7-letter alphabet → two-letter labels
        #expect(s.handle(letter("f", mods: [.shift])) == .redraw)
        #expect(s.labelMatcher.typed == "f")
        #expect(s.handle(key(KeyCode.backspace)) == .redraw)
        #expect(s.labelMatcher.typed == "")
        #expect(s.displayQuery == "item")
        #expect(s.handle(key(KeyCode.backspace)) == .redraw)
        #expect(s.displayQuery == "ite")
        #expect(s.handle(key(KeyCode.backspace, mods: [.command])) == .redraw)
        #expect(s.displayQuery == "")
        #expect(s.handle(key(KeyCode.backspace)) == .none)
    }

    @Test func returnWithoutMatchIsNoMatch() {
        var s = session()
        _ = s.setRanker(FakeRanker(names).rank)
        _ = type("zzz", into: &s)
        #expect(s.matches.isEmpty)
        #expect(s.focused == nil)
        #expect(s.handle(key(KeyCode.returnKey)) == .noMatch)
        #expect(s.handle(key(KeyCode.tab)) == .none)
    }

    @Test func autoClickSingleMatchOnTypingOnly() {
        var s = session(autoClick: true)
        _ = s.setRanker(FakeRanker(names).rank)
        #expect(type("se", into: &s) == .redraw) // Settings… and nothing else? "se" also hits "Close"
        #expect(s.matches == [3, 4])
        #expect(s.handle(letter("t")) == .perform(target: 4, action: .leftClick, modifiers: []))
    }

    @Test func autoClickIgnoresDeletion() {
        var s = session(autoClick: true)
        _ = s.setRanker(FakeRanker(["alpha", "alpine", "beta"]).rank)
        _ = type("alp", into: &s)
        #expect(s.matches == [0, 1])
        // "alpx" matches nothing, deleting back to "alp" leaves two; deleting never clicks.
        _ = s.handle(letter("x"))
        #expect(s.handle(key(KeyCode.backspace)) == .redraw)
        #expect(s.matches == [0, 1])
    }

    @Test func keysBeforeResultsAreReplayedInOrder() {
        let ranker = FakeRanker(names)
        var s = session()
        #expect(!s.isReady)
        // Query edits show at once.
        #expect(type("op", into: &s) == .redraw)
        #expect(s.displayQuery == "op")
        #expect(s.matches.isEmpty)
        // Return needs a match: queued, and so is everything after it.
        #expect(s.handle(key(KeyCode.returnKey)) == .none)
        #expect(s.handle(letter("x")) == .none)
        #expect(s.displayQuery == "op")
        #expect(s.setRanker(ranker.rank) == .perform(target: 2, action: .leftClick, modifiers: []))
    }

    @Test func shiftLetterBeforeResultsWaitsForLabels() {
        var s = session()
        _ = type("sa", into: &s)
        #expect(s.handle(letter("a", mods: [.shift])) == .none)
        #expect(s.setRanker(FakeRanker(names).rank) == .perform(target: 1, action: .leftClick, modifiers: []))
    }

    @Test func shiftLetterWithoutLabelsIsText() {
        var s = session()
        _ = s.setRanker(FakeRanker(names).rank)
        #expect(s.handle(letter("s", mods: [.shift])) == .redraw)
        #expect(s.displayQuery == "S")
        #expect(s.matches == [0, 1, 3, 4])
    }

    @Test func escapeExitsEvenWhileScanning() {
        let typing = FakeTyping()
        var s = session(typing: typing)
        #expect(s.handle(key(KeyCode.escape)) == .exit)
        #expect(typing.resets == 1)
    }

    @Test func deadKeysCompose() {
        let typing = FakeTyping()
        var s = session(typing: typing)
        _ = s.setRanker(FakeRanker(["fête"]).rank)
        _ = type("f", into: &s)
        #expect(s.handle(key(KeyCode.six, "6")) == .redraw)
        #expect(s.displayQuery == "f^")
        #expect(s.query.text == "f")
        _ = s.handle(letter("e"))
        #expect(s.displayQuery == "fê")
        _ = type("te", into: &s)
        #expect(s.matches == [0])
        // Backspace over the composed character removes both strokes.
        _ = s.handle(key(KeyCode.backspace))
        _ = s.handle(key(KeyCode.backspace))
        _ = s.handle(key(KeyCode.backspace))
        #expect(s.displayQuery == "f")
        #expect(s.query.entries.count == 1)
    }

    @Test func strokesThatTypeNothingAreIgnored() {
        let typing = FakeTyping()
        typing.characters[KeyCode.x] = ""
        var s = session(typing: typing)
        _ = s.setRanker(FakeRanker(names).rank)
        #expect(s.handle(letter("x")) == .none)
        #expect(s.query.isEmpty)
    }

    @Test func backspaceDropsAPendingDeadKey() {
        let typing = FakeTyping()
        var s = session(typing: typing)
        _ = s.setRanker(FakeRanker(names).rank)
        _ = type("a", into: &s)
        _ = s.handle(key(KeyCode.six, "6"))
        #expect(s.handle(key(KeyCode.backspace)) == .redraw)
        #expect(typing.pendingDeadKey == nil)
        #expect(s.displayQuery == "a")
    }

    @Test func inputMethodFallsBackToEventText() {
        let typing = FakeTyping()
        typing.available = false
        var s = session(typing: typing)
        _ = s.setRanker(FakeRanker(["Файл"]).rank)
        _ = s.handle(key(KeyCode.a, "a", text: "ф"))
        #expect(s.displayQuery == "ф")
        #expect(s.matches == [0])
        // No text from the event either: the base character.
        _ = s.handle(key(KeyCode.b, "b"))
        #expect(s.displayQuery == "фb")
    }

    @Test func alternativeLayoutsFromTwoCharacters() {
        let ranker = FakeRanker(["Привет", "Other"])
        var asked: [[KeyboardLayouts.Stroke]] = []
        var s = session(alternatives: { strokes in
            asked.append(strokes)
            return strokes.count == 2 ? ["пр", "gh"] : ["п"]
        })
        _ = s.setRanker(ranker.rank)
        _ = type("g", into: &s)
        #expect(ranker.asked.last == [SearchQuery(text: "g", weight: 1.0)])
        #expect(s.matches.isEmpty)
        _ = type("h", into: &s)
        // The current text itself is not repeated as an alternative.
        #expect(ranker.asked.last == [SearchQuery(text: "gh", weight: 1.0), SearchQuery(text: "пр", weight: 0.9)])
        #expect(s.matches == [0])
        #expect(asked.last?.map(\.keyCode) == [KeyCode.g, KeyCode.h])
    }

    @Test func spacesTypeButDoNotCountAsCharacters() {
        let ranker = FakeRanker(names)
        var calls = 0
        var s = session(alternatives: { _ in calls += 1; return [] })
        _ = s.setRanker(ranker.rank)
        _ = type("a ", into: &s)
        #expect(s.displayQuery == "a ")
        #expect(calls == 0)
        _ = s.handle(key(KeyCode.backspace, mods: [.option]))
        #expect(s.displayQuery == "")
    }
}

@Suite struct SearchSessionAsyncRankingTests {
    let names = ["Save", "Save As…", "Open", "Close Window", "Settings"]

    /// Runs the session's ranking request with `ranker`, as SearchMode does off the main thread.
    private func answer(_ s: inout SearchSession, _ ranker: FakeRanker) -> SearchSession.Outcome? {
        guard let request = s.takeRankRequest() else { return nil }
        return s.rankingFinished(generation: request.generation, matches: ranker.rank(request.queries))
    }

    @Test func editsShowAtOnceAndAreRankedLater() throws {
        let ranker = FakeRanker(names)
        var s = session()
        s.beginRanking()
        #expect(answer(&s, ranker) == .redraw) // the empty query
        #expect(s.isReady)
        #expect(type("op", into: &s) == .redraw)
        #expect(s.displayQuery == "op")
        #expect(!s.isReady)
        #expect(ranker.asked.count == 1) // typing ranked nothing
        // Only the newest query waits to be ranked.
        let taken = s.takeRankRequest()
        let request = try #require(taken)
        #expect(request.queries == [SearchQuery(text: "op", weight: 1.0)])
        #expect(s.takeRankRequest() == nil)
        #expect(s.rankingFinished(generation: request.generation, matches: ranker.rank(request.queries)) == .redraw)
        #expect(s.matches == [2])
        #expect(s.isReady)
    }

    @Test func keysThatNeedMatchesWaitForTheNewestQuery() throws {
        let ranker = FakeRanker(names)
        var s = session()
        s.beginRanking()
        _ = answer(&s, ranker)
        _ = type("s", into: &s)
        let taken = s.takeRankRequest() // "s" is being ranked
        let first = try #require(taken)
        _ = type("et", into: &s)
        #expect(s.handle(key(KeyCode.returnKey)) == .none) // waits
        // The result for "s" is stale: nothing changes, the Return keeps waiting.
        #expect(s.rankingFinished(generation: first.generation, matches: ranker.rank(first.queries)) == .none)
        #expect(s.matches.isEmpty)
        #expect(answer(&s, ranker) == .perform(target: 4, action: .leftClick, modifiers: []))
    }

    @Test func aReplayedEditRanksAgainBeforeTheKeysAfterIt() {
        let ranker = FakeRanker(names)
        var s = session()
        s.beginRanking()
        _ = answer(&s, ranker)
        _ = type("s", into: &s)
        #expect(s.handle(key(KeyCode.tab)) == .none)
        #expect(s.handle(letter("a")) == .none) // behind the Tab
        #expect(s.handle(key(KeyCode.returnKey)) == .none)
        #expect(s.displayQuery == "s")
        // "s" ranked: Tab moves the focus, "a" edits the query, Return waits for "sa".
        #expect(answer(&s, ranker) == .redraw)
        #expect(s.displayQuery == "sa")
        #expect(!s.isReady)
        #expect(answer(&s, ranker) == .perform(target: 0, action: .leftClick, modifiers: []))
    }

    @Test func autoClickWaitsForTheResult() {
        let ranker = FakeRanker(names)
        var s = session(autoClick: true)
        s.beginRanking()
        _ = answer(&s, ranker)
        _ = type("se", into: &s)
        #expect(answer(&s, ranker) == .redraw)
        #expect(s.matches == [3, 4])
        #expect(s.handle(letter("t")) == .redraw)
        #expect(answer(&s, ranker) == .perform(target: 4, action: .leftClick, modifiers: []))
    }

    @Test func keysTypedDuringTheScanReplayAfterTheFirstRanking() {
        var s = session()
        _ = type("op", into: &s)
        #expect(s.takeRankRequest() == nil) // nothing to rank before the scan
        #expect(s.handle(key(KeyCode.returnKey)) == .none)
        s.beginRanking()
        #expect(answer(&s, FakeRanker(names)) == .perform(target: 2, action: .leftClick, modifiers: []))
    }

    @Test func aReplayedKeyThatFindsNothingStillReportsNoMatch() {
        // Synchronously, Return with nothing focused and a label letter that matches no label are `.noMatch`
        // (the "Funk" sound). Queued behind a ranking they must report it too.
        let ranker = FakeRanker(names)
        var s = session()
        s.beginRanking()
        _ = answer(&s, ranker)
        _ = type("zzz", into: &s)
        #expect(s.handle(key(KeyCode.returnKey)) == .none) // waits for "zzz"
        #expect(answer(&s, ranker) == .noMatch)
        #expect(s.isReady)
        // A label letter that matches no label, then a key that finds something: still `.noMatch` (one sound).
        var t = session()
        t.beginRanking()
        _ = answer(&t, ranker)
        _ = type("s", into: &t)
        #expect(t.handle(letter("k", mods: [.shift])) == .none) // only 4 labels: s a d f
        #expect(t.handle(key(KeyCode.tab)) == .none)
        #expect(answer(&t, ranker) == .noMatch)
        #expect(t.focused == 1)
        // A replay without misses is a plain redraw.
        var u = session()
        u.beginRanking()
        _ = answer(&u, ranker)
        _ = type("s", into: &u)
        #expect(u.handle(key(KeyCode.tab)) == .none)
        #expect(answer(&u, ranker) == .redraw)
    }

    @Test func keysQueuedDuringTheScanThatFindNothingReportNoMatch() {
        var s = session()
        _ = type("zzz", into: &s)
        #expect(s.handle(key(KeyCode.returnKey)) == .none)
        #expect(s.setRanker(FakeRanker(names).rank) == .noMatch)
    }
}

@Suite struct SearchSessionRepeatTests {
    @Test func repeatsOfAKeyPressedBeforeTheSessionAreIgnored() {
        // Hint mode hands over on the "/" key down; the still-held "/" keeps repeating into search mode.
        var s = session()
        _ = s.setRanker(FakeRanker(["a/b"]).rank)
        let slashRepeat = key(KeyCode.slash, "/", isRepeat: true, text: "/")
        for _ in 0 ..< 3 { #expect(s.handle(slashRepeat) == .none) }
        #expect(s.displayQuery == "")
        // A new press of "/" types, and so do its repeats.
        #expect(s.handle(key(KeyCode.slash, "/", text: "/")) == .redraw)
        #expect(s.handle(slashRepeat) == .redraw)
        #expect(s.displayQuery == "//")
    }

    @Test func repeatsOfKeysPressedInTheSessionStillWork() {
        var s = session()
        _ = s.setRanker(FakeRanker(["Save"]).rank)
        _ = type("sa", into: &s)
        #expect(s.handle(key(KeyCode.a, "a", isRepeat: true, text: "a")) == .redraw)
        #expect(s.displayQuery == "saa")
        _ = s.handle(key(KeyCode.backspace))
        #expect(s.handle(key(KeyCode.backspace, isRepeat: true)) == .redraw)
        #expect(s.displayQuery == "s")
    }
}

/// Search overlay recorder.
private final class SearchFakeOverlay: SearchOverlayDrawing {
    var bars: [SearchBarState] = []
    var hints: [HintOverlayState] = []
    var flashes: [String] = []
    var hideAllCount = 0

    func showHints(_ state: HintOverlayState) { hints.append(state) }
    func showGrid(_ state: GridOverlayState) {}
    func showHUD(_ text: String, screenPoint: CGPoint?) {}
    func flashHUD(_ text: String, duration: TimeInterval, screenPoint: CGPoint?) { flashes.append(text) }
    func hideHUD() {}
    func hideAll() { hideAllCount += 1 }
    func showSearchBar(_ state: SearchBarState) { bars.append(state) }
    func hideSearchBar() {}
}

/// Search mode driven with fakes: three buttons "Save", "Open", "Settings" left to right; rankings wait in
/// `rankings` until `finishRanking()` (as if they ran on the background queue).
@MainActor
private final class SearchHarness {
    static let frames = [CGRect(x: 10, y: 10, width: 60, height: 20), CGRect(x: 100, y: 10, width: 60, height: 20),
                         CGRect(x: 200, y: 10, width: 60, height: 20)]

    let pointer = ModeFakePointer(cursor: CGPoint(x: 300, y: 300))
    let overlay = SearchFakeOverlay()
    let scanner = ModeFakeScanner()
    let watch = ModeFakeMissionControlWatch()
    var preparation: HintScanPlan.Preparation = .plan(HintScanPlan(pid: 4242, options: ScanOptions()))
    /// Rankings asked for and not answered yet, oldest first.
    private(set) var rankings: [(queries: [SearchQuery], finish: () -> Void)] = []
    var handovers: [ModeKind] = []
    var finishes = 0
    /// Sounds the mode played (`general.playSounds` is on only with `init(playSounds: true)`).
    private(set) var sounds: [ModeSound] = []
    private(set) var mode: SearchMode!

    init(playSounds: Bool = false) {
        scanner.targets = zip(["Save", "Open", "Settings"], Self.frames).map { title, frame in
            UIElementTarget(element: ModeFakeTargets.element, role: "AXButton", subrole: nil, title: title,
                            frame: frame, visibleFrame: frame, isTextInput: false)
        }
        let env = SearchMode.Environment(
            pointer: pointer,
            overlay: overlay,
            scanner: scanner,
            hasFrontmostApp: { true },
            prepare: { [weak self] _, completion in
                if let self { completion(self.preparation) }
            },
            focusedWindowFrame: { completion in completion(nil) },
            rank: { [weak self] index, queries, completion in
                self?.rankings.append((queries, { completion(index.rank(queries: queries, limit: Int.max)) }))
            },
            makeTyping: { FakeTyping() },
            alternatives: { _ in [] },
            missionControlWatch: watch.watch,
            playSound: { [weak self] in self?.sounds.append($0) }
        )
        mode = SearchMode(configStore: ModeFakeStores.make { $0.general.playSounds = playSounds }, environment: env)
        mode.finish = { [weak self] in self?.finishes += 1 }
        mode.switchMode = { [weak self] kind in
            self?.handovers.append(kind)
            self?.mode.deactivate()
        }
    }

    /// Answers the oldest ranking.
    func finishRanking() {
        guard !rankings.isEmpty else { return }
        rankings.removeFirst().finish()
    }

    func down(_ c: Character) -> KeyDisposition { mode.handle(letter(c)) }
}

@MainActor
@Suite struct SearchModeTests {
    @Test func rankingRunsAfterTheKeyHandlerAndKeysKeepTheirOrder() {
        let h = SearchHarness()
        h.mode.activate()
        #expect(h.rankings.map(\.queries) == [[SearchQuery(text: "", weight: 1.0)]])
        h.finishRanking()
        #expect(h.down("s") == .consume)
        // The bar shows the query at once; the ranking waits for the background queue.
        #expect(h.overlay.bars.last?.query == "s")
        #expect(h.overlay.bars.last?.matchCount == 0)
        #expect(h.rankings.map(\.queries) == [[SearchQuery(text: "s", weight: 1.0)]])
        #expect(h.mode.handle(key(KeyCode.returnKey)) == .consume)
        #expect(h.pointer.calls.isEmpty)
        // "s" → Save, Settings; then the Return typed after it clicks the first.
        h.finishRanking()
        #expect(h.pointer.clicks == [.click(CGPoint(x: 40, y: 20), .left, 1, [])])
        #expect(h.finishes == 1)
    }

    @Test func onlyTheNewestQueryIsRankedNext() {
        let h = SearchHarness()
        h.mode.activate()
        h.finishRanking()
        _ = h.down("s")
        _ = h.down("e")
        _ = h.down("t")
        #expect(h.rankings.count == 1) // "s" still running; "se" never ranks
        h.finishRanking()
        #expect(h.rankings.map(\.queries) == [[SearchQuery(text: "set", weight: 1.0)]])
        h.finishRanking()
        #expect(h.overlay.bars.last?.matchCount == 1)
        #expect(h.overlay.hints.last?.labels.map { $0.anchor } == [SearchHarness.frames[2]])
        h.mode.deactivate()
    }

    @Test func missionControlOpeningOverTheBarHandsOverToTheWindowSwitcher() {
        let h = SearchHarness()
        h.mode.activate()
        #expect(h.watch.starts == 1)
        h.watch.open()
        #expect(h.handovers == [.windows])
        #expect(!h.watch.isRunning)
    }

    @Test func missionControlAtActivationHandsOverAtOnce() {
        let h = SearchHarness()
        h.preparation = .missionControl
        h.mode.activate()
        #expect(h.handovers == [.windows])
        #expect(h.watch.starts == 0)
        #expect(h.scanner.scans.isEmpty)
    }

    @Test func aReturnThatWaitedForTheRankingAndFindsNothingPlaysTheSoundAndRedraws() {
        let h = SearchHarness(playSounds: true)
        h.mode.activate()
        h.finishRanking()
        _ = h.down("z")
        #expect(h.mode.handle(key(KeyCode.returnKey)) == .consume) // waits for "z"
        #expect(h.sounds.isEmpty)
        let bars = h.overlay.bars.count
        h.finishRanking()
        #expect(h.sounds == [.noMatch])
        #expect(h.overlay.bars.count == bars + 1)
        #expect(h.overlay.bars.last?.matchCount == 0)
        #expect(h.pointer.clicks.isEmpty)
        h.mode.deactivate()
    }

    @Test func theHeldSlashOfAHintHandoverTypesNothing() {
        let h = SearchHarness()
        h.mode.activate()
        h.finishRanking()
        for _ in 0 ..< 3 {
            #expect(h.mode.handle(key(KeyCode.slash, "/", isRepeat: true, text: "/")) == .consume)
        }
        #expect(h.rankings.isEmpty)
        #expect(h.overlay.bars.last?.query == "")
        h.mode.deactivate()
    }
}

@Suite struct SearchBarPlacementTests {
    @Test func barFollowsTheLabels() {
        let display = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let window = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(SearchMode.barScreenPoint(filter: display, focusedWindow: window) == CGPoint(x: 2400, y: 540))
        #expect(SearchMode.barScreenPoint(filter: nil, focusedWindow: window) == CGPoint(x: 300, y: 250))
        #expect(SearchMode.barScreenPoint(filter: .null, focusedWindow: nil) == nil)
        #expect(SearchMode.barScreenPoint(filter: nil, focusedWindow: .zero) == nil)
    }
}

@Suite struct SearchReadingOrderTests {
    @Test func rowsThenColumns() {
        let frames = [
            CGRect(x: 300, y: 104, width: 10, height: 10), // row 13
            CGRect(x: 10, y: 200, width: 10, height: 10),
            CGRect(x: 100, y: 100, width: 10, height: 10), // row 12
            CGRect(x: 50, y: 106, width: 10, height: 10), // row 13, left of the first
        ]
        #expect(SearchReadingOrder.order(frames) == [2, 3, 0, 1])
        #expect(SearchReadingOrder.order([]) == [])
    }

    @Test func fieldsFallBackToTitle() {
        #expect(SearchReadingOrder.fields(searchText: [.help("Tip")], title: "Save") == [.help("Tip")])
        #expect(SearchReadingOrder.fields(searchText: [], title: "Save") == [.name("Save")])
        #expect(SearchReadingOrder.fields(searchText: [], title: "") == [])
        #expect(SearchReadingOrder.fields(searchText: [], title: nil) == [])
    }
}
