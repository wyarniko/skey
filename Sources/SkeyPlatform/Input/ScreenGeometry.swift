import AppKit
import CoreGraphics

/// Coordinate conversion between the two spaces macOS uses.
///
/// - **CG global** (used by AX positions, CGEvent mouse locations, and everything in skey's models):
///   origin at the top-left of the primary display, y grows down.
/// - **Cocoa** (NSWindow / NSScreen frames): origin at the bottom-left of the primary display, y grows up.
///
/// The primary display is `NSScreen.screens.first` (the one with the menu bar), not `NSScreen.main`.
public enum ScreenGeometry {
    /// Height of the primary display in points.
    public static var primaryHeight: CGFloat {
        if let primary = NSScreen.screens.first {
            return primary.frame.height
        }
        return CGDisplayBounds(CGMainDisplayID()).height
    }

    public static func cgRect(fromCocoa rect: NSRect) -> CGRect {
        flip(rect, primaryHeight: primaryHeight)
    }

    public static func cocoaRect(fromCG rect: CGRect) -> NSRect {
        // The flip is its own inverse: y' = H - y - h.
        flip(rect, primaryHeight: primaryHeight)
    }

    public static func cgPoint(fromCocoa point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Inverse of `cgPoint(fromCocoa:)`.
    public static func cocoaPoint(fromCG point: CGPoint) -> NSPoint {
        NSPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Full frame of `screen` in CG global coordinates.
    public static func cgFrame(of screen: NSScreen) -> CGRect {
        cgRect(fromCocoa: screen.frame)
    }

    /// Visible frame (without menu bar and Dock) in CG global coordinates.
    public static func cgVisibleFrame(of screen: NSScreen) -> CGRect {
        cgRect(fromCocoa: screen.visibleFrame)
    }

    /// The screen whose CG frame contains `point`, or nil.
    public static func screen(containing point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        let height = primaryHeight
        if let exact = screens.first(where: { flip($0.frame, primaryHeight: height).contains(point) }) {
            return exact
        }
        // CGRect.contains excludes maxX/maxY, and the cursor can report coordinates exactly on the
        // far edge (or a fraction past it). Accept points within one point of a screen's frame.
        return screens.first(where: { flip($0.frame, primaryHeight: height).insetBy(dx: -1, dy: -1).contains(point) })
    }

    /// Screen under the mouse cursor (falls back to the primary screen).
    public static func screenWithMouse() -> NSScreen {
        if let screen = screen(containing: mouseLocation()) {
            return screen
        }
        // NSScreen() only happens without any display (headless); it yields a zero-sized screen
        // instead of crashing.
        return NSScreen.screens.first ?? NSScreen.main ?? NSScreen()
    }

    /// Current mouse location in CG global coordinates.
    public static func mouseLocation() -> CGPoint {
        // CGEvent(source: nil) only creates an event object carrying the current cursor state; nothing is posted.
        if let location = CGEvent(source: nil)?.location {
            return location
        }
        return cgPoint(fromCocoa: NSEvent.mouseLocation)
    }

    /// Screens sorted left to right by their CG frame's minX (for "next/previous monitor").
    public static func screensLeftToRight() -> [NSScreen] {
        let height = primaryHeight
        return NSScreen.screens
            .map { (screen: $0, frame: flip($0.frame, primaryHeight: height)) }
            .sorted { a, b in
                if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
                return a.frame.minY < b.frame.minY
            }
            .map(\.screen)
    }

    // MARK: - Private

    /// Converts a rect between Cocoa and CG global space (the operation is an involution).
    private static func flip(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        let r = rect.standardized
        return CGRect(x: r.minX, y: primaryHeight - r.minY - r.height, width: r.width, height: r.height)
    }
}
