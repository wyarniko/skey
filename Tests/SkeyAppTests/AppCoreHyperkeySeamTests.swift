import Combine
import Foundation
import Testing
import SkeyCore
@testable import SkeyPlatform
@testable import skey

/// The controller driven through the remapper's real install / uninstall logic (`HyperkeyRemapper.install(using:)`)
/// on an in-memory mapping: nothing here runs hidutil, writes the real mapping or touches the Caps Lock state.
@Suite("Hyperkey controller and remapper")
@MainActor
struct AppCoreHyperkeySeamTests {
    /// An in-memory UserKeyMapping whose next write can fail at the time limit after the event system took it.
    final class MemoryHID {
        var mapping: [HIDKeyMappingEntry] = []
        var nextWriteTimesOutAfterApplying = false

        var system: HyperkeyRemapper.System {
            HyperkeyRemapper.System(
                readMapping: { [self] in .success(mapping) },
                writeMapping: { [self] entries in
                    mapping = entries
                    if nextWriteTimesOutAfterApplying {
                        nextWriteTimesOutAfterApplying = false
                        return .timedOut
                    }
                    return nil
                },
                keyboards: { [] },
                turnCapsLockOff: {})
        }

        var remapper: HyperkeyController.Remapper {
            HyperkeyController.Remapper(
                install: { [self] in HyperkeyRemapper.install(using: system).result },
                uninstall: { [self] in HyperkeyRemapper.uninstall(using: system).removed },
                installedState: { [self] in HyperkeyRemapper.installedState(using: system) }
            )
        }
    }

    /// A `hidutil --set` stopped at the time limit after the event system took the list: the entry is skey's, so it
    /// is guarded and removed at quit instead of staying behind as a dead F18.
    @Test func timedOutWriteThatTookIsRemovedAtQuit() {
        let hid = MemoryHID()
        hid.nextWriteTimesOutAfterApplying = true
        let storage = MemoryStorage()
        let hooks = FakeHyperkeyHooks()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skey-app-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: url)
        store.reloadsOnExternalChange = false
        var config = store.config
        config.hyperkey.capsLockToHyper = true
        store.config = config
        let interceptor = KeyboardInterceptor()
        let controller = HyperkeyController(store: store, interceptor: interceptor, environment: .init(
            remapper: hid.remapper, ownership: storage.ownership(boot: "boot-1"), executor: hooks.inlineExecutor,
            guardian: hooks.guardian, keyboards: hooks.keyboards))
        controller.start()
        #expect(hid.mapping == [HIDKeyMapping.skeyEntry])
        #expect(controller.isActive)
        #expect(interceptor.hyperkey != nil)
        #expect(storage.value == "boot-1")
        #expect(hooks.guardianRunning)

        controller.stop()
        #expect(hid.mapping.isEmpty)
        #expect(storage.value == nil)
        #expect(interceptor.hyperkey == nil)
    }

    /// skey can end (a crash) after `hidutil --set` wrote its entry and before install returns. The ownership record
    /// must already say "skey's" then, or the entry looks like someone else's for the rest of the boot: the guardian
    /// and the next launch would leave it, a dead Caps Lock after quit. A refused or failed install clears it again.
    @Test func ownershipIsRecordedBeforeTheWrite() {
        let storage = MemoryStorage()
        var recordAtWrite: String?? = .none
        var result: HyperkeyRemapper.InstallResult = .installed
        var installed = false
        let remapper = HyperkeyController.Remapper(
            install: {
                recordAtWrite = .some(storage.value)
                if result.wroteEntry { installed = true }
                return result
            },
            uninstall: { installed = false; return true },
            installedState: { installed }
        )
        let ownership = storage.ownership(boot: "boot-1")
        let request = HyperkeyController.Request(wanted: true, push: .none)
        #expect(HyperkeyController.perform(request, remapper: remapper, ownership: ownership) == .installed(verified: true))
        #expect(recordAtWrite == .some("boot-1"))
        #expect(storage.value == "boot-1")

        for failure: HyperkeyRemapper.InstallResult in [.refused("No."), .failed("hidutil exited with status 1")] {
            installed = false
            storage.value = nil
            recordAtWrite = .none
            result = failure
            _ = HyperkeyController.perform(request, remapper: remapper, ownership: ownership)
            #expect(recordAtWrite == .some("boot-1"))
            #expect(storage.value == nil) // nothing was written: no record
        }
    }
}
