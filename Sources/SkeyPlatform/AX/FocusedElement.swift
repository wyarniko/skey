import AppKit
import ApplicationServices
import Foundation

/// The system-wide focused UI element.
///
/// The focused application comes from the system-wide AX element (it is answered locally, without messaging
/// an app); every question to the app itself carries the caller's messaging timeout, set on that app's element
/// only. The global timeout (the one set on the system-wide element) is never changed.
public enum FocusedElement {
    /// What has keyboard focus right now (skey-probe `focused`).
    public struct Info: Sendable, Equatable {
        /// The focused application's pid.
        public var pid: pid_t
        /// Role and subrole of the focused element; nil when the app reports no focused element.
        public var role: String?
        public var subrole: String?
        /// The element is a text input (see `isTextInputFocused`).
        public var isTextInput: Bool
        /// The focused window's frame (CG global), nil when unknown.
        public var windowFrame: CGRect?

        public init(pid: pid_t, role: String?, subrole: String?, isTextInput: Bool, windowFrame: CGRect?) {
            self.pid = pid
            self.role = role
            self.subrole = subrole
            self.isTextInput = isTextInput
            self.windowFrame = windowFrame
        }
    }

    /// True when keyboard focus is in a text input (text field, text area, search field, combo box, editable
    /// web content). Bounded by `timeout` (AX messaging timeout, seconds); false when unknown. Any thread.
    public static func isTextInputFocused(timeout: Float = 0.15) -> Bool {
        guard let app = focusedApplication(timeout: timeout), let element = focusedElement(app) else { return false }
        let names = [AXName.role, AXName.subrole, AXName.editableAncestor] as CFArray
        guard let v = AXRead.values(element, names, count: 3, timeout: timeout) else { return false }
        return isTextInput(role: AXRead.string(v[0]), subrole: AXRead.string(v[1]),
                           hasEditableAncestor: AXRead.element(v[2]) != nil)
    }

    /// Frame (CG global) of the frontmost app's focused window, nil when unknown. Any thread.
    public static func focusedWindowFrame(timeout: Float = 0.15) -> CGRect? {
        guard let app = focusedApplication(timeout: timeout) else { return nil }
        return windowFrame(of: app, timeout: timeout)
    }

    /// Focused application, element and window in one go; nil when no application has focus. Any thread.
    public static func info(timeout: Float = 0.15) -> Info? {
        guard let app = focusedApplication(timeout: timeout) else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(app, &pid)
        var role: String?
        var subrole: String?
        var textInput = false
        if let element = focusedElement(app) {
            let names = [AXName.role, AXName.subrole, AXName.editableAncestor] as CFArray
            if let v = AXRead.values(element, names, count: 3, timeout: timeout) {
                role = AXRead.string(v[0])
                subrole = AXRead.string(v[1])
                textInput = isTextInput(role: role, subrole: subrole, hasEditableAncestor: AXRead.element(v[2]) != nil)
            }
        }
        return Info(pid: pid, role: role, subrole: subrole, isTextInput: textInput,
                    windowFrame: windowFrame(of: app, timeout: timeout))
    }

    // MARK: - Rules

    private static let textInputRoles: Set<String> = [AXName.textField, AXName.textArea, AXName.comboBox,
                                                      AXName.searchField]
    private static let textInputSubroles: Set<String> = [AXName.searchField, AXName.secureTextField]

    /// Text fields, text areas, combo boxes, search and secure fields, and anything inside editable web content
    /// (WebKit and Chromium report `AXEditableAncestor` for contenteditable text).
    static func isTextInput(role: String?, subrole: String?, hasEditableAncestor: Bool) -> Bool {
        if let role, textInputRoles.contains(role) { return true }
        if let subrole, textInputSubroles.contains(subrole) { return true }
        return hasEditableAncestor
    }

    // MARK: - Private

    /// The system-wide AXFocusedApplication, else NSWorkspace's frontmost application; its messaging timeout is
    /// set to `timeout`.
    private static func focusedApplication(timeout: Float) -> AXUIElement? {
        var app: AXUIElement?
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), AXName.focusedApplication as CFString, &value)
            == .success {
            app = AXRead.element(value)
        }
        if app == nil, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            app = AXUIElementCreateApplication(pid)
        }
        guard let app else { return nil }
        AXUIElementSetMessagingTimeout(app, max(0.01, timeout))
        return app
    }

    private static func focusedElement(_ app: AXUIElement) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(app, AXName.focusedUIElement as CFString, &value) == .success else {
            return nil
        }
        return AXRead.element(value)
    }

    /// AXFocusedWindow of `app`, else its AXMainWindow.
    private static func windowFrame(of app: AXUIElement, timeout: Float) -> CGRect? {
        let names = [AXName.focusedWindow, AXName.mainWindow] as CFArray
        guard let v = AXRead.values(app, names, count: 2, timeout: timeout),
              let window = AXRead.element(v[0]) ?? AXRead.element(v[1]),
              let f = AXRead.values(window, [AXName.position, AXName.size] as CFArray, count: 2, timeout: timeout)
        else { return nil }
        return AXRead.frame(position: f[0], size: f[1])
    }
}
