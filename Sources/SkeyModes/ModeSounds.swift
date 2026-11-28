import AppKit
import Foundation
import SkeyCore
import SkeyPlatform

/// Click / no-match feedback sounds (`config.general.playSounds`). Callers check the setting.
///
/// The modes call these from inside the event tap's callback, which must return in microseconds (docs/ARCHITECTURE.md,
/// "Threading"): `play` only schedules the playback on the main queue and returns, and the sounds come from
/// `ModeSoundPlayer`'s cache. `ModeCoordinator` preloads them once `general.playSounds` is on, so the first click does
/// no disk I/O either.
enum ModeSounds {
    static func click() { play(.click) }
    static func noMatch() { play(.noMatch) }

    /// Returns at once; the sound plays from the main queue. Any thread.
    static func play(_ sound: ModeSound) {
        ModeSoundPlayer.shared.play(sound)
    }

    /// Loads every sound into the cache (disk I/O on the first call). Main thread, outside the tap's callback.
    static func preload() {
        ModeSoundPlayer.shared.preload()
    }
}

/// A loaded sound (`NSSound`).
protocol ModeSoundClip: AnyObject {
    @discardableResult func stop() -> Bool
    @discardableResult func play() -> Bool
}

extension NSSound: ModeSoundClip {}

/// Caches the feedback sounds and plays them off the caller's stack. `ModeSounds` uses `shared`; tests pass a loader
/// and a scheduler that never touch the audio system.
final class ModeSoundPlayer {
    static let shared = ModeSoundPlayer(
        load: { NSSound(named: NSSound.Name($0)) },
        schedule: { DispatchQueue.main.async(execute: $0) }
    )

    private let load: (String) -> ModeSoundClip?
    private let schedule: (@escaping () -> Void) -> Void
    /// Main thread only (`preload` and the scheduled playbacks run there).
    private var cache: [String: ModeSoundClip] = [:]
    /// Names that could not be loaded; not looked up again.
    private var missing: Set<String> = []

    /// - load: looks a sound up by name (`NSSound(named:)`, disk I/O on the first lookup of a name). Main thread.
    /// - schedule: runs a playback later on the main thread.
    init(load: @escaping (String) -> ModeSoundClip?, schedule: @escaping (@escaping () -> Void) -> Void) {
        self.load = load
        self.schedule = schedule
    }

    /// System sound name: "Tink" for a click, "Funk" for no match.
    static func name(of sound: ModeSound) -> String {
        switch sound {
        case .click: return "Tink"
        case .noMatch: return "Funk"
        }
    }

    /// Schedules the playback (restarting the sound when it is still playing) and returns. Any thread.
    func play(_ sound: ModeSound) {
        let name = Self.name(of: sound)
        schedule { [self] in
            guard let clip = clip(named: name) else { return }
            clip.stop()
            clip.play()
        }
    }

    /// Loads every sound that is not cached yet. Main thread.
    func preload() {
        for sound in [ModeSound.click, .noMatch] { _ = clip(named: Self.name(of: sound)) }
    }

    private func clip(named name: String) -> ModeSoundClip? {
        if let cached = cache[name] { return cached }
        guard !missing.contains(name) else { return nil }
        guard let clip = load(name) else {
            Log.modes.error("Sound \(name, privacy: .public) not found")
            missing.insert(name)
            return nil
        }
        cache[name] = clip
        return clip
    }
}
