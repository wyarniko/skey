import CoreGraphics
import Foundation
import Testing
@testable import SkeyPlatform

@Suite("Web scan: waiting for the web tree")
struct WebTreeWaitTests {
    @Test func justEnabledWaitsForAMissingOrEmptyWebArea() {
        #expect(ScanWalker.shouldWaitForWebTree(justEnabled: true, isChromium: false, webAreas: 0, emptyWebArea: false))
        #expect(ScanWalker.shouldWaitForWebTree(justEnabled: true, isChromium: true, webAreas: 1, emptyWebArea: true))
        #expect(!ScanWalker.shouldWaitForWebTree(justEnabled: true, isChromium: true, webAreas: 2, emptyWebArea: false))
    }

    @Test func chromiumWaitsOnlyWhileNoWebAreaExists() {
        // Chrome rejects AXManualAccessibility and builds the tree on the first queries.
        #expect(ScanWalker.shouldWaitForWebTree(justEnabled: false, isChromium: true, webAreas: 0, emptyWebArea: false))
        // An empty web area of a warm app is a blank page: no waiting on every scan.
        #expect(!ScanWalker.shouldWaitForWebTree(justEnabled: false, isChromium: true, webAreas: 1, emptyWebArea: true))
    }

    @Test func nativeAppsNeverWait() {
        #expect(!ScanWalker.shouldWaitForWebTree(justEnabled: false, isChromium: false, webAreas: 0, emptyWebArea: false))
        #expect(!ScanWalker.shouldWaitForWebTree(justEnabled: false, isChromium: false, webAreas: 1, emptyWebArea: true))
    }
}

@Suite("Web scan: click-handler containers")
struct WebContainerTests {
    private let strip = CGRect(x: 0, y: 0, width: 600, height: 40)
    private let tab1 = CGRect(x: 10, y: 5, width: 200, height: 30)
    private let tab2 = CGRect(x: 220, y: 5, width: 200, height: 30)

    @Test func pressOnlyElementHoldingTwoTargetsIsAContainer() {
        let drop = ScanWalker.containerIndices(frames: [strip, tab1, tab2], isPressOnly: [true, true, true])
        #expect(drop == [0])
    }

    @Test func pressOnlyElementHoldingOneTargetStays() {
        // A clickable card with one link inside: both keep their labels.
        let drop = ScanWalker.containerIndices(frames: [strip, tab1], isPressOnly: [true, false])
        #expect(drop.isEmpty)
    }

    @Test func realControlsAreNeverContainers() {
        // A web button holding two smaller targets keeps its label.
        let drop = ScanWalker.containerIndices(frames: [strip, tab1, tab2], isPressOnly: [false, false, false])
        #expect(drop.isEmpty)
    }

    @Test func sameSizeTargetIsNotHeld() {
        // A div around a button of the same size is left to dedupe (the button replaces the div there).
        let button = strip
        let drop = ScanWalker.containerIndices(frames: [strip, button, tab1], isPressOnly: [true, false, false])
        #expect(drop.isEmpty)
    }

    @Test func centersOutsideDoNotCount() {
        let outside = CGRect(x: 700, y: 5, width: 100, height: 30)
        let drop = ScanWalker.containerIndices(frames: [strip, tab1, outside], isPressOnly: [true, false, false])
        #expect(drop.isEmpty)
    }

    @Test func nestedContainersAreBothDropped() {
        let list = CGRect(x: 0, y: 0, width: 600, height: 400)
        let group = CGRect(x: 0, y: 0, width: 600, height: 40)
        let items = [list, group, tab1, tab2]
        let drop = ScanWalker.containerIndices(frames: items, isPressOnly: [true, true, false, false])
        #expect(drop == [0, 1])
    }
}

@Suite("Web scan: Chromium detection")
struct ChromiumDetectionTests {
    private func makeBundle(_ frameworks: [String: Bool]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-chromium-\(UUID().uuidString)/Test.app")
        let dir = root.appendingPathComponent("Contents/Frameworks")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, chromium) in frameworks {
            let resources = dir.appendingPathComponent(name).appendingPathComponent("Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            let file = resources.appendingPathComponent(chromium ? "chrome_100_percent.pak" : "Info.plist")
            try Data().write(to: file)
        }
        return root
    }

    private func cleanUp(_ bundle: URL) {
        try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent())
    }

    @Test func electronAndChromeFrameworksAreChromium() throws {
        for name in ["Electron Framework.framework", "Google Chrome Framework.framework", "ArcCore.framework"] {
            let bundle = try makeBundle(["Squirrel.framework": false, name: true])
            defer { cleanUp(bundle) }
            #expect(WebAccessibility.hasChromiumFramework(bundle), "\(name)")
        }
    }

    @Test func nativeFrameworksAreNot() throws {
        let bundle = try makeBundle(["Sparkle.framework": false, "Lottie.framework": false])
        defer { cleanUp(bundle) }
        #expect(!WebAccessibility.hasChromiumFramework(bundle))
    }

    @Test func bundleWithoutFrameworksIsNot() {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("skey-none-\(UUID().uuidString).app")
        #expect(!WebAccessibility.hasChromiumFramework(bundle))
        #expect(!WebAccessibility.isChromium(nil))
    }

    @Test func resultIsCachedPerBundle() throws {
        let bundle = try makeBundle(["Electron Framework.framework": true])
        #expect(WebAccessibility.isChromium(bundle))
        cleanUp(bundle)
        #expect(WebAccessibility.isChromium(bundle))  // not looked up again
    }
}
