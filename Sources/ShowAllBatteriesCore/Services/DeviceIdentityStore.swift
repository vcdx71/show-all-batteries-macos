import Foundation

/// Persists learned hardware identity details (PID, Logitech extendedModel, Apple BLE color byte, colorway, SKU)
/// per physical device key under ~/Library/Application Support/ShowAllBatteries/device_identities.json.
public final class DeviceIdentityStore: @unchecked Sendable {
    public struct PersistedDeviceIdentity: Codable, Sendable, Equatable {
        public var vendorId: UInt16?
        public var productId: UInt16?
        public var appleBleModelId: UInt16?
        public var appleColorByte: UInt8?
        public var logiExtendedModel: UInt8?
        public var colorName: String?
        public var modelCode: String?
        public var iconVariantKey: String?
        public var lastSeenUtc: Date

        public init(
            vendorId: UInt16? = nil,
            productId: UInt16? = nil,
            appleBleModelId: UInt16? = nil,
            appleColorByte: UInt8? = nil,
            logiExtendedModel: UInt8? = nil,
            colorName: String? = nil,
            modelCode: String? = nil,
            iconVariantKey: String? = nil,
            lastSeenUtc: Date = Date()
        ) {
            self.vendorId = vendorId
            self.productId = productId
            self.appleBleModelId = appleBleModelId
            self.appleColorByte = appleColorByte
            self.logiExtendedModel = logiExtendedModel
            self.colorName = colorName
            self.modelCode = modelCode
            self.iconVariantKey = iconVariantKey
            self.lastSeenUtc = lastSeenUtc
        }
    }

    public static let shared = DeviceIdentityStore()

    private let lock = NSLock()
    private let fileURL: URL
    private let persistToDisk: Bool
    private var entries: [String: PersistedDeviceIdentity] = [:]

    public init(fileURL: URL? = nil, persistToDisk: Bool = true) {
        self.fileURL = fileURL ?? AppPaths.deviceIdentitiesFileURL
        self.persistToDisk = persistToDisk
        if persistToDisk {
            loadFromDisk()
        }
    }

    public func tryGet(_ keys: String?...) -> PersistedDeviceIdentity? {
        tryGet(keys)
    }

    public func tryGet(_ keys: [String?]) -> PersistedDeviceIdentity? {
        lock.lock()
        defer { lock.unlock() }
        for rawKey in keys {
            guard let key = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { continue }
            if let found = entries[key.lowercased()] {
                return found
            }
        }
        return nil
    }

    public func remember(primaryKey: String, update: PersistedDeviceIdentity, secondaryKey: String? = nil) {
        let pKey = primaryKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !pKey.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        var changed = mergeKey(pKey, incoming: update)
        if let sRaw = secondaryKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !sRaw.isEmpty, sRaw != pKey {
            if mergeKey(sRaw, incoming: update) {
                changed = true
            }
        }

        if changed && persistToDisk {
            saveToDiskLocked()
        }
    }

    private func mergeKey(_ key: String, incoming: PersistedDeviceIdentity) -> Bool {
        var existing = entries[key] ?? PersistedDeviceIdentity()
        var changed = false

        if let v = incoming.vendorId, existing.vendorId != v { existing.vendorId = v; changed = true }
        if let v = incoming.productId, existing.productId != v { existing.productId = v; changed = true }
        if let v = incoming.appleBleModelId, existing.appleBleModelId != v { existing.appleBleModelId = v; changed = true }
        if let v = incoming.appleColorByte, existing.appleColorByte != v { existing.appleColorByte = v; changed = true }
        if let v = incoming.logiExtendedModel, existing.logiExtendedModel != v { existing.logiExtendedModel = v; changed = true }
        if let v = incoming.colorName, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, existing.colorName != v {
            existing.colorName = v; changed = true
        }
        if let v = incoming.modelCode, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, existing.modelCode != v {
            existing.modelCode = v; changed = true
        }
        if let v = incoming.iconVariantKey, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, existing.iconVariantKey != v {
            existing.iconVariantKey = v; changed = true
        }

        if changed {
            existing.lastSeenUtc = Date()
            entries[key] = existing
        }
        return changed
    }

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let parsed = try decoder.decode([String: PersistedDeviceIdentity].self, from: data)
            var normalized: [String: PersistedDeviceIdentity] = [:]
            for (k, v) in parsed {
                normalized[k.lowercased()] = v
            }
            entries = normalized
        } catch {
            // Start cleanly if file is unreadable
        }
    }

    private func saveToDiskLocked() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entries)
            try AppPaths.atomicWrite(data, to: fileURL)
        } catch {
            // Non-fatal persistence error
        }
    }
}
