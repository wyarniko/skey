import AppKit

// `skey --hyperkey-guardian <pid>` is the Hyperkey crash guardian (HyperkeyGuardian): it must run before anything
// touches NSApplication, so it never becomes an app (no LaunchServices check-in, no UI) and takes no instance lock.
switch HyperkeyGuardian.launch(arguments: CommandLine.arguments) {
case .guardian(let parent):
    HyperkeyGuardian.run(parent: parent)
case .invalid(let message):
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(64) // EX_USAGE
case .app:
    break
}

// "skey is running" for skeyctl and the guardian (InstanceLock): held for the life of the process, released by the
// kernel however it ends.
let instanceLock = InstanceLock.acquireShared(at: InstanceLock.instanceURL)

// skey is a menu bar app: no Dock icon, no main window. The delegate is held strongly here because
// NSApplication.delegate is weak.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime((delegate, instanceLock)) {
        app.run()
    }
}
