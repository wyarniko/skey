import Foundation

/// One searchable text of an element with its weight: names 1.0, secondary row cells 0.5, placeholder 0.6,
/// help 0.4 (see docs/ARCHITECTURE.md, "Search text").
public struct SearchField: Equatable, Sendable {
    public var text: String
    public var weight: Double

    public init(text: String, weight: Double = 1.0) {
        self.text = text
        self.weight = weight
    }

    public static func name(_ text: String) -> SearchField { SearchField(text: text, weight: 1.0) }
    public static func secondary(_ text: String) -> SearchField { SearchField(text: text, weight: 0.5) }
    public static func placeholder(_ text: String) -> SearchField { SearchField(text: text, weight: 0.6) }
    public static func help(_ text: String) -> SearchField { SearchField(text: text, weight: 0.4) }
}

/// One way to read what the user typed: the text in the current layout (weight 1.0) or in another enabled
/// keyboard layout (weight 0.9, only used for queries of 2+ characters).
public struct SearchQuery: Equatable, Sendable {
    public var text: String
    public var weight: Double

    public init(text: String, weight: Double = 1.0) {
        self.text = text
        self.weight = weight
    }
}

/// Text matching for search mode. Behavior in docs/ARCHITECTURE.md ("Search text").
public enum SearchText {
    /// Matching form of a text: case, diacritics and width folded, only alphanumerics kept
    /// ("Save As…" → "saveas", "Wi‑Fi" → "wifi", "Ёлка" → "елка").
    ///
    /// Details of this implementation:
    /// - `folding([.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)`, then ø→o, ł→l, đ→d,
    ///   œ→oe, æ→ae (letters that folding keeps), then only `CharacterSet.alphanumerics` scalars are kept.
    /// - It is the same routine `SearchIndex` uses for its fields and queries, so both sides always agree.
    public static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for value in compact(text).units {
            if let scalar = Unicode.Scalar(value) { scalars.append(scalar) }
        }
        return String(scalars)
    }

    // MARK: Compact form

    /// Normalized scalars of a text plus where its words start (indices into `units`).
    struct Compact: Equatable, Sendable {
        var units: [UInt32] = []
        /// `starts[i]`: a word starts at `units[i]`. Same count as `units`.
        var starts: [Bool] = []
    }

    static let foldOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// Letters that `folding` leaves alone but users type without the stroke (lower and upper case, because the
    /// map is applied to folded text, which is already lowercase).
    static let extraFolds: [Unicode.Scalar: String] = [
        "ø": "o", "Ø": "o", "ł": "l", "Ł": "l", "đ": "d", "Đ": "d",
        "œ": "oe", "Œ": "oe", "æ": "ae", "Æ": "ae",
    ]

    /// What a character of the ORIGINAL text is, for word starts.
    private enum Kind: Equatable {
        case separator, digit, lower, upper, uncased
    }

    /// Normalized form with word starts. Word starts are the positions after a non-alphanumeric, at letter↔digit
    /// changes and at lower→upper camelCase changes of the original text (the first unit always starts a word).
    static func compact(_ text: String) -> Compact {
        if text.utf8.allSatisfy({ $0 < 0x80 }) { return compactASCII(text) }
        var result = Compact()
        let original = Array(text)
        // One `folding` call for the whole text. When it keeps the character count (the usual case: é → e,
        // Ё → е, Ａ → a) the folded characters line up with the original ones; otherwise (ß → ss, ﬁ → fi) every
        // character is folded on its own.
        let wholeFold = Array(text.folding(options: foldOptions, locale: nil))
        let aligned = wholeFold.count == original.count
        var previous = Kind.separator
        for (i, character) in original.enumerated() {
            let folded = aligned ? String(wholeFold[i]) : String(character).folding(options: foldOptions, locale: nil)
            let piece = alphanumericScalars(folded)
            guard !piece.isEmpty else {
                if !isAlphanumeric(character) { previous = .separator }
                continue
            }
            let kind = kind(of: character)
            let start = previous == .separator
                || (previous == .digit) != (kind == .digit)
                || (previous == .lower && kind == .upper)
            for (k, unit) in piece.enumerated() {
                result.units.append(unit)
                result.starts.append(start && k == 0)
            }
            previous = kind
        }
        return result
    }

    /// Fast path for ASCII text (most UI text): folding is lowercasing, alphanumerics are [0-9A-Za-z].
    private static func compactASCII(_ text: String) -> Compact {
        var result = Compact()
        result.units.reserveCapacity(text.utf8.count)
        result.starts.reserveCapacity(text.utf8.count)
        var previous = Kind.separator
        for byte in text.utf8 {
            let kind: Kind
            switch byte {
            case 0x30 ... 0x39: kind = .digit
            case 0x41 ... 0x5A: kind = .upper
            case 0x61 ... 0x7A: kind = .lower
            default:
                previous = .separator
                continue
            }
            let start = previous == .separator
                || (previous == .digit) != (kind == .digit)
                || (previous == .lower && kind == .upper)
            result.units.append(UInt32(kind == .upper ? byte + 0x20 : byte))
            result.starts.append(start)
            previous = kind
        }
        return result
    }

    /// Folded text → extra folds → alphanumeric scalar values.
    private static func alphanumericScalars(_ folded: String) -> [UInt32] {
        var out: [UInt32] = []
        for scalar in folded.unicodeScalars {
            if let replacement = extraFolds[scalar] {
                out.append(contentsOf: replacement.unicodeScalars.map(\.value))
            } else if CharacterSet.alphanumerics.contains(scalar) {
                out.append(scalar.value)
            }
        }
        return out
    }

    private static func isAlphanumeric(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) } ?? false
    }

    private static func kind(of character: Character) -> Kind {
        if character.isNumber { return .digit }
        if character.isUppercase { return .upper }
        if character.isLowercase { return .lower }
        return .uncased
    }
}

/// One ranked result of `SearchIndex.matches`.
public struct SearchMatch: Equatable, Sendable {
    /// Index of the target (`entries` index).
    public var index: Int
    /// tier × field weight × query weight (0 for "show everything").
    public var score: Double

    public init(index: Int, score: Double) {
        self.index = index
        self.score = score
    }
}

/// Folded, ranked index over the targets' search fields. Build once per scan; `rank` is cheap per keystroke.
///
/// Tiers per field, on the compact (normalized) text (docs/ARCHITECTURE.md, "Search text"):
/// 1000 exact, 900 prefix of the whole text, 700 (+50 when it also ends at a word end) starting at a word start,
/// 500 word-initials acronym, 300 inner substring, and 100 − 10 × gaps for a subsequence (queries of 3+
/// characters, only when no target matched at 300 or better). A raw query with spaces also scores token-AND:
/// every token must hit the same field (at a word start or as a substring) and the field scores the mean of the
/// token tiers; the better of the two counts.
///
/// Details of this implementation:
/// - "Ends at a word end": the match reaches the end of the text or the next character starts a word.
/// - Acronym: the query characters are the first characters of words of the field, in order; words may be
///   skipped ("gs" matches "Group and sort").
/// - Gaps of a subsequence: the number of places where two consecutive query characters are not adjacent in the
///   text, minimized over all placements. Placements with 10 or more gaps do not match.
/// - Fields with an empty compact text or a weight ≤ 0, and queries with a weight ≤ 0, are ignored.
/// - Scores are compared after rounding to 1e-6, so tiers × weights that are equal in decimal tie exactly.
/// - The tie-break length is the compact length of the field that gave the target its score (the shortest one
///   when several fields give the same score).
/// - Cost per keystroke: every field keeps the set of characters it contains as 64 bits (`characterMask(of:)`).
///   Every tier needs all query characters in the field, so a field that lacks one is skipped without reading its
///   text; for queries of a few characters that is most fields. The subsequence tier rejects a field with one
///   greedy O(n) scan before its O(n·m) dynamic programming, which only visits the positions each query character
///   can take and works in one buffer per `matches` call (grown when a field needs more), not one per field.
public struct SearchIndex: Sendable {
    struct Field: Sendable {
        var text: [UInt32]
        var starts: [Bool]
        /// First unit of every word, in order (for acronyms).
        var initials: [UInt32]
        var weight: Double
        /// `SearchIndex.characterMask(of: text)`.
        var mask: UInt64
    }

    /// Fields of all targets, target after target, in reading order.
    let fields: [Field]
    /// `fields[k].mask` for every k, in an array of its own so that skipping a field reads nothing else.
    let masks: [UInt64]
    /// The fields of target i are `fields[fieldStarts[i] ..< fieldStarts[i + 1]]` (one element more than targets).
    let fieldStarts: [Int]

    /// `entries[i]` are the fields of target i (targets in reading order).
    public init(entries: [[SearchField]]) {
        var fields: [Field] = []
        var fieldStarts = [0]
        fieldStarts.reserveCapacity(entries.count + 1)
        for entry in entries {
            for field in entry where field.weight > 0 && field.weight.isFinite {
                let compact = SearchText.compact(field.text)
                guard !compact.units.isEmpty else { continue }
                var initials: [UInt32] = []
                for (i, isStart) in compact.starts.enumerated() where isStart { initials.append(compact.units[i]) }
                fields.append(Field(text: compact.units, starts: compact.starts, initials: initials,
                                    weight: field.weight, mask: Self.characterMask(of: compact.units)))
            }
            fieldStarts.append(fields.count)
        }
        self.fields = fields
        self.masks = fields.map(\.mask)
        self.fieldStarts = fieldStarts
    }

    /// Number of targets.
    public var count: Int { fieldStarts.count - 1 }

    /// Indices of matching targets, best first, at most `limit`. Each target's score is the best over
    /// queries × fields. A query that is empty after normalization matches nothing, except that "*" or ";" alone
    /// matches everything in reading order. Ties: shorter text first, then reading order.
    public func rank(queries: [SearchQuery], limit: Int) -> [Int] {
        matches(queries: queries, limit: limit).map(\.index)
    }

    /// `rank` with the scores (skey-probe, tests).
    public func matches(queries: [SearchQuery], limit: Int) -> [SearchMatch] {
        guard limit > 0, !queries.isEmpty else { return [] }
        if queries.contains(where: { Self.isShowAll($0.text) }) {
            return (0 ..< count).prefix(limit).map { SearchMatch(index: $0, score: 0) }
        }
        let prepared = queries.compactMap(PreparedQuery.init)
        guard !prepared.isEmpty else { return [] }

        var found = score(queries: prepared, needs: \.requiredMask) { query, field in Self.tier(query, field) }
        if found.isEmpty {
            let long = prepared.filter { $0.units.count >= 3 }
            if !long.isEmpty {
                var scratch: [Int] = []
                found = score(queries: long, needs: \.unitMask) { query, field in
                    Self.subsequenceTier(query.units, field.text, scratch: &scratch)
                }
            }
        }
        found.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.length != b.length { return a.length < b.length }
            return a.index < b.index
        }
        return found.prefix(limit).map { SearchMatch(index: $0.index, score: $0.score) }
    }

    // MARK: Scoring

    private struct PreparedQuery {
        var units: [UInt32]
        /// Compact tokens when the raw text has 2+ non-empty tokens separated by whitespace, else empty.
        var tokens: [[UInt32]]
        var weight: Double
        /// `characterMask(of: units)`: what the plain tiers need in a field.
        var unitMask: UInt64
        /// The characters of all tokens: what token-AND needs in a field (0 without tokens).
        var tokenMask: UInt64

        init?(_ query: SearchQuery) {
            guard query.weight > 0, query.weight.isFinite else { return nil }
            units = SearchText.compact(query.text).units
            guard !units.isEmpty else { return nil }
            let parts = query.text.split(whereSeparator: { $0.isWhitespace })
                .map { SearchText.compact(String($0)).units }
                .filter { !$0.isEmpty }
            tokens = parts.count >= 2 ? parts : []
            weight = query.weight
            unitMask = SearchIndex.characterMask(of: units)
            tokenMask = tokens.reduce(0) { $0 | SearchIndex.characterMask(of: $1) }
        }

        /// Characters a field must have for `tier(_:_:)` to be above 0: those of the plain tiers or of token-AND,
        /// so the ones both need.
        var requiredMask: UInt64 { tokens.isEmpty ? unitMask : unitMask & tokenMask }
    }

    private struct Scored {
        var index: Int
        var score: Double
        var length: Int
    }

    /// Best score per target over `queries` × fields, for every target with a score > 0. `tier` only runs for the
    /// fields that have every character of `needs(query)` (it is 0 for the others).
    private func score(queries: [PreparedQuery], needs: (PreparedQuery) -> UInt64,
                       tier: (PreparedQuery, Field) -> Double) -> [Scored] {
        let required = queries.map(needs)
        let targets = count, queryCount = queries.count
        var out: [Scored] = []
        // Plain pointers for the loop that rejects most fields (see `minimumGaps(_:_:scratch:)`).
        masks.withUnsafeBufferPointer { masks in
            fieldStarts.withUnsafeBufferPointer { starts in
                required.withUnsafeBufferPointer { required in
                    guard let mask = masks.baseAddress, let start = starts.baseAddress,
                          let needs = required.baseAddress else { return }
                    var k = 0
                    var target = 0
                    while target < targets {
                        var best = 0.0
                        var bestLength = Int.max
                        let end = start[target + 1]
                        while k < end {
                            var q = 0
                            while q < queryCount {
                                if needs[q] & ~mask[k] == 0 {
                                    let field = fields[k], query = queries[q]
                                    let t = tier(query, field)
                                    if t > 0 {
                                        let s = Self.rounded(t * field.weight * query.weight)
                                        if s > best || (s == best && field.text.count < bestLength) {
                                            best = s
                                            bestLength = field.text.count
                                        }
                                    }
                                }
                                q += 1
                            }
                            k += 1
                        }
                        if best > 0 { out.append(Scored(index: target, score: best, length: bestLength)) }
                        target += 1
                    }
                }
            }
        }
        return out
    }

    static func rounded(_ value: Double) -> Double { (value * 1_000_000).rounded() / 1_000_000 }

    static func isShowAll(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "*" || trimmed == ";"
    }

    /// The set of compact units in `units` as 64 bits: digits are bits 0–9, a–z bits 10–35, any other unit bit
    /// 36 + unit mod 28 (most Cyrillic letters get a bit of their own). Different units can share a bit, so
    /// `a & ~b != 0` means that some unit of a is certainly not in b, while `a & ~b == 0` proves nothing.
    static func characterMask(of units: [UInt32]) -> UInt64 {
        var mask: UInt64 = 0
        for unit in units {
            switch unit {
            case 0x30 ... 0x39: mask |= 1 << UInt64(unit - 0x30)
            case 0x61 ... 0x7A: mask |= 1 << UInt64(unit - 0x61 + 10)
            default: mask |= 1 << UInt64(36 + unit % 28)
            }
        }
        return mask
    }

    /// Exact / prefix / word start / acronym / substring tier, or the token-AND mean when it is better; 0 = no match.
    /// A part whose characters are not all in the field (`Field.mask`) is not tried.
    private static func tier(_ query: PreparedQuery, _ field: Field) -> Double {
        var best = 0.0
        if query.unitMask & ~field.mask == 0 {
            best = substringTier(query.units, field)
            if best < 500, isAcronym(query.units, field) { best = 500 }
        }
        if !query.tokens.isEmpty, best < 1000, query.tokenMask & ~field.mask == 0,
           let tokens = tokenTier(query.tokens, field), tokens > best {
            best = tokens
        }
        return best
    }

    /// 1000 exact, 900 prefix, 750 / 700 at a word start (ending at a word end or not), 300 inside, 0 none.
    static func substringTier(_ q: [UInt32], _ field: Field) -> Double {
        let text = field.text
        let n = text.count, m = q.count
        guard m > 0, m <= n else { return 0 }
        var best = 0.0
        let first = q[0]
        var p = 0
        while p <= n - m {
            if text[p] == first, matches(q, text, at: p) {
                if p == 0 { return m == n ? 1000 : 900 }
                let t: Double
                if field.starts[p] {
                    let end = p + m
                    t = end == n || field.starts[end] ? 750 : 700
                } else {
                    t = 300
                }
                if t > best {
                    best = t
                    if best >= 750 { break }   // only a prefix scores more, and p > 0 here
                }
            }
            p += 1
        }
        return best
    }

    private static func matches(_ q: [UInt32], _ text: [UInt32], at p: Int) -> Bool {
        var j = 1
        while j < q.count {
            if text[p + j] != q[j] { return false }
            j += 1
        }
        return true
    }

    /// The query is a subsequence of the field's word initials.
    static func isAcronym(_ q: [UInt32], _ field: Field) -> Bool {
        guard q.count >= 2, q.count <= field.initials.count else { return false }
        return field.initials.withUnsafeBufferPointer { initials in
            var j = 0
            for initial in initials where initial == q[j] {
                j += 1
                if j == q.count { return true }
            }
            return false
        }
    }

    /// Mean of the token tiers when every token hits the field at a word start or as a substring, else nil.
    private static func tokenTier(_ tokens: [[UInt32]], _ field: Field) -> Double? {
        var sum = 0.0
        for token in tokens {
            let t = substringTier(token, field)
            guard t > 0 else { return nil }
            sum += t
        }
        return sum / Double(tokens.count)
    }

    /// 100 − 10 × gaps for the placement of `q` as a subsequence of `text` with the fewest gaps; 0 when `q` is not
    /// a subsequence or needs 10 or more gaps. `scratch` as in `minimumGaps(_:_:scratch:)`.
    static func subsequenceTier(_ q: [UInt32], _ text: [UInt32], scratch: inout [Int]) -> Double {
        guard let gaps = minimumGaps(q, text, scratch: &scratch) else { return 0 }
        return max(0, 100 - 10 * Double(gaps))
    }

    /// Fewest gaps over all placements of `q` as a subsequence of `text`; nil when it is not a subsequence.
    static func minimumGaps(_ q: [UInt32], _ text: [UInt32]) -> Int? {
        var scratch: [Int] = []
        return minimumGaps(q, text, scratch: &scratch)
    }

    /// `minimumGaps(_:_:)` with its working memory in `scratch` (grown when too small, contents ignored), so that
    /// ranking reuses one buffer for all fields.
    ///
    /// A greedy scan from the left places every query unit as early as possible; when it runs out of text, `q` is
    /// not a subsequence (O(n), the usual case). A greedy scan from the right places every unit as late as
    /// possible. Unit j of any placement lies between those two positions, so the dynamic programming (fewest
    /// gaps with unit j at text position i, O(n·m) at worst) only visits that window of each row.
    static func minimumGaps(_ q: [UInt32], _ text: [UInt32], scratch: inout [Int]) -> Int? {
        let n = text.count, m = q.count
        guard m > 0, m <= n else { return nil }
        let needed = 2 * (m + n)
        if scratch.count < needed { scratch = [Int](repeating: 0, count: max(needed, 2 * scratch.count)) }
        // Plain pointers: array subscripts cost several times more in debug builds, and skey is often run as one.
        return q.withUnsafeBufferPointer { query in
            text.withUnsafeBufferPointer { text in
                scratch.withUnsafeMutableBufferPointer { scratch in
                    minimumGaps(query.baseAddress!, m, text.baseAddress!, n, scratch.baseAddress!)
                }
            }
        }
    }

    /// `minimumGaps(_:_:scratch:)` for `m` query units and `n` text units, 0 < m ≤ n, with 2 × (m + n) scratch.
    private static func minimumGaps(_ q: UnsafePointer<UInt32>, _ m: Int, _ text: UnsafePointer<UInt32>, _ n: Int,
                                    _ scratch: UnsafeMutablePointer<Int>) -> Int? {
        // scratch: earliest position of unit j at [j], latest at [m + j], then two rows of n.
        let earliest = scratch, latest = scratch + m
        var i = 0, j = 0
        while i < n {
            if text[i] == q[j] {
                earliest[j] = i
                j += 1
                if j == m { break }
            }
            i += 1
        }
        guard j == m else { return nil }
        i = n - 1
        j = m - 1
        while j >= 0 {   // cannot run out of text: the left scan found a placement
            if text[i] == q[j] {
                latest[j] = i
                j -= 1
            }
            i -= 1
        }

        let impossible = Int.max / 2
        // previous[i]: fewest gaps with unit j - 1 at text[i], valid for i in earliest[j - 1] ... latest[j - 1].
        var previous = scratch + 2 * m, current = scratch + 2 * m + n
        i = earliest[0]
        while i <= latest[0] {
            previous[i] = text[i] == q[0] ? 0 : impossible
            i += 1
        }
        j = 1
        while j < m {
            let unit = q[j], previousLast = latest[j - 1]
            var bestBefore = impossible   // min of previous[k] for k ≤ i - 2 in the previous window
            var k = earliest[j - 1]
            i = earliest[j]
            while i <= latest[j] {
                while k <= i - 2, k <= previousLast {
                    if previous[k] < bestBefore { bestBefore = previous[k] }
                    k += 1
                }
                if text[i] == unit {
                    // i - 1 ≥ earliest[j - 1], because the earliest positions increase.
                    let adjacent = i - 1 <= previousLast ? previous[i - 1] : impossible
                    current[i] = min(adjacent, bestBefore + 1)
                } else {
                    current[i] = impossible
                }
                i += 1
            }
            swap(&previous, &current)
            j += 1
        }
        var best = impossible
        i = earliest[m - 1]
        while i <= latest[m - 1] {
            if previous[i] < best { best = previous[i] }
            i += 1
        }
        return best >= impossible ? nil : best
    }
}
