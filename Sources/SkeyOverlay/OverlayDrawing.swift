import AppKit
import SkeyCore
import CoreText

// Shared drawing helpers for the overlay content views.
// Everything here is main-thread only and used from `draw(_:)`.

// MARK: - Base content view

/// Base class of every overlay content view.
///
/// The view covers one screen. It receives model state in CG global coordinates and converts it to its
/// own flipped (y-down) local coordinates by subtracting `screenFrame.origin`.
class OverlayContentView: NSView {
    /// CG global frame of the screen this view covers (origin top-left of the primary display, y down).
    var screenFrame: CGRect = .zero {
        didSet { if screenFrame != oldValue { screenFrameDidChange() } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    /// Called when `screenFrame` changes; subclasses invalidate their layout.
    func screenFrameDidChange() { needsDisplay = true }

    @inline(__always)
    final func local(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
    }

    @inline(__always)
    final func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - screenFrame.minX, y: point.y - screenFrame.minY)
    }

    /// Local bounds of the covered screen (always origin zero).
    final var localScreenBounds: CGRect { CGRect(origin: .zero, size: screenFrame.size) }
}

// MARK: - Geometry helpers

enum Draw {
    /// Device pixels per point of the context currently drawn into (2 on Retina, 1 otherwise).
    static func deviceScale(_ ctx: CGContext) -> CGFloat {
        let unit = ctx.convertToDeviceSpace(CGRect(x: 0, y: 0, width: 1, height: 1))
        let scale = max(abs(unit.width), abs(unit.height))
        return scale > 0.01 ? scale : 1
    }

    /// Rounds to the device pixel grid.
    @inline(__always)
    static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }

    static func snap(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = snap(rect.minX, scale: scale)
        let minY = snap(rect.minY, scale: scale)
        let maxX = snap(rect.maxX, scale: scale)
        let maxY = snap(rect.maxY, scale: scale)
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// Moves `rect` so it lies inside `bounds` (as far as its size allows).
    static func clamp(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        var r = rect
        if r.maxX > bounds.maxX { r.origin.x = bounds.maxX - r.width }
        if r.minX < bounds.minX { r.origin.x = bounds.minX }
        if r.maxY > bounds.maxY { r.origin.y = bounds.maxY - r.height }
        if r.minY < bounds.minY { r.origin.y = bounds.minY }
        return r
    }

    static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

// MARK: - Colors

extension CGColor {
    /// `0xRRGGBB` plus alpha, sRGB.
    static func hex(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha)
    }

    static func white(_ white: CGFloat, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: white, green: white, blue: white, alpha: alpha)
    }
}

/// Accent colors shared by grid, scroll and HUD.
extension RGBA {
    /// sRGB, like `CGColor.hex`.
    public var cgColor: CGColor { CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a)) }

    /// `color` in sRGB (a wide-gamut color is clamped into it); nil when it cannot be converted (a pattern).
    public init?(cgColor color: CGColor) {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .relativeColorimetric, options: nil),
              let c = converted.components, c.count >= 4 else { return nil }
        self.init(Double(c[0]), Double(c[1]), Double(c[2]), Double(c[3]))
    }
}

/// Fonts for the Appearance settings, looked up like the overlay looks them up.
public enum OverlayFonts {
    /// Installed font families, sorted; monospaced ones only with `monospacedOnly`.
    @MainActor public static func families(monospacedOnly: Bool) -> [String] {
        GlyphFont.families(monospacedOnly: monospacedOnly)
    }

    /// `family` is a system name or an installed family (else the overlay draws SF Mono).
    @MainActor public static func isAvailable(_ family: String) -> Bool { GlyphFont.isAvailable(family) }
}

extension CGColor {
    /// The same color with its alpha multiplied by `factor` (itself at 1).
    func scaledAlpha(_ factor: CGFloat) -> CGColor {
        factor >= 1 ? self : (copy(alpha: alpha * max(0, factor)) ?? self)
    }
}

enum OverlayPalette {
    /// systemBlue (dark-mode variant reads well on both backgrounds).
    static let blue = CGColor.hex(0x0A84FF)
    static let blueFill = CGColor.hex(0x0A84FF, alpha: 0.10)
    static let amber = CGColor.hex(0xFFB340)
    static let dragOrange = CGColor.hex(0xFF6B2C)
}

// MARK: - Monospaced glyph font

/// A CTFont with a glyph and advance cache, so thousands of short labels can be drawn with `CTFontDrawGlyphs`
/// without building attributed strings or CTLines.
///
/// Labels are laid out on a fixed pitch, `advance`: the widest label character of the font (every glyph's
/// advance in a monospaced font). Plates and pills of one label length are then all the same size, whatever
/// the letters (one sprite each), and the text, drawn with its real advances, is centered in them.
final class GlyphFont {
    let font: CTFont
    let nsFont: NSFont
    let size: CGFloat
    /// Layout pitch of one label character (see the type's note).
    let advance: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let capHeight: CGFloat
    /// `FontSpec.yOffset` in points (positive = down): add it to the baseline.
    let baselineShift: CGFloat
    /// The requested family is not installed (or has no usable face): SF Mono is drawn instead.
    let isFallback: Bool
    /// Every label character has the same advance (a monospaced font): no per-glyph lookups.
    private let isUniform: Bool
    private var glyphCache: [UInt16: CGGlyph] = [:]
    private var advanceCache: [CGGlyph: CGFloat] = [:]

    /// Characters a label can hold, for the layout pitch: the default alphabets' keys, uppercased.
    static let labelCharacters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789;,./'[]-=\\`"

    convenience init(size: CGFloat, weight: NSFont.Weight) {
        self.init(NSFont.monospacedSystemFont(ofSize: size, weight: weight), size: size, isFallback: false)
    }

    convenience init(spec: FontSpec, size: CGFloat) {
        let resolved = Self.resolve(spec, size: size)
        self.init(resolved.font, size: size, baselineShift: CGFloat(spec.yOffset) * size, isFallback: resolved.isFallback)
    }

    private init(_ ns: NSFont, size: CGFloat, baselineShift: CGFloat = 0, isFallback: Bool) {
        nsFont = ns
        font = ns as CTFont
        self.size = size
        self.baselineShift = baselineShift
        self.isFallback = isFallback
        ascent = CTFontGetAscent(font)
        descent = CTFontGetDescent(font)
        capHeight = CTFontGetCapHeight(font)
        var widest: CGFloat = 0
        var narrowest = CGFloat.greatestFiniteMagnitude
        var glyphs = [CGGlyph](repeating: 0, count: Self.labelCharacters.utf16.count)
        let chars = Array(Self.labelCharacters.utf16)
        CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count)
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        for (g, a) in zip(glyphs, advances) where g != 0 {
            widest = max(widest, a.width)
            narrowest = min(narrowest, a.width)
        }
        advance = widest > 0 ? widest : size * 0.6
        isUniform = widest <= 0 || widest - narrowest < 0.01
    }

    // MARK: Font lookup

    /// CSS weight (100…900) → AppKit weight.
    static func weight(_ css: Int) -> NSFont.Weight {
        switch FontSpec.clampWeight(css) {
        case ...100: return .ultraLight
        case 200: return .thin
        case 300: return .light
        case 400: return .regular
        case 500: return .medium
        case 600: return .semibold
        case 700: return .bold
        case 800: return .heavy
        default: return .black
        }
    }

    /// CSS weight → `NSFontManager` weight (0…15, 5 regular, 9 bold).
    private static func managerWeight(_ css: Int) -> Int {
        [2, 3, 4, 5, 6, 8, 9, 10, 11][max(0, min(8, FontSpec.clampWeight(css) / 100 - 1))]
    }

    /// The installed font for `spec`: the system fonts by name, else the family's face nearest the weight;
    /// SF Mono at that weight when the family is not installed. Italic uses the family's italic face, or a
    /// slanted copy of the upright one.
    static func resolve(_ spec: FontSpec, size: CGFloat) -> (font: NSFont, isFallback: Bool) {
        let weight = weight(spec.weight)
        var font: NSFont?
        var fallback = false
        switch spec.family {
        case FontSpec.systemMonospaced:
            font = .monospacedSystemFont(ofSize: size, weight: weight)
        case FontSpec.system:
            font = .systemFont(ofSize: size, weight: weight)
        default:
            font = NSFontManager.shared.font(withFamily: spec.family, traits: [], weight: managerWeight(spec.weight),
                                             size: size)
            if font == nil {
                fallback = true
                font = .monospacedSystemFont(ofSize: size, weight: weight)
            }
        }
        var result = font ?? .monospacedSystemFont(ofSize: size, weight: weight)
        if spec.italic { result = italic(result, size: size) }
        return (result, fallback)
    }

    private static func italic(_ font: NSFont, size: CGFloat) -> NSFont {
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
        if let italic = NSFont(descriptor: descriptor, size: size),
           italic.fontDescriptor.symbolicTraits.contains(.italic), italic.familyName == font.familyName {
            return italic
        }
        // No italic face: slant the upright one (about 11°, like synthesized obliques).
        var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(font as CTFont, size, &slant, nil) as NSFont
    }

    /// Installed font families, sorted; monospaced ones only with `monospacedOnly`.
    static func families(monospacedOnly: Bool) -> [String] {
        let manager = NSFontManager.shared
        let all = manager.availableFontFamilies.filter { !$0.hasPrefix(".") }
        guard monospacedOnly else { return all.sorted() }
        return all.filter { family in
            guard let font = manager.font(withFamily: family, traits: [], weight: 5, size: 12) else { return false }
            return font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace)
        }.sorted()
    }

    /// `family` is a system name or an installed family.
    static func isAvailable(_ family: String) -> Bool {
        family == FontSpec.system || family == FontSpec.systemMonospaced
            || NSFontManager.shared.availableMembers(ofFontFamily: family)?.isEmpty == false
    }

    // MARK: Glyphs

    /// Glyphs for `string` (one per UTF-16 unit), or nil when a character has no glyph in this font
    /// (callers then fall back to attributed-string drawing).
    func glyphs(for string: String) -> [CGGlyph]? {
        var result: [CGGlyph] = []
        result.reserveCapacity(string.utf16.count)
        for unit in string.utf16 {
            if let cached = glyphCache[unit] {
                if cached == 0 { return nil }
                result.append(cached)
                continue
            }
            var ch = unit
            var glyph = CGGlyph(0)
            if !CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1) { glyph = 0 }
            glyphCache[unit] = glyph
            if glyph == 0 { return nil }
            result.append(glyph)
        }
        return result
    }

    /// Layout width of `count` label characters (`count` × `advance`).
    func width(ofCount count: Int) -> CGFloat { advance * CGFloat(count) }

    /// Real advance of `glyph`.
    func advance(of glyph: CGGlyph) -> CGFloat {
        if isUniform { return advance }
        if let cached = advanceCache[glyph] { return cached }
        var g = glyph
        var size = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &size, 1)
        advanceCache[glyph] = size.width
        return size.width
    }

    /// Drawn width of `glyphs[range]` (the sum of their real advances).
    func textWidth(_ glyphs: [CGGlyph], range: Range<Int>? = nil) -> CGFloat {
        if isUniform { return advance * CGFloat(range?.count ?? glyphs.count) }
        var w: CGFloat = 0
        for i in range ?? glyphs.indices { w += advance(of: glyphs[i]) }
        return w
    }

    /// Draws `glyphs[range]` where they fall in the whole run starting at `origin` (baseline, flipped y-down view
    /// coordinates), with the context's current fill color: drawing 0..<k and k..<n in two colors gives the same
    /// glyph positions as drawing all of them.
    func draw(_ glyphs: [CGGlyph], range: Range<Int>, at origin: CGPoint, in ctx: CGContext) {
        guard !range.isEmpty else { return }
        var positions = [CGPoint]()
        positions.reserveCapacity(range.count)
        var x = textWidth(glyphs, range: 0..<range.lowerBound)
        for i in range {
            positions.append(CGPoint(x: x, y: 0))
            x += advance(of: glyphs[i])
        }
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        glyphs.withUnsafeBufferPointer { buf in
            positions.withUnsafeBufferPointer { pos in
                CTFontDrawGlyphs(font, buf.baseAddress! + range.lowerBound, pos.baseAddress!, range.count, ctx)
            }
        }
        ctx.restoreGState()
    }

    /// Fallback for strings `glyphs(for:)` cannot handle: draws with AppKit at `origin` (baseline).
    func drawFallback(_ string: String, at origin: CGPoint, color: CGColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: nsFont,
            .foregroundColor: NSColor(cgColor: color) ?? NSColor.white,
        ]
        let s = NSAttributedString(string: string, attributes: attrs)
        // NSString drawing in a flipped view takes the top-left of the line box.
        s.draw(at: CGPoint(x: origin.x, y: origin.y - ascent))
    }

    /// The fallback path's text outline (stroke only), drawn under `drawFallback`.
    func drawFallbackOutline(_ string: String, at origin: CGPoint, color: CGColor, width: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: nsFont,
            .strokeColor: NSColor(cgColor: color) ?? NSColor.black,
            // Positive: stroke only; the value is a percentage of the font size.
            .strokeWidth: width / max(1, size) * 100 * 2,
        ]
        NSAttributedString(string: string, attributes: attrs).draw(at: CGPoint(x: origin.x, y: origin.y - ascent))
    }

    /// Width of `string` for the fallback path.
    func fallbackWidth(_ string: String) -> CGFloat {
        NSAttributedString(string: string, attributes: [.font: nsFont]).size().width
    }
}

/// Small cache of glyph fonts keyed by (font spec, size rounded to half a point).
final class GlyphFontCache {
    private struct Key: Hashable {
        let spec: FontSpec
        let size: CGFloat
    }

    private var fonts: [Key: GlyphFont] = [:]

    func font(_ spec: FontSpec, size: CGFloat) -> GlyphFont {
        let key = Key(spec: spec, size: (size * 2).rounded() / 2)
        if let f = fonts[key] { return f }
        if fonts.count > 16 { fonts.removeAll() }
        let f = GlyphFont(spec: spec, size: key.size)
        fonts[key] = f
        return f
    }
}

// MARK: - Sprites

/// Small pre-rendered bitmaps (label pills, chips) keyed by (size, device scale, variant), so drawing
/// thousands of identical-looking shapes is a series of pixel-aligned image blits.
final class SpriteCache {
    struct Sprite {
        let image: CGImage
        /// Full sprite size in points, margin included.
        let size: CGSize
        let margin: CGFloat
    }

    private struct Key: Hashable {
        let width: Int
        let height: Int
        let scale: Int
        let variant: Int
    }

    private var sprites: [Key: Sprite] = [:]
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    func removeAll() { sprites.removeAll() }

    /// Returns the cached sprite or renders it: `draw` is called with a y-down context in points and the
    /// content rect (origin at `margin`).
    func sprite(size: CGSize, margin: CGFloat, scale: CGFloat, variant: Int = 0,
                draw: (CGContext, CGRect) -> Void) -> Sprite? {
        let key = Key(width: Int((size.width * 8).rounded()), height: Int((size.height * 8).rounded()),
                      scale: Int((scale * 100).rounded()), variant: variant)
        if let cached = sprites[key] { return cached }
        let pixelW = Int(((size.width + 2 * margin) * scale).rounded(.up))
        let pixelH = Int(((size.height + 2 * margin) * scale).rounded(.up))
        guard pixelW > 0, pixelH > 0, pixelW < 4096, pixelH < 4096,
              let ctx = CGContext(data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: scale, y: -scale)
        draw(ctx, CGRect(x: margin, y: margin, width: size.width, height: size.height))
        guard let image = ctx.makeImage() else { return nil }
        if sprites.count > 64 { sprites.removeAll() }
        let sprite = Sprite(image: image,
                            size: CGSize(width: CGFloat(pixelW) / scale, height: CGFloat(pixelH) / scale),
                            margin: margin)
        sprites[key] = sprite
        return sprite
    }

    /// Draws `sprite` so its content rect starts at `origin` (flipped view coordinates). Sprites are upright
    /// images, so the view's flip is undone for the blit.
    static func blit(_ sprite: Sprite, at origin: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: origin.x - sprite.margin, y: origin.y - sprite.margin + sprite.size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(sprite.image, in: CGRect(origin: .zero, size: sprite.size))
        ctx.restoreGState()
    }
}
