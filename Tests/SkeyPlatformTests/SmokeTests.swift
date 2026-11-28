import Testing
import SkeyCore
@testable import SkeyPlatform

@Suite struct PlatformSmokeTests {
    @Test func syntheticMarkerSpellsSkey() {
        #expect(SyntheticEventMarker.value == 0x736B_6579)
    }
}
