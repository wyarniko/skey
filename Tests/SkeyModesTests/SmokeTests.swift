import Testing
@testable import SkeyModes

@Suite struct ModesSmokeTests {
    @Test func modeTitles() {
        #expect(ModeKind.free.title == "Free mode")
    }
}
