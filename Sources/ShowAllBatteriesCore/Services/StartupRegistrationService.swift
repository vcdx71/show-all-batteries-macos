import Foundation
import ServiceManagement

/// Manages "Start at Login" using macOS's native `SMAppService.mainApp` API.
public enum StartupRegistrationService {
    public static var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    public static func isEnabled() -> Bool {
        guard isRunningFromAppBundle else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    public static func setEnabled(_ enable: Bool) -> (ok: Bool, message: String) {
        guard isRunningFromAppBundle else {
            return (false, "Install ShowAllBatteries.app in /Applications to enable Launch at Login")
        }
        do {
            if enable {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
                return (true, "Launch at Login enabled")
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
                return (true, "Launch at Login disabled")
            }
        } catch {
            return (false, "Could not update Login Items: \(error.localizedDescription)")
        }
    }
}
