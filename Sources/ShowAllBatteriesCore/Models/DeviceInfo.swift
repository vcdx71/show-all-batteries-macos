import Foundation

public struct DeviceInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    /// Optional user-defined display alias. Underlying `name` (hardware name) stays intact for
    /// canonical key generation, artwork resolution, hardware lookup, and history tracking.
    public var customAlias: String?
    public var brand: String
    public var category: DeviceCategory
    public var state: DeviceConnectionState
    public var batteryPercent: Int?
    public var isCharging: Bool

    public var leftBatteryPercent: Int?
    public var isLeftCharging: Bool
    public var rightBatteryPercent: Int?
    public var isRightCharging: Bool
    public var caseBatteryPercent: Int?
    public var isCaseCharging: Bool

    public var connectionType: ConnectionType
    public var connectionLabel: String
    public var iconKey: String

    /// Official manufacturer colorway name when resolved from hardware IDs (e.g. "Space Gray", "Black").
    public var colorName: String?

    /// Manufacturer model / SKU / hardware identifier (e.g. "MGYH3AM (A2096)", "910-007560", "PID 00BF").
    public var hardwareModelCode: String?

    public var chargingEtaTooltip: String?
    public var dischargeEtaText: String?
    public var statusDetail: String?
    /// UTC timestamp when an inactive device was last observed connected/active.
    public var lastSeenUtc: Date?
    /// Human-readable relative last-seen text for recently inactive devices (e.g. "Last seen 12 min ago").
    public var lastSeenText: String?
    public var lastUpdated: Date

    private var _relativeMaxCapacityPercent: Int?
    public var relativeMaxCapacityPercent: Int? {
        get { _relativeMaxCapacityPercent }
        set { _relativeMaxCapacityPercent = newValue.map { min(max($0, 0), 100) } }
    }

    private var _chargeCycleCount: Int?
    public var chargeCycleCount: Int? {
        get { _chargeCycleCount }
        set {
            if let v = newValue, v >= 0 {
                _chargeCycleCount = v
            } else {
                _chargeCycleCount = nil
            }
        }
    }

    private var _designedCycleCount: Int?
    public var designedCycleCount: Int? {
        get { _designedCycleCount }
        set {
            if let v = newValue, v > 0 {
                _designedCycleCount = v
            } else {
                _designedCycleCount = nil
            }
        }
    }

    public var reportedBatteryHealth: BatteryHealthLevel?
    public var sortPriority: Int

    public init(
        id: String,
        name: String,
        customAlias: String? = nil,
        brand: String = "",
        category: DeviceCategory = .generic,
        state: DeviceConnectionState = .inactive,
        batteryPercent: Int? = nil,
        isCharging: Bool = false,
        leftBatteryPercent: Int? = nil,
        isLeftCharging: Bool = false,
        rightBatteryPercent: Int? = nil,
        isRightCharging: Bool = false,
        caseBatteryPercent: Int? = nil,
        isCaseCharging: Bool = false,
        connectionType: ConnectionType = .wirelessReceiver,
        connectionLabel: String = "",
        iconKey: String = "generic",
        colorName: String? = nil,
        hardwareModelCode: String? = nil,
        chargingEtaTooltip: String? = nil,
        dischargeEtaText: String? = nil,
        statusDetail: String? = nil,
        lastSeenUtc: Date? = nil,
        lastSeenText: String? = nil,
        lastUpdated: Date = Date(),
        relativeMaxCapacityPercent: Int? = nil,
        chargeCycleCount: Int? = nil,
        designedCycleCount: Int? = nil,
        reportedBatteryHealth: BatteryHealthLevel? = nil,
        sortPriority: Int = 100
    ) {
        self.id = id
        self.name = name
        self.customAlias = customAlias
        self.brand = brand
        self.category = category
        self.state = state
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.leftBatteryPercent = leftBatteryPercent
        self.isLeftCharging = isLeftCharging
        self.rightBatteryPercent = rightBatteryPercent
        self.isRightCharging = isRightCharging
        self.caseBatteryPercent = caseBatteryPercent
        self.isCaseCharging = isCaseCharging
        self.connectionType = connectionType
        self.connectionLabel = connectionLabel
        self.iconKey = iconKey
        self.colorName = colorName
        self.hardwareModelCode = hardwareModelCode
        self.chargingEtaTooltip = chargingEtaTooltip
        self.dischargeEtaText = dischargeEtaText
        self.statusDetail = statusDetail
        self.lastSeenUtc = lastSeenUtc
        self.lastSeenText = lastSeenText
        self.lastUpdated = lastUpdated
        self._relativeMaxCapacityPercent = relativeMaxCapacityPercent.map { min(max($0, 0), 100) }
        self._chargeCycleCount = chargeCycleCount.flatMap { $0 >= 0 ? $0 : nil }
        self._designedCycleCount = designedCycleCount.flatMap { $0 > 0 ? $0 : nil }
        self.reportedBatteryHealth = reportedBatteryHealth
        self.sortPriority = sortPriority
    }

    public var hardwareName: String { name }

    public var effectiveCustomAlias: String? {
        guard let normalized = AppSettings.normalizeAlias(customAlias) else { return nil }
        if normalized == name.trimmingCharacters(in: .whitespacesAndNewlines) {
            return nil
        }
        return normalized
    }

    public var hasCustomAlias: Bool { effectiveCustomAlias != nil }
    public var displayName: String { effectiveCustomAlias ?? name }

    public var isInactive: Bool { state == .inactive }
    public var isChargingState: Bool { !isInactive && (state == .charging || isCharging) }
    public var isConnectedOrCharging: Bool { state != .inactive }
    public var hasBatteryReading: Bool { (batteryPercent ?? -1) >= 0 && batteryPercent != nil }
    public var chargeLevelCaptionText: String { isInactive ? "Last Known Charge" : "Current Charge" }

    public func isLowBattery(lowThreshold: Int = AppSettings.defaultGentleThresholdPercent) -> Bool {
        guard !isInactive, let pct = batteryPercent, !isChargingState else { return false }
        return pct < lowThreshold
    }

    public func isCriticalBattery(criticalThreshold: Int = AppSettings.defaultCriticalThresholdPercent) -> Bool {
        guard !isInactive, let pct = batteryPercent, !isChargingState else { return false }
        return pct < criticalThreshold
    }

    public var variantSummaryText: String? {
        let color = colorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let code = hardwareModelCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !color.isEmpty && !code.isEmpty {
            return "\(color) • \(code)"
        }
        if !color.isEmpty { return color }
        if !code.isEmpty { return code }
        return nil
    }

    public var hasSubBatteries: Bool {
        leftBatteryPercent != nil || rightBatteryPercent != nil || caseBatteryPercent != nil
    }

    public var hasCaseBattery: Bool { caseBatteryPercent != nil }

    public var leftBatteryDisplayText: String {
        leftBatteryPercent.map { "\($0)%" } ?? "--"
    }

    public var rightBatteryDisplayText: String {
        rightBatteryPercent.map { "\($0)%" } ?? "--"
    }

    public var caseBatteryDisplayText: String {
        caseBatteryPercent.map { "\($0)%" } ?? "--"
    }

    public var subBatteryCompactSummary: String? {
        guard hasSubBatteries else { return nil }
        var parts: [String] = []
        parts.reserveCapacity(3)
        if let l = leftBatteryPercent {
            parts.append("L \(l)%\(isLeftCharging ? "⚡" : "")")
        }
        if let r = rightBatteryPercent {
            parts.append("R \(r)%\(isRightCharging ? "⚡" : "")")
        }
        if let c = caseBatteryPercent {
            parts.append("Case \(c)%\(isCaseCharging ? "⚡" : "")")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var effectiveEtaText: String? {
        isInactive ? nil : (isChargingState ? chargingEtaTooltip : dischargeEtaText)
    }

    public var effectiveBatteryTooltip: String? {
        if isInactive {
            let trimmedLastSeen = lastSeenText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let lastKnown: String? = if !trimmedLastSeen.isEmpty {
                hasBatteryReading ? "Last known battery (\(trimmedLastSeen))" : trimmedLastSeen
            } else {
                statusDetail
            }
            let inactiveSub = subBatteryCompactSummary
            let hasLastKnown = !(lastKnown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasSub = !(inactiveSub?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if hasSub, hasLastKnown, let inactiveSub, let lastKnown {
                return "\(inactiveSub)\n\(lastKnown)"
            }
            return hasSub ? inactiveSub : (hasLastKnown ? lastKnown : nil)
        }

        let primary = isChargingState ? chargingEtaTooltip : (dischargeEtaText ?? statusDetail)
        let sub = subBatteryCompactSummary
        let hasPrimary = !(primary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasSub = !(sub?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasSub, hasPrimary, let sub, let primary {
            return "\(sub)\n\(primary)"
        }
        return hasSub ? sub : (hasPrimary ? primary : nil)
    }

    public var flyoutSubtitleText: String {
        if isInactive {
            let trimmedLastSeen = lastSeenText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let sub = subBatteryCompactSummary, !sub.isEmpty {
                return !trimmedLastSeen.isEmpty ? "\(trimmedLastSeen) • \(sub)" : sub
            }
            return !trimmedLastSeen.isEmpty ? trimmedLastSeen : "Inactive • \(connectionLabel)"
        }

        if let sub = subBatteryCompactSummary, !sub.isEmpty {
            return sub
        }
        if isChargingState {
            return chargingEtaTooltip ?? "Charging"
        }
        if let eta = dischargeEtaText, !eta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(connectionLabel) • \(eta)"
        }
        return connectionLabel
    }

    public var hasRelativeMaxCapacity: Bool { relativeMaxCapacityPercent != nil }
    public var hasChargeCycleCount: Bool { chargeCycleCount != nil }

    /// Overall battery health derived from relativeMaxCapacityPercent:
    /// Good (≥ 80%), Fair (60–79%), Poor (< 60%), or Unavailable when not reported.
    public var batteryHealth: BatteryHealthLevel {
        if let cap = relativeMaxCapacityPercent {
            if cap >= 80 { return .good }
            if cap >= 60 { return .fair }
            return .poor
        }
        if let reported = reportedBatteryHealth, reported != .unavailable {
            return reported
        }
        return .unavailable
    }

    public var hasBatteryHealthData: Bool {
        hasRelativeMaxCapacity || hasChargeCycleCount || batteryHealth != .unavailable
    }

    public var relativeMaxCapacityDisplayText: String {
        relativeMaxCapacityPercent.map { "\($0)%" } ?? "Not available"
    }

    public var relativeMaxCapacitySubtitle: String {
        hasRelativeMaxCapacity
            ? "Remaining maximum capacity compared to new"
            : "Capacity telemetry not exposed by device firmware"
    }

    public var chargeCycleCountDisplayText: String {
        guard let count = chargeCycleCount else { return "Not available" }
        return Self.numberFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    public var chargeCycleSubtitle: String {
        guard chargeCycleCount != nil else {
            return "Cycle counter not exposed by device firmware"
        }
        if let designed = designedCycleCount {
            let formatted = Self.numberFormatter.string(from: NSNumber(value: designed)) ?? "\(designed)"
            return "Full charge cycles completed (rated for \(formatted))"
        }
        return "Total full charge cycles completed"
    }

    public var categoryDisplayText: String { category.displayText }

    public var batteryDisplayText: String {
        batteryPercent.map { "\($0)%" } ?? "--"
    }

    public var stateDisplayText: String {
        switch state {
        case .charging:
            return batteryPercent == 100 ? "Fully Charged" : "Charging"
        case .inactive:
            let trimmed = lastSeenText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Inactive" : trimmed
        case .connected:
            return "Connected"
        }
    }

    public var isPreview: Bool {
        id.lowercased().hasPrefix("preview:")
    }

    /// Compares all telemetry/UI fields except `lastUpdated` so unchanged polls do not trigger view churn.
    public func hasSameTelemetry(as other: DeviceInfo) -> Bool {
        name == other.name
            && effectiveCustomAlias == other.effectiveCustomAlias
            && brand == other.brand
            && category == other.category
            && state == other.state
            && batteryPercent == other.batteryPercent
            && isCharging == other.isCharging
            && leftBatteryPercent == other.leftBatteryPercent
            && isLeftCharging == other.isLeftCharging
            && rightBatteryPercent == other.rightBatteryPercent
            && isRightCharging == other.isRightCharging
            && caseBatteryPercent == other.caseBatteryPercent
            && isCaseCharging == other.isCaseCharging
            && connectionType == other.connectionType
            && connectionLabel == other.connectionLabel
            && iconKey == other.iconKey
            && colorName == other.colorName
            && hardwareModelCode == other.hardwareModelCode
            && chargingEtaTooltip == other.chargingEtaTooltip
            && dischargeEtaText == other.dischargeEtaText
            && statusDetail == other.statusDetail
            && lastSeenText == other.lastSeenText
            && relativeMaxCapacityPercent == other.relativeMaxCapacityPercent
            && chargeCycleCount == other.chargeCycleCount
            && designedCycleCount == other.designedCycleCount
            && reportedBatteryHealth == other.reportedBatteryHealth
    }

    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()
}
