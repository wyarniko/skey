import ApplicationServices
import CoreGraphics
import SkeyCore

/// A clickable element found by `AccessibilityScanner`.
public struct UIElementTarget: @unchecked Sendable {
    public let element: AXUIElement
    public let role: String
    public let subrole: String?
    /// Best human-readable text: AXTitle, else AXDescription; with `ScanOptions.resolveTitles` also
    /// AXValue (strings only), else AXPlaceholderValue, else AXHelp.
    public let title: String?
    /// Element frame (AXPosition + AXSize), CG global coordinates.
    public let frame: CGRect
    /// `frame` clipped by the window and every clipping ancestor (scroll areas, web areas); non-empty.
    public let visibleFrame: CGRect
    /// Text fields, text areas, combo boxes, search fields: chain clicks stop after clicking these.
    public let isTextInput: Bool
    /// Texts search mode matches against, with weights (filled only with `ScanOptions.collectSearchText`, else
    /// empty). Which attributes are read: docs/ARCHITECTURE.md, "Search text".
    public let searchText: [SearchField]

    public init(element: AXUIElement, role: String, subrole: String?, title: String?,
                frame: CGRect, visibleFrame: CGRect, isTextInput: Bool, searchText: [SearchField] = []) {
        self.element = element
        self.role = role
        self.subrole = subrole
        self.title = title
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isTextInput = isTextInput
        self.searchText = searchText
    }

    /// Where to click: center of the visible frame.
    public var clickPoint: CGPoint { CGPoint(x: visibleFrame.midX, y: visibleFrame.midY) }
}
