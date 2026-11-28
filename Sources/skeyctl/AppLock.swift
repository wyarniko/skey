import Foundation
import SkeyCore

/// skeyctl's copy of the app's lock probe (`InstanceLock` in Sources/skey/InstanceLock.swift, same paths; the tests
/// check that both agree). Every main skey instance holds a shared `flock` on `skey.lock` for its life, and its
/// command server holds one on `skey-commands.lock` while it listens. The Hyperkey crash guardian (the same skey
/// executable) holds neither, so it never counts as a running skey, which an `NSRunningApplication` check could not
/// promise. The kernel drops the locks however skey ends, so they are never stale.
enum AppLock {
    /// Held by every main skey instance.
    static var instanceURL: URL { directory.appendingPathComponent("skey.lock") }
    /// Held while skey's command server listens.
    static var commandsURL: URL { directory.appendingPathComponent("skey-commands.lock") }

    /// `~/Library/Application Support/skey`, next to config.json (`ConfigStore.defaultURL`).
    static var directory: URL {
        ConfigStore.defaultURL.deletingLastPathComponent()
    }

    /// Whether some process holds a lock on `url` (a missing file: nobody). Takes an exclusive lock for a moment
    /// and drops it at once; a failed attempt is retried a few times, since two probes at the same instant (the
    /// guardian and skeyctl) could see each other, while a real holder keeps its lock.
    static func isHeld(at url: URL, attempts: Int = 4) -> Bool {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        for attempt in 0..<max(1, attempts) {
            if attempt > 0 { usleep(10_000) }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                flock(fd, LOCK_UN)
                return false
            }
            guard errno == EWOULDBLOCK || errno == EINTR else { return false }
        }
        return true
    }
}
