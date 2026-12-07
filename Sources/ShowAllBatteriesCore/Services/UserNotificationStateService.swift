import AppKit
import CoreGraphics
import Foundation

/// Detects fullscreen apps/games, screen lock, and macOS Focus / Do Not Disturb
/// so low-battery and full-charge notices are politely deferred without interrupting the user.
public enum UserNotificationStateService {
    public static func shouldSuppressNotifications() -> Bool {
        if isScreenLockedOrOffConsole() {
            return true
        }
        if isFrontmostAppFullscreen() {
            return true
        }
        if isFocusOrDoNotDisturbActive() {
            return true
        }
        return false
    }

    public static func isScreenLockedOrOffConsole() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool, locked {
            return true
        }
        if let onConsole = dict["kCGSSessionOnConsoleKey"] as? Bool, !onConsole {
            return true
        }
        return false
    }

    public static func isFrontmostAppFullscreen() -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        let frontPid = frontApp.processIdentifier
        let bundleId = frontApp.bundleIdentifier ?? ""
        if bundleId == "com.apple.finder" || bundleId == "com.apple.dock" || bundleId == "com.apple.loginwindow" {
            return false
        }
        if bundleId == "com.apple.ScreenSaver.Engine" {
            return true
        }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }

        for info in windowList {
            guard let ownerPid = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPid == frontPid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let x = boundsDict["X"] as? Double,
                  let y = boundsDict["Y"] as? Double,
                  let w = boundsDict["Width"] as? Double,
                  let h = boundsDict["Height"] as? Double else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha <= 0.01 { continue }

            for screen in screens {
                let sf = screen.frame
                // Fullscreen space covers the entire display width & height (including menu bar area)
                if abs(w - Double(sf.width)) <= 2.0 && abs(h - Double(sf.height)) <= 2.0 && abs(x - Double(sf.origin.x)) <= 2.0 {
                    // Confirm y is near screen top (CG coordinates are top-down)
                    if y <= Double(sf.height) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Best-effort read of macOS Focus assertions JSON without triggering any TCC prompt.
    public static func isFocusOrDoNotDisturbActive() -> Bool {
        let assertionsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
        guard FileManager.default.isReadableFile(atPath: assertionsURL.path),
              let data = try? Data(contentsOf: assertionsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return false
        }

        for entry in entries {
            if let records = entry["storeAssertionRecords"] as? [[String: Any]], !records.isEmpty {
                return true
            }
        }
        return false
    }
}
