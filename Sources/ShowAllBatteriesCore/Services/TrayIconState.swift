import Foundation

public enum TrayAlertTier: String, Sendable, Equatable, Hashable {
    case normal
    case low
    case critical
}

public enum TrayIconStyleKind: String, CaseIterable, Sendable, Equatable, Hashable {
    case retroCells = "RetroCells"
    case fluentSpectrum = "FluentSpectrum"
    case monochromeCells = "MonochromeCells"
    case classicRainbow = "ClassicRainbow"

    public static func parse(_ raw: String?) -> TrayIconStyleKind {
        guard let raw else { return .retroCells }
        if raw.caseInsensitiveCompare(AppSettings.trayStyleFluentSpectrum) == .orderedSame {
            return .fluentSpectrum
        }
        if raw.caseInsensitiveCompare(AppSettings.trayStyleMonochromeCells) == .orderedSame {
            return .monochromeCells
        }
        if raw.caseInsensitiveCompare(AppSettings.trayStyleClassicRainbow) == .orderedSame {
            return .classicRainbow
        }
        return .retroCells
    }

    public var displayName: String {
        switch self {
        case .retroCells: "Retro Cells"
        case .fluentSpectrum: "Fluent Spectrum"
        case .monochromeCells: "Monochrome Cells"
        case .classicRainbow: "Classic Rainbow"
        }
    }

    public var subtitle: String {
        switch self {
        case .retroCells: "Slim 4-bar 80s cells"
        case .fluentSpectrum: "Smooth rainbow capsule"
        case .monochromeCells: "Auto Light/Dark · macOS"
        case .classicRainbow: "Original app icon"
        }
    }
}

/// Value-equatable tray icon rendering key quantized into 5% fill buckets
/// so steady-state polling performs zero icon image allocations when unchanged.
public struct TrayIconState: Sendable, Equatable, Hashable {
    public let isStaticDefault: Bool
    public let fillBucket: Int
    public let tier: TrayAlertTier
    public let anyCharging: Bool
    public let style: TrayIconStyleKind
    public let isLightMenuBar: Bool

    public static let staticDefault = TrayIconState(
        isStaticDefault: true,
        fillBucket: 0,
        tier: .normal,
        anyCharging: false,
        style: .retroCells,
        isLightMenuBar: false
    )

    public init(
        isStaticDefault: Bool,
        fillBucket: Int,
        tier: TrayAlertTier,
        anyCharging: Bool,
        style: TrayIconStyleKind = .retroCells,
        isLightMenuBar: Bool = false
    ) {
        self.isStaticDefault = isStaticDefault
        self.fillBucket = fillBucket
        self.tier = tier
        self.anyCharging = anyCharging
        self.style = style
        self.isLightMenuBar = isLightMenuBar
    }

    public static func compute(
        devices: [DeviceInfo],
        dynamicEnabled: Bool,
        gentleThreshold: Int = AppSettings.defaultGentleThresholdPercent,
        criticalThreshold: Int = AppSettings.defaultCriticalThresholdPercent,
        style: TrayIconStyleKind = .retroCells,
        isLightMenuBar: Bool = false,
        excludeMacBattery: Bool = false
    ) -> TrayIconState {
        let staticForStyle = TrayIconState(
            isStaticDefault: true,
            fillBucket: 0,
            tier: .normal,
            anyCharging: false,
            style: style,
            isLightMenuBar: isLightMenuBar
        )
        guard dynamicEnabled else { return staticForStyle }

        var lowestDischarging: Int?
        var lowestAny: Int?
        var anyCharging = false

        for dev in devices where dev.isConnectedOrCharging {
            if excludeMacBattery && dev.connectionType == .builtIn {
                continue
            }
            if dev.isChargingState { anyCharging = true }
            guard let pct = dev.batteryPercent, pct >= 0 else { continue }
            let clamped = min(max(pct, 0), 100)
            if lowestAny == nil || clamped < lowestAny! {
                lowestAny = clamped
            }
            if !dev.isChargingState {
                if lowestDischarging == nil || clamped < lowestDischarging! {
                    lowestDischarging = clamped
                }
            }
        }

        guard let representative = lowestDischarging ?? lowestAny else {
            return staticForStyle
        }

        let tier: TrayAlertTier
        if let lowDis = lowestDischarging {
            if lowDis < criticalThreshold {
                tier = .critical
            } else if lowDis < gentleThreshold {
                tier = .low
            } else {
                tier = .normal
            }
        } else {
            // Charging-only low devices stay Normal
            tier = .normal
        }

        let bucket: Int = if representative <= 5 {
            5
        } else {
            min(max(Int((Double(representative) / 5.0).rounded()) * 5, 5), 100)
        }

        return TrayIconState(
            isStaticDefault: false,
            fillBucket: bucket,
            tier: tier,
            anyCharging: anyCharging,
            style: style,
            isLightMenuBar: isLightMenuBar
        )
    }

    /// Formats the compact menu bar tooltip summary (first 3 active devices with battery readings).
    public static func formatTooltip(devices: [DeviceInfo]) -> String {
        let active = devices.filter { $0.isConnectedOrCharging && $0.hasBatteryReading }
        guard !active.isEmpty else {
            let sleepingDongles = devices.filter {
                $0.isInactive && $0.connectionType != .bluetooth
            }.count
            if sleepingDongles > 0 {
                let noun = sleepingDongles == 1 ? "device" : "devices"
                return "Show All Batteries — \(sleepingDongles) USB receiver \(noun) asleep"
            }
            return "Show All Batteries — No devices connected"
        }

        let parts = active.prefix(3).compactMap { dev -> String? in
            guard let pct = dev.batteryPercent else { return nil }
            let short = shortDisplayName(dev)
            return "\(short): \(pct)%\(dev.isChargingState ? "⚡" : "")"
        }
        let joined = parts.joined(separator: " | ")
        return joined.count <= 63 ? joined : String(joined.prefix(63))
    }

    public static func shortDisplayName(_ device: DeviceInfo) -> String {
        if let alias = device.effectiveCustomAlias {
            return alias.count > 14 ? "\(alias.prefix(13))…" : alias
        }
        return shortDeviceName(device.name)
    }

    public static func shortDeviceName(_ name: String) -> String {
        let l = name.lowercased()
        if l.contains("mx master 4") { return "MX4" }
        if l.contains("mx master 3") && l.contains("mac") { return "MX3M" }
        if l.contains("mx master 3") { return "MX3" }
        if l.contains("mx master") { return "MX" }
        if l.contains("deathadder v4") { return "DAv4" }
        if l.contains("q11") { return "Q11" }
        if l.contains("airpods max") { return "AirPodsMax" }
        if l.contains("airpods pro") { return "AirPodsPro" }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(10))
    }
}
