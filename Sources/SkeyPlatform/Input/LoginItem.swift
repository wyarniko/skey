import Foundation
import ServiceManagement

/// Launch at login via SMAppService.mainApp (macOS 13+). Only works when running from an .app bundle.
public enum LoginItem {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// True when the app is registered but the user still has to allow it in
    /// System Settings → General → Login Items.
    public static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    public static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            guard service.status != .enabled else { return }
            try service.register()
        } else {
            switch service.status {
            case .enabled, .requiresApproval:
                try service.unregister()
            default:
                // .notRegistered / .notFound: nothing to remove (unregister would throw).
                return
            }
        }
    }
}
