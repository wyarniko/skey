import Foundation
import IOKit
import IOKit.hidsystem
import SkeyCore

/// Caps Lock → F18 in the HID "UserKeyMapping" (what `hidutil property --set` changes), so the event tap can
/// treat F18 as the Hyperkey (`KeyboardInterceptor.hyperkey`). Behavior in docs/ARCHITECTURE.md ("Hyperkey").
/// The mapping is set on the HID event system (not per keyboard, so keyboards connected later get it too), applies
/// to every user logged in, and lives until reboot unless removed, so skey removes it when the option is turned off
/// and when it quits, and removes a leftover one at launch when the option is off.
///
/// The list is read, changed with `HIDKeyMapping` and written back whole, so the user's own entries survive; when
/// the current list cannot be read or understood nothing is written. A read takes the HID event system client's
/// value (`IOHIDEventSystemClientCopyProperty`, one client for the app's life, no process) when it shows skey's
/// entry, and otherwise runs `/usr/bin/hidutil property --get UserKeyMapping`, which stays the authority for an
/// absent entry; writes go through `/usr/bin/hidutil property --set` (no root, entitlement or Input Monitoring needed
/// for a Caps Lock source).
/// Before writing, install checks the keyboards' System Settings "Modifier Keys" pairs read-only (the services'
/// `HIDKeyboardModifierMappingPairs` and the `com.apple.keyboard.modifiermapping.…` preferences).
///
/// Blocking (a hidutil run takes a few milliseconds, with a time limit): call off the main thread. Thread-safe:
/// `install()`, `uninstall()` and `installedState()` are serialized; `lastFailure` can be read from any thread.
public enum HyperkeyRemapper {
    /// What `install()` did.
    public enum InstallResult: Equatable, Sendable {
        /// Written and read back: Caps Lock → F18 is in the mapping.
        case installed
        /// `--set` succeeded but the read-back failed or could not be understood, or `--set` was stopped before it
        /// reported (`Failure.mayHaveWritten`: the event system may still take the list) and the entry is not seen:
        /// skey's entry was (or may have been) written (count it as skey's own), its presence is not confirmed.
        case writtenUnverified
        /// Preflight refusal, nothing written. The text is a full sentence for the user (`HyperkeyController.lastError`
        /// shows it as is), e.g. "Caps Lock is already remapped in System Settings → Keyboard → Modifier Keys."
        case refused(String)
        /// Reading or writing failed. The text is the cause ("hidutil exited with status 1: …"), shown after
        /// "Could not remap Caps Lock: ".
        case failed(String)

        /// Whether skey's entry was written (`.installed` or `.writtenUnverified`).
        public var wroteEntry: Bool {
            switch self {
            case .installed, .writtenUnverified: return true
            case .refused, .failed: return false
            }
        }
    }

    /// Why the last `install()` or `uninstall()` did not fully succeed; nil after a success. For
    /// `HyperkeyController.lastError`: the cause of a failure ("hidutil exited with status 1: …", as in `.failed`),
    /// the refusal sentence after `.refused`, and after `.writtenUnverified` why the write could not be confirmed.
    public static var lastFailure: String? {
        failureLock.lock()
        defer { failureLock.unlock() }
        return storedFailure
    }

    /// Adds skey's Caps Lock → F18 entry, keeping every other entry (logged on failure).
    ///
    /// The list is written even when the entry is already there: setting the property again pushes it to every
    /// keyboard, so calling this again repairs a keyboard that lost the remap. Also turns Caps Lock's lock state
    /// off when it is on: after the remap no key can turn it off any more. Preflight (docs/ARCHITECTURE.md,
    /// "Hyperkey") refuses when another entry maps Caps Lock elsewhere (event-system-level or a keyboard's own list)
    /// or a keyboard has a Modifier Keys remap of Caps Lock; a Karabiner virtual keyboard is only logged. Blocking
    /// (runs hidutil): call off the main thread. Thread-safe (calls are serialized).
    @discardableResult
    public static func install() -> InstallResult {
        operationLock.lock()
        defer { operationLock.unlock() }
        let outcome = install(using: .live)
        setFailure(outcome.failure)
        return outcome.result
    }

    /// Removes only skey's entry (no-op when absent). True when the entry is gone (or was never there); false when
    /// the mapping could not be read or written (logged, `lastFailure`). Blocking: call off the main thread.
    /// Thread-safe (calls are serialized).
    @discardableResult
    public static func uninstall() -> Bool {
        operationLock.lock()
        defer { operationLock.unlock() }
        let outcome = uninstall(using: .live)
        setFailure(outcome.failure)
        return outcome.removed
    }

    /// Whether the Caps Lock → F18 entry is currently present; nil when the mapping could not be read (then nothing
    /// about it is known: keep the ownership record, try again later). Blocking: call off the main thread.
    /// Thread-safe (serialized with `install()` and `uninstall()`).
    public static func installedState() -> Bool? {
        operationLock.lock()
        defer { operationLock.unlock() }
        return installedState(using: .live)
    }

    /// `installedState() ?? false`.
    public static var isInstalled: Bool {
        installedState() ?? false
    }

    // MARK: - Install logic (testable with a fake `System`)

    /// The system calls `install`, `uninstall` and `installedState` make, replaceable in tests (which never touch
    /// the real mapping).
    struct System {
        /// Reads the event-system-level UserKeyMapping.
        var readMapping: () -> Result<[HIDKeyMappingEntry], Failure>
        /// Replaces it.
        var writeMapping: ([HIDKeyMappingEntry]) -> Failure?
        /// The keyboard services for the preflight; nil when they could not be listed (the preflight then checks
        /// the mapping only).
        var keyboards: () -> [Keyboard]?
        /// Turns Caps Lock's lock state off when it is on.
        var turnCapsLockOff: () -> Void

        static let live = System(readMapping: { HyperkeyRemapper.readMapping() },
                                 writeMapping: { HyperkeyRemapper.writeMapping($0) },
                                 keyboards: { KeyboardServices.current() },
                                 turnCapsLockOff: { CapsLockState.turnOffIfOn() })
    }

    /// What the preflight knows about one keyboard service.
    struct Keyboard: Equatable {
        /// The service's product name ("Apple Internal Keyboard / Trackpad"), when it has one.
        var name: String?
        /// Its System Settings "Modifier Keys" pairs (service property and preference together).
        var modifierPairs: [HIDKeyMappingEntry] = []
        /// Its own UserKeyMapping (`hidutil property --matching … --set`); nil when unset or not understood.
        var userKeyMapping: [HIDKeyMappingEntry]?

        /// Karabiner-Elements' virtual keyboard ("Karabiner DriverKit VirtualHIDKeyboard …").
        var isKarabiner: Bool {
            name?.range(of: "Karabiner", options: .caseInsensitive) != nil
        }
    }

    static func install(using system: System) -> (result: InstallResult, failure: String?) {
        let current: [HIDKeyMappingEntry]
        switch system.readMapping() {
        case .success(let entries): current = entries
        case .failure(let failure): return failed("install", failure)
        }
        let keyboards = system.keyboards() ?? []
        if let refusal = refusal(mapping: current, keyboards: keyboards) {
            Log.input.notice("HyperkeyRemapper: install refused: \(refusal, privacy: .public)")
            return (.refused(refusal), refusal)
        }
        for note in notes(mapping: current, keyboards: keyboards) {
            logOnce(note)
        }
        guard let wanted = HIDKeyMapping.installing(into: current) else {
            // Not reached: `refusal` checks for the same foreign Caps Lock entry first.
            let destination = HIDKeyMapping.foreignCapsLockEntry(in: current)?.destination ?? HIDKeyMapping.capsLockUsage
            let refusal = foreignMappingRefusal(keyboard: nil, destination: destination)
            return (.refused(refusal), refusal)
        }
        if let failure = system.writeMapping(wanted) {
            guard failure.mayHaveWritten else { return failed("install", failure) }
            // hidutil was stopped while it waited for the event system, which may have taken (or may still take) the
            // list. Reporting a failure would make skey take an entry that shows up later for someone else's and
            // leave it behind (a dead Caps Lock after quit): count it as skey's, like a write whose read-back failed.
            if case .success(let entries) = system.readMapping(), entries.contains(HIDKeyMapping.skeyEntry) {
                Log.input.notice("""
                    HyperkeyRemapper: hidutil did not report the write (\(failure.message, privacy: .public)), but \
                    Caps Lock → F18 is in place
                    """)
                system.turnCapsLockOff()
                return (.installed, nil)
            }
            Log.input.notice("""
                HyperkeyRemapper: writing Caps Lock → F18 did not finish (\(failure.message, privacy: .public)); \
                counting it as skey's entry
                """)
            system.turnCapsLockOff()
            return (.writtenUnverified, failure.message)
        }
        // hidutil exits 0 even when the event system ignores the value; check that it is there now.
        switch system.readMapping() {
        case .success(let entries) where entries.contains(HIDKeyMapping.skeyEntry):
            break
        case .success:
            return failed("install", .notApplied)
        case .failure(let failure):
            Log.input.notice("""
                HyperkeyRemapper: Caps Lock → F18 written, but reading it back failed: \(failure.message, privacy: .public)
                """)
            system.turnCapsLockOff()
            return (.writtenUnverified, failure.message)
        }
        if wanted != current {
            Log.input.info("HyperkeyRemapper: Caps Lock → F18 installed (\(wanted.count, privacy: .public) entries)")
        } else {
            Log.input.debug("HyperkeyRemapper: Caps Lock → F18 re-applied")
        }
        system.turnCapsLockOff()
        return (.installed, nil)
    }

    static func uninstall(using system: System) -> (removed: Bool, failure: String?) {
        let current: [HIDKeyMappingEntry]
        switch system.readMapping() {
        case .success(let entries): current = entries
        case .failure(let failure): return (false, failed("uninstall", failure).failure)
        }
        let wanted = HIDKeyMapping.removingSkeyEntry(from: current)
        guard wanted != current else { return (true, nil) }
        if let failure = system.writeMapping(wanted) {
            return (false, failed("uninstall", failure).failure)
        }
        Log.input.info("HyperkeyRemapper: Caps Lock → F18 removed (\(wanted.count, privacy: .public) entries left)")
        return (true, nil)
    }

    static func installedState(using system: System) -> Bool? {
        switch system.readMapping() {
        case .success(let entries): return entries.contains(HIDKeyMapping.skeyEntry)
        case .failure: return nil
        }
    }

    /// Why install must not write (a full sentence for the user), or nil: another entry maps Caps Lock (the
    /// event-system-level list first, then a keyboard's own list), or a keyboard has a Modifier Keys remap of Caps
    /// Lock (applied before UserKeyMapping, so skey's entry would never fire).
    static func refusal(mapping: [HIDKeyMappingEntry], keyboards: [Keyboard]) -> String? {
        if let foreign = HIDKeyMapping.foreignCapsLockEntry(in: mapping) {
            return foreignMappingRefusal(keyboard: nil, destination: foreign.destination)
        }
        for keyboard in keyboards {
            if let pair = HIDKeyMapping.capsLockModifierRemap(in: keyboard.modifierPairs) {
                let on = keyboard.name.map { " for \($0)" } ?? ""
                return "Caps Lock is set to \(HIDKeyMapping.usageName(pair.destination)) in System Settings → Keyboard → "
                    + "Keyboard Shortcuts → Modifier Keys\(on). Set it back to Caps Lock to use it as the Hyperkey."
            }
            if let own = keyboard.userKeyMapping, let foreign = HIDKeyMapping.foreignCapsLockEntry(in: own) {
                return foreignMappingRefusal(keyboard: keyboard.name ?? "a keyboard", destination: foreign.destination)
            }
        }
        return nil
    }

    /// Things worth a log line that do not stop the install: a Karabiner virtual keyboard (Karabiner may take Caps
    /// Lock first; its own Hyper is the better choice there), and a keyboard with its own UserKeyMapping that differs
    /// from the event-system-level list (setting the system-level list replaces it).
    static func notes(mapping: [HIDKeyMappingEntry], keyboards: [Keyboard]) -> [String] {
        var notes: [String] = []
        if let karabiner = keyboards.first(where: \.isKarabiner) {
            notes.append("a Karabiner virtual keyboard is present (\(karabiner.name ?? "?")); Karabiner may handle "
                         + "Caps Lock before the Hyperkey mapping applies")
        }
        let systemList = HIDKeyMapping.removingSkeyEntry(from: mapping)
        for keyboard in keyboards {
            guard let own = keyboard.userKeyMapping else { continue }
            let ownList = HIDKeyMapping.removingSkeyEntry(from: own)
            if !ownList.isEmpty, ownList != systemList {
                notes.append("\(keyboard.name ?? "a keyboard") has its own key mapping (\(ownList.count) entries); "
                             + "setting the system-wide mapping may replace it")
            }
        }
        return notes
    }

    private static func foreignMappingRefusal(keyboard: String?, destination: UInt64) -> String {
        let key = keyboard.map { "Caps Lock on \($0)" } ?? "Caps Lock"
        return "\(key) is already mapped to \(HIDKeyMapping.usageName(destination)) by another key mapping "
            + "(hidutil UserKeyMapping). skey leaves it as it is: remove that mapping to use Caps Lock as the Hyperkey."
    }

    /// Logs and returns `failure` as an install result.
    private static func failed(_ operation: String, _ failure: Failure) -> (result: InstallResult, failure: String) {
        Log.input.error("HyperkeyRemapper: \(operation, privacy: .public) failed: \(failure.message, privacy: .public)")
        return (.failed(failure.message), failure.message)
    }

    // MARK: - State

    /// Serializes install, uninstall and installedState (each runs hidutil and IOKit calls).
    private static let operationLock = NSLock()
    /// Guards `storedFailure` (held briefly, never across a tool run).
    private static let failureLock = NSLock()
    private static var storedFailure: String?
    /// Notes already logged (guarded by `operationLock`), so a repeated install does not log them again.
    private static var loggedNotes = Set<String>()

    private static func setFailure(_ failure: String?) {
        failureLock.lock()
        storedFailure = failure
        failureLock.unlock()
    }

    private static func logOnce(_ note: String) {
        guard loggedNotes.insert(note).inserted else { return }
        Log.input.notice("HyperkeyRemapper: \(note, privacy: .public)")
    }

    // MARK: - Reading and writing the mapping

    /// Why reading or writing the mapping failed.
    enum Failure: Error, Equatable {
        /// The tool could not be started.
        case toolUnavailable(String)
        /// The tool did not finish within `toolTimeout` and was stopped.
        case timedOut
        /// Non-zero exit status, with what the tool printed on stderr; status -1: it was ended by a signal.
        case toolFailed(status: Int32, message: String)
        /// `--get` printed something `HIDKeyMapping.parse` does not understand.
        case unreadable(String)
        /// `--set` succeeded but the entry is not in the property afterwards.
        case notApplied

        var message: String {
            switch self {
            case .toolUnavailable(let reason):
                return reason
            case .timedOut:
                return "hidutil did not finish within \(Int(toolTimeout)) s"
            case .toolFailed(let status, let message):
                return message.isEmpty ? "hidutil exited with status \(status)"
                                       : "hidutil exited with status \(status): \(message)"
            case .unreadable(let output):
                return "unexpected hidutil output: \(output.prefix(120))"
            case .notApplied:
                return "the system did not accept the key mapping"
            }
        }

        /// A `--set` that failed this way may still have changed the mapping: the tool was stopped (time limit) or
        /// ended by a signal before it could report.
        var mayHaveWritten: Bool {
            switch self {
            case .timedOut: return true
            case .toolFailed(let status, _): return status == -1
            case .toolUnavailable, .unreadable, .notApplied: return false
            }
        }
    }

    static let toolPath = "/usr/bin/hidutil"
    /// Upper bound for one hidutil run (normally ~10 ms).
    static let toolTimeout: TimeInterval = 3

    /// The HID event system client for reads, created once (`IOHIDEventSystemClientCreateSimpleClient`; no Input
    /// Monitoring needed). Used under `operationLock` only.
    private static let eventSystem = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)

    /// The event-system-level UserKeyMapping: the event system client's value when it is a list skey understands
    /// that holds skey's entry (no tool run: the common read while the Hyperkey is on), otherwise
    /// `hidutil property --get`. hidutil decides every "absent" answer: the client reads an unset property as nil,
    /// which alone does not prove the list is empty, and an absent entry makes the caller write or forget ownership.
    static func readMapping() -> Result<[HIDKeyMappingEntry], Failure> {
        if let value = IOHIDEventSystemClientCopyProperty(eventSystem, HIDKeyMapping.propertyKey as CFString),
           let entries = HIDKeyMapping.entries(fromProperty: value), entries.contains(HIDKeyMapping.skeyEntry) {
            return .success(entries)
        }
        return readMappingWithTool()
    }

    /// `hidutil property --get UserKeyMapping`, parsed.
    static func readMappingWithTool() -> Result<[HIDKeyMappingEntry], Failure> {
        let result = runTool(["property", "--get", HIDKeyMapping.propertyKey])
        if let failure = result.failure { return .failure(failure) }
        guard let entries = HIDKeyMapping.parse(hidutilOutput: result.output) else {
            return .failure(.unreadable(result.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return .success(entries)
    }

    static func writeMapping(_ entries: [HIDKeyMappingEntry]) -> Failure? {
        runTool(["property", "--set", HIDKeyMapping.setArgument(entries)]).failure
    }

    /// The keyboard services and their Modifier Keys pairs, read-only.
    enum KeyboardServices {
        static let modifierPairsKey = "HIDKeyboardModifierMappingPairs"

        /// Every service that conforms to Generic Desktop / Keyboard (page 1, usage 6); nil when the services could
        /// not be listed.
        static func current() -> [Keyboard]? {
            guard let services = IOHIDEventSystemClientCopyServices(eventSystem) as? [IOHIDServiceClient] else {
                return nil
            }
            let preferences = modifierMappingPreferences()
            return services.compactMap { service -> Keyboard? in
                guard IOHIDServiceClientConformsTo(service, 1, 6) != 0 else { return nil }
                func property(_ key: String) -> AnyObject? {
                    IOHIDServiceClientCopyProperty(service, key as CFString)
                }
                var pairs = property(modifierPairsKey).map(HIDKeyMapping.pairs(fromProperty:)) ?? []
                if let vendor = (property("VendorID") as? NSNumber)?.intValue,
                   let product = (property("ProductID") as? NSNumber)?.intValue {
                    let prefix = HIDKeyMapping.modifierMappingPreferencePrefix(vendorID: vendor, productID: product)
                    for (key, value) in preferences where key.hasPrefix(prefix) {
                        pairs += value
                    }
                }
                let ownMapping = property(HIDKeyMapping.propertyKey).flatMap(HIDKeyMapping.entries(fromProperty:))
                return Keyboard(name: property("Product") as? String, modifierPairs: pairs, userKeyMapping: ownMapping)
            }
        }

        /// System Settings' Modifier Keys pairs per preference key (global domain, current host), read-only.
        static func modifierMappingPreferences() -> [String: [HIDKeyMappingEntry]] {
            let domain = kCFPreferencesAnyApplication
            let user = kCFPreferencesCurrentUser
            let host = kCFPreferencesCurrentHost
            guard let keys = CFPreferencesCopyKeyList(domain, user, host) as? [String] else { return [:] }
            var result: [String: [HIDKeyMappingEntry]] = [:]
            for key in keys where key.hasPrefix(HIDKeyMapping.modifierMappingPreferenceKeyPrefix) {
                guard let value = CFPreferencesCopyValue(key as CFString, domain, user, host) else { continue }
                result[key] = HIDKeyMapping.pairs(fromProperty: value)
            }
            return result
        }
    }

    // MARK: - hidutil

    struct ToolResult {
        var output = ""
        var failure: Failure?
    }

    /// Runs hidutil with `arguments`, collecting stdout and stderr; kills it after `toolTimeout`.
    static func runTool(_ arguments: [String]) -> ToolResult {
        guard FileManager.default.isExecutableFile(atPath: toolPath) else {
            return ToolResult(failure: .toolUnavailable("\(toolPath) not found"))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: toolPath)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return ToolResult(failure: .toolUnavailable("could not run hidutil: \(error.localizedDescription)"))
        }
        // Drain both pipes while waiting, so a large output cannot fill a pipe and block the tool.
        let outReader = PipeReader(stdout.fileHandleForReading)
        let errReader = PipeReader(stderr.fileHandleForReading)
        if finished.wait(timeout: .now() + toolTimeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 0.5)
            return ToolResult(failure: .timedOut)
        }
        let output = outReader.finish()
        let errors = errReader.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let status = process.terminationReason == .exit ? process.terminationStatus : -1
            return ToolResult(output: output, failure: .toolFailed(status: status, message: String(errors.prefix(200))))
        }
        return ToolResult(output: output)
    }

    /// Reads a pipe to its end on a background queue.
    private final class PipeReader: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var data = Data()

        init(_ handle: FileHandle) {
            DispatchQueue.global(qos: .userInitiated).async {
                self.data = handle.readDataToEndOfFile()
                self.done.signal()
            }
        }

        /// Waits briefly for the end of the stream (the tool has exited, so it comes at once).
        func finish() -> String {
            guard done.wait(timeout: .now() + 1) == .success else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
    }
}

/// Caps Lock's lock state (the one the key toggles and the LED shows), through the IOHIDSystem parameter
/// connection.
enum CapsLockState {
    /// Turns the lock off when it is on (installing the remap leaves it as it was, with no key left to change it).
    static func turnOffIfOn() {
        let result: kern_return_t? = withConnection { connect in
            var state = false
            let read = IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &state)
            guard read == KERN_SUCCESS else { return read }
            guard state else { return KERN_SUCCESS }
            Log.input.info("HyperkeyRemapper: Caps Lock was on; turning it off")
            return IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), false)
        }
        if let result, result != KERN_SUCCESS {
            Log.input.error("HyperkeyRemapper: could not reset the Caps Lock state (\(result, privacy: .public))")
        }
    }

    private static func withConnection<T>(_ body: (io_connect_t) -> T) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = IO_OBJECT_NULL
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else {
            return nil
        }
        defer { IOServiceClose(connect) }
        return body(connect)
    }
}

/// Calls back when a keyboard is connected (IOKit `IOServiceAddMatchingNotification`, `kIOFirstMatchNotification`,
/// `IOHIDEventService` with PrimaryUsagePage 1 / PrimaryUsage 6; no Input Monitoring needed), so the Hyperkey remap
/// can be re-applied: docs/ARCHITECTURE.md, "Hyperkey". Keyboards already present when `start` runs do not call
/// back. Several arrivals within 0.5 s call back once. Main thread API; the callback runs on the main queue.
public final class KeyboardConnectionObserver {
    /// Time from the first of several arrivals to the callback; arrivals in between share it.
    let debounce: TimeInterval
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = IO_OBJECT_NULL
    private var onConnect: (() -> Void)?
    private var pending: DispatchWorkItem?

    public convenience init() {
        self.init(debounce: 0.5)
    }

    /// For tests: a shorter debounce.
    init(debounce: TimeInterval) {
        self.debounce = debounce
    }

    deinit {
        stop()
    }

    /// Starts observing; replaces an earlier callback.
    public func start(_ onConnect: @escaping () -> Void) {
        self.onConnect = onConnect
        guard port == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            Log.input.error("KeyboardConnectionObserver: could not create a notification port")
            return
        }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        guard let service = IOServiceMatching("IOHIDEventService") else {
            IONotificationPortDestroy(port)
            Log.input.error("KeyboardConnectionObserver: could not create the matching dictionary")
            return
        }
        let matching = service as NSMutableDictionary
        matching["PrimaryUsagePage"] = 1 // Generic Desktop
        matching["PrimaryUsage"] = 6     // Keyboard
        var iterator: io_iterator_t = IO_OBJECT_NULL
        let result = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching,
                                                      keyboardConnectionCallback,
                                                      Unmanaged.passUnretained(self).toOpaque(), &iterator)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            Log.input.error("KeyboardConnectionObserver: IOServiceAddMatchingNotification failed (\(result, privacy: .public))")
            return
        }
        self.port = port
        self.iterator = iterator
        // Draining the iterator arms the notification; the keyboards it lists now are not arrivals.
        let present = Self.drain(iterator)
        Log.input.debug("KeyboardConnectionObserver: started (\(present, privacy: .public) keyboards present)")
    }

    /// Stops observing (no callback after this returns).
    public func stop() {
        pending?.cancel()
        pending = nil
        onConnect = nil
        if iterator != IO_OBJECT_NULL {
            IOObjectRelease(iterator)
            iterator = IO_OBJECT_NULL
        }
        if let port {
            IONotificationPortDestroy(port)
            self.port = nil
        }
    }

    /// The notification fired: drain (and so re-arm) the iterator, then report.
    fileprivate func servicesMatched(_ iterator: io_iterator_t) {
        let count = Self.drain(iterator)
        Log.input.debug("KeyboardConnectionObserver: \(count, privacy: .public) keyboards connected")
        keyboardsConnected(count)
    }

    /// `count` keyboards arrived: schedules the callback `debounce` after the first arrival, unless one is already
    /// scheduled. Nothing while stopped.
    func keyboardsConnected(_ count: Int) {
        guard count > 0, onConnect != nil, pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.onConnect?()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    /// Releases every service the iterator holds; returns how many there were.
    private static func drain(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while true {
            let service = IOIteratorNext(iterator)
            guard service != IO_OBJECT_NULL else { break }
            IOObjectRelease(service)
            count += 1
        }
        return count
    }
}

/// C callback for `KeyboardConnectionObserver` (main queue). The observer comes in through `refcon`
/// (passUnretained: it destroys the port in `stop()` / `deinit`, before it can dangle).
private func keyboardConnectionCallback(refcon: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    guard let refcon else { return }
    Unmanaged<KeyboardConnectionObserver>.fromOpaque(refcon).takeUnretainedValue().servicesMatched(iterator)
}
