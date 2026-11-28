import Testing
@testable import SkeyCore

@Suite("LabelGenerator")
struct LabelGeneratorTests {
    static let alphabets = ["ab", "abcde", "sadfjklewcmpgh", "abcdefghijklmnopqrstuvwxyz"]

    /// Smallest L ≥ 1 with k^L ≥ count.
    static func minimalLength(count: Int, k: Int) -> Int {
        var length = 1, capacity = k
        while capacity < count { length += 1; capacity *= k }
        return length
    }

    @Test(arguments: alphabets)
    func properties(alphabet: String) {
        let k = alphabet.count
        let allowed = Set(alphabet)
        for count in 0 ... 600 {
            let labels = LabelGenerator.labels(count: count, alphabet: alphabet)
            #expect(labels.count == count, "count \(count)")
            #expect(Set(labels).count == labels.count, "unique, count \(count)")
            #expect(labels.allSatisfy { !$0.isEmpty && $0.allSatisfy(allowed.contains) }, "charset, count \(count)")

            // Prefix-free: in sorted order a prefix would sit right before a string it prefixes.
            let sorted = labels.sorted()
            let prefixFree = zip(sorted, sorted.dropFirst()).allSatisfy { !$1.hasPrefix($0) }
            #expect(prefixFree, "prefix-free, count \(count)")

            let lengths = labels.map(\.count)
            #expect(zip(lengths, lengths.dropFirst()).allSatisfy { $0 <= $1 }, "short first, count \(count)")
            if count > 0 {
                #expect(lengths.max() == Self.minimalLength(count: count, k: k), "minimal length, count \(count)")
            }
            if count <= k {
                #expect(labels == alphabet.prefix(count).map(String.init), "single chars, count \(count)")
            }
            #expect(labels == LabelGenerator.labels(count: count, alphabet: alphabet), "deterministic, count \(count)")
        }
    }

    @Test func smallCases() {
        #expect(LabelGenerator.labels(count: 0, alphabet: "ab") == [])
        #expect(LabelGenerator.labels(count: -3, alphabet: "ab") == [])
        #expect(LabelGenerator.labels(count: 1, alphabet: "sadf") == ["s"])
        #expect(LabelGenerator.labels(count: 3, alphabet: "ab") == ["b", "aa", "ab"])
        #expect(LabelGenerator.labels(count: 4, alphabet: "ab") == ["aa", "ab", "ba", "bb"])
        #expect(LabelGenerator.labels(count: 5, alphabet: "ab") == ["ab", "ba", "bb", "aaa", "aab"])
    }

    @Test func defaultAlphabetExpandsHomeRowFirst() {
        let labels = LabelGenerator.labels(count: 15, alphabet: "sadfjklewcmpgh")
        #expect(Array(labels.prefix(13)) == "adfjklewcmpgh".map(String.init))
        #expect(Array(labels.suffix(2)) == ["ss", "sa"])
    }

    @Test func degenerateAlphabets() {
        // Duplicates are dropped.
        #expect(LabelGenerator.labels(count: 3, alphabet: "aabb") == ["b", "aa", "ab"])
        // Fewer than 2 unique characters → default alphabet (and no endless loop).
        let fallback = LabelGenerator.labels(count: 3, alphabet: "aaa")
        #expect(fallback == ["s", "a", "d"])
        #expect(LabelGenerator.labels(count: 2, alphabet: "") == ["s", "a"])
    }
}

@Suite("LabelMatcher")
struct LabelMatcherTests {
    // "ab" alphabet, 3 labels.
    let labels = ["b", "aa", "ab"]

    @Test func partialThenMatched() {
        var m = LabelMatcher(labels: labels)
        #expect(m.visibleIndices == [0, 1, 2])
        #expect(m.type("a") == .partial(remaining: 2))
        #expect(m.typed == "a")
        #expect(m.visibleIndices == [1, 2])
        #expect(!m.isVisible(0))
        #expect(m.isVisible(1) && m.isVisible(2))
        #expect(m.type("b") == .matched(index: 2))
        #expect(m.typed == "ab")
        #expect(m.visibleIndices == [2])
    }

    @Test func singleCharacterMatch() {
        var m = LabelMatcher(labels: labels)
        #expect(m.type("b") == .matched(index: 0))
        #expect(m.typed == "b")
    }

    @Test func partialWithOneRemaining() {
        var m = LabelMatcher(labels: ["s", "da", "db", "fa"])
        #expect(m.type("f") == .partial(remaining: 1))
        #expect(m.type("a") == .matched(index: 3))
    }

    @Test func noMatchLeavesTypedUnchanged() {
        var m = LabelMatcher(labels: labels)
        #expect(m.type("x") == .noMatch)
        #expect(m.typed == "")
        #expect(m.type("a") == .partial(remaining: 2))
        #expect(m.type("x") == .noMatch)
        #expect(m.typed == "a")
        #expect(m.type("") == .noMatch)
        #expect(m.typed == "a")
    }

    @Test func backspaceAndReset() {
        var m = LabelMatcher(labels: labels)
        m.backspace() // no-op when empty
        #expect(m.typed == "")
        _ = m.type("a")
        m.backspace()
        #expect(m.typed == "")
        #expect(m.visibleIndices == [0, 1, 2])
        _ = m.type("a")
        m.reset()
        #expect(m.typed == "")
        #expect(m.type("b") == .matched(index: 0))
    }

    @Test func uppercaseInputIsLowercased() {
        var m = LabelMatcher(labels: labels)
        #expect(m.type("A") == .partial(remaining: 2))
        #expect(m.type("A") == .matched(index: 1))
    }

    @Test func visibilityBounds() {
        let m = LabelMatcher(labels: labels)
        #expect(!m.isVisible(-1))
        #expect(!m.isVisible(3))
        var empty = LabelMatcher(labels: [])
        #expect(empty.visibleIndices.isEmpty)
        #expect(empty.type("a") == .noMatch)
    }

    @Test func worksWithGeneratedLabels() {
        let generated = LabelGenerator.labels(count: 200, alphabet: "sadfjklewcmpgh")
        for (i, label) in generated.enumerated() {
            var m = LabelMatcher(labels: generated)
            var last: LabelMatcher.Result = .noMatch
            for ch in label { last = m.type(String(ch)) }
            #expect(last == .matched(index: i), "label \(label)")
        }
    }
}
