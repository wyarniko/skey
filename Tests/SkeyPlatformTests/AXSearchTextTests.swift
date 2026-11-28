import CoreGraphics
import Testing
import SkeyCore
@testable import SkeyPlatform

/// A fake AX tree: element ids map to nodes; `values` are what AXValue reads return.
private struct FakeTree {
    typealias Node = SearchTextRules.ChildNode<Int>
    var nodes: [Int: Node] = [:]
    var values: [Int: String] = [:]

    mutating func add(_ id: Int, _ role: String, subrole: String? = nil, title: String? = nil, detail: String? = nil,
                      value: String? = nil, children: [Int] = []) {
        nodes[id] = Node(role: role, subrole: subrole, title: title, detail: detail, children: children)
        if let value { values[id] = value }
    }

    func cells(_ children: [Int]) -> (cells: [String], reads: Int, valueReads: [Int]) {
        var valueReads: [Int] = []
        let r = SearchTextRules.childCells(of: children, read: { nodes[$0] }, readValue: {
            valueReads.append($0)
            return values[$0]
        })
        return (r.cells, r.reads, valueReads)
    }
}

@Suite struct AXSearchTextRuleTests {
    @Test func valueIsReadOnlyForNamedRolesAndNeverForSecrets() {
        #expect(SearchTextRules.readsValue(role: "AXPopUpButton", subrole: nil))
        #expect(SearchTextRules.readsValue(role: "AXTextField", subrole: nil))
        #expect(SearchTextRules.readsValue(role: "AXDockItem", subrole: "AXApplicationDockItem"))
        #expect(!SearchTextRules.readsValue(role: "AXTextField", subrole: "AXSecureTextField"))
        #expect(!SearchTextRules.readsValue(role: "AXTextArea", subrole: nil))
        #expect(!SearchTextRules.readsValue(role: "AXWebArea", subrole: nil))
        #expect(!SearchTextRules.readsValue(role: "AXCheckBox", subrole: nil))  // numeric state
    }

    @Test func childTextNeverForMenuLikeRoles() {
        for role in ["AXRow", "AXCell", "AXButton", "AXLink", "AXRadioButton", "AXCheckBox", "AXGroup", "AXImage",
                     "AXStaticText"] {
            #expect(SearchTextRules.usesChildText(role: role), "\(role)")
        }
        for role in ["AXMenuBarItem", "AXMenuItem", "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextArea"] {
            #expect(!SearchTextRules.usesChildText(role: role), "\(role)")
        }
    }

    @Test func namesKeepTitleAndDescriptionWhenTheyDiffer() {
        #expect(SearchTextRules.names(title: "Save", detail: "Save the document") == ["Save", "Save the document"])
        #expect(SearchTextRules.names(title: "Save", detail: "Save") == ["Save"])
        #expect(SearchTextRules.names(title: nil, detail: "back") == ["back"])
        #expect(SearchTextRules.names(title: nil, detail: nil).isEmpty)
        // No letters or digits: it can never match a query, so it is not a name.
        #expect(SearchTextRules.names(title: "+", detail: "—").isEmpty)
    }

    @Test func usableNeedsALetterOrDigit() {
        #expect(SearchTextRules.usable("Ёлка") == "Ёлка")
        #expect(SearchTextRules.usable("42") == "42")
        #expect(SearchTextRules.usable("--") == nil)
        #expect(SearchTextRules.usable("") == nil)
        #expect(SearchTextRules.usable(nil) == nil)
    }

    @Test func rowFirstCellIsTheNameOtherCellsSecondary() {
        let split = SearchTextRules.split(cells: ["build", "Today at 00:26", "Folder"], isRow: true)
        #expect(split.names == ["build"])
        #expect(split.secondary == ["Today at 00:26", "Folder"])
    }

    @Test func nonRowChildTextIsOneName() {
        let split = SearchTextRules.split(cells: ["Wi‑Fi", "Connected"], isRow: false)
        #expect(split.names == ["Wi‑Fi Connected"])
        #expect(split.secondary.isEmpty)
        #expect(SearchTextRules.split(cells: [], isRow: true).names.isEmpty)
    }

    @Test func fieldsHaveTheDocumentedWeightsAndNoDuplicates() {
        let fields = SearchTextRules.fields(names: ["Search", "Find"], secondary: ["Today", "Search"],
                                            placeholder: "Type here", help: "Find")
        #expect(fields == [.name("Search"), .name("Find"), .secondary("Today"), .placeholder("Type here")])
        #expect(fields.map(\.weight) == [1.0, 1.0, 0.5, 0.6])
        #expect(SearchTextRules.fields(names: [], help: "Opens it") == [SearchField(text: "Opens it", weight: 0.4)])
        #expect(SearchTextRules.fields(names: ["…"]).isEmpty)
    }
}

@Suite struct AXChildTextTests {
    @Test func finderListRowCellsInAXOrder() {
        // AXRow > AXCell > (AXImage, AXTextField "build") | AXCell > AXStaticText "Today…"
        //       | AXCell > AXStaticText "Folder"
        var t = FakeTree()
        t.add(1, "AXCell", children: [11, 12])
        t.add(11, "AXImage")
        t.add(12, "AXTextField", value: "build")
        t.add(2, "AXCell", children: [21])
        t.add(21, "AXStaticText", value: "Today at 00:26")
        t.add(3, "AXCell", children: [31])
        t.add(31, "AXStaticText", value: "Folder")
        let r = t.cells([1, 2, 3])
        #expect(r.cells == ["build", "Today at 00:26", "Folder"])
        // cell, image, field + value, cell, text + value, cell, text + value
        #expect(r.reads == 10)
        #expect(r.valueReads == [12, 21, 31])
    }

    @Test func textLeafFallsBackToDescription() {
        var t = FakeTree()
        t.add(1, "AXStaticText", detail: "Battery", value: "")
        #expect(t.cells([1]).cells == ["Battery"])
    }

    @Test func secureFieldValueIsNeverRead() {
        var t = FakeTree()
        t.add(1, "AXTextField", subrole: "AXSecureTextField", detail: "Password", value: "hunter2")
        let r = t.cells([1])
        #expect(r.valueReads.isEmpty)
        #expect(r.cells == ["Password"])
    }

    @Test func titledChildIsNotDescended() {
        var t = FakeTree()
        t.add(1, "AXButton", title: "Open", children: [11])
        t.add(11, "AXStaticText", value: "inner")
        let r = t.cells([1])
        #expect(r.cells == ["Open"])
        #expect(r.reads == 1)
    }

    @Test func blockedRolesAreNotEntered() {
        var t = FakeTree()
        for (id, role) in [(1, "AXMenu"), (2, "AXTable"), (3, "AXScrollArea"), (4, "AXWebArea"), (5, "AXTextArea"),
                           (6, "AXPopUpButton"), (7, "AXList"), (8, "AXOutline")] {
            t.add(id, role, children: [id * 10])
            t.add(id * 10, "AXStaticText", value: "hidden \(id)")
        }
        let r = t.cells([1, 2, 3, 4, 5, 6, 7, 8])
        #expect(r.cells.isEmpty)
        #expect(r.valueReads.isEmpty)  // never AXValue of a text area or web area either
    }

    @Test func depthIsAtMostTwo() {
        var t = FakeTree()
        t.add(1, "AXGroup", children: [11])
        t.add(11, "AXGroup", children: [111])
        t.add(111, "AXStaticText", value: "too deep")
        t.add(2, "AXGroup", children: [21])
        t.add(21, "AXStaticText", value: "deep enough")
        #expect(t.cells([1, 2]).cells == ["deep enough"])
    }

    @Test func atMostEightChildrenPerLevel() {
        var t = FakeTree()
        let ids = Array(1...10)
        for id in ids { t.add(id, "AXImage", detail: "image \(id)") }
        let r = t.cells(ids)
        #expect(r.cells.count == 8)
        #expect(r.cells.last == "image 8")
    }

    @Test func atMostTwelveReadsPerTarget() {
        var t = FakeTree()
        // 8 cells, each with one text: 2 reads per text plus 1 per cell = 3 reads per cell.
        for id in 1...8 {
            t.add(id, "AXCell", children: [id * 10])
            t.add(id * 10, "AXStaticText", value: "cell \(id)")
        }
        let r = t.cells(Array(1...8))
        #expect(r.reads <= SearchTextRules.maxChildReadsPerTarget)
        #expect(r.cells == ["cell 1", "cell 2", "cell 3", "cell 4"])
    }

    @Test func textsBelowOneChildAreJoined() {
        var t = FakeTree()
        t.add(1, "AXGroup", children: [11, 12, 13])
        t.add(11, "AXStaticText", value: "Wi‑Fi")
        t.add(12, "AXStaticText", value: "Connected")
        t.add(13, "AXStaticText", value: "Connected")  // a repeated text is dropped
        #expect(t.cells([1]).cells == ["Wi‑Fi Connected"])
    }

    @Test func unreadableChildrenAreSkipped() {
        var t = FakeTree()
        t.add(2, "AXStaticText", value: "ok")
        #expect(t.cells([1, 2]).cells == ["ok"])  // 1 does not answer
    }
}

@Suite struct AXDisplayFilterTests {
    @Test func targetsMustShareAnAreaWithTheFilter() {
        let display = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
        #expect(ScanWalker.passesDisplayFilter(CGRect(x: 1800, y: 10, width: 40, height: 20), display))
        #expect(ScanWalker.passesDisplayFilter(CGRect(x: 1700, y: 10, width: 40, height: 20), display))  // straddles
        #expect(!ScanWalker.passesDisplayFilter(CGRect(x: 10, y: 0, width: 34, height: 33), display))   // other display
        #expect(!ScanWalker.passesDisplayFilter(CGRect(x: 1688, y: 0, width: 40, height: 20), display)) // touches edge
        #expect(ScanWalker.passesDisplayFilter(CGRect(x: 10, y: 0, width: 34, height: 33), nil))       // no filter
    }

    @Test func overlapsIgnoresTouchingEdges() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(RectMath.overlaps(a, CGRect(x: 50, y: 50, width: 100, height: 100)))
        #expect(!RectMath.overlaps(a, CGRect(x: 100, y: 0, width: 100, height: 100)))
        #expect(!RectMath.overlaps(a, CGRect(x: 0, y: 100, width: 100, height: 100)))
        #expect(!RectMath.overlaps(a, .null))
    }
}

@Suite struct AXFocusedElementTests {
    @Test func textInputRoles() {
        #expect(FocusedElement.isTextInput(role: "AXTextField", subrole: nil, hasEditableAncestor: false))
        #expect(FocusedElement.isTextInput(role: "AXTextArea", subrole: nil, hasEditableAncestor: false))
        #expect(FocusedElement.isTextInput(role: "AXComboBox", subrole: nil, hasEditableAncestor: false))
        #expect(FocusedElement.isTextInput(role: "AXTextField", subrole: "AXSecureTextField",
                                           hasEditableAncestor: false))
        #expect(FocusedElement.isTextInput(role: "AXButton", subrole: "AXSearchField", hasEditableAncestor: false))
        // contenteditable web text
        #expect(FocusedElement.isTextInput(role: "AXGroup", subrole: nil, hasEditableAncestor: true))
        #expect(!FocusedElement.isTextInput(role: "AXButton", subrole: nil, hasEditableAncestor: false))
        #expect(!FocusedElement.isTextInput(role: "AXWebArea", subrole: nil, hasEditableAncestor: false))
        #expect(!FocusedElement.isTextInput(role: nil, subrole: nil, hasEditableAncestor: false))
    }
}
