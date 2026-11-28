import Foundation

/// Builds hint labels.
public enum LabelGenerator {
    /// Returns exactly `count` labels over `alphabet` (≥ 2 unique lowercase characters).
    ///
    /// Requirements:
    /// - Prefix-free: no label is a prefix of another, so a label fires as soon as it is fully typed.
    /// - Minimal length: uses the shortest labels possible for `count`; when not all labels can have the
    ///   same length, short labels come first (Vimium's algorithm: repeatedly expand the earliest
    ///   label into `alphabet.count` children until there are ≥ count leaves, then take the first `count`).
    /// - Deterministic for the same input.
    /// - count 0 → []; count 1 → [first character].
    ///
    /// For `count <= alphabet.count` the labels are single characters in alphabet order. Duplicate
    /// characters in `alphabet` are dropped (first occurrence wins); when fewer than 2 unique characters
    /// remain, the default alphabet (`HintsConfig().alphabet`) is used instead. Negative counts → [].
    public static func labels(count: Int, alphabet: String) -> [String] {
        guard count > 0 else { return [] }
        let chars = uniqueCharacters(alphabet)
        let symbols = (chars.count >= 2 ? chars : uniqueCharacters(HintsConfig().alphabet)).map(String.init)

        // Breadth-first expansion. `queue[offset...]` are the current leaves in order; expanding the
        // earliest leaf removes it (offset += 1) and appends its children at the end, so leaves stay sorted
        // by length and every expanded label is a strict prefix that is no longer a leaf (prefix-free).
        var queue: [String] = [""]
        queue.reserveCapacity(count + symbols.count + 1)
        var offset = 0
        while queue.count - offset < count || queue.count == 1 {
            let parent = queue[offset]
            offset += 1
            for symbol in symbols { queue.append(parent + symbol) }
        }
        return Array(queue[offset ..< offset + count])
    }

    private static func uniqueCharacters(_ s: String) -> [Character] {
        var seen = Set<Character>()
        return s.filter { seen.insert($0).inserted }.map { $0 }
    }
}

/// Tracks typed characters against a fixed set of prefix-free labels.
public struct LabelMatcher: Sendable, Equatable {
    public enum Result: Equatable, Sendable {
        /// The typed prefix matches `remaining` labels (more than one, or one not fully typed).
        case partial(remaining: Int)
        /// A label was typed completely.
        case matched(index: Int)
        /// The character does not continue any label; `typed` is left unchanged.
        case noMatch
    }

    public let labels: [String]
    public private(set) var typed: String = ""

    public init(labels: [String]) {
        self.labels = labels
    }

    /// Appends one lowercase character.
    ///
    /// The character is lowercased defensively (labels are always lowercase). An empty string is a
    /// `.noMatch`. On `.matched` and `.partial`, `typed` includes the new character; a complete label
    /// wins over longer labels that share its prefix (only possible when the labels are not prefix-free).
    public mutating func type(_ character: String) -> Result {
        let piece = character.lowercased()
        guard !piece.isEmpty else { return .noMatch }
        let candidate = typed + piece
        var remaining = 0
        var exact: Int?
        for (i, label) in labels.enumerated() where label.hasPrefix(candidate) {
            remaining += 1
            if exact == nil, label == candidate { exact = i }
        }
        guard remaining > 0 else { return .noMatch }
        typed = candidate
        if let exact { return .matched(index: exact) }
        return .partial(remaining: remaining)
    }

    /// Removes the last typed character (no-op when empty).
    public mutating func backspace() {
        guard !typed.isEmpty else { return }
        typed.removeLast()
    }

    public mutating func reset() { typed = "" }

    /// True when label `index` still starts with `typed`.
    public func isVisible(_ index: Int) -> Bool {
        guard labels.indices.contains(index) else { return false }
        return labels[index].hasPrefix(typed)
    }

    /// Indices of labels that still start with `typed`.
    public var visibleIndices: [Int] {
        labels.indices.filter { labels[$0].hasPrefix(typed) }
    }
}
