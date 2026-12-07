import Foundation

/// Loads and persists `AppSettings` as lightweight JSON under
/// ~/Library/Application Support/ShowAllBatteries/settings.json.
/// Never throws on missing or malformed config files.
public final class SettingsService: Sendable {
    public let settingsFileURL: URL

    public init(customFileURL: URL? = nil) {
        self.settingsFileURL = customFileURL ?? AppPaths.settingsFileURL
    }

    public func load() -> AppSettings {
        guard FileManager.default.fileExists(atPath: settingsFileURL.path) else {
            return AppSettings.createDefaults()
        }
        do {
            let data = try Data(contentsOf: settingsFileURL)
            let decoder = JSONDecoder()
            let loaded = try decoder.decode(AppSettings.self, from: data)
            return loaded.normalized()
        } catch {
            return AppSettings.createDefaults()
        }
    }

    @discardableResult
    public func save(_ settings: AppSettings) -> Bool {
        let normalized = settings.normalized()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(normalized)
            try AppPaths.atomicWrite(data, to: settingsFileURL)
            return true
        } catch {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(normalized)
                AppPaths.ensureDirectoryExists(settingsFileURL.deletingLastPathComponent())
                try data.write(to: settingsFileURL)
                return true
            } catch {
                return false
            }
        }
    }
}
