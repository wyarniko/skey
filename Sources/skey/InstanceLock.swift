import Foundation
import SkeyCore

/// "skey is running" without LaunchServices. Every main skey instance holds a shared `flock` on
/// `~/Library/Application Support/skey/skey.lock` for its whole life (taken in main.swift before NSApplication
/// starts), and the command server holds one on `skey-commands.lock` while it listens for skeyctl. The kernel drops
/// a lock when its process ends in any way (crash and SIGKILL included), so a probe never sees a stale one.
///
/// Why not `NSRunningApplication`: the Hyperkey crash guardian (`HyperkeyGuardian`) is the same executable, and it
/// must never count as a running skey, neither for skeyctl nor for itself. The guardian takes no lock (and never
/// touches NSApplication or NSWorkspace, so it does not check in with LaunchServices either). The files are opened
/// with `O_CLOEXEC`, so child processes (the guardian, hidutil) never inherit a lock.
///
/// skeyctl has its own copy of the probe (`AppLock`, Sources/skeyctl/AppLock.swift) with the same paths;
/// AppCoreSkeyctlTests checks that both agree. Foundation only (the guardian uses it).
final class InstanceLock {
    /// Held by every main skey instance.
    static var instanceURL: URL { directory.appendingPathComponent("skey.lock") }
    /// Held while the command server listens for skeyctl (`CommandServer.start()`).
    static var commandsURL: URL { directory.appendingPathComponent("skey-commands.lock") }

    /// `~/Library/Application Support/skey`, next to config.json (`ConfigStore.defaultURL`).
    static var directory: URL {
        ConfigStore.defaultURL.deletingLastPathComponent()
    }

    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        release()
    }

    /// Takes a shared lock on `url` (creating the file and its folder when needed); nil when that fails (logged).
    /// Several holders can share it; it is held until `release()`, deinit or the end of the process.
    static func acquireShared(at url: URL) -> InstanceLock? {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            Log.general.error("Could not create \(url.deletingLastPathComponent().path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let fd = open(url.path, O_RDONLY | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            Log.general.error("Could not open \(url.path, privacy: .public): errno \(errno)")
            return nil
        }
        // Only an exclusive lock blocks a shared one, and probes hold theirs for microseconds: retry briefly.
        for attempt in 0..<5 {
            if attempt > 0 { usleep(10_000) }
            if flock(fd, LOCK_SH | LOCK_NB) == 0 {
                return InstanceLock(descriptor: fd)
            }
            guard errno == EWOULDBLOCK || errno == EINTR else { break }
        }
        Log.general.error("Could not lock \(url.path, privacy: .public): errno \(errno)")
        close(fd)
        return nil
    }

    /// Drops the lock (idempotent).
    func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    /// Whether some process holds a lock on `url`. A missing file means nobody does. A lock held by this process
    /// through another `InstanceLock` counts too (flock locks belong to the open file, not to the process).
    ///
    /// The probe takes an exclusive lock for a moment and drops it at once. Two probes at the same instant (skeyctl and
    /// the guardian) could see each other, so a failed attempt is retried a few times: a real holder keeps its lock.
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
