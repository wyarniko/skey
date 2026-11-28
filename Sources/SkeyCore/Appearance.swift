import Foundation

// MARK: - Color

/// An sRGB color with alpha, components 0…1. Stored in the config as `"#RRGGBBAA"`.
///
/// Equality compares the 8-bit values the file can hold, so a preset value such as alpha 0.42 equals what reading
/// it back from `"#…6B"` gives (an unmodified style stays unmodified after a save and a reload).
public struct RGBA: Codable, Equatable, Sendable, CustomStringConvertible {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = Self.unit(r)
        self.g = Self.unit(g)
        self.b = Self.unit(b)
        self.a = Self.unit(a)
    }

    /// `0xRRGGBB` plus alpha.
    public init(hex rgb: UInt32, alpha: Double = 1) {
        self.init(Double((rgb >> 16) & 0xFF) / 255, Double((rgb >> 8) & 0xFF) / 255, Double(rgb & 0xFF) / 255, alpha)
    }

    public static func white(_ w: Double, alpha: Double = 1) -> RGBA { RGBA(w, w, w, alpha) }
    public static let clear = RGBA(0, 0, 0, 0)

    public var isClear: Bool { bytes.3 == 0 }

    public func withAlpha(_ alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }
    public func scaledAlpha(_ factor: Double) -> RGBA { RGBA(r, g, b, a * factor) }

    /// Relative luminance (sRGB, 0 = black, 1 = white).
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    var bytes: (UInt8, UInt8, UInt8, UInt8) {
        (Self.byte(r), Self.byte(g), Self.byte(b), Self.byte(a))
    }

    public static func == (x: RGBA, y: RGBA) -> Bool { x.bytes == y.bytes }

    /// `#RRGGBBAA`, uppercase.
    public var hexString: String {
        let (r, g, b, a) = bytes
        return String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    public var description: String { hexString }

    /// Parses `#RGB`, `#RGBA`, `#RRGGBB` or `#RRGGBBAA` (the `#` is optional, any case). nil when it is not one.
    public init?(hexString text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard [3, 4, 6, 8].contains(s.count), s.allSatisfy(\.isHexDigit) else { return nil }
        if s.count <= 4 { s = String(s.flatMap { [$0, $0] }) }
        guard let value = UInt64(s, radix: 16) else { return nil }
        let hasAlpha = s.count == 8
        let v = hasAlpha ? value : (value << 8 | 0xFF)
        self.init(Double((v >> 24) & 0xFF) / 255, Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255,
                  Double(v & 0xFF) / 255)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let text = try? c.decode(String.self) {
            guard let color = RGBA(hexString: text) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a #RRGGBBAA color: \(text)")
            }
            self = color
            return
        }
        // Colors may also be written as [r, g, b, a] with components 0…1.
        let parts = try c.decode([Double].self)
        guard parts.count == 3 || parts.count == 4, parts.allSatisfy(\.isFinite) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Expected 3 or 4 components")
        }
        self.init(parts[0], parts[1], parts[2], parts.count == 4 ? parts[3] : 1)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hexString)
    }

    private static func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
    private static func byte(_ v: Double) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }
}

// MARK: - Decoding against a base

/// A style part that decodes over a base value: a missing or invalid field keeps the base's value (the
/// preset's, not a fixed default), and encoding writes only the fields that differ from the base.
public protocol BasedCodable: Equatable, Sendable {
    init(from decoder: Decoder, base: Self) throws
    func encode(to encoder: Encoder, base: Self) throws
}

extension KeyedDecodingContainer {
    /// The nested object at `key` decoded over `base`; `base` when the key is missing or not an object.
    func based<T: BasedCodable>(_ key: Key, _ base: T) -> T {
        guard contains(key), let decoder = try? superDecoder(forKey: key) else { return base }
        return (try? T(from: decoder, base: base)) ?? base
    }

    /// A number at `key` clamped to `range`; `base` when it is missing, invalid or not finite.
    func number(_ key: Key, _ base: Double, _ range: ClosedRange<Double>) -> Double {
        let v = value(key, base)
        return v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : base
    }
}

extension KeyedEncodingContainer {
    mutating func changed<T: Encodable & Equatable>(_ value: T, _ base: T, _ key: Key) throws {
        if value != base { try encode(value, forKey: key) }
    }

    mutating func changedBased<T: BasedCodable>(_ value: T, _ base: T, _ key: Key) throws {
        if value != base { try value.encode(to: superEncoder(forKey: key), base: base) }
    }
}

// MARK: - Parts

/// A font for overlay text. `family` is an installed font family name, or `system-monospaced` (SF Mono) /
/// `system` (SF Pro). A family that is not installed falls back to SF Mono when drawing.
public struct FontSpec: BasedCodable, Hashable {
    public static let systemMonospaced = "system-monospaced"
    public static let system = "system"
    public static let weightRange = 100...900

    public var family: String
    /// CSS-style weight: 100 thin … 400 regular … 700 bold … 900 black.
    public var weight: Int
    public var italic: Bool
    /// Vertical text offset as a fraction of the font size (positive = down), for fonts whose capitals are not
    /// optically centered. -0.5…0.5.
    public var yOffset: Double

    public init(family: String = FontSpec.systemMonospaced, weight: Int = 700, italic: Bool = false,
                yOffset: Double = 0) {
        self.family = family
        self.weight = Self.clampWeight(weight)
        self.italic = italic
        self.yOffset = yOffset.isFinite ? min(max(yOffset, -0.5), 0.5) : 0
    }

    public static func clampWeight(_ w: Int) -> Int {
        min(max(Int((Double(w) / 100).rounded()) * 100, weightRange.lowerBound), weightRange.upperBound)
    }

    enum CodingKeys: String, CodingKey { case family, weight, italic, yOffset }

    public init(from decoder: Decoder, base: FontSpec) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = c.value(.family, base.family).trimmingCharacters(in: .whitespaces)
        self.init(family: name.isEmpty ? base.family : name, weight: c.value(.weight, base.weight),
                  italic: c.value(.italic, base.italic), yOffset: c.number(.yOffset, base.yOffset, -0.5...0.5))
    }

    public func encode(to encoder: Encoder, base: FontSpec) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(family, base.family, .family)
        try c.changed(weight, base.weight, .weight)
        try c.changed(italic, base.italic, .italic)
        try c.changed(yOffset, base.yOffset, .yOffset)
    }
}

/// One set of grid lines: the line over a wider casing (a darker or lighter edge that keeps it visible on any
/// background). Width 0 hides the line, casing width 0 (or a clear casing) hides the casing.
public struct LineAppearance: BasedCodable {
    public static let widthRange: ClosedRange<Double> = 0...12

    public var color: RGBA
    public var width: Double
    public var casing: RGBA
    public var casingWidth: Double

    public init(color: RGBA, width: Double, casing: RGBA = .clear, casingWidth: Double = 0) {
        self.color = color
        self.width = Self.clampWidth(width)
        self.casing = casing
        self.casingWidth = Self.clampWidth(casingWidth)
    }

    static func clampWidth(_ w: Double) -> Double { w.isFinite ? min(max(w, widthRange.lowerBound), widthRange.upperBound) : 0 }

    enum CodingKeys: String, CodingKey { case color, width, casing, casingWidth }

    public init(from decoder: Decoder, base: LineAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(color: c.value(.color, base.color), width: c.number(.width, base.width, Self.widthRange),
                  casing: c.value(.casing, base.casing),
                  casingWidth: c.number(.casingWidth, base.casingWidth, Self.widthRange))
    }

    public func encode(to encoder: Encoder, base: LineAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(color, base.color, .color)
        try c.changed(width, base.width, .width)
        try c.changed(casing, base.casing, .casing)
        try c.changed(casingWidth, base.casingWidth, .casingWidth)
    }
}

/// A drop shadow; a clear color means none. Offsets and blur in points (offset y positive = down).
public struct ShadowAppearance: BasedCodable {
    public var color: RGBA
    public var blur: Double
    public var offsetX: Double
    public var offsetY: Double

    public init(color: RGBA = .clear, blur: Double = 0, offsetX: Double = 0, offsetY: Double = 0) {
        self.color = color
        self.blur = blur.isFinite ? min(max(blur, 0), 20) : 0
        self.offsetX = offsetX.isFinite ? min(max(offsetX, -10), 10) : 0
        self.offsetY = offsetY.isFinite ? min(max(offsetY, -10), 10) : 0
    }

    public static let none = ShadowAppearance()
    public var isVisible: Bool { !color.isClear }

    enum CodingKeys: String, CodingKey { case color, blur, offsetX, offsetY }

    public init(from decoder: Decoder, base: ShadowAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(color: c.value(.color, base.color), blur: c.number(.blur, base.blur, 0...20),
                  offsetX: c.number(.offsetX, base.offsetX, -10...10), offsetY: c.number(.offsetY, base.offsetY, -10...10))
    }

    public func encode(to encoder: Encoder, base: ShadowAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(color, base.color, .color)
        try c.changed(blur, base.blur, .blur)
        try c.changed(offsetX, base.offsetX, .offsetX)
        try c.changed(offsetY, base.offsetY, .offsetY)
    }
}

/// How the level-1 cell colors are laid out.
public enum GridCellPattern: String, Codable, CaseIterable, Sendable {
    /// colors[(row + column) % count]: alternating like a chessboard (with two colors).
    case checkerboard
    /// colors[(cell / blockSize) % count] in reading order: blocks of `cellBlockSize` cells per color
    ///
    case cycle
}

public enum GridLineStyle: String, Codable, CaseIterable, Sendable {
    case lines
    /// A dot at every cell corner.
    case dots
    /// A small cross at every cell corner.
    case crosses
    case none
}

public enum LabelOutline: String, Codable, CaseIterable, Sendable {
    /// Outline label text as the chip fades (`GridConfig.backdropOpacity` below 1): dark around light text,
    /// light around dark text.
    case auto
    case none
}

/// Grid label text (the two-key labels and the subgrid's single keys).
public struct GridLabelAppearance: BasedCodable {
    public var text: RGBA
    /// The first key of every label at level 1.
    public var accent: RGBA
    /// The keys typed so far.
    public var typed: RGBA
    public var outline: LabelOutline
    public var shadow: ShadowAppearance
    /// Label height relative to the cell height (the automatic size is min(cell width × 0.26, cell height ×
    /// this), kept within 10…22 pt, times `GridConfig.labelScale`).
    public var heightFraction: Double
    public static let heightFractionRange: ClosedRange<Double> = 0.15...0.9

    public init(text: RGBA, accent: RGBA, typed: RGBA, outline: LabelOutline = .auto,
                shadow: ShadowAppearance = .none, heightFraction: Double = 0.42) {
        self.text = text
        self.accent = accent
        self.typed = typed
        self.outline = outline
        self.shadow = shadow
        let range = Self.heightFractionRange
        self.heightFraction = heightFraction.isFinite ? min(max(heightFraction, range.lowerBound), range.upperBound) : 0.42
    }

    enum CodingKeys: String, CodingKey { case text, accent, typed, outline, shadow, heightFraction }

    public init(from decoder: Decoder, base: GridLabelAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(text: c.value(.text, base.text), accent: c.value(.accent, base.accent),
                  typed: c.value(.typed, base.typed), outline: c.value(.outline, base.outline),
                  shadow: c.based(.shadow, base.shadow),
                  heightFraction: c.number(.heightFraction, base.heightFraction, Self.heightFractionRange))
    }

    public func encode(to encoder: Encoder, base: GridLabelAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(text, base.text, .text)
        try c.changed(accent, base.accent, .accent)
        try c.changed(typed, base.typed, .typed)
        try c.changed(outline, base.outline, .outline)
        try c.changedBased(shadow, base.shadow, .shadow)
        try c.changed(heightFraction, base.heightFraction, .heightFraction)
    }
}

/// The small plate behind each grid label. A clear color means no plate.
public struct ChipAppearance: BasedCodable {
    public var color: RGBA
    /// 1 px border; clear = none.
    public var border: RGBA
    /// Horizontal padding as a fraction of the font size (single-key labels get 79 % of it).
    public var paddingX: Double
    /// Vertical padding as a fraction of the font size.
    public var paddingY: Double
    /// Corner radius as a fraction of the font size (capped at half the plate height: 1 = pill).
    public var roundness: Double

    public init(color: RGBA, border: RGBA = .clear, paddingX: Double = 0.38, paddingY: Double = 0.30,
                roundness: Double = 0.32) {
        self.color = color
        self.border = border
        self.paddingX = Self.unit(paddingX, 0.38)
        self.paddingY = Self.unit(paddingY, 0.30)
        self.roundness = Self.unit(roundness, 0.32)
    }

    static func unit(_ v: Double, _ fallback: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : fallback }

    enum CodingKeys: String, CodingKey { case color, border, paddingX, paddingY, roundness }

    public init(from decoder: Decoder, base: ChipAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(color: c.value(.color, base.color), border: c.value(.border, base.border),
                  paddingX: c.number(.paddingX, base.paddingX, 0...1), paddingY: c.number(.paddingY, base.paddingY, 0...1),
                  roundness: c.number(.roundness, base.roundness, 0...1))
    }

    public func encode(to encoder: Encoder, base: ChipAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(color, base.color, .color)
        try c.changed(border, base.border, .border)
        try c.changed(paddingX, base.paddingX, .paddingX)
        try c.changed(paddingY, base.paddingY, .paddingY)
        try c.changed(roundness, base.roundness, .roundness)
    }
}

/// What the grid's next action will be, shown by the virtual cursor's color.
public enum GridCursorAction: String, Codable, CaseIterable, Sendable {
    /// A left click (the default).
    case primary
    case rightButton
    /// Move the pointer only.
    case move
    case drag
    /// Any other action (double click, middle click, back / forward).
    case other
}

extension GridCursorAction {
    /// The color group of a pointer action: a drag (with any button) is `drag`, a single left click `primary`,
    /// a single right click `rightButton`, any other click (double, middle, back, forward) `other`.
    public init(_ action: PointerAction) {
        switch action.kind {
        case .move: self = .move
        case .drag: self = .drag
        case .click:
            switch (action.button, action.clickCount) {
            case (.left, 1): self = .primary
            case (.right, 1): self = .rightButton
            default: self = .other
            }
        }
    }
}

/// The grid's virtual cursor: a ring with four short arms and a center dot.
public struct GridCursorAppearance: BasedCodable {
    public static let radiusRange: ClosedRange<Double> = 3...30

    /// Ring radius in points (arms and dot scale with it).
    public var radius: Double
    /// The light edge under the ring, arms and dot.
    public var casing: RGBA
    public var primary: RGBA
    public var rightButton: RGBA
    public var move: RGBA
    public var drag: RGBA
    public var other: RGBA

    public init(radius: Double = 8, casing: RGBA, primary: RGBA, rightButton: RGBA, move: RGBA, drag: RGBA,
                other: RGBA) {
        self.radius = radius.isFinite ? min(max(radius, Self.radiusRange.lowerBound), Self.radiusRange.upperBound) : 8
        self.casing = casing
        self.primary = primary
        self.rightButton = rightButton
        self.move = move
        self.drag = drag
        self.other = other
    }

    public func color(for action: GridCursorAction) -> RGBA {
        switch action {
        case .primary: return primary
        case .rightButton: return rightButton
        case .move: return move
        case .drag: return drag
        case .other: return other
        }
    }

    enum CodingKeys: String, CodingKey { case radius, casing, primary, rightButton, move, drag, other }

    public init(from decoder: Decoder, base: GridCursorAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(radius: c.number(.radius, base.radius, Self.radiusRange), casing: c.value(.casing, base.casing),
                  primary: c.value(.primary, base.primary), rightButton: c.value(.rightButton, base.rightButton),
                  move: c.value(.move, base.move), drag: c.value(.drag, base.drag), other: c.value(.other, base.other))
    }

    public func encode(to encoder: Encoder, base: GridCursorAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(radius, base.radius, .radius)
        try c.changed(casing, base.casing, .casing)
        try c.changed(primary, base.primary, .primary)
        try c.changed(rightButton, base.rightButton, .rightButton)
        try c.changed(move, base.move, .move)
        try c.changed(drag, base.drag, .drag)
        try c.changed(other, base.other, .other)
    }
}

// MARK: - Grid

public struct GridAppearance: BasedCodable {
    public static let maxCellColors = 12

    /// Level-1 cell tints, laid out by `cellPattern`. Empty = no tint.
    public var cellColors: [RGBA]
    public var cellPattern: GridCellPattern
    /// `cycle`: level-1 cells per color before the next one (0 = spread the colors evenly over all cells).
    public var cellBlockSize: Int
    public var lineStyle: GridLineStyle
    /// Lines around level-1 cells.
    public var level1Line: LineAppearance
    /// Lines between the cells that carry labels.
    public var leafLine: LineAppearance
    public var subgridLine: LineAppearance
    /// Everything outside the selected cell while its subgrid shows.
    public var subgridDim: RGBA
    public var subgridText: RGBA
    public var highlightFill: RGBA
    public var highlightStroke: RGBA
    public var highlightCasing: RGBA
    public var label: GridLabelAppearance
    public var chip: ChipAppearance
    public var font: FontSpec
    public var cursor: GridCursorAppearance
    /// The marker at a drag's start point.
    public var dragOrigin: RGBA

    public init(cellColors: [RGBA], cellPattern: GridCellPattern, cellBlockSize: Int, lineStyle: GridLineStyle,
                level1Line: LineAppearance, leafLine: LineAppearance, subgridLine: LineAppearance, subgridDim: RGBA,
                subgridText: RGBA, highlightFill: RGBA, highlightStroke: RGBA, highlightCasing: RGBA,
                label: GridLabelAppearance, chip: ChipAppearance, font: FontSpec, cursor: GridCursorAppearance,
                dragOrigin: RGBA) {
        self.cellColors = Array(cellColors.prefix(Self.maxCellColors))
        self.cellPattern = cellPattern
        self.cellBlockSize = min(max(cellBlockSize, 0), 100)
        self.lineStyle = lineStyle
        self.level1Line = level1Line
        self.leafLine = leafLine
        self.subgridLine = subgridLine
        self.subgridDim = subgridDim
        self.subgridText = subgridText
        self.highlightFill = highlightFill
        self.highlightStroke = highlightStroke
        self.highlightCasing = highlightCasing
        self.label = label
        self.chip = chip
        self.font = font
        self.cursor = cursor
        self.dragOrigin = dragOrigin
    }

    /// Index into `cellColors` for level-1 cell `index` (row-major, `columns` per row, `count` in all).
    public func cellColorIndex(index: Int, columns: Int, count: Int) -> Int? {
        let n = cellColors.count
        guard n > 0, index >= 0 else { return nil }
        switch cellPattern {
        case .checkerboard:
            let cols = max(1, columns)
            return (index / cols + index % cols) % n
        case .cycle:
            let block = cellBlockSize > 0 ? cellBlockSize : max(1, Int((Double(max(count, 1)) / Double(n)).rounded(.up)))
            return (index / block) % n
        }
    }

    enum CodingKeys: String, CodingKey {
        case cellColors, cellPattern, cellBlockSize, lineStyle, level1Line, leafLine, subgridLine, subgridDim,
             subgridText, highlightFill, highlightStroke, highlightCasing, label, chip, font, cursor, dragOrigin
    }

    public init(from decoder: Decoder, base: GridAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One bad color drops only that color.
        let colors = c.value(.cellColors, [Lossy<RGBA>]?.none).map { $0.compactMap(\.value) } ?? base.cellColors
        self.init(cellColors: colors, cellPattern: c.value(.cellPattern, base.cellPattern),
                  cellBlockSize: c.value(.cellBlockSize, base.cellBlockSize), lineStyle: c.value(.lineStyle, base.lineStyle),
                  level1Line: c.based(.level1Line, base.level1Line), leafLine: c.based(.leafLine, base.leafLine),
                  subgridLine: c.based(.subgridLine, base.subgridLine), subgridDim: c.value(.subgridDim, base.subgridDim),
                  subgridText: c.value(.subgridText, base.subgridText),
                  highlightFill: c.value(.highlightFill, base.highlightFill),
                  highlightStroke: c.value(.highlightStroke, base.highlightStroke),
                  highlightCasing: c.value(.highlightCasing, base.highlightCasing),
                  label: c.based(.label, base.label), chip: c.based(.chip, base.chip), font: c.based(.font, base.font),
                  cursor: c.based(.cursor, base.cursor), dragOrigin: c.value(.dragOrigin, base.dragOrigin))
    }

    public func encode(to encoder: Encoder, base: GridAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(cellColors, base.cellColors, .cellColors)
        try c.changed(cellPattern, base.cellPattern, .cellPattern)
        try c.changed(cellBlockSize, base.cellBlockSize, .cellBlockSize)
        try c.changed(lineStyle, base.lineStyle, .lineStyle)
        try c.changedBased(level1Line, base.level1Line, .level1Line)
        try c.changedBased(leafLine, base.leafLine, .leafLine)
        try c.changedBased(subgridLine, base.subgridLine, .subgridLine)
        try c.changed(subgridDim, base.subgridDim, .subgridDim)
        try c.changed(subgridText, base.subgridText, .subgridText)
        try c.changed(highlightFill, base.highlightFill, .highlightFill)
        try c.changed(highlightStroke, base.highlightStroke, .highlightStroke)
        try c.changed(highlightCasing, base.highlightCasing, .highlightCasing)
        try c.changedBased(label, base.label, .label)
        try c.changedBased(chip, base.chip, .chip)
        try c.changedBased(font, base.font, .font)
        try c.changedBased(cursor, base.cursor, .cursor)
        try c.changed(dragOrigin, base.dragOrigin, .dragOrigin)
    }
}

// MARK: - Hints

public struct HintAppearance: BasedCodable {
    public var background: RGBA
    /// With a value: the pill is a vertical gradient from `background` (top) to this (bottom).
    public var backgroundBottom: RGBA?
    /// 1 px border; clear = none.
    public var border: RGBA
    public var text: RGBA
    /// The keys typed so far.
    public var typed: RGBA
    /// Corner radius as a fraction of the font size (capped at half the pill height).
    public var roundness: Double
    public var shadow: ShadowAppearance
    public var font: FontSpec

    public init(background: RGBA, backgroundBottom: RGBA? = nil, border: RGBA, text: RGBA, typed: RGBA,
                roundness: Double = 0.29, shadow: ShadowAppearance, font: FontSpec = FontSpec()) {
        self.background = background
        self.backgroundBottom = backgroundBottom
        self.border = border
        self.text = text
        self.typed = typed
        self.roundness = ChipAppearance.unit(roundness, 0.29)
        self.shadow = shadow
        self.font = font
    }

    /// The look of the fixed hint themes skey had before Appearance (dark / light / classic).
    public static func theme(_ theme: HintTheme) -> HintAppearance {
        switch theme {
        case .dark:
            return HintAppearance(background: RGBA(hex: 0x1C1C1E, alpha: 0.92), border: .white(1, alpha: 0.16),
                                  text: .white(1), typed: RGBA(hex: 0xFFB340),
                                  shadow: ShadowAppearance(color: .white(0, alpha: 0.40), blur: 2, offsetY: 0.5))
        case .light:
            return HintAppearance(background: .white(1, alpha: 0.95), border: .white(0, alpha: 0.20),
                                  text: RGBA(hex: 0x1C1C1E), typed: RGBA(hex: 0x8E8E93),
                                  shadow: ShadowAppearance(color: .white(0, alpha: 0.28), blur: 2, offsetY: 0.5))
        case .classic:
            return HintAppearance(background: RGBA(hex: 0xFFF785), backgroundBottom: RGBA(hex: 0xFFC542),
                                  border: RGBA(hex: 0xC38A22), text: RGBA(hex: 0x302505), typed: RGBA(hex: 0xD4AC3A),
                                  shadow: ShadowAppearance(color: .white(0, alpha: 0.30), blur: 2, offsetY: 0.5))
        }
    }

    /// This look with the colors, roundness and shadow of `theme` (the font stays).
    public func withColors(of theme: HintTheme) -> HintAppearance {
        var look = HintAppearance.theme(theme)
        look.font = font
        return look
    }

    /// The fixed theme whose colors this look has (whatever its font), if any.
    public var matchingTheme: HintTheme? {
        HintTheme.allCases.first { withColors(of: $0) == self }
    }

    /// The fixed theme closest to this look (kept in `hints.theme` for older skey builds).
    public var nearestTheme: HintTheme {
        let c = background
        if c.r > 0.85, c.g > 0.6, c.r - c.b > 0.3 { return .classic }
        return c.luminance > 0.5 ? .light : .dark
    }

    enum CodingKeys: String, CodingKey { case background, backgroundBottom, border, text, typed, roundness, shadow, font }

    public init(from decoder: Decoder, base: HintAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var bottom = base.backgroundBottom
        if c.contains(.backgroundBottom) {
            // An explicit null (or an invalid value) removes the gradient.
            bottom = (try? c.decodeIfPresent(RGBA.self, forKey: .backgroundBottom)) ?? nil
        }
        self.init(background: c.value(.background, base.background), backgroundBottom: bottom,
                  border: c.value(.border, base.border), text: c.value(.text, base.text), typed: c.value(.typed, base.typed),
                  roundness: c.number(.roundness, base.roundness, 0...1), shadow: c.based(.shadow, base.shadow),
                  font: c.based(.font, base.font))
    }

    public func encode(to encoder: Encoder, base: HintAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(background, base.background, .background)
        if backgroundBottom != base.backgroundBottom {
            if let backgroundBottom { try c.encode(backgroundBottom, forKey: .backgroundBottom) } else { try c.encodeNil(forKey: .backgroundBottom) }
        }
        try c.changed(border, base.border, .border)
        try c.changed(text, base.text, .text)
        try c.changed(typed, base.typed, .typed)
        try c.changed(roundness, base.roundness, .roundness)
        try c.changedBased(shadow, base.shadow, .shadow)
        try c.changedBased(font, base.font, .font)
    }
}

// MARK: - Free mode indicator

public struct FreeIndicatorAppearance: BasedCodable {
    public static let sizeRange: ClosedRange<Double> = 4...40
    public static let offsetRange: ClosedRange<Double> = -60...60

    /// Diameter of the colored dot, points (the casing adds 2 pt around it; the drag dot and the scroll capsule
    /// scale with it).
    public var size: Double
    /// Dot center relative to the pointer's hotspot, points (scaled with the system pointer size).
    public var offsetX: Double
    public var offsetY: Double
    public var casing: RGBA
    public var normal: RGBA
    /// A mouse button is held (drag).
    public var buttonDown: RGBA
    /// A wheel key is held.
    public var scrolling: RGBA

    public init(size: Double = 10, offsetX: Double = 19, offsetY: Double = 25, casing: RGBA, normal: RGBA,
                buttonDown: RGBA, scrolling: RGBA) {
        self.size = size.isFinite ? min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound) : 10
        self.offsetX = offsetX.isFinite ? min(max(offsetX, Self.offsetRange.lowerBound), Self.offsetRange.upperBound) : 19
        self.offsetY = offsetY.isFinite ? min(max(offsetY, Self.offsetRange.lowerBound), Self.offsetRange.upperBound) : 25
        self.casing = casing
        self.normal = normal
        self.buttonDown = buttonDown
        self.scrolling = scrolling
    }

    enum CodingKeys: String, CodingKey { case size, offsetX, offsetY, casing, normal, buttonDown, scrolling }

    public init(from decoder: Decoder, base: FreeIndicatorAppearance) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(size: c.number(.size, base.size, Self.sizeRange),
                  offsetX: c.number(.offsetX, base.offsetX, Self.offsetRange),
                  offsetY: c.number(.offsetY, base.offsetY, Self.offsetRange), casing: c.value(.casing, base.casing),
                  normal: c.value(.normal, base.normal), buttonDown: c.value(.buttonDown, base.buttonDown),
                  scrolling: c.value(.scrolling, base.scrolling))
    }

    public func encode(to encoder: Encoder, base: FreeIndicatorAppearance) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.changed(size, base.size, .size)
        try c.changed(offsetX, base.offsetX, .offsetX)
        try c.changed(offsetY, base.offsetY, .offsetY)
        try c.changed(casing, base.casing, .casing)
        try c.changed(normal, base.normal, .normal)
        try c.changed(buttonDown, base.buttonDown, .buttonDown)
        try c.changed(scrolling, base.scrolling, .scrolling)
    }
}

// MARK: - Appearance

public enum AppearancePreset: String, Codable, CaseIterable, Sendable {
    /// skey's own look (what skey drew before Appearance existed).
    case skeyDark
    case skeyLight
    /// Light pastel cells, thin lines and dark text.
    case pastel
    case highContrast

    public var title: String {
        switch self {
        case .skeyDark: return "skey dark"
        case .skeyLight: return "skey light"
        case .pastel: return "Pastel"
        case .highContrast: return "High contrast"
        }
    }
}

/// The look of the grid, hint labels and free mode's indicator: a preset (`basedOn`) plus the user's changes
/// to it. The config file keeps only the changes, so `{"basedOn": "skeyDark"}` is the whole untouched style.
public struct AppearanceConfig: Codable, Equatable, Sendable {
    public var basedOn: AppearancePreset
    public var grid: GridAppearance
    public var hints: HintAppearance
    public var freeIndicator: FreeIndicatorAppearance

    public init(basedOn: AppearancePreset, grid: GridAppearance, hints: HintAppearance,
                freeIndicator: FreeIndicatorAppearance) {
        self.basedOn = basedOn
        self.grid = grid
        self.hints = hints
        self.freeIndicator = freeIndicator
    }

    public init() { self = .preset(.skeyDark) }

    /// The style differs from its preset.
    public var isModified: Bool { self != .preset(basedOn) }

    /// Back to the preset's values.
    public mutating func reset() { self = .preset(basedOn) }

    enum CodingKeys: String, CodingKey { case basedOn, grid, hints, freeIndicator }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let preset = c.value(.basedOn, AppearancePreset.skeyDark)
        let base = Self.preset(preset)
        self.init(basedOn: preset, grid: c.based(.grid, base.grid), hints: c.based(.hints, base.hints),
                  freeIndicator: c.based(.freeIndicator, base.freeIndicator))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let base = Self.preset(basedOn)
        try c.encode(basedOn, forKey: .basedOn)
        try c.changedBased(grid, base.grid, .grid)
        try c.changedBased(hints, base.hints, .hints)
        try c.changedBased(freeIndicator, base.freeIndicator, .freeIndicator)
    }
}
