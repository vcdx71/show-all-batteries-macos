import Foundation

/// Persisted user preferences for Show All Batteries.
/// Stored as JSON in ~/Library/Application Support/ShowAllBatteries/settings.json.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let defaultGentleThresholdPercent = 25
    public static let defaultCriticalThresholdPercent = 10
    public static let defaultGentleCooldownMinutes = 60
    public static let defaultCriticalCooldownMinutes = 15
    public static let defaultFullChargeTargetPercent = 100

    public static let trayStyleRetroCells = "RetroCells"
    public static let trayStyleFluentSpectrum = "FluentSpectrum"
    public static let trayStyleClassicRainbow = "ClassicRainbow"

    public var startAtLogin: Bool
    public var dynamicTrayIconEnabled: Bool
    public var trayIconStyle: String
    public var includeMacBattery: Bool
    public var excludeMacBatteryFromTrayIcon: Bool
    public var showSleepingDongleDevices: Bool
    public var showInactiveBluetoothDevices: Bool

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
        } else if trayIconStyle.caseInsensitiveCompare(Self.trayStyleClassicRainbow) == .orderedSame {
            trayIconStyle = Self.trayStyleClassicRainbow
        } else {
            trayIconStyle = Self.trayStyleRetroCells
        }
        themeMode = ThemeMode.parse(themeMode).rawValue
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
