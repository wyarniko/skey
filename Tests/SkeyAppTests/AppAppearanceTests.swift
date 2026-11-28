import AppKit
import Foundation
import SkeyCore
import SkeyOverlay
import SwiftUI
import Testing
@testable import skey

// The Appearance tab's pieces: color conversion for the color picker, preview pictures, the Hints tab's theme
// picker. Offscreen only: nothing is shown on screen.

@Suite struct AppAppearanceColorTests {
    @Test func cgColorRoundTripsThroughRGBA() throws {
        let c = RGBA(hex: 0x0A84FF, alpha: 0.5)
        #expect(try #require(RGBA(cgColor: c.cgColor)) == c)
    }

    @Test func displayP3IsStoredAsSRGB() throws {
        // A P3 red outside sRGB is clamped to sRGB red; an in-gamut P3 color converts to its sRGB value.
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let red = try #require(CGColor(colorSpace: p3, components: [1, 0, 0, 1]))
        let converted = try #require(RGBA(cgColor: red))
        #expect(converted.r > 0.99 && converted.g < 0.01 && converted.b < 0.01)
        let gray = try #require(CGColor(colorSpace: p3, components: [0.5, 0.5, 0.5, 0.3]))
        let g = try #require(RGBA(cgColor: gray))
        #expect(abs(g.r - 0.5) < 0.01 && abs(g.a - 0.3) < 0.01)
    }

    @Test func grayColorsConvert() throws {
        let rgba = try #require(RGBA(cgColor: CGColor(gray: 0.25, alpha: 1)))
        #expect(abs(rgba.r - rgba.b) < 0.001 && rgba.a == 1)
    }
}

@MainActor
@Suite struct AppAppearancePreviewTests {
    @Test func everyPresetRendersEveryPicture() {
        for preset in AppearancePreset.allCases {
            let style = AppearanceConfig.preset(preset)
            for stage in AppearancePreview.Stage.allCases {
                let image = AppearancePreview.grid(style.grid, options: .init(stage: stage))
                #expect(image?.size == CGSize(width: 330, height: 230), "\(preset) \(stage)")
            }
            #expect(AppearancePreview.hints(style.hints, fontSize: 12, darkContent: true) != nil)
            #expect(AppearancePreview.indicator(style.freeIndicator, darkContent: false) != nil)
        }
    }

    @Test func invalidLayoutOrTooSmallScreenGivesNoPicture() {
        var spec = GridSpec()
        spec.level1.keys = "q"
        #expect(AppearancePreview.grid(.skeyDark, options: .init(spec: spec)) == nil)
        #expect(AppearancePreview.grid(.skeyDark, options: .init(screenSize: CGSize(width: 100, height: 100))) == nil)
    }

    @Test func modelRendersAfterAShortDelay() async throws {
        let model = AppearancePreviewModel()
        model.schedule(SkeyConfig())
        #expect(model.grid == nil)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(model.grid != nil && model.hints != nil && model.indicator != nil)
    }
}

@Suite struct AppAppearanceThemeTests {
    @Test func hintThemeMatchingIgnoresTheFont() {
        var look = HintAppearance.theme(.light)
        look.font = FontSpec(family: "Menlo", weight: 400)
        #expect(look.matchingTheme == .light)
        look.text = RGBA(hex: 0xFF0000)
        #expect(look.matchingTheme == nil)
        let classic = look.withColors(of: .classic)
        #expect(classic.font == look.font)
        #expect(classic.matchingTheme == .classic)
    }
}

/// Renders the Appearance tab offscreen to `$SKEY_SNAPSHOT_DIR/appearance-tab.png` when that variable is set
/// (a layout check by eye; no window is shown).
@MainActor
@Suite struct AppAppearanceTabSnapshot {
    @Test func renderTabWhenAsked() async throws {
        guard let dir = ProcessInfo.processInfo.environment["SKEY_SNAPSHOT_DIR"] else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skey-appearance-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        store.config.appearance = .preset(.pastel)
        store.config.appearance.grid.lineStyle = .dots
        let view = AppearanceSettingsView(store: store)
            .frame(width: SettingsView.size.width, height: SettingsView.size.height)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: SettingsView.size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Lets the preview's delayed render land.
        try await Task.sleep(nanoseconds: 400_000_000)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("appearance-tab.png"))
        window.contentView = nil
    }
}
