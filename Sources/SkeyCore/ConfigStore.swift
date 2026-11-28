import Combine
import Foundation
import os

/// Owns the live configuration and persists it as pretty-printed JSON.
///
/// Main thread only. `config` is `@Published`: SwiftUI settings bind to it and the mode coordinator
/// subscribes to `$config` to rebind hotkeys. Every change is saved after a short debounce.
///
/// File: `~/Library/Application Support/skey/config.json`. A file that fails to parse at launch is moved to
/// `config.json.invalid.bak` and defaults are used. Once a config is live, a file that fails to parse is
/// copied to `config.json.invalid.bak` and the live config is kept.
///
/// Details of this implementation:
/// - `load()` does not schedule a debounced save. It writes the file right away only when it is missing,
///   invalid on the first load, or not in canonical form (for example new settings were added since it was
///   written). Loading an up-to-date file writes nothing.
/// - The first `load()` of a store is the launch-time load. If the file is invalid, its contents are written to
///   `invalidBackupURL` (replacing an older backup), then defaults are applied and written. If the backup cannot
///   be written, the file is left alone (defaults are still used).
/// - A later `load()` ("Reload from Disk", `skeyctl reload`, or an automatic reload, see below) that finds an
///   invalid or unreadable file keeps the live `config` and does not write `config.json`, so the typo can be
///   fixed and reloaded. An invalid file is also copied to `invalidBackupURL`, because the next settings change
///   saves over it.
/// - A later `load()` that finds no file (moved away, or removed by a sync tool) keeps the live `config` and
///   writes it to the file, and `lastLoadError` says so. Only the first load uses defaults for a missing file.
/// - A file that exists but cannot be read (permissions, it is a directory) is left alone. On the first load
///   defaults are used.
/// - `lastLoadError` says why the last `load()` could not use the file, and is nil after a successful load.
/// - When `config.json` is a symbolic link (a dotfiles setup), saves write to the link's target and the link
///   stays in place.
/// - Automatic reload: from the first `load()` on, the store watches `config.json`, its directory and, for a
///   symlink, the target's directory (DispatchSource file-system sources on the main queue). When the file is
///   changed by someone else (for example saved by hand in an editor), `load()` runs `reloadDelay` after the
///   last change, with the rules above. Changes that leave the file with the bytes this store last read or
///   wrote are ignored, so the store's own saves and backups never trigger a reload. A deleted file is ignored
///   too: the live config is kept and the next save recreates the file. A reload replaces in-memory changes
///   whose debounced save has not run yet. `reloadsOnExternalChange` turns the watch off.
/// - A pending debounced save is flushed when the app terminates (`NSApplicationWillTerminateNotification`)
///   and can be flushed explicitly with `flushPendingSave()`. Terminating without a pending save writes nothing.
/// - Errors are logged to `Log.general`; nothing here throws or crashes.
public final class ConfigStore: ObservableObject {
    public static let shared = ConfigStore()

    @Published public var config: SkeyConfig {
        didSet { if config != oldValue { scheduleSave() } }
    }

    public let fileURL: URL

    /// Debounce delay between a change and the write, seconds.
    public static let saveDelay: TimeInterval = 0.3

    /// Debounce delay between the last change of the file on disk and the automatic reload, seconds.
    public static let reloadDelay: TimeInterval = 0.25

    /// Reload automatically when the file is changed on disk by someone else (see the type's doc comment).
    /// Default true. The watch starts with the first `load()`; setting this to false stops it.
    public var reloadsOnExternalChange = true {
        didSet {
            guard reloadsOnExternalChange != oldValue else { return }
            if reloadsOnExternalChange {
                if hasLoaded { startWatching() }
            } else {
                pendingReload?.cancel()
                pendingReload = nil
                stopWatching()
            }
        }
    }

    private var pendingSave: DispatchWorkItem?
    /// True while `load()` assigns `config`, so the assignment does not schedule a save.
    private var isLoading = false
    private var terminateObserver: NSObjectProtocol?
    /// True once `load()` has run: from then on `config` is the live configuration.
    private var hasLoaded = false
    /// The file contents this store last read or wrote. A file-system event after which the file still holds
    /// these bytes was caused by this store (or changed nothing) and does not reload.
    private var lastSyncedData: Data?
    private var watchSources: [DispatchSourceFileSystemObject] = []
    private var pendingReload: DispatchWorkItem?
    /// Number of reloads started by the file watch (for tests).
    private(set) var externalReloadCount = 0

    public init(fileURL: URL = ConfigStore.defaultURL) {
        self.fileURL = fileURL
        self.config = SkeyConfig()
        // AppKit's NSApplication.willTerminateNotification, by name so SkeyCore stays free of AppKit.
        terminateObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.flushPendingSave()
        }
    }

    deinit {
        pendingSave?.cancel()
        pendingReload?.cancel()
        stopWatching()
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("skey", isDirectory: true).appendingPathComponent("config.json")
    }

    /// `config.json.invalid.bak` next to `fileURL`.
    public var invalidBackupURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(fileURL.lastPathComponent + ".invalid.bak")
    }

    /// Human-readable reason the last `load()` could not use the file (parse error, unreadable file, a file
    /// missing on a reload), nil after a successful load. Published so the settings UI can show it. The text also
    /// says what was done (current settings kept, or defaults used and the file moved to the backup).
    @Published public private(set) var lastLoadError: String?

    /// True while a debounced save is waiting.
    public var hasPendingSave: Bool { pendingSave != nil }

    /// Loads the file if it exists. Missing file → defaults on the first load, the live config on a reload
    /// (written to the file either way). An invalid or unreadable file is handled as described in the type's doc
    /// comment.
    public func load() {
        pendingSave?.cancel()
        pendingSave = nil
        let isReload = hasLoaded
        defer {
            hasLoaded = true
            // (Re)arm after the writes above: the file may be new, and an atomic write replaces it.
            if reloadsOnExternalChange { startWatching() }
        }

        let fm = FileManager.default
        let name = fileURL.lastPathComponent
        guard fm.fileExists(atPath: fileURL.path) else {
            if isReload {
                // Resetting every setting because the file is gone would surprise; put the live ones back.
                if write() {
                    Log.general.info("Config at \(self.fileURL.path, privacy: .public) is missing. Kept the current settings and wrote them to it.")
                    lastLoadError = "\(name) was missing. The current settings were kept and written to it."
                } else {
                    Log.general.error("Config at \(self.fileURL.path, privacy: .public) is missing and could not be written. Keeping the current settings.")
                    lastLoadError = "\(name) is missing and could not be written. The current settings were kept."
                }
            } else {
                apply(makeDefaults())
                lastLoadError = nil
                save()
            }
            return
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            if isReload {
                Log.general.error("Cannot read config at \(self.fileURL.path, privacy: .public): \(String(describing: error), privacy: .public). Keeping the current settings.")
                lastLoadError = "Cannot read \(name): \(error.localizedDescription) The current settings were kept."
            } else {
                Log.general.error("Cannot read config at \(self.fileURL.path, privacy: .public): \(String(describing: error), privacy: .public). Using defaults.")
                apply(SkeyConfig())
                lastLoadError = "Cannot read \(name): \(error.localizedDescription) Defaults are used."
            }
            return
        }
        lastSyncedData = data

        do {
            let decoded = try JSONDecoder().decode(SkeyConfig.self, from: data)
            apply(decoded)
            lastLoadError = nil
            // Rewrite only when the file differs from what we would write (missing or invalid fields,
            // hand formatting). An up-to-date file is not touched.
            if let canonical = try? encode(decoded), canonical != data {
                save()
            }
        } catch {
            let reason = Self.describe(error)
            let bakName = invalidBackupURL.lastPathComponent
            if isReload {
                // Keep the running config and leave the file as it is, so the typo can be fixed and reloaded.
                Log.general.error("Config at \(self.fileURL.path, privacy: .public) is invalid: \(String(describing: error), privacy: .public). Keeping the current settings and copying it to \(bakName, privacy: .public).")
                let backedUp = writeInvalidBackup(data)
                lastLoadError = "\(name) is invalid: \(reason). The current settings were kept"
                    + (backedUp ? "; a copy of the file is in \(bakName)." : ".")
            } else if writeInvalidBackup(data) {
                Log.general.error("Config at \(self.fileURL.path, privacy: .public) is invalid: \(String(describing: error), privacy: .public). Moved it to \(bakName, privacy: .public), using defaults.")
                apply(SkeyConfig())
                save()
                lastLoadError = "\(name) was invalid: \(reason). It was moved to \(bakName) and defaults are used."
            } else {
                // Without a backup, overwriting the file would lose it.
                Log.general.error("Config at \(self.fileURL.path, privacy: .public) is invalid: \(String(describing: error), privacy: .public). Using defaults and leaving the file alone.")
                apply(SkeyConfig())
                lastLoadError = "\(name) is invalid: \(reason). Defaults are used; the file was left unchanged."
            }
        }
    }

    /// Writes immediately (atomic write, creates the directory). A symlinked file is written through the link.
    public func save() {
        write()
    }

    /// `save()`, returning whether the file was written.
    @discardableResult
    private func write() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        do {
            let data = try encode(config)
            // An atomic write renames a temporary file over the path, which would replace a symlink with a
            // regular file. Write to the link's target instead.
            let target = resolvedFileURL
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            lastSyncedData = data
            return true
        } catch {
            Log.general.error("Cannot save config to \(self.fileURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Saves now if a debounced save is pending.
    public func flushPendingSave() {
        if pendingSave != nil { save() }
    }

    /// Builds the default config: used when the file does not exist yet (first launch) and by
    /// `resetToDefaults()`. The app sets it to defaults translated to the user's keyboard layout
    /// (`LayoutTranslation.translatingDefaults`) before calling `load()`. Invalid files still fall back to
    /// plain `SkeyConfig()`.
    public var makeDefaults: () -> SkeyConfig = { SkeyConfig() }

    public func resetToDefaults() {
        config = makeDefaults()
    }

    private func scheduleSave() {
        guard !isLoading else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSave = nil
            self.save()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    // MARK: - Helpers

    /// The canonical file contents for `config`.
    func encode(_ config: SkeyConfig) throws -> Data {
        let encoder = JSONEncoder()
        // withoutEscapingSlashes keeps grid keys like ",./" readable when editing the file by hand.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A) // trailing newline
        return data
    }

    private func apply(_ newValue: SkeyConfig) {
        isLoading = true
        config = newValue
        isLoading = false
    }

    /// Writes the contents of an invalid file to `invalidBackupURL`, replacing an older backup.
    private func writeInvalidBackup(_ data: Data) -> Bool {
        let bak = invalidBackupURL
        do {
            try data.write(to: bak, options: .atomic)
            return true
        } catch {
            Log.general.error("Cannot back up invalid config to \(bak.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// `fileURL` with symbolic links in its last path component followed (also a dangling link, whose target
    /// a save then creates). At most 16 links are followed, so a link cycle ends.
    var resolvedFileURL: URL {
        let fm = FileManager.default
        var url = fileURL
        for _ in 0..<16 {
            guard let destination = try? fm.destinationOfSymbolicLink(atPath: url.path) else { break }
            url = URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent()).absoluteURL
        }
        return url
    }

    /// A short description of a load failure for `lastLoadError`, without a trailing period.
    static func describe(_ error: Error) -> String {
        var text: String
        if let decodingError = error as? DecodingError {
            let context: DecodingError.Context
            switch decodingError {
            case .dataCorrupted(let c), .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c):
                context = c
            @unknown default:
                return error.localizedDescription
            }
            text = context.debugDescription
            // JSONSerialization puts the position of a syntax error here ("... around line 3, column 5.").
            if let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String {
                text += " " + detail
            }
            if !context.codingPath.isEmpty {
                text = context.codingPath.map(\.stringValue).joined(separator: ".") + ": " + text
            }
        } else {
            text = error.localizedDescription
        }
        while text.hasSuffix(".") || text.hasSuffix(" ") { text.removeLast() }
        return text
    }

    // MARK: - Watching the file for external changes

    /// (Re)creates the file-system sources. Runs after every load and before every change check, because an
    /// atomic save (ours or an editor's) replaces the file and the old file source then watches a deleted file.
    private func startWatching() {
        stopWatching()
        let directory = fileURL.deletingLastPathComponent()
        let target = resolvedFileURL
        let targetDirectory = target.deletingLastPathComponent()
        // A directory's .write event: entries were added, removed or renamed (atomic saves, the file appearing).
        addWatchSource(path: directory.path, events: .write)
        if targetDirectory.resolvingSymlinksInPath().path != directory.resolvingSymlinksInPath().path {
            addWatchSource(path: targetDirectory.path, events: .write)
        }
        // Editors that save in place (truncate and write) do not change the directory.
        addWatchSource(path: target.path, events: [.write, .extend, .delete, .rename])
    }

    private func stopWatching() {
        for source in watchSources { source.cancel() }
        watchSources.removeAll()
    }

    private func addWatchSource(path: String, events: DispatchSource.FileSystemEvent) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return } // missing: a directory source reports it appearing
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: events, queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReloadCheck() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watchSources.append(source)
    }

    private func scheduleReloadCheck() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reloadIfChangedOnDisk() }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reloadDelay, execute: work)
    }

    private func reloadIfChangedOnDisk() {
        pendingReload = nil
        guard reloadsOnExternalChange else { return }
        startWatching()
        // Deleted: keep the live config; the next save recreates the file.
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        // Our own save or backup, or nothing changed. An unreadable file goes through load() to set lastLoadError.
        if let data = try? Data(contentsOf: fileURL), data == lastSyncedData { return }
        Log.general.info("Config at \(self.fileURL.path, privacy: .public) changed on disk, reloading.")
        externalReloadCount += 1
        load()
    }
}
