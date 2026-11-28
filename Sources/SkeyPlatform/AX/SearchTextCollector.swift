import ApplicationServices
import CoreGraphics
import Foundation
import SkeyCore

/// Which attributes give a target its search text (`ScanOptions.collectSearchText`). Behavior in
/// docs/ARCHITECTURE.md ("Search text"). Pure rules and a generic child-text walk, so they can be tested
/// without a live Accessibility tree; `SearchTextCollector` applies them to real elements.
enum SearchTextRules {
    /// Roles whose own AXValue may name them (when it is a string). Never AXSecureTextField, AXTextArea or
    /// AXWebArea (secrets, whole documents); numbers are skipped by reading strings only.
    static let valueRoles: Set<String> = [
        "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextField", "AXStaticText", "AXCell", "AXButton",
        "AXLink", "AXRadioButton", "AXDockItem",
    ]
    /// Roles that may take their name from child text. Menu-like roles (menu bar items, menu items, pop-up and
    /// menu buttons, combo boxes) are deliberately absent: their children are whole menus.
    static let childTextRoles: Set<String> = [
        "AXRow", "AXCell", "AXButton", "AXLink", "AXRadioButton", "AXCheckBox", "AXGroup", "AXImage", "AXStaticText",
    ]
    /// The child-text walk never descends into these.
    static let noDescendRoles: Set<String> = [
        "AXMenu", "AXMenuBar", "AXTable", "AXOutline", "AXList", "AXScrollArea", "AXWebArea", "AXPopUpButton",
        "AXMenuButton", "AXComboBox", "AXTextArea",
    ]
    /// Children whose text is their AXValue (else AXDescription); always leaves.
    static let textLeafRoles: Set<String> = ["AXStaticText", "AXTextField"]

    static let maxChildDepth = 2
    static let maxChildrenPerLevel = 8
    static let maxChildReadsPerTarget = 12

    /// Targets that get the extra attribute batch, targets that get the child-text fallback, and the soft time
    /// budget for both (seconds).
    static let maxExtraBatches = 250
    static let maxChildTextTargets = 200
    static let softBudget: TimeInterval = 0.060

    /// Whether the target's own AXValue may be read as its name.
    static func readsValue(role: String, subrole: String?) -> Bool {
        subrole != AXName.secureTextField && valueRoles.contains(role)
    }

    /// Whether a target without a name may take one from its children.
    static func usesChildText(role: String) -> Bool {
        childTextRoles.contains(role)
    }

    /// `text` when it has at least one letter or digit (anything else can never match a query), else nil.
    static func usable(_ text: String?) -> String? {
        guard let text, text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        return text
    }

    /// Names from the walk batch: AXTitle and AXDescription, both when they differ.
    static func names(title: String?, detail: String?) -> [String] {
        var out: [String] = []
        if let t = usable(title) { out.append(t) }
        if let d = usable(detail), d != out.first { out.append(d) }
        return out
    }

    /// Splits per-child texts into names and secondary texts: for a row the first cell is the name and the other
    /// cells are secondary (Finder rows match their file name, not their date); for anything else all child
    /// texts together are one name.
    static func split(cells: [String], isRow: Bool) -> (names: [String], secondary: [String]) {
        guard let first = cells.first else { return ([], []) }
        if isRow { return ([first], Array(cells.dropFirst())) }
        guard let joined = AXRead.cleanText(cells.joined(separator: " ")) else { return ([], []) }
        return ([joined], [])
    }

    /// The final field list: names (1.0), secondary cells (0.5), placeholder (0.6), help (0.4). Empty and
    /// duplicate texts are left out (a duplicate keeps its first, heavier, field).
    static func fields(names: [String], secondary: [String] = [], placeholder: String? = nil,
                       help: String? = nil) -> [SearchField] {
        var out: [SearchField] = []
        var seen = Set<String>()
        func add(_ text: String?, _ make: (String) -> SearchField) {
            guard let text = usable(text), seen.insert(text).inserted else { return }
            out.append(make(text))
        }
        names.forEach { add($0, SearchField.name) }
        secondary.forEach { add($0, SearchField.secondary) }
        add(placeholder, SearchField.placeholder)
        add(help, SearchField.help)
        return out
    }

    /// What the child-text walk needs from one child (one batched read).
    struct ChildNode<Element> {
        var role: String
        var subrole: String?
        var title: String?
        var detail: String?
        var children: [Element]
    }

    /// Child text of a target: one string per direct child that yields any text (its own text, or the texts
    /// found below it joined by spaces), in AX order. Depth-first, at most `maxChildDepth` levels and
    /// `maxChildrenPerLevel` children per level, at most `maxChildReadsPerTarget` reads in all (`read` and
    /// `readValue` each count one). A text leaf (AXStaticText, AXTextField) gives `readValue` (skipped for
    /// secure fields), else its AXDescription; any other child with AXTitle or AXDescription gives that and is
    /// not descended into; `noDescendRoles` are never entered.
    static func childCells<Element>(of children: [Element], read: (Element) -> ChildNode<Element>?,
                                    readValue: (Element) -> String?) -> (cells: [String], reads: Int) {
        var reads = 0
        var cells: [String] = []
        for child in children.prefix(maxChildrenPerLevel) {
            if reads >= maxChildReadsPerTarget { break }
            var texts: [String] = []
            collect(child, depth: 1, reads: &reads, texts: &texts, read: read, readValue: readValue)
            if let cell = AXRead.cleanText(texts.joined(separator: " ")) { cells.append(cell) }
        }
        return (cells, reads)
    }

    private static func collect<Element>(_ element: Element, depth: Int, reads: inout Int, texts: inout [String],
                                         read: (Element) -> ChildNode<Element>?,
                                         readValue: (Element) -> String?) {
        guard reads < maxChildReadsPerTarget else { return }
        reads += 1
        guard let node = read(element) else { return }
        if textLeafRoles.contains(node.role) {
            var value: String?
            if node.subrole != AXName.secureTextField, reads < maxChildReadsPerTarget {
                reads += 1
                value = readValue(element)
            }
            if let text = usable(value) ?? usable(node.detail), texts.last != text { texts.append(text) }
            return
        }
        if let text = usable(node.title) ?? usable(node.detail) {
            if texts.last != text { texts.append(text) }
            return
        }
        guard depth < maxChildDepth, !noDescendRoles.contains(node.role) else { return }
        for child in node.children.prefix(maxChildrenPerLevel) {
            if reads >= maxChildReadsPerTarget { return }
            collect(child, depth: depth + 1, reads: &reads, texts: &texts, read: read, readValue: readValue)
        }
    }
}

/// Reads search text for scanned targets (see `SearchTextRules`). Runs on the scanner's background queue,
/// after the walk.
struct SearchTextCollector {
    /// A target as the walk found it.
    struct Input {
        let element: AXUIElement
        let role: String
        let subrole: String?
        /// AXTitle and AXDescription from the walk batch.
        let title: String?
        let detail: String?
        /// AXChildren from the walk batch.
        let children: [AXUIElement]
    }

    struct Result {
        var fields: [[SearchField]]
        var extraBatches = 0
        var childTextTargets = 0
        var reads = 0
        var duration: TimeInterval = 0
        /// The soft budget ran out (or the scan was cancelled) before every target was read.
        var budgetExhausted = false
    }

    private static let childCF = [AXName.role, AXName.subrole, AXName.title, AXName.description, AXName.children]
        as CFArray
    private static let labelCF = [AXName.value, AXName.title, AXName.description] as CFArray
    private static let nameFallbackValueCF = [AXName.titleUIElement, AXName.placeholder, AXName.help, AXName.value]
        as CFArray
    private static let nameFallbackCF = [AXName.titleUIElement, AXName.placeholder, AXName.help] as CFArray
    private static let secondaryCF = [AXName.placeholder, AXName.help] as CFArray

    var budget: TimeInterval = SearchTextRules.softBudget
    var isCancelled: () -> Bool = { false }

    func collect(_ inputs: [Input]) -> Result {
        let start = axNow()
        let deadline = start + budget
        // Past the budget a target keeps only the names the walk already read.
        var result = Result(fields: inputs.map {
            SearchTextRules.fields(names: SearchTextRules.names(title: $0.title, detail: $0.detail))
        })
        for (i, input) in inputs.enumerated() {
            if axNow() >= deadline || (i & 7 == 7 && isCancelled()) {
                result.budgetExhausted = true
                break
            }
            var names = SearchTextRules.names(title: input.title, detail: input.detail)
            var secondary: [String] = []
            var placeholder: String?
            var help: String?

            if result.extraBatches < SearchTextRules.maxExtraBatches {
                result.extraBatches += 1
                result.reads += 1
                if names.isEmpty {
                    let readValue = SearchTextRules.readsValue(role: input.role, subrole: input.subrole)
                    let attributes = readValue ? Self.nameFallbackValueCF : Self.nameFallbackCF
                    if let v = AXRead.values(input.element, attributes, count: readValue ? 4 : 3) {
                        placeholder = AXRead.text(v[1])
                        help = AXRead.text(v[2])
                        if let label = AXRead.element(v[0]) {
                            result.reads += 1
                            if let text = labelText(label) { names = [text] }
                        }
                        if names.isEmpty, readValue, let value = SearchTextRules.usable(AXRead.text(v[3])) {
                            names = [value]
                        }
                    }
                } else if let v = AXRead.values(input.element, Self.secondaryCF, count: 2) {
                    placeholder = AXRead.text(v[0])
                    help = AXRead.text(v[1])
                }
            }

            if names.isEmpty, SearchTextRules.usesChildText(role: input.role),
               result.childTextTargets < SearchTextRules.maxChildTextTargets, !input.children.isEmpty {
                result.childTextTargets += 1
                // Reads stop at the deadline too (some apps take 5–15 ms per read): the texts found so far count.
                let child = SearchTextRules.childCells(
                    of: input.children,
                    read: { axNow() < deadline ? Self.readChild($0) : nil },
                    readValue: { axNow() < deadline ? Self.readValue($0) : nil })
                result.reads += child.reads
                let split = SearchTextRules.split(cells: child.cells, isRow: input.role == AXName.row)
                names = split.names
                secondary = split.secondary
            }
            result.fields[i] = SearchTextRules.fields(names: names, secondary: secondary, placeholder: placeholder,
                                                      help: help)
        }
        result.duration = axNow() - start
        return result
    }

    /// Text of an AXTitleUIElement: its AXValue, AXTitle or AXDescription.
    private func labelText(_ label: AXUIElement) -> String? {
        guard let v = AXRead.values(label, Self.labelCF, count: 3) else { return nil }
        return v.lazy.compactMap { SearchTextRules.usable(AXRead.text($0)) }.first
    }

    private static func readChild(_ element: AXUIElement) -> SearchTextRules.ChildNode<AXUIElement>? {
        guard let v = AXRead.values(element, childCF, count: 5) else { return nil }
        return SearchTextRules.ChildNode(role: AXRead.string(v[0]) ?? "", subrole: AXRead.string(v[1]),
                                         title: AXRead.text(v[2]), detail: AXRead.text(v[3]),
                                         children: AXRead.elements(v[4]))
    }

    private static func readValue(_ element: AXUIElement) -> String? {
        AXRead.text(AXRead.attribute(element, AXName.value))
    }
}
