import Foundation

// The built-in looks. `skeyDark` is exactly what skey drew before Appearance existed: every value here was copied
// from the old fixed constants (the grid colors, HintStyle themes, CursorIndicatorView), and the render tests pin it.

extension AppearanceConfig {
    public static func preset(_ preset: AppearancePreset) -> AppearanceConfig {
        switch preset {
        case .skeyDark:
            return AppearanceConfig(basedOn: .skeyDark, grid: .skeyDark, hints: .theme(.dark), freeIndicator: .skeyDefault)
        case .skeyLight:
            return AppearanceConfig(basedOn: .skeyLight, grid: .skeyLight, hints: .theme(.light), freeIndicator: .skeyDefault)
        case .pastel:
            return AppearanceConfig(basedOn: .pastel, grid: .pastel, hints: .pastel, freeIndicator: .pastel)
        case .highContrast:
            return AppearanceConfig(basedOn: .highContrast, grid: .highContrast, hints: .highContrast,
                                    freeIndicator: .highContrast)
        }
    }

    /// The look of a config written before Appearance existed: skey dark, with the hint labels of its
    /// `hints.theme`.
    public static func legacy(hintTheme: HintTheme) -> AppearanceConfig {
        var style = preset(.skeyDark)
        style.hints = .theme(hintTheme)
        return style
    }
}

private enum Palette {
    static let blue = RGBA(hex: 0x0A84FF)
    static let orange = RGBA(hex: 0xFF6B2C)
    static let purple = RGBA(hex: 0xBF5AF2)
    static let green = RGBA(hex: 0x30D158)
    static let amber = RGBA(hex: 0xFFB340)
    static let red = RGBA(hex: 0xFF453A)
    static let yellow = RGBA(hex: 0xFFD60A)
    static let ink = RGBA(hex: 0x1C1C1E)
}

extension GridCursorAppearance {
    /// Blue click, purple right click, green move, orange drag, amber anything else.
    static let skeyDefault = GridCursorAppearance(radius: 8, casing: .white(1, alpha: 0.95), primary: Palette.blue,
                                                  rightButton: Palette.purple, move: Palette.green, drag: Palette.orange,
                                                  other: Palette.amber)
}

extension GridAppearance {
    public static let skeyDark = GridAppearance(
        cellColors: [RGBA(hex: 0x0B1020, alpha: 0.20), .white(1, alpha: 0.06)], cellPattern: .checkerboard,
        cellBlockSize: 0, lineStyle: .lines,
        level1Line: LineAppearance(color: .white(1, alpha: 0.88), width: 1.5, casing: .white(0, alpha: 0.42), casingWidth: 3),
        leafLine: LineAppearance(color: .white(1, alpha: 0.30), width: 0.5, casing: .white(0, alpha: 0.10), casingWidth: 1.5),
        subgridLine: LineAppearance(color: .white(1, alpha: 0.70), width: 1, casing: .white(0, alpha: 0.35), casingWidth: 2),
        subgridDim: RGBA(hex: 0x05070D, alpha: 0.62), subgridText: .white(1),
        highlightFill: Palette.blue.withAlpha(0.14), highlightStroke: Palette.blue, highlightCasing: .white(1, alpha: 0.85),
        label: GridLabelAppearance(text: .white(1), accent: RGBA(hex: 0xFFCF6E), typed: .white(1, alpha: 0.55)),
        chip: ChipAppearance(color: RGBA(hex: 0x15171C, alpha: 0.74), border: .white(1, alpha: 0.16)),
        font: FontSpec(), cursor: .skeyDefault, dragOrigin: Palette.orange)

    public static let skeyLight = GridAppearance(
        cellColors: [.white(1, alpha: 0.24), RGBA(hex: 0x0B1020, alpha: 0.05)], cellPattern: .checkerboard,
        cellBlockSize: 0, lineStyle: .lines,
        level1Line: LineAppearance(color: Palette.ink.withAlpha(0.78), width: 1.5, casing: .white(1, alpha: 0.55), casingWidth: 3),
        leafLine: LineAppearance(color: Palette.ink.withAlpha(0.26), width: 0.5, casing: .white(1, alpha: 0.18), casingWidth: 1.5),
        subgridLine: LineAppearance(color: Palette.ink.withAlpha(0.62), width: 1, casing: .white(1, alpha: 0.45), casingWidth: 2),
        subgridDim: .white(0.97, alpha: 0.6), subgridText: Palette.ink,
        highlightFill: Palette.blue.withAlpha(0.14), highlightStroke: Palette.blue, highlightCasing: .white(1, alpha: 0.85),
        label: GridLabelAppearance(text: Palette.ink, accent: RGBA(hex: 0xC2410C), typed: Palette.ink.withAlpha(0.45)),
        chip: ChipAppearance(color: .white(1, alpha: 0.84), border: .white(0, alpha: 0.14)),
        font: FontSpec(), cursor: .skeyDefault, dragOrigin: Palette.orange)

    /// Pastel style: green / white cells, thin white lines, dark text without plates in
    /// the system font, a lime highlight.
    public static let pastel = GridAppearance(
        cellColors: [RGBA(hex: 0xBED1BE, alpha: 0.35), RGBA(hex: 0xFAFAFA, alpha: 0.33),
                     RGBA(hex: 0xBED1BE, alpha: 0.33), RGBA(hex: 0xFAFAFA, alpha: 0.33)],
        cellPattern: .cycle, cellBlockSize: 1, lineStyle: .lines,
        level1Line: LineAppearance(color: .white(1, alpha: 0.5), width: 1),
        leafLine: LineAppearance(color: .white(1, alpha: 0.5), width: 0.5),
        subgridLine: LineAppearance(color: .white(1, alpha: 0.5), width: 1),
        subgridDim: .clear, subgridText: RGBA(hex: 0x050A0F, alpha: 0.8),
        highlightFill: RGBA(hex: 0xBDF235, alpha: 0.2), highlightStroke: .clear, highlightCasing: .clear,
        label: GridLabelAppearance(text: RGBA(hex: 0x050A0F, alpha: 0.8), accent: RGBA(hex: 0x050A0F, alpha: 0.8),
                                   typed: RGBA(hex: 0x050A0F, alpha: 0.44), outline: .none, heightFraction: 0.4),
        chip: ChipAppearance(color: .clear, roundness: 0.25),
        font: FontSpec(family: FontSpec.system, weight: 400),
        cursor: GridCursorAppearance(radius: 7, casing: .clear, primary: RGBA(hex: 0x4D6B94, alpha: 0.8),
                                     rightButton: RGBA(hex: 0xEB5252, alpha: 0.7), move: RGBA(hex: 0xBF69EB, alpha: 0.7),
                                     drag: RGBA(hex: 0x0080FF, alpha: 0.7), other: .white(1, alpha: 0.7)),
        dragOrigin: RGBA(hex: 0x0080FF))

    public static let highContrast = GridAppearance(
        cellColors: [.white(0, alpha: 0.30), .white(0, alpha: 0.12)], cellPattern: .checkerboard,
        cellBlockSize: 0, lineStyle: .lines,
        level1Line: LineAppearance(color: Palette.yellow, width: 2, casing: .white(0, alpha: 0.9), casingWidth: 4),
        leafLine: LineAppearance(color: .white(1, alpha: 0.7), width: 1, casing: .white(0, alpha: 0.6), casingWidth: 2.5),
        subgridLine: LineAppearance(color: Palette.yellow, width: 1.5, casing: .white(0, alpha: 0.85), casingWidth: 3),
        subgridDim: .white(0, alpha: 0.78), subgridText: .white(1),
        highlightFill: Palette.yellow.withAlpha(0.16), highlightStroke: Palette.yellow, highlightCasing: .white(0, alpha: 0.9),
        label: GridLabelAppearance(text: .white(1), accent: Palette.yellow, typed: .white(1, alpha: 0.5)),
        chip: ChipAppearance(color: .white(0, alpha: 0.92), border: .white(1, alpha: 0.55)),
        font: FontSpec(weight: 800),
        cursor: GridCursorAppearance(radius: 9, casing: .white(0, alpha: 0.95), primary: Palette.yellow,
                                     rightButton: RGBA(hex: 0xFF375F), move: RGBA(hex: 0x32D74B), drag: RGBA(hex: 0xFF9F0A),
                                     other: RGBA(hex: 0x64D2FF)),
        dragOrigin: RGBA(hex: 0xFF9F0A))
}

extension HintAppearance {
    /// Yellow labels with black text.
    public static let pastel = HintAppearance(
        background: RGBA(hex: 0xFFD60A, alpha: 0.95), border: .clear, text: .white(0), typed: .white(0, alpha: 0.45),
        roundness: 0.25, shadow: ShadowAppearance(color: .white(0, alpha: 0.25), blur: 2, offsetY: 0.5),
        font: FontSpec(family: FontSpec.system, weight: 600))

    public static let highContrast = HintAppearance(
        background: .white(0, alpha: 0.95), border: Palette.yellow, text: .white(1), typed: Palette.yellow,
        shadow: ShadowAppearance(color: .white(0, alpha: 0.5), blur: 2, offsetY: 0.5), font: FontSpec(weight: 800))
}

extension FreeIndicatorAppearance {
    public static let skeyDefault = FreeIndicatorAppearance(
        casing: .white(1, alpha: 0.95), normal: Palette.blue, buttonDown: Palette.orange, scrolling: Palette.purple)

    public static let pastel = FreeIndicatorAppearance(
        size: 10, offsetX: 20, offsetY: 20, casing: .clear, normal: RGBA(hex: 0x4D6B94, alpha: 0.9),
        buttonDown: RGBA(hex: 0x0080FF, alpha: 0.9), scrolling: RGBA(hex: 0xBF69EB, alpha: 0.9))

    public static let highContrast = FreeIndicatorAppearance(
        size: 12, casing: .white(0, alpha: 0.95), normal: Palette.yellow, buttonDown: Palette.red,
        scrolling: RGBA(hex: 0x64D2FF))
}
