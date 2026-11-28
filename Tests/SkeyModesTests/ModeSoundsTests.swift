import Foundation
import Testing
@testable import SkeyModes

/// `ModeSoundPlayer` with a recording loader and scheduler: nothing reaches the audio system.
@Suite struct ModeSoundPlayerTests {
    private final class Clip: ModeSoundClip {
        let name: String
        let log: Recording

        init(name: String, log: Recording) {
            self.name = name
            self.log = log
        }

        func stop() -> Bool {
            log.events.append("stop \(name)")
            return true
        }

        func play() -> Bool {
            log.events.append("play \(name)")
            return true
        }
    }

    private final class Recording {
        var loads: [String] = []
        var events: [String] = []
        var scheduled: [() -> Void] = []
        var available: Set<String> = ["Tink", "Funk"]

        func runScheduled() {
            let work = scheduled
            scheduled.removeAll()
            for block in work { block() }
        }
    }

    private func player(_ log: Recording) -> ModeSoundPlayer {
        ModeSoundPlayer(
            load: { name in
                log.loads.append(name)
                return log.available.contains(name) ? Clip(name: name, log: log) : nil
            },
            schedule: { log.scheduled.append($0) }
        )
    }

    @Test func playReturnsBeforeLoadingOrPlaying() {
        let log = Recording()
        let player = player(log)
        player.play(.click)
        // Called from the tap's callback: no lookup (disk I/O) and no playback on the caller's stack.
        #expect(log.loads.isEmpty)
        #expect(log.events.isEmpty)
        #expect(log.scheduled.count == 1)
        log.runScheduled()
        #expect(log.loads == ["Tink"])
        #expect(log.events == ["stop Tink", "play Tink"])
    }

    @Test func preloadLoadsEachSoundOnce() {
        let log = Recording()
        let player = player(log)
        player.preload()
        #expect(log.loads == ["Tink", "Funk"])
        player.preload()
        player.play(.noMatch)
        player.play(.click)
        log.runScheduled()
        #expect(log.loads == ["Tink", "Funk"])
        #expect(log.events == ["stop Funk", "play Funk", "stop Tink", "play Tink"])
    }

    @Test func missingSoundIsLookedUpOnce() {
        let log = Recording()
        log.available = ["Funk"]
        let player = player(log)
        player.preload()
        player.play(.click)
        player.play(.click)
        log.runScheduled()
        #expect(log.loads == ["Tink", "Funk"])
        #expect(log.events.isEmpty)
    }

    @Test func names() {
        #expect(ModeSoundPlayer.name(of: .click) == "Tink")
        #expect(ModeSoundPlayer.name(of: .noMatch) == "Funk")
    }
}
