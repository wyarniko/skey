import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SkeyCore

/// Private functions the window switcher uses, resolved at run time with `dlsym` (never linked), each nil when
/// the running macOS does not have it. Only frameworks the process has already loaded are searched.
enum PrivateSymbols {
    typealias AXGetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias GetProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias SetFrontProcessWithOptions = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID,
                                                           UInt32) -> CGError
    typealias PostEventRecordTo = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>,
                                                  UnsafeMutablePointer<UInt8>) -> CGError

    /// `_AXUIElementGetWindow` (HIServices): the CGWindowID of an AX window.
    static let axGetWindow: AXGetWindow? = load("_AXUIElementGetWindow", as: AXGetWindow.self)
    /// `GetProcessForPID` (HIServices; unavailable to Swift as a deprecated Carbon call).
    static let getProcessForPID: GetProcessForPID? = load("GetProcessForPID", as: GetProcessForPID.self)
    /// `_SLPSSetFrontProcessWithOptions` (SkyLight).
    static let setFrontProcess: SetFrontProcessWithOptions? =
        load("_SLPSSetFrontProcessWithOptions", as: SetFrontProcessWithOptions.self)
    /// `SLPSPostEventRecordTo` (SkyLight).
    static let postEventRecord: PostEventRecordTo? = load("SLPSPostEventRecordTo", as: PostEventRecordTo.self)

    /// `_SLPSSetFrontProcessWithOptions` mode: the activation counts as user generated.
    static let userGeneratedMode: UInt32 = 0x200

    /// RTLD_DEFAULT: search every image loaded in the process.
    private static let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)
    /// Searched when RTLD_DEFAULT misses a symbol; RTLD_NOLOAD never loads anything new.
    private static let frameworks = [
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
    ]

    static func address(_ name: String) -> UnsafeMutableRawPointer? {
        if let p = dlsym(defaultHandle, name) { return p }
        for path in frameworks {
            guard let handle = dlopen(path, RTLD_LAZY | RTLD_NOLOAD) else { continue }
            defer { dlclose(handle) }
            if let p = dlsym(handle, name) { return p }
        }
        return nil
    }

    private static func load<T>(_ name: String, as type: T.Type) -> T? {
        guard let p = address(name) else {
            Log.ax.info("private symbol \(name, privacy: .public) is missing")
            return nil
        }
        return unsafeBitCast(p, to: type)
    }

    /// The window ID of an AX window, nil when unknown.
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let axGetWindow else { return nil }
        var id: CGWindowID = 0
        guard axGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}
