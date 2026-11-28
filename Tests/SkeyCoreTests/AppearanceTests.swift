import Foundation
import Testing
@testable import SkeyCore

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

private func roundTrip(_ style: AppearanceConfig) throws -> AppearanceConfig {
    try JSONDecoder().decode(AppearanceConfig.self, from: JSONEncoder().encode(style))
}

@Suite("Appearance: colors")
struct RGBATests {
    @Test func parsesHexForms() {
        #expect(RGBA(hexString: "#FFF") == RGBA(1, 1, 1, 1))
        #expect(RGBA(hexString: "#0008") == RGBA(0, 0, 0, Double(0x88) / 255))
        #expect(RGBA(hexString: "0a84ff") == RGBA(hex: 0x0A84FF))
        #expect(RGBA(hexString: " #11223344 ")?.hexString == "#11223344")
        #expect(RGBA(hexString: "#12") == nil)
        #expect(RGBA(hexString: "#GGGGGG") == nil)
        #expect(RGBA(hexString: "") == nil)
    }

    @Test func decodesStringsAndComponentArrays() throws {
        #expect(try decode([RGBA].self, ##"["#FF000080", [0, 1, 0], [0, 0, 1, 0.5]]"##)
            == [RGBA(1, 0, 0, 128.0 / 255), RGBA(0, 1, 0), RGBA(0, 0, 1, 0.5)])
        #expect(throws: (any Error).self) { try decode(RGBA.self, #""red""#) }
        #expect(throws: (any Error).self) { try decode(RGBA.self, "[1, 2]") }
    }

    @Test func clampsComponents() {
        let c = RGBA(2, -1, 0.5, 9)
        #expect(c.r == 1 && c.g == 0 && c.a == 1)
    }

    @Test func equalityMatchesWhatTheFileHolds() throws {
        // A preset's 0.42 alpha is stored as 6B (0.4196…): reading it back must not make the style "modified".
        let preset = RGBA(0, 0, 0, 0.42)
        #expect(try decode(RGBA.self, try encodeJSON(preset)) == preset)
        #expect(try encodeJSON(preset) == ##""#0000006B""##)
    }

    @Test func luminance() {
        #expect(RGBA.white(1).luminance > 0.99)
        #expect(RGBA.white(0).luminance < 0.01)
    }
}

@Suite("Appearance: presets and decoding")
struct AppearanceDecodingTests {
    @Test func untouchedPresetIsWrittenAsItsNameAlone() throws {
        for preset in AppearancePreset.allCases {
            #expect(try encodeJSON(AppearanceConfig.preset(preset)) == #"{"basedOn":"\#(preset.rawValue)"}"#)
        }
    }

    @Test func everyPresetRoundTrips() throws {
        for preset in AppearancePreset.allCases {
            let style = AppearanceConfig.preset(preset)
            #expect(try roundTrip(style) == style, "\(preset)")
            #expect(!style.isModified)
        }
    }

    @Test func changesAreWrittenSparselyAndRoundTrip() throws {
        var style = AppearanceConfig.preset(.pastel)
        style.grid.lineStyle = .dots
        style.grid.label.accent = RGBA(hex: 0xFF0000)
        style.grid.font.weight = 300
        style.hints = .theme(.classic)
        style.freeIndicator.size = 14
        #expect(style.isModified)
        #expect(try roundTrip(style) == style)

        let json = try encodeJSON(style)
        #expect(json.contains(#""lineStyle":"dots""#))
        #expect(json.contains(##""accent":"#FF0000FF""##))
        #expect(json.contains(#""font":{"weight":300}"#))
        #expect(json.contains(#""freeIndicator":{"size":14}"#))
        #expect(!json.contains("cellColors"))
        #expect(!json.contains("subgridLine"))
    }

    @Test func missingFieldsComeFromTheChosenPreset() throws {
        let style = try decode(AppearanceConfig.self, #"{"basedOn": "pastel", "grid": {"lineStyle": "crosses"}}"#)
        var expected = AppearanceConfig.preset(.pastel)
        expected.grid.lineStyle = .crosses
        #expect(style == expected)
    }

    @Test func invalidFieldsFallBackToThePresetNotTheDefault() throws {
        let style = try decode(AppearanceConfig.self, #"""
            {"basedOn": "skeyLight",
             "grid": {"leafLine": {"width": "wide", "color": "#FF0000"}, "lineStyle": "zigzag", "label": 7},
             "hints": {"text": "nope"}}
            """#)
        let light = AppearanceConfig.preset(.skeyLight)
        #expect(style.grid.leafLine.width == light.grid.leafLine.width)
        #expect(style.grid.leafLine.color == RGBA(hex: 0xFF0000))
        #expect(style.grid.lineStyle == light.grid.lineStyle)
        #expect(style.grid.label == light.grid.label)
        #expect(style.hints.text == light.hints.text)
    }

    @Test func unknownPresetIsSkeyDark() throws {
        #expect(try decode(AppearanceConfig.self, #"{"basedOn": "neon"}"#) == .preset(.skeyDark))
        #expect(try decode(AppearanceConfig.self, "{}") == .preset(.skeyDark))
    }

    @Test func oneBadCellColorDropsOnlyThatColor() throws {
        let style = try decode(AppearanceConfig.self, ##"{"grid": {"cellColors": ["#FFF", "nope", [0, 0, 0, 0.5]]}}"##)
        #expect(style.grid.cellColors == [RGBA(1, 1, 1), RGBA(0, 0, 0, 0.5)])
    }

    @Test func rangesAreClamped() throws {
        let style = try decode(AppearanceConfig.self, #"""
            {"grid": {"level1Line": {"width": 100, "casingWidth": -3}, "cursor": {"radius": 0},
                      "font": {"weight": 950, "yOffset": 2}, "label": {"heightFraction": 5},
                      "chip": {"roundness": 3}, "cellBlockSize": 1000},
             "hints": {"font": {"weight": 450}},
             "freeIndicator": {"size": 100, "offsetX": -500}}
            """#)
        #expect(style.grid.level1Line.width == 12)
        #expect(style.grid.level1Line.casingWidth == 0)
        #expect(style.grid.cursor.radius == 3)
        #expect(style.grid.font.weight == 900)
        #expect(style.grid.font.yOffset == 0.5)
        #expect(style.grid.label.heightFraction == 0.9)
        #expect(style.grid.chip.roundness == 1)
        #expect(style.grid.cellBlockSize == 100)
        #expect(style.hints.font.weight == 500)
        #expect(style.freeIndicator.size == 40)
        #expect(style.freeIndicator.offsetX == -60)
    }

    @Test func emptyFontFamilyKeepsThePresetFamily() throws {
        let style = try decode(AppearanceConfig.self, #"{"basedOn": "pastel", "grid": {"font": {"family": "  "}}}"#)
        #expect(style.grid.font.family == FontSpec.system)
    }

    @Test func resetReturnsToThePreset() {
        var style = AppearanceConfig.preset(.highContrast)
        style.grid.cellColors = []
        #expect(style.isModified)
        style.reset()
        #expect(style == .preset(.highContrast))
    }

    @Test func classicGradientRoundTripsAndNullRemovesIt() throws {
        let classic = AppearanceConfig.legacy(hintTheme: .classic)
        #expect(classic.hints.backgroundBottom != nil)
        #expect(try roundTrip(classic) == classic)

        let flat = try decode(AppearanceConfig.self, ##"{"hints": {"background": "#FFF785FF", "backgroundBottom": null}}"##)
        #expect(flat.hints.backgroundBottom == nil)
    }
}

@Suite("Appearance: grid cell colors")
struct GridCellColorTests {
    private func indices(_ grid: GridAppearance, columns: Int, count: Int) -> [Int?] {
        (0..<count).map { grid.cellColorIndex(index: $0, columns: columns, count: count) }
    }

    @Test func checkerboardAlternatesByRowAndColumn() {
        let grid = GridAppearance.skeyDark
        #expect(indices(grid, columns: 3, count: 6) == [0, 1, 0, 1, 0, 1])
        #expect(indices(grid, columns: 2, count: 4) == [0, 1, 1, 0])
    }

    @Test func cycleUsesBlocks() {
        var grid = GridAppearance.pastel
        grid.cellColors = [.white(1), .white(0.5), .white(0)]
        grid.cellBlockSize = 1
        #expect(indices(grid, columns: 4, count: 5) == [0, 1, 2, 0, 1])
        grid.cellBlockSize = 2
        #expect(indices(grid, columns: 4, count: 5) == [0, 0, 1, 1, 2])
        // 0 spreads the colors evenly: 7 cells over 3 colors = blocks of 3.
        grid.cellBlockSize = 0
        #expect(indices(grid, columns: 4, count: 7) == [0, 0, 0, 1, 1, 1, 2])
    }

    @Test func noColorsNoTint() {
        var grid = GridAppearance.skeyDark
        grid.cellColors = []
        #expect(grid.cellColorIndex(index: 0, columns: 2, count: 4) == nil)
    }
}

@Suite("Appearance: in SkeyConfig")
struct AppearanceConfigMigrationTests {
    @Test func configWithoutAppearanceKeepsItsHintTheme() throws {
        let config = try decode(SkeyConfig.self, #"{"hints": {"theme": "light"}}"#)
        #expect(config.appearance.basedOn == .skeyDark)
        #expect(config.appearance.grid == .skeyDark)
        #expect(config.appearance.hints == .theme(.light))
        #expect(try decode(SkeyConfig.self, "{}").appearance == .preset(.skeyDark))
    }

    @Test func appearanceKeyWinsOverHintTheme() throws {
        let config = try decode(SkeyConfig.self, #"{"hints": {"theme": "classic"}, "appearance": {"basedOn": "skeyLight"}}"#)
        #expect(config.appearance == .preset(.skeyLight))
    }

    @Test func invalidAppearanceFallsBackToTheLegacyLook() throws {
        let config = try decode(SkeyConfig.self, #"{"hints": {"theme": "classic"}, "appearance": "pink"}"#)
        #expect(config.appearance == .legacy(hintTheme: .classic))
    }

    @Test func defaultConfigWritesOnlyThePresetName() throws {
        let json = try encodeJSON(SkeyConfig())
        #expect(json.contains(#""appearance":{"basedOn":"skeyDark"}"#))
    }

    @Test func modifiedAppearanceRoundTripsThroughTheConfig() throws {
        var config = SkeyConfig()
        config.appearance = .preset(.pastel)
        config.appearance.grid.cursor.drag = RGBA(hex: 0x00FF00, alpha: 0.5)
        let back = try JSONDecoder().decode(SkeyConfig.self, from: JSONEncoder().encode(config))
        #expect(back == config)
    }

    @Test func nearestThemeForOlderBuilds() {
        #expect(HintAppearance.theme(.dark).nearestTheme == .dark)
        #expect(HintAppearance.theme(.light).nearestTheme == .light)
        #expect(HintAppearance.theme(.classic).nearestTheme == .classic)
        #expect(HintAppearance.pastel.nearestTheme == .classic)
        #expect(HintAppearance.highContrast.nearestTheme == .dark)
    }

    @Test func cursorColorPerAction() {
        let cursor = GridAppearance.skeyDark.cursor
        #expect(cursor.color(for: .primary) == RGBA(hex: 0x0A84FF))
        #expect(cursor.color(for: .drag) == RGBA(hex: 0xFF6B2C))
        #expect(Set(GridCursorAction.allCases.map { cursor.color(for: $0).hexString }).count == 5)
    }
}
