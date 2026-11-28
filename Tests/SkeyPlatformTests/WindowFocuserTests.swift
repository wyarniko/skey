import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import SkeyPlatform

// `WindowFocuser.frontWithSkyLight` driven with fake SkyLight functions (C function pointers that only record their
// calls): nothing is fronted, no event record is posted, the real private symbols are never called.

/// What the fake SkyLight functions saw and what they answer. Only the serialized suite below touches it.
private enum FakeSkyLight {
    static var calls: [String] = []
    static var psnResult: OSStatus = noErr
    static var frontResult: CGError = .success
    static var postResult: CGError = .success
    static var frontedPSN: UInt32 = 0
    static var frontedWindow: CGWindowID = 0
    static var frontMode: UInt32 = 0
    static var postedPSN: UInt32 = 0
    static var postedWindowBytes: [UInt8] = []

    static func reset() {
        calls = []
        psnResult = noErr
        frontResult = .success
        postResult = .success
        frontedPSN = 0
        frontedWindow = 0
        frontMode = 0
        postedPSN = 0
        postedWindowBytes = []
    }

    static let getPSN: PrivateSymbols.GetProcessForPID = { pid, psn in
        FakeSkyLight.calls.append("psn")
        psn.pointee = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(pid) + 1000)
        return FakeSkyLight.psnResult
    }

    static let setFront: PrivateSymbols.SetFrontProcessWithOptions = { psn, windowID, mode in
        FakeSkyLight.calls.append("front")
        FakeSkyLight.frontedPSN = psn.pointee.lowLongOfPSN
        FakeSkyLight.frontedWindow = windowID
        FakeSkyLight.frontMode = mode
        return FakeSkyLight.frontResult
    }

    static let post: PrivateSymbols.PostEventRecordTo = { psn, bytes in
        FakeSkyLight.calls.append("post")
        FakeSkyLight.postedPSN = psn.pointee.lowLongOfPSN
        FakeSkyLight.postedWindowBytes = (0x3c..<0x40).map { bytes[$0] }
        return FakeSkyLight.postResult
    }

    static func symbols(psn: Bool = true, front: Bool = true, post: Bool = true) -> WindowFocuser.SkyLightSymbols {
        WindowFocuser.SkyLightSymbols(getProcessForPID: psn ? getPSN : nil, setFrontProcess: front ? setFront : nil,
                                      postEventRecord: post ? Self.post : nil)
    }
}

@Suite(.serialized) struct WindowFocuserSkyLightTests {
    let windowID: CGWindowID = 0x1234_5678

    init() { FakeSkyLight.reset() }

    @Test func allStepsRun() {
        #expect(WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols()))
        #expect(FakeSkyLight.calls == ["psn", "front", "post"])
        #expect(FakeSkyLight.frontedPSN == 1042)
        #expect(FakeSkyLight.frontedWindow == windowID)
        #expect(FakeSkyLight.frontMode == PrivateSymbols.userGeneratedMode)
        #expect(FakeSkyLight.postedPSN == 1042)
        #expect(FakeSkyLight.postedWindowBytes == [0x78, 0x56, 0x34, 0x12])
    }

    @Test func missingPostEventRecordSkipsOnlyTheRecord() {
        #expect(WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols(post: false)))
        #expect(FakeSkyLight.calls == ["psn", "front"])
        #expect(FakeSkyLight.frontedWindow == windowID)
    }

    @Test func failedRecordStillCountsAsFronted() {
        FakeSkyLight.postResult = .failure
        #expect(WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols()))
        #expect(FakeSkyLight.calls == ["psn", "front", "post"])
    }

    @Test func frontingNeedsBothFunctions() {
        #expect(!WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols(front: false)))
        #expect(!WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols(psn: false)))
        #expect(!WindowFocuser.frontWithSkyLight(
            pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols(psn: false, front: false, post: false)))
        #expect(FakeSkyLight.calls.isEmpty)
    }

    @Test func failuresStopTheSteps() {
        FakeSkyLight.psnResult = -600 // procNotFound
        #expect(!WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols()))
        #expect(FakeSkyLight.calls == ["psn"])
        FakeSkyLight.reset()
        FakeSkyLight.frontResult = .failure
        #expect(!WindowFocuser.frontWithSkyLight(pid: 42, windowID: windowID, symbols: FakeSkyLight.symbols()))
        #expect(FakeSkyLight.calls == ["psn", "front"])
    }

    @Test func systemSymbolsMatchTheLookup() {
        // Reads the resolved pointers only; nothing is called.
        let system = WindowFocuser.SkyLightSymbols.system
        #expect((system.getProcessForPID == nil) == (PrivateSymbols.getProcessForPID == nil))
        #expect((system.setFrontProcess == nil) == (PrivateSymbols.setFrontProcess == nil))
        #expect((system.postEventRecord == nil) == (PrivateSymbols.postEventRecord == nil))
    }
}
