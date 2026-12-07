import Foundation

public enum AppPaths {
    public static let appFolderName = "ShowAllBatteries"

    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(appFolderName, isDirectory: true)
    }

    public static var settingsFileURL: URL {
        applicationSupportDirectory.appendingPathComponent("settings.json")
    }

    public static var historyFileURL: URL {
        applicationSupportDirectory.appendingPathComponent("battery_history.json")
    }

    public static var deviceIdentitiesFileURL: URL {
        applicationSupportDirectory.appendingPathComponent("device_identities.json")
    }

    public static var iconCacheDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("icon_cache", isDirectory: true)
    }

    public static func ensureDirectoryExists(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public static func atomicWrite(_ data: Data, to destination: URL) throws {
        ensureDirectoryExists(destination.deletingLastPathComponent())
        let tmp = destination.appendingPathExtension("tmp.\(UUID().uuidString.prefix(8))")
        try data.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: destination)
        }
    }
}

public enum AppResources {
    private static let spmBundleName = "ShowAllBatteries_ShowAllBatteriesCore.bundle"

    private final class BundleToken {}

    /// Safely resolves the core resource bundle both in SwiftPM (`swift run` / `swift test`)
    /// and inside a standalone macOS `.app` bundle (`Contents/Resources/`).
    public static let resourceBundle: Bundle? = {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(spmBundleName),
            Bundle.main.bundleURL.appendingPathComponent(spmBundleName),
            Bundle(for: BundleToken.self).resourceURL?.appendingPathComponent(spmBundleName),
            Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent().appendingPathComponent(spmBundleName),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(spmBundleName)
        ]

        for candidate in candidates {
            if let url = candidate, fm.fileExists(atPath: url.path), let b = Bundle(url: url) {
                return b
            }
        }

        if let directResources = Bundle.main.resourceURL,
           fm.fileExists(atPath: directResources.appendingPathComponent("Devices").path) {
            return Bundle.main
        }

        return Bundle.module
    }()

    public static func appIconURL() -> URL? {
        resourceBundle?.url(forResource: "app_icon", withExtension: "png")
    }

    public static func deviceImageURL(filename: String) -> URL? {
        let name = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension.isEmpty ? "png" : (filename as NSString).pathExtension
        if let url = resourceBundle?.url(forResource: name, withExtension: ext, subdirectory: "Devices") {
            return url
        }
        return resourceBundle?.resourceURL?.appendingPathComponent("Devices/\(name).\(ext)")
            .takeIfExists()
    }
}

private extension URL {
    func takeIfExists() -> URL? {
        FileManager.default.fileExists(atPath: path) ? self : nil
    }
}
