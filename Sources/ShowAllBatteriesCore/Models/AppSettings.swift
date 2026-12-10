import Foundation

/// Persisted user preferences for Show All Batteries.
/// Stored as JSON in ~/Library/Application Support/ShowAllBatteries/settings.json.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let defaultGentleThresholdPercent = 25
    public static let defaultCriticalThresholdPercent = 10
    public static let defaultGentleCooldownMinutes = 60
    public static let defaultCriticalCooldownMinutes = 15
    public static let defaultFullChargeTargetPercent = 100
    public static let maxDeviceAliasLength = 48

    public static let trayStyleRetroCells = "RetroCells"
    public static let trayStyleFluentSpectrum = "FluentSpectrum"
    public static let trayStyleMonochromeCells = "MonochromeCells"
    public static let trayStyleClassicRainbow = "ClassicRainbow"

    public static let stripPlacementBelowMenuBar = "BelowMenuBar"
    public static let stripClickToggleFlyout = "ToggleFlyout"
    public static let stripClickOpenDashboard = "OpenDashboard"

    public var startAtLogin: Bool
    public var dynamicTrayIconEnabled: Bool
    public var trayIconStyle: String
    public var includeMacBattery: Bool
    public var excludeMacBatteryFromTrayIcon: Bool
    public var showSleepingDongleDevices: Bool
    public var showInactiveBluetoothDevices: Bool
    public var showRecentlyInactiveDevices: Bool

    /// Optional user-defined display aliases keyed by canonical device key.
    /// Underlying hardware names remain unchanged for matching, icons, and history.
    public var customDeviceAliases: [String: String]

    /// Glanceable floating inline battery percentage strip docked below the macOS menu bar.
    public var inlineBatteryStripEnabled: Bool
    public var inlineStripPlacement: String
    public var inlineStripClickAction: String
    public var inlineStripAutoHideInFullscreen: Bool
    /// Saved horizontal offset in points from the right edge of the menu-bar screen (`nil` = default right-aligned).
    public var inlineStripRightOffsetDip: Double?

    public var lowBatteryNoticesEnabled: Bool
    public var gentleThresholdPercent: Int
    public var criticalThresholdPercent: Int
    public var gentleCooldownMinutes: Int
    public var criticalCooldownMinutes: Int
    public var playCriticalAlertSound: Bool

    public var fullChargeNoticesEnabled: Bool
    public var fullChargeTargetPercent: Int
    public var suppressAlertsInFullscreen: Bool

    /// Canonical device keys for which the user has already dismissed or handled the
    /// "newly detected device has duplicate companion app alerts" banner.
    public var dismissedCompanionBannerDeviceKeys: [String]

    /// Companion alert source IDs marked silenced/handled by the user on macOS.
    public var mutedCompanionSourceIds: [String]

    /// App visual theme preference: "System" (default), "Dark", or "Light".
    public var themeMode: String

    public var resolvedThemeMode: ThemeMode {
        get { ThemeMode.parse(themeMode) }
        set { themeMode = newValue.rawValue }
    }

    public init(
        startAtLogin: Bool = false,
        dynamicTrayIconEnabled: Bool = true,
        trayIconStyle: String = trayStyleRetroCells,
        includeMacBattery: Bool = false,
        excludeMacBatteryFromTrayIcon: Bool = false,
        showSleepingDongleDevices: Bool = true,
        showInactiveBluetoothDevices: Bool = false,
        showRecentlyInactiveDevices: Bool = false,
        customDeviceAliases: [String: String] = [:],
        inlineBatteryStripEnabled: Bool = false,
        inlineStripPlacement: String = stripPlacementBelowMenuBar,
        inlineStripClickAction: String = stripClickToggleFlyout,
        inlineStripAutoHideInFullscreen: Bool = true,
        inlineStripRightOffsetDip: Double? = nil,
        lowBatteryNoticesEnabled: Bool = true,
        gentleThresholdPercent: Int = defaultGentleThresholdPercent,
        criticalThresholdPercent: Int = defaultCriticalThresholdPercent,
        gentleCooldownMinutes: Int = defaultGentleCooldownMinutes,
        criticalCooldownMinutes: Int = defaultCriticalCooldownMinutes,
        playCriticalAlertSound: Bool = true,
        fullChargeNoticesEnabled: Bool = true,
        fullChargeTargetPercent: Int = defaultFullChargeTargetPercent,
        suppressAlertsInFullscreen: Bool = true,
        dismissedCompanionBannerDeviceKeys: [String] = [],
        mutedCompanionSourceIds: [String] = [],
        themeMode: String = ThemeMode.system.rawValue
    ) {
        self.startAtLogin = startAtLogin
        self.dynamicTrayIconEnabled = dynamicTrayIconEnabled
        self.trayIconStyle = trayIconStyle
        self.includeMacBattery = includeMacBattery
        self.excludeMacBatteryFromTrayIcon = excludeMacBatteryFromTrayIcon
        self.showSleepingDongleDevices = showSleepingDongleDevices
        self.showInactiveBluetoothDevices = showInactiveBluetoothDevices
        self.showRecentlyInactiveDevices = showRecentlyInactiveDevices
        self.customDeviceAliases = customDeviceAliases
        self.inlineBatteryStripEnabled = inlineBatteryStripEnabled
        self.inlineStripPlacement = inlineStripPlacement
        self.inlineStripClickAction = inlineStripClickAction
        self.inlineStripAutoHideInFullscreen = inlineStripAutoHideInFullscreen
        self.inlineStripRightOffsetDip = inlineStripRightOffsetDip
        self.lowBatteryNoticesEnabled = lowBatteryNoticesEnabled
        self.gentleThresholdPercent = gentleThresholdPercent
        self.criticalThresholdPercent = criticalThresholdPercent
        self.gentleCooldownMinutes = gentleCooldownMinutes
        self.criticalCooldownMinutes = criticalCooldownMinutes
        self.playCriticalAlertSound = playCriticalAlertSound
        self.fullChargeNoticesEnabled = fullChargeNoticesEnabled
        self.fullChargeTargetPercent = fullChargeTargetPercent
        self.suppressAlertsInFullscreen = suppressAlertsInFullscreen
        self.dismissedCompanionBannerDeviceKeys = dismissedCompanionBannerDeviceKeys
        self.mutedCompanionSourceIds = mutedCompanionSourceIds
        self.themeMode = themeMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings.createDefaults()
        startAtLogin = try c.decodeIfPresent(Bool.self, forKey: .startAtLogin)
            ?? c.decodeIfPresent(Bool.self, forKey: .startWithWindowsLegacy)
            ?? defaults.startAtLogin
        dynamicTrayIconEnabled = try c.decodeIfPresent(Bool.self, forKey: .dynamicTrayIconEnabled) ?? defaults.dynamicTrayIconEnabled
        trayIconStyle = try c.decodeIfPresent(String.self, forKey: .trayIconStyle) ?? defaults.trayIconStyle
        includeMacBattery = try c.decodeIfPresent(Bool.self, forKey: .includeMacBattery) ?? defaults.includeMacBattery
        excludeMacBatteryFromTrayIcon = try c.decodeIfPresent(Bool.self, forKey: .excludeMacBatteryFromTrayIcon) ?? defaults.excludeMacBatteryFromTrayIcon
        showSleepingDongleDevices = try c.decodeIfPresent(Bool.self, forKey: .showSleepingDongleDevices) ?? defaults.showSleepingDongleDevices
        showInactiveBluetoothDevices = try c.decodeIfPresent(Bool.self, forKey: .showInactiveBluetoothDevices) ?? defaults.showInactiveBluetoothDevices
        showRecentlyInactiveDevices = try c.decodeIfPresent(Bool.self, forKey: .showRecentlyInactiveDevices) ?? defaults.showRecentlyInactiveDevices
        customDeviceAliases = try c.decodeIfPresent([String: String].self, forKey: .customDeviceAliases) ?? [:]
        inlineBatteryStripEnabled = try c.decodeIfPresent(Bool.self, forKey: .inlineBatteryStripEnabled) ?? defaults.inlineBatteryStripEnabled
        inlineStripPlacement = try c.decodeIfPresent(String.self, forKey: .inlineStripPlacement) ?? defaults.inlineStripPlacement
        inlineStripClickAction = try c.decodeIfPresent(String.self, forKey: .inlineStripClickAction) ?? defaults.inlineStripClickAction
        inlineStripAutoHideInFullscreen = try c.decodeIfPresent(Bool.self, forKey: .inlineStripAutoHideInFullscreen) ?? defaults.inlineStripAutoHideInFullscreen
        inlineStripRightOffsetDip = try c.decodeIfPresent(Double.self, forKey: .inlineStripRightOffsetDip)
        lowBatteryNoticesEnabled = try c.decodeIfPresent(Bool.self, forKey: .lowBatteryNoticesEnabled) ?? defaults.lowBatteryNoticesEnabled
        gentleThresholdPercent = try c.decodeIfPresent(Int.self, forKey: .gentleThresholdPercent) ?? defaults.gentleThresholdPercent
        criticalThresholdPercent = try c.decodeIfPresent(Int.self, forKey: .criticalThresholdPercent) ?? defaults.criticalThresholdPercent
        gentleCooldownMinutes = try c.decodeIfPresent(Int.self, forKey: .gentleCooldownMinutes) ?? defaults.gentleCooldownMinutes
        criticalCooldownMinutes = try c.decodeIfPresent(Int.self, forKey: .criticalCooldownMinutes) ?? defaults.criticalCooldownMinutes
        playCriticalAlertSound = try c.decodeIfPresent(Bool.self, forKey: .playCriticalAlertSound) ?? defaults.playCriticalAlertSound
        fullChargeNoticesEnabled = try c.decodeIfPresent(Bool.self, forKey: .fullChargeNoticesEnabled) ?? defaults.fullChargeNoticesEnabled
        fullChargeTargetPercent = try c.decodeIfPresent(Int.self, forKey: .fullChargeTargetPercent) ?? defaults.fullChargeTargetPercent
        suppressAlertsInFullscreen = try c.decodeIfPresent(Bool.self, forKey: .suppressAlertsInFullscreen) ?? defaults.suppressAlertsInFullscreen
        dismissedCompanionBannerDeviceKeys = try c.decodeIfPresent([String].self, forKey: .dismissedCompanionBannerDeviceKeys) ?? []
        mutedCompanionSourceIds = try c.decodeIfPresent([String].self, forKey: .mutedCompanionSourceIds) ?? []
        themeMode = try c.decodeIfPresent(String.self, forKey: .themeMode) ?? defaults.themeMode
        normalize()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startAtLogin, forKey: .startAtLogin)
        try c.encode(dynamicTrayIconEnabled, forKey: .dynamicTrayIconEnabled)
        try c.encode(trayIconStyle, forKey: .trayIconStyle)
        try c.encode(includeMacBattery, forKey: .includeMacBattery)
        try c.encode(excludeMacBatteryFromTrayIcon, forKey: .excludeMacBatteryFromTrayIcon)
        try c.encode(showSleepingDongleDevices, forKey: .showSleepingDongleDevices)
        try c.encode(showInactiveBluetoothDevices, forKey: .showInactiveBluetoothDevices)
        try c.encode(showRecentlyInactiveDevices, forKey: .showRecentlyInactiveDevices)
        try c.encode(customDeviceAliases, forKey: .customDeviceAliases)
        try c.encode(inlineBatteryStripEnabled, forKey: .inlineBatteryStripEnabled)
        try c.encode(inlineStripPlacement, forKey: .inlineStripPlacement)
        try c.encode(inlineStripClickAction, forKey: .inlineStripClickAction)
        try c.encode(inlineStripAutoHideInFullscreen, forKey: .inlineStripAutoHideInFullscreen)
        try c.encodeIfPresent(inlineStripRightOffsetDip, forKey: .inlineStripRightOffsetDip)
        try c.encode(lowBatteryNoticesEnabled, forKey: .lowBatteryNoticesEnabled)
        try c.encode(gentleThresholdPercent, forKey: .gentleThresholdPercent)
        try c.encode(criticalThresholdPercent, forKey: .criticalThresholdPercent)
        try c.encode(gentleCooldownMinutes, forKey: .gentleCooldownMinutes)
        try c.encode(criticalCooldownMinutes, forKey: .criticalCooldownMinutes)
        try c.encode(playCriticalAlertSound, forKey: .playCriticalAlertSound)
        try c.encode(fullChargeNoticesEnabled, forKey: .fullChargeNoticesEnabled)
        try c.encode(fullChargeTargetPercent, forKey: .fullChargeTargetPercent)
        try c.encode(suppressAlertsInFullscreen, forKey: .suppressAlertsInFullscreen)
        try c.encode(dismissedCompanionBannerDeviceKeys, forKey: .dismissedCompanionBannerDeviceKeys)
        try c.encode(mutedCompanionSourceIds, forKey: .mutedCompanionSourceIds)
        try c.encode(themeMode, forKey: .themeMode)
    }

    private enum CodingKeys: String, CodingKey {
        case startAtLogin
        case startWithWindowsLegacy = "startWithWindows"
        case dynamicTrayIconEnabled
        case trayIconStyle
        case includeMacBattery
        case excludeMacBatteryFromTrayIcon
        case showSleepingDongleDevices
        case showInactiveBluetoothDevices
        case showRecentlyInactiveDevices
        case customDeviceAliases
        case inlineBatteryStripEnabled
        case inlineStripPlacement
        case inlineStripClickAction
        case inlineStripAutoHideInFullscreen
        case inlineStripRightOffsetDip
        case lowBatteryNoticesEnabled
        case gentleThresholdPercent
        case criticalThresholdPercent
        case gentleCooldownMinutes
        case criticalCooldownMinutes
        case playCriticalAlertSound
        case fullChargeNoticesEnabled
        case fullChargeTargetPercent
        case suppressAlertsInFullscreen
        case dismissedCompanionBannerDeviceKeys
        case mutedCompanionSourceIds
        case themeMode
    }

    /// Trims whitespace, collapses consecutive spaces/control characters into single spaces,
    /// and clamps to `maxDeviceAliasLength`. Returns `nil` when empty.
    public static func normalizeAlias(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var collapsed = String()
        collapsed.reserveCapacity(min(trimmed.count, maxDeviceAliasLength))
        var previousWasSpace = false

        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                if !previousWasSpace && !collapsed.isEmpty {
                    collapsed.append(" ")
                    previousWasSpace = true
                }
            } else {
                collapsed.unicodeScalars.append(scalar)
                previousWasSpace = false
            }
        }

        let cleaned = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxDeviceAliasLength {
            let prefix = String(cleaned.prefix(maxDeviceAliasLength)).trimmingCharacters(in: .whitespacesAndNewlines)
            return prefix.isEmpty ? nil : prefix
        }
        return cleaned
    }

    public func getDeviceAlias(for canonicalKey: String) -> String? {
        let key = canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let direct = customDeviceAliases[key] {
            return Self.normalizeAlias(direct)
        }
        for (k, v) in customDeviceAliases where k.caseInsensitiveCompare(key) == .orderedSame {
            return Self.normalizeAlias(v)
        }
        return nil
    }

    @discardableResult
    public mutating func setDeviceAlias(_ rawAlias: String?, for canonicalKey: String) -> Bool {
        let key = canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }

        let normalized = Self.normalizeAlias(rawAlias)
        let existingKeys = customDeviceAliases.keys.filter { $0.caseInsensitiveCompare(key) == .orderedSame }
        let existingValue = existingKeys.first.flatMap { customDeviceAliases[$0] }

        if let normalized {
            if existingKeys.count == 1 && existingKeys[0] == key && existingValue == normalized {
                return false
            }
            for k in existingKeys { customDeviceAliases.removeValue(forKey: k) }
            customDeviceAliases[key] = normalized
            return true
        } else {
            if existingKeys.isEmpty {
                return false
            }
            for k in existingKeys { customDeviceAliases.removeValue(forKey: k) }
            return true
        }
    }

    @discardableResult
    public mutating func normalize() -> AppSettings {
        gentleThresholdPercent = min(max(gentleThresholdPercent, 10), 50)
        criticalThresholdPercent = min(max(criticalThresholdPercent, 5), 30)

        if criticalThresholdPercent >= gentleThresholdPercent {
            criticalThresholdPercent = max(5, gentleThresholdPercent - 5)
            if criticalThresholdPercent >= gentleThresholdPercent {
                gentleThresholdPercent = min(50, criticalThresholdPercent + 5)
            }
        }

        gentleCooldownMinutes = min(max(gentleCooldownMinutes, 5), 240)
        criticalCooldownMinutes = min(max(criticalCooldownMinutes, 5), 120)
        fullChargeTargetPercent = min(max(fullChargeTargetPercent, 70), 100)
        if trayIconStyle.caseInsensitiveCompare(Self.trayStyleFluentSpectrum) == .orderedSame {
            trayIconStyle = Self.trayStyleFluentSpectrum
        } else if trayIconStyle.caseInsensitiveCompare(Self.trayStyleMonochromeCells) == .orderedSame {
            trayIconStyle = Self.trayStyleMonochromeCells
        } else if trayIconStyle.caseInsensitiveCompare(Self.trayStyleClassicRainbow) == .orderedSame {
            trayIconStyle = Self.trayStyleClassicRainbow
        } else {
            trayIconStyle = Self.trayStyleRetroCells
        }
        themeMode = ThemeMode.parse(themeMode).rawValue

        var normalizedAliases: [String: String] = [:]
        for (rawKey, rawValue) in customDeviceAliases {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, let alias = Self.normalizeAlias(rawValue) else { continue }
            normalizedAliases[key] = alias
        }
        customDeviceAliases = normalizedAliases

        inlineStripPlacement = Self.stripPlacementBelowMenuBar
        if inlineStripClickAction.caseInsensitiveCompare(Self.stripClickOpenDashboard) == .orderedSame {
            inlineStripClickAction = Self.stripClickOpenDashboard
        } else {
            inlineStripClickAction = Self.stripClickToggleFlyout
        }
        if let offset = inlineStripRightOffsetDip {
            if !offset.isFinite || offset < 0 {
                inlineStripRightOffsetDip = nil
            } else {
                inlineStripRightOffsetDip = min(offset, 8000)
            }
        }
        return self
    }

    public func normalized() -> AppSettings {
        var copy = self
        copy.normalize()
        return copy
    }

    public static func createDefaults() -> AppSettings {
        AppSettings().normalized()
    }
}
