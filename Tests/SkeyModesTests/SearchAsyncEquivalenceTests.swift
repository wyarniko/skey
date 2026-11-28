import CoreGraphics
import Foundation
import Testing
@testable import SkeyCore
@testable import SkeyModes
@testable import SkeyPlatform

// Asynchronous search ranking (any completion timing, stale results dropped, keys queued behind a ranking) must end
// like synchronous ranking for the same keys, when autoClickSingleMatch is off (with it on, intermediate queries
// are legitimately never ranked): the same click, or the same query, focus, matches and typed label letters, and
// a no-match sound whenever the synchronous run has one. Pure: SearchSession only.

private struct LCG {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

private final class VTyping: SearchTyping {
    func type(_ stroke: KeyboardLayouts.Stroke) -> String? {
        for c in "abcdefghijklmnopqrstuvwxyz" where KeyCode.ansiKeyCode(for: c) == stroke.keyCode {
            return stroke.modifiers.contains(.shift) ? String(c).uppercased() : String(c)
        }
        if stroke.keyCode == KeyCode.space { return " " }
        return ""
    }
    var pendingDeadKey: String? { nil }
    func reset() {}
}

private func ev(_ code: UInt16, _ ch: String? = nil, mods: Modifiers = [], rep: Bool = false) -> KeyEvent {
    KeyEvent(keyCode: code, phase: .down, isRepeat: rep, modifiers: mods, character: ch,
             text: ch.map { mods.contains(.shift) ? $0.uppercased() : $0 })
}

private func letterEv(_ c: Character, mods: Modifiers = []) -> KeyEvent {
    ev(KeyCode.ansiKeyCode(for: c)!, String(c), mods: mods)
}

private func randomKeys(_ r: inout LCG, count: Int) -> [KeyEvent] {
    var keys: [KeyEvent] = []
    for _ in 0 ..< count {
        switch r.int(12) {
        case 0, 1, 2, 3: keys.append(letterEv(Array("aeostnr")[r.int(7)]))
        case 4: keys.append(ev(KeyCode.tab))
        case 5: keys.append(ev(KeyCode.tab, mods: [.shift]))
        case 6: keys.append(ev(KeyCode.backspace))
        case 7, 8: keys.append(letterEv(Array("sadf")[r.int(4)], mods: [.shift]))
        case 9: keys.append(ev(KeyCode.space, " "))
        case 10: keys.append(ev(KeyCode.returnKey))
        default: keys.append(letterEv(Array("aeostnr")[r.int(7)], mods: []))
        }
    }
    return keys
}

private func rank(_ names: [String], _ queries: [SearchQuery]) -> [Int] {
    let needles = queries.map { $0.text.lowercased().filter { !$0.isWhitespace } }.filter { !$0.isEmpty }
    guard !needles.isEmpty else { return [] }
    return names.indices.filter { i in needles.contains { names[i].lowercased().contains($0) } }
}

/// How a run ended. `noMatches` is compared only for runs that did not end in a click or an exit (a miss replayed
/// right before a click is not reported in either mode), and only as "at least one" (one replay reports one).
private struct End: Equatable {
    var terminal: SearchSession.Outcome?
    var noMatches: Int
    var query: String
    var focused: Int?
    var matches: [Int]
    var typedLabel: String

    var comparable: End {
        var end = self
        end.noMatches = terminal == nil ? min(noMatches, 1) : 0
        return end
    }
}

private func runSync(_ names: [String], _ keys: [KeyEvent], scanAfter: Int) -> End {
    var s = SearchSession(alphabet: "sadf", maxResults: 40, autoClickSingleMatch: false, typing: VTyping(),
                          alternatives: { _ in [] })
    var noMatches = 0
    func note(_ o: SearchSession.Outcome) -> SearchSession.Outcome? {
        switch o {
        case .perform, .exit: return o
        case .noMatch: noMatches += 1; return nil
        default: return nil
        }
    }
    for (i, k) in keys.enumerated() {
        if i == scanAfter, let t = note(s.setRanker { rank(names, $0) }) {
            return End(terminal: t, noMatches: noMatches, query: "", focused: nil, matches: [], typedLabel: "")
        }
        if let t = note(s.handle(k)) {
            return End(terminal: t, noMatches: noMatches, query: "", focused: nil, matches: [], typedLabel: "")
        }
    }
    if scanAfter >= keys.count, let t = note(s.setRanker { rank(names, $0) }) {
        return End(terminal: t, noMatches: noMatches, query: "", focused: nil, matches: [], typedLabel: "")
    }
    return End(terminal: nil, noMatches: noMatches, query: s.displayQuery, focused: s.focused, matches: s.matches,
               typedLabel: s.labelMatcher.typed)
}

private func runAsync(_ names: [String], _ keys: [KeyEvent], scanAfter: Int, r: inout LCG) -> End {
    var s = SearchSession(alphabet: "sadf", maxResults: 40, autoClickSingleMatch: false, typing: VTyping(),
                          alternatives: { _ in [] })
    var noMatches = 0
    var began = false
    var inFlight: SearchSession.RankRequest?
    func note(_ o: SearchSession.Outcome) -> SearchSession.Outcome? {
        switch o {
        case .perform, .exit: return o
        case .noMatch: noMatches += 1; return nil
        default: return nil
        }
    }
    func pump() {
        guard began, inFlight == nil else { return }
        inFlight = s.takeRankRequest()
    }
    func finish() -> SearchSession.Outcome? {
        guard let req = inFlight else { return nil }
        inFlight = nil
        let o = note(s.rankingFinished(generation: req.generation, matches: rank(names, req.queries)))
        pump()
        return o
    }
    func done(_ t: SearchSession.Outcome) -> End {
        End(terminal: t, noMatches: noMatches, query: "", focused: nil, matches: [], typedLabel: "")
    }
    for (i, k) in keys.enumerated() {
        if i == scanAfter {
            s.beginRanking()
            began = true
            pump()
        }
        if let t = note(s.handle(k)) { return done(t) }
        pump()
        while inFlight != nil && r.int(3) == 0 {
            if let t = finish() { return done(t) }
        }
    }
    if scanAfter >= keys.count {
        s.beginRanking()
        began = true
        pump()
    }
    while inFlight != nil {
        if let t = finish() { return done(t) }
    }
    return End(terminal: nil, noMatches: noMatches, query: s.displayQuery, focused: s.focused, matches: s.matches,
               typedLabel: s.labelMatcher.typed)
}

@Suite struct SearchAsyncRankingEquivalenceTests {
    @Test func asyncRankingEndsLikeSyncRanking() {
        var names: [String] = []
        var g = LCG(state: 7)
        for _ in 0 ..< 30 {
            let len = 3 + g.int(6)
            names.append(String((0 ..< len).map { _ in Array("aeostnrbcd")[g.int(10)] }))
        }
        names += ["Save", "Settings", "Open", "Close", "Restore"]
        var mismatches = 0
        var r = LCG(state: 42)
        for trial in 0 ..< 4000 {
            let keys = randomKeys(&r, count: 1 + r.int(14))
            let scanAfter = r.int(keys.count + 1)
            let sync = runSync(names, keys, scanAfter: scanAfter)
            let async = runAsync(names, keys, scanAfter: scanAfter, r: &r)
            if sync.comparable != async.comparable {
                mismatches += 1
                if mismatches <= 5 {
                    Issue.record("trial \(trial) scanAfter \(scanAfter) keys \(keys.map { ($0.character ?? "\($0.special.map { "\($0)" } ?? "?")") + ($0.modifiers.contains(.shift) ? "⇧" : "") }) sync \(sync) async \(async)")
                }
            }
        }
        #expect(mismatches == 0)
    }
}
