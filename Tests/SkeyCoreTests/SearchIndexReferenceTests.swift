import Foundation
import Testing
@testable import SkeyCore

/// Deterministic generator (LCG), so every run checks the same cases.
private struct Generator {
    var state: UInt64

    mutating func next(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(n))
    }

    mutating func pick<T>(_ items: [T]) -> T { items[next(items.count)] }
}

/// Fewest gaps of `q` as a subsequence of `text` straight from the definition: over every placement, the number
/// of consecutive query units that are not adjacent in the text (memoized, O(m·n²)).
private func referenceGaps(_ q: [UInt32], _ text: [UInt32]) -> Int? {
    var memo: [Int: Int?] = [:]
    // Fewest gaps placing q[j...] after q[j - 1] was placed at text position i.
    func rest(_ j: Int, after i: Int) -> Int? {
        if j == q.count { return 0 }
        let key = j * (text.count + 1) + i + 1
        if let known = memo[key] { return known }
        var best: Int?
        for k in i + 1 ..< text.count where text[k] == q[j] {
            guard let later = rest(j + 1, after: k) else { continue }
            let gaps = later + (j > 0 && k != i + 1 ? 1 : 0)
            best = min(best ?? gaps, gaps)
        }
        memo[key] = best
        return best
    }
    return q.isEmpty ? nil : rest(0, after: -1)
}

/// `SearchIndex.matches` from the tier table in docs/ARCHITECTURE.md ("Search text") with no shortcuts: every
/// query is tried on every field, by plain array searches.
private func referenceMatches(_ entries: [[SearchField]], _ queries: [SearchQuery]) -> [SearchMatch] {
    struct Field { var units: [UInt32]; var starts: [Bool]; var weight: Double }
    struct Query { var units: [UInt32]; var tokens: [[UInt32]]; var weight: Double }
    let targets = entries.map { fields in
        fields.compactMap { field -> Field? in
            let compact = SearchText.compact(field.text)
            guard field.weight > 0, !compact.units.isEmpty else { return nil }
            return Field(units: compact.units, starts: compact.starts, weight: field.weight)
        }
    }
    let prepared = queries.compactMap { query -> Query? in
        let units = SearchText.compact(query.text).units
        guard query.weight > 0, !units.isEmpty else { return nil }
        let tokens = query.text.split(whereSeparator: \.isWhitespace)
            .map { SearchText.compact(String($0)).units }.filter { !$0.isEmpty }
        return Query(units: units, tokens: tokens.count >= 2 ? tokens : [], weight: query.weight)
    }
    func substring(_ q: [UInt32], _ f: Field) -> Double {
        let n = f.units.count, m = q.count
        guard m <= n else { return 0 }
        var best = 0.0
        for p in 0 ... n - m where Array(f.units[p ..< p + m]) == q {
            if p == 0 {
                best = max(best, m == n ? 1000 : 900)
            } else if f.starts[p] {
                best = max(best, p + m == n || f.starts[p + m] ? 750 : 700)
            } else {
                best = max(best, 300)
            }
        }
        return best
    }
    func isSubsequence(_ q: [UInt32], _ text: [UInt32]) -> Bool { referenceGaps(q, text) != nil }
    func plain(_ q: Query, _ f: Field) -> Double {
        var best = substring(q.units, f)
        let initials = f.units.indices.filter { f.starts[$0] }.map { f.units[$0] }
        if q.units.count >= 2, isSubsequence(q.units, initials) { best = max(best, 500) }
        let tokens = q.tokens.map { substring($0, f) }
        if !tokens.isEmpty, !tokens.contains(0) { best = max(best, tokens.reduce(0, +) / Double(tokens.count)) }
        return best
    }
    func fuzzy(_ q: Query, _ f: Field) -> Double {
        guard q.units.count >= 3, let gaps = referenceGaps(q.units, f.units), gaps < 10 else { return 0 }
        return 100 - 10 * Double(gaps)
    }
    func ranked(_ tier: (Query, Field) -> Double, _ queries: [Query]) -> [(index: Int, score: Double, length: Int)] {
        var out: [(index: Int, score: Double, length: Int)] = []
        for (index, fields) in targets.enumerated() {
            var best = 0.0, length = Int.max
            for query in queries {
                for field in fields {
                    let t = tier(query, field)
                    guard t > 0 else { continue }
                    let s = ((t * field.weight * query.weight) * 1_000_000).rounded() / 1_000_000
                    if s > best || (s == best && field.units.count < length) { (best, length) = (s, field.units.count) }
                }
            }
            if best > 0 { out.append((index, best, length)) }
        }
        return out
    }
    var found = ranked(plain, prepared)
    if found.isEmpty { found = ranked(fuzzy, prepared) }
    found.sort { a, b in
        a.score != b.score ? a.score > b.score : a.length != b.length ? a.length < b.length : a.index < b.index
    }
    return found.map { SearchMatch(index: $0.index, score: $0.score) }
}

/// Words with case changes, digits, separators, diacritics, Cyrillic letters whose bits collide in
/// `SearchIndex.characterMask` (а/ь, б/э, в/ю: same value mod 28) and a few other scripts.
private let words = ["New", "Folder", "newFolder", "Save", "As", "Wi-Fi", "Ёлка", "елка", "ель", "Папка", "аь", "Ьа",
                     "бэв", "Юв", "Café", "x2", "2x", "ab12cd", "Straße", "Group", "sort", "Submit", "Issue",
                     "SNI", "gs", "αβγ", "日本", "dwn", "Download", "Dawn", "tools", "aab", "abxab", "bab"]

@Suite("Search index against the reference")
struct SearchIndexReferenceTests {
    @Test func minimumGapsAgreesWithEveryPlacement() {
        var g = Generator(state: 11)
        // One buffer for all calls, filled with values the dynamic programming must never read.
        var scratch = [Int](repeating: -7, count: 5)
        for _ in 0 ..< 3000 {
            let text = (0 ..< 1 + g.next(14)).map { _ in UInt32(0x61 + g.next(3)) }   // "abc" only: many placements
            let query = (0 ..< 1 + g.next(5)).map { _ in UInt32(0x61 + g.next(3)) }
            let expected = referenceGaps(query, text)
            #expect(SearchIndex.minimumGaps(query, text, scratch: &scratch) == expected, "\(query) in \(text)")
            #expect(SearchIndex.minimumGaps(query, text) == expected)
            for k in scratch.indices { scratch[k] = -7 }
        }
    }

    @Test func characterMaskOnlyRejectsMissingCharacters() {
        var g = Generator(state: 5)
        // ASCII, digits, and units that share a bit (0x430 and 0x44C are both 8 mod 28).
        let pool: [UInt32] = [0x30, 0x39, 0x61, 0x7A, 0x6D, 0x430, 0x44C, 0x431, 0x44D, 0x3B1, 0x65E5, 0xE9]
        for _ in 0 ..< 2000 {
            let text = (0 ..< 1 + g.next(8)).map { _ in g.pick(pool) }
            let query = (0 ..< 1 + g.next(4)).map { _ in g.pick(pool) }
            let rejected = SearchIndex.characterMask(of: query) & ~SearchIndex.characterMask(of: text) != 0
            if rejected { #expect(!Set(query).isSubset(of: Set(text)), "\(query) in \(text)") }
        }
        let folder = SearchIndex.characterMask(of: SearchText.compact("Folder").units)
        #expect(SearchIndex.characterMask(of: SearchText.compact("qzx").units) & ~folder != 0)
        #expect(SearchIndex.characterMask(of: SearchText.compact("FOLD").units) & ~folder == 0)
    }

    @Test func rankingAgreesWithTheReference() {
        var g = Generator(state: 42)
        let weights = [1.0, 0.5, 0.6, 0.4, 0]
        var matched = 0, fuzzy = 0, tokens = 0
        for _ in 0 ..< 300 {
            let entries: [[SearchField]] = (0 ..< 1 + g.next(12)).map { _ in
                (0 ..< g.next(4)).map { _ in
                    let text = (0 ..< 1 + g.next(4)).map { _ in g.pick(words) }.joined(separator: g.pick([" ", "", "-"]))
                    return SearchField(text: text, weight: g.pick(weights))
                }
            }
            let texts = entries.joined().map(\.text)
            for _ in 0 ..< 6 {
                var raw: String
                switch g.next(6) {
                case 0 where !texts.isEmpty:   // part of a field
                    let text = Array(g.pick(texts))
                    let start = g.next(text.count)
                    raw = String(text[start ..< start + 1 + g.next(text.count - start)])
                case 1:   // tokens
                    raw = (0 ..< 2 + g.next(2)).map { _ in String(g.pick(words).prefix(1 + g.next(4))) }
                        .joined(separator: " ")
                case 2:   // letters for the subsequence tier
                    raw = String((0 ..< 3 + g.next(4)).map { _ in g.pick(Array("abdnswxoле")) })
                case 3 where !texts.isEmpty:   // a few letters of a field, in order, usually with gaps
                    let letters = Array(g.pick(texts).filter(\.isLetter))
                    let picked = (0 ..< min(letters.count, 3 + g.next(3))).map { _ in g.next(letters.count) }
                    raw = String(Set(picked).sorted().map { letters[$0] })
                default:
                    raw = g.pick(words)
                }
                var queries = [SearchQuery(text: raw)]
                if g.next(2) == 0 { queries.append(SearchQuery(text: g.pick(words), weight: 0.9)) }
                let expected = referenceMatches(entries, queries)
                #expect(SearchIndex(entries: entries).matches(queries: queries, limit: Int.max) == expected,
                        "\(queries.map(\.text)) in \(entries.map { $0.map(\.text) })")
                if !expected.isEmpty { matched += 1 }
                if expected.contains(where: { $0.score <= 100 }) { fuzzy += 1 }
                if raw.contains(" "), !expected.isEmpty { tokens += 1 }
            }
        }
        // The cases cover every kind of match.
        #expect(matched > 800 && fuzzy > 100 && tokens > 80, "\(matched) \(fuzzy) \(tokens)")
    }
}
