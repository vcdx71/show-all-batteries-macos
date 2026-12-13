import Foundation

/// Loads and persists `AppSettings` as lightweight JSON under
/// ~/Library/Application Support/ShowAllBatteries/settings.json.
/// Never throws on missing or malformed config files.
public final class SettingsService: @unchecked Sendable {
    public let settingsFileURL: URL

    private let stateLock = NSLock()
    private let saveQueue = DispatchQueue(label: "com.vcdx71.ShowAllBatteries.settingsSave", qos: .utility)
    private let saveGroup = DispatchGroup()
    private var pendingSave: AppSettings?
    private var isWorkerScheduled = false

    public init(customFileURL: URL? = nil) {
        self.settingsFileURL = customFileURL ?? AppPaths.settingsFileURL
    }

    public func load() -> AppSettings {
        flush()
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

    /// Enqueues a non-blocking, latest-wins atomic disk write off the caller thread so UI toggles
    /// never stall on filesystem I/O. Call `flush()` on shutdown.
    public func saveAsync(_ settings: AppSettings) {
        let normalized = settings.normalized()
        let shouldStartWorker: Bool = stateLock.withLock {
            pendingSave = normalized
            if isWorkerScheduled {
                return false
            }
            isWorkerScheduled = true
            saveGroup.enter()
            return true
        }
        if shouldStartWorker {
            saveQueue.async {
                defer { self.saveGroup.leave() }
                self.drainSaveQueue()
            }
        }
    }

    /// Waits for any queued background settings save to finish committing atomically to disk.
    public func flush() {
        saveGroup.wait()
    }

    @discardableResult
    public func save(_ settings: AppSettings) -> Bool {
        flush()
        return saveImmediate(settings.normalized())
    }

    private func drainSaveQueue() {
        while true {
            let next: AppSettings? = stateLock.withLock {
                if let pending = pendingSave {
                    pendingSave = nil
                    return pending
                }
                isWorkerScheduled = false
                return nil
            }
            guard let next else { return }
            _ = saveImmediate(next)
        }
    }

    private func saveImmediate(_ normalized: AppSettings) -> Bool {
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
