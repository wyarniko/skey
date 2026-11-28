import Foundation
import Testing
@testable import SkeyCore

private func index(_ names: [String]) -> SearchIndex {
    SearchIndex(entries: names.map { [.name($0)] })
}

private func q(_ text: String, _ weight: Double = 1.0) -> SearchQuery {
    SearchQuery(text: text, weight: weight)
}

/// Score of the single-entry index `[fields]` for `query` (nil = no match).
private func score(_ fields: [SearchField], _ query: String, weight: Double = 1.0) -> Double? {
    SearchIndex(entries: [fields]).matches(queries: [q(query, weight)], limit: 10).first?.score
}

private func score(_ name: String, _ query: String) -> Double? {
    score([.name(name)], query)
}

@Suite("Search text normalization")
struct SearchNormalizationTests {
    @Test func documentedExamples() {
        #expect(SearchText.normalize("Save As…") == "saveas")
        #expect(SearchText.normalize("Wi\u{2011}Fi") == "wifi")
        #expect(SearchText.normalize("Ёлка") == "елка")
    }

    @Test func caseDiacriticsAndWidth() {
        #expect(SearchText.normalize("Ünïcödé Café") == "unicodecafe")
        #expect(SearchText.normalize("CAFE\u{301}") == "cafe")          // decomposed acute
        #expect(SearchText.normalize("Straße") == "strasse")
        #expect(SearchText.normalize("ﬁle") == "file")
        #expect(SearchText.normalize("ＡＢＣ１２３") == "abc123")
        #expect(SearchText.normalize("İstanbul") == "istanbul")
        #expect(SearchText.normalize("New Folder 2") == "newfolder2")
    }

    @Test func cyrillicFolding() {
        #expect(SearchText.normalize("Жёлтый") == SearchText.normalize("Желтый"))
        #expect(SearchText.normalize("ЁЛКА") == "елка")
        #expect(SearchText.normalize("Йод") == SearchText.normalize("иод"))
        #expect(SearchText.normalize("Новая папка") == "новаяпапка")
        #expect(SearchText.normalize("Ўзбек") == "узбек")
    }

    @Test func lettersFoldingKeeps() {
        #expect(SearchText.normalize("Ø Łódź œuvre Æble đak") == "olodzoeuvreaebledak")
        #expect(SearchText.normalize("ØRSTED") == "orsted")
    }

    @Test func onlyAlphanumericsRemain() {
        #expect(SearchText.normalize("") == "")
        #expect(SearchText.normalize("  …—!?  ") == "")
        #expect(SearchText.normalize("a-b_c.d/e") == "abcde")
        #expect(SearchText.normalize("日本語") == "日本語")
        #expect(SearchText.normalize("Ελληνικά") == "ελληνικα")
    }

    @Test func wordStarts() {
        func starts(_ text: String) -> [Int] {
            SearchText.compact(text).starts.enumerated().filter(\.element).map(\.offset)
        }
        #expect(starts("Submit New Issue") == [0, 6, 9])
        #expect(starts("iPhone") == [0, 1])
        #expect(starts("HTMLParser") == [0])
        #expect(starts("Tab12x") == [0, 3, 5])
        #expect(starts("2Fast") == [0, 1])
        #expect(starts("Новая Папка") == [0, 5])
        #expect(starts("Wi\u{2011}Fi") == [0, 2])
        #expect(starts("naïve—test") == [0, 5])
        #expect(starts("--") == [])
    }

    @Test func asciiAndUnicodePathsAgree() {
        // The same words with an ASCII and a non-ASCII separator give the same compact text and word starts.
        #expect(SearchText.compact("Open-Recent iPhone2") == SearchText.compact("Open\u{2011}Recent\u{00A0}iPhone2"))
    }
}

@Suite("Search ranking")
struct SearchRankingTests {
    @Test func tiers() {
        #expect(score("Save", "save") == 1000)
        #expect(score("Save As", "sav") == 900)
        #expect(score("Save As", "as") == 750)                 // word start, ends at the end
        #expect(score("Save As Copy", "as") == 750)            // word start, ends at a word end
        #expect(score("Save Assets", "as") == 700)             // word start, not at a word end
        #expect(score("Submit New Issue", "sni") == 500)       // acronym
        #expect(score("Group and sort", "gs") == 500)          // acronym skipping a word
        #expect(score("Download", "load") == 300)              // inner substring
        #expect(score("Download", "dwn") == 90)                // subsequence with one gap
        #expect(score("Download", "dnlad") == 80)              // two gaps
        #expect(score("Download", "xyz") == nil)
    }

    @Test func wordStartsFromCamelCaseAndDigits() {
        #expect(score("iPhone", "phone") == 750)
        #expect(score("Tab12", "12") == 750)
        #expect(score("HTMLParser", "parser") == 300)
    }

    @Test func caseDiacriticsAndPunctuationAreIgnored() {
        #expect(score("Café", "CAFE") == 1000)
        #expect(score("Wi\u{2011}Fi", "wifi") == 1000)
        #expect(score("Wi\u{2011}Fi", "wi-fi") == 1000)
        #expect(score("New Folder…", "new folder") == 1000)
    }

    @Test func cyrillic() {
        #expect(score("Новая папка", "нов") == 900)
        #expect(score("Новая папка", "ПАП") == 700)
        #expect(score("Новая папка", "папка") == 750)
        #expect(score("Жёлтый", "желт") == 900)
        #expect(score("Желтый", "ЖЁЛТЫЙ") == 1000)
        #expect(score("Настройки", "нстр") == 90)
    }

    @Test func subsequenceOnlyForLongQueries() {
        #expect(score("Download", "dw") == nil)
        #expect(score("Download", "dwn") != nil)
        #expect(score("abcdefghijklmnopqrstuvwxyz", "acegikmoqsuw") == nil)   // 11 gaps: no match
        #expect(score("abcdefghijklmnopqrstuvwxyz", "acegikmoqs") == 10)      // 9 gaps
    }

    @Test func subsequenceOnlyWhenNothingMatchedBetter() {
        let idx = index(["Download", "dwn tools"])
        #expect(idx.rank(queries: [q("dwn")], limit: 10) == [1])
        let fuzzyOnly = index(["Download", "Dawn"])
        #expect(fuzzyOnly.rank(queries: [q("dwn")], limit: 10) == [1, 0])   // both 90, shorter first
    }

    @Test func minimumGapsPicksTheBestPlacement() {
        let text = SearchText.compact("abxab").units
        #expect(SearchIndex.minimumGaps(SearchText.compact("ab").units, text) == 0)
        #expect(SearchIndex.minimumGaps(SearchText.compact("aab").units, text) == 1)
        #expect(SearchIndex.minimumGaps(SearchText.compact("ba").units, text) == 1)
        #expect(SearchIndex.minimumGaps(SearchText.compact("bb").units, text) == 1)
        #expect(SearchIndex.minimumGaps(SearchText.compact("abab").units, text) == 1)
        #expect(SearchIndex.minimumGaps(SearchText.compact("bab").units, text) == 1)
        #expect(SearchIndex.minimumGaps(SearchText.compact("bax").units, text) == nil)
        #expect(SearchIndex.minimumGaps(SearchText.compact("abxabx").units, text) == nil)
    }

    @Test func fieldWeights() {
        #expect(score([.placeholder("Search")], "search") == 600)
        #expect(score([.help("Opens the inspector")], "inspector") == 300)
        #expect(score([.secondary("Today at 10:00")], "today") == 450)
        #expect(score([.name("Compose"), .help("Write a new message")], "compose") == 1000)
        // The best field counts.
        #expect(score([.help("Search"), .name("Find")], "search") == 400)
        // A placeholder exact match beats a name substring.
        let idx = SearchIndex(entries: [[.name("Research")], [.placeholder("Search")]])
        #expect(idx.rank(queries: [q("search")], limit: 10) == [1, 0])
    }

    @Test func queryWeightsAndAlternativeLayouts() {
        // Typed "ghbdtn" on ABC; the Russian layout reads the same keys as "привет".
        let idx = index(["Привет мир", "Ghost"])
        let queries = [q("ghbdtn"), q("привет", 0.9)]
        #expect(idx.matches(queries: queries, limit: 10) == [SearchMatch(index: 0, score: 810)])
        // The current-layout reading wins when both match.
        let both = index(["ghbdtn", "Привет"])
        #expect(both.matches(queries: queries, limit: 10).map(\.index) == [0, 1])
        #expect(both.matches(queries: queries, limit: 10).map(\.score) == [1000, 900])
    }

    @Test func maxOverQueriesAndFields() {
        let idx = SearchIndex(entries: [[.name("Save"), .help("Store the document")]])
        #expect(idx.matches(queries: [q("stor"), q("save", 0.9)], limit: 1).first?.score == 900)
    }

    @Test func orderingAndTies() {
        let idx = index(["Open Recent Items", "Open", "Opener", "Reopen"])
        #expect(idx.rank(queries: [q("open")], limit: 10) == [1, 2, 0, 3])
        // Complete ties keep reading order.
        #expect(index(["Copy", "Copy", "Copy"]).rank(queries: [q("copy")], limit: 10) == [0, 1, 2])
        // Same score: shorter compact text first; punctuation does not count.
        #expect(index(["Save it", "Saved…………"]).rank(queries: [q("save")], limit: 10) == [1, 0])
        // Equal decimal products tie exactly: 1000 × 0.9 and 900 × 1.0.
        let mixed = index(["abcd", "ab"])
        #expect(mixed.matches(queries: [q("ab", 0.9), q("abc")], limit: 10).map(\.index) == [1, 0])
    }

    @Test func tieLengthIsTheScoringField() {
        // Both score 900 from a 4-letter name; the long help text of entry 0 does not count.
        let idx = SearchIndex(entries: [[.name("Edit"), .help("Edit the very long description")],
                                        [.name("Editorial")]])
        #expect(idx.rank(queries: [q("edi")], limit: 10) == [0, 1])
    }

    @Test func limit() {
        let idx = index(["a1", "a2", "a3", "a4"])
        #expect(idx.rank(queries: [q("a")], limit: 2) == [0, 1])
        #expect(idx.rank(queries: [q("a")], limit: 0) == [])
        #expect(idx.rank(queries: [q("a")], limit: -3) == [])
        #expect(idx.rank(queries: [q("a")], limit: Int.max).count == 4)
    }

    @Test func emptyQueriesMatchNothing() {
        let idx = index(["Save", "Open"])
        #expect(idx.rank(queries: [], limit: 10) == [])
        #expect(idx.rank(queries: [q("")], limit: 10) == [])
        #expect(idx.rank(queries: [q("   ")], limit: 10) == [])
        #expect(idx.rank(queries: [q("…!")], limit: 10) == [])
        #expect(idx.rank(queries: [q("save", 0)], limit: 10) == [])
    }

    @Test func starOrSemicolonShowsEverything() {
        let idx = SearchIndex(entries: [[.name("Save")], [], [.name("Open")]])
        #expect(idx.rank(queries: [q("*")], limit: 10) == [0, 1, 2])
        #expect(idx.rank(queries: [q(";")], limit: 10) == [0, 1, 2])
        #expect(idx.rank(queries: [q(" * ")], limit: 2) == [0, 1])
        #expect(idx.rank(queries: [q("**")], limit: 10) == [])
        #expect(idx.rank(queries: [q("save"), q(";", 0.9)], limit: 10) == [0, 1, 2])
    }

    @Test func entriesWithoutUsableFieldsNeverMatch() {
        let idx = SearchIndex(entries: [[], [.name("…")], [SearchField(text: "Save", weight: 0)], [.name("Save")]])
        #expect(idx.count == 4)
        #expect(idx.rank(queries: [q("save")], limit: 10) == [3])
    }

    @Test func tokenAnd() {
        #expect(score("New Folder", "fol new") == 800)                  // (700 + 900) / 2
        #expect(score("New Folder", "new fol") == 900)                  // the compact prefix is better
        #expect(score("Submit New Issue", "iss sub") == 800)            // (700 + 900) / 2
        #expect(score("Submit New Issue", "issue sub") == 825)          // (750 + 900) / 2
        #expect(score("Open Recent", "rec op") == 800)
        // Every token must hit the same field.
        #expect(SearchIndex(entries: [[.name("New"), .name("Folder")]])
                    .rank(queries: [q("fol new")], limit: 10) == [])
        // A token that misses fails the whole token-AND.
        #expect(score("New Folder", "fol zzz") == nil)
        // Leading/trailing spaces do not make a token query.
        #expect(score("Save As", " as ") == 750)
    }

    @Test func rankAndMatchesAgree() {
        let idx = index(["Save", "Save As", "Autosave", "Discard"])
        let queries = [q("save")]
        #expect(idx.rank(queries: queries, limit: 10) == idx.matches(queries: queries, limit: 10).map(\.index))
        #expect(idx.rank(queries: queries, limit: 10) == [0, 1, 2])
    }

    @Test func fastEnoughForTwoThousandEntriesPerKeystroke() {
        let words = ["New", "Folder", "Search", "Settings", "Share", "Open", "Close", "Back", "Forward", "Group",
                     "Sort", "Name", "Date", "Modified", "Новый", "Поиск", "Настройки", "Открыть", "Закрыть",
                     "Сохранить", "Жёлтый", "Группа", "session", "Pinned", "Customize", "Artifacts"]
        var seed: UInt64 = 42
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        let entries: [[SearchField]] = (0 ..< 2000).map { _ in
            let name = (0 ... next(4)).map { _ in words[next(words.count)] }.joined(separator: " ")
            return [.name(name), .help(words[next(words.count)] + " " + words[next(words.count)])]
        }
        let start = Date()
        let idx = SearchIndex(entries: entries)
        let built = Date()
        var total = 0
        for text in ["n", "ne", "new", "newf", "поис", "жел", "sett", "group sort", "zzq", "gs"] {
            total += idx.rank(queries: [q(text), q(text + "x", 0.9)], limit: Int.max).count
        }
        let ranked = Date()
        #expect(total > 0)
        let perKeystroke = ranked.timeIntervalSince(built) / 10
        // Debug build, generous bounds; release is about 10× faster.
        #expect(built.timeIntervalSince(start) < 1.0, "build \(built.timeIntervalSince(start)) s")
        #expect(perKeystroke < 0.1, "rank \(perKeystroke) s per keystroke")
    }
}
