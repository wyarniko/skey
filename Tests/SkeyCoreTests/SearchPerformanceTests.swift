import Foundation
import Testing
@testable import SkeyCore

/// Deterministic generator (LCG), so every run ranks the same corpus.
private struct Seeded {
    var state: UInt64

    mutating func next(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(n))
    }

    mutating func pick(_ words: [String]) -> String { words[next(words.count)] }

    mutating func phrase(_ words: [String], _ count: ClosedRange<Int>) -> String {
        (0 ..< count.lowerBound + next(count.count)).map { _ in pick(words) }.joined(separator: " ")
    }
}

private let english = ["New", "Folder", "Search", "Settings", "Share", "Open", "Close", "Back", "Forward", "Group",
                       "Sort", "Name", "Date", "Modified", "Size", "Kind", "View", "Edit", "File", "Window", "Help",
                       "Toolbar", "Sidebar", "Show", "Hide", "Delete", "Rename", "Duplicate", "Move", "Copy",
                       "Paste", "Select", "All", "Preview", "Inspector", "Account", "Profile", "Notifications",
                       "Message", "Reply", "Archive", "Filter", "Options", "Advanced", "General", "Display",
                       "Sound", "Network", "Bluetooth", "Battery", "Keyboard", "Trackpad", "Printer", "Download",
                       "Upload", "Refresh", "Bookmark", "History", "Tab", "Pinned", "Customize", "Session"]
private let russian = ["Новый", "Поиск", "Настройки", "Открыть", "Закрыть", "Сохранить", "Группа", "Папка",
                       "Файл", "Правка", "Вид", "Окно", "Справка", "Удалить", "Переименовать", "Копировать",
                       "Вставить", "Выбрать", "Просмотр", "Учетная", "запись", "Уведомления", "Сообщение",
                       "Ответить", "Архив", "Фильтр", "Параметры", "Дополнительно", "Основные", "Монитор"]
private let filler = ["the", "a", "of", "to", "and", "in", "for", "with", "this", "that", "when", "your", "is",
                      "are", "be", "on", "items", "selected", "current", "document", "changes", "click", "press"]

/// The largest scan search mode gets (docs/ARCHITECTURE.md, "Search text"): `hints.maxElements` (1500) targets
/// with a title, 40 % also a description; 250 with a help text of up to 120 characters (a third also a
/// placeholder) and 200 with three row cells.
private func largeWindow() -> [[SearchField]] {
    var r = Seeded(state: 7)
    let vocabulary = english + russian
    return (0 ..< 1500).map { i in
        var fields: [SearchField] = [.name(r.phrase(vocabulary, 1 ... 3))]
        if r.next(10) < 4 { fields.append(.name(r.phrase(vocabulary, 1 ... 4))) }
        if i < 250 {
            fields.append(.help(String(r.phrase(english + filler + filler, 10 ... 20).prefix(120))))
            if r.next(3) == 0 { fields.append(.placeholder(r.phrase(english, 1 ... 3))) }
        } else if i < 450 {
            fields.append(.secondary("Today at \(10 + r.next(12)):\(10 + r.next(50))"))
            fields.append(.secondary("\(1 + r.next(900)) KB"))
            fields.append(.secondary(r.pick(["Folder", "PDF document", "Plain Text", "PNG image", "Папка"])))
        }
        return fields
    }
}

/// Far more text than a scan gives: 2000 targets with four 120-character fields each.
private func denseText() -> [[SearchField]] {
    var r = Seeded(state: 3)
    return (0 ..< 2000).map { _ in
        (0 ..< 4).map { _ in .name(String(r.phrase(english + filler, 10 ... 20).prefix(120))) }
    }
}

/// What search mode ranks for one keystroke of `text` with a Russian layout enabled: the typed text and its
/// reading in the other layout (`SearchSession`, weight 0.9).
private func keystroke(_ text: String, _ otherLayout: String) -> [SearchQuery] {
    [SearchQuery(text: text), SearchQuery(text: otherLayout, weight: 0.9)]
}

/// Keystrokes that match no target, so the subsequence fallback runs: typos, text that is not on screen,
/// text typed in the wrong layout ("ghbdtn" is "привет" typed with a US layout), and queries that are a
/// subsequence of many long texts without being a substring of any.
private let worstKeystrokes: [[SearchQuery]] = [
    keystroke("qzx", "йяч"),
    keystroke("qzxwv", "йячцм"),
    keystroke("привет", "ghbdtn"),
    keystroke("ghbdtn", "привет"),
    keystroke("eeee", "уууу"),
    keystroke("tstst", "еыеые"),
    keystroke("aeiouy", "фушщгн"),
]

/// Fastest of `runs` timings of `body`, seconds (the minimum filters out other work on the machine).
private func fastest(runs: Int = 5, _ body: () -> Void) -> TimeInterval {
    var best = TimeInterval.infinity
    for _ in 0 ..< runs {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        best = min(best, TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
    }
    return best
}

/// The slowest of `keystrokes` on `index`, each timed as the fastest of `runs`, seconds, with its text.
private func slowest(_ keystrokes: [[SearchQuery]], on index: SearchIndex, runs: Int) -> (TimeInterval, String) {
    var worst: (TimeInterval, String) = (0, "")
    for queries in keystrokes {
        let t = fastest(runs: runs) { _ = index.rank(queries: queries, limit: Int.max) }
        if t > worst.0 { worst = (t, queries[0].text) }
    }
    return worst
}

/// Search ranks again on every keystroke, so the worst keystroke is what counts, not the average.
/// The bounds hold for a debug build (what `swift test` and scripts/run.sh build), with room for a busy machine;
/// before the character masks and the subsequence pre-check these keystrokes took 70–120 ms on the large window
/// and 0.7–1.4 s on the dense text (now about 4 ms and 50 ms).
@Suite("Search performance")
struct SearchPerformanceTests {
    @Test func worstKeystrokeOnTheLargestScan() {
        let index = SearchIndex(entries: largeWindow())
        let (seconds, text) = slowest(worstKeystrokes, on: index, runs: 5)
        #expect(seconds < 0.025, "\(text): \(seconds * 1000) ms")
    }

    @Test func worstKeystrokeOnDenseText() {
        let index = SearchIndex(entries: denseText())
        let (seconds, text) = slowest(worstKeystrokes, on: index, runs: 3)
        #expect(seconds < 0.3, "\(text): \(seconds * 1000) ms")
    }

    @Test func timedKeystrokesReachTheSubsequenceFallback() {
        // Otherwise the bounds above would time a shortcut.
        let index = SearchIndex(entries: largeWindow())
        #expect(index.rank(queries: keystroke("qzx", "йяч"), limit: Int.max).isEmpty)
        let fuzzy = index.matches(queries: keystroke("eeee", "уууу"), limit: Int.max)
        #expect(fuzzy.count > 100)
        #expect(fuzzy.allSatisfy { $0.score > 0 && $0.score <= 100 })
    }
}
