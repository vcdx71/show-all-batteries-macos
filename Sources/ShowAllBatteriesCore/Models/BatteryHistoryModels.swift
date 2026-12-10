import Foundation

/// Compact persisted battery reading point. Short JSON property names keep 30-day logs lightweight.
public struct BatterySample: Codable, Sendable, Equatable, Hashable {
    public let timestampUtc: Date
    public let percent: Int
    public let isCharging: Bool

    public init(timestampUtc: Date, percent: Int, isCharging: Bool) {
        self.timestampUtc = timestampUtc
        self.percent = percent
        self.isCharging = isCharging
    }

    private enum CodingKeys: String, CodingKey {
        case timestampUtc = "t"
        case percent = "p"
        case isCharging = "c"
    }
}

/// Recorded Mac sleep/suspend interval used to prevent multi-hour sleep gaps from
/// distorting active discharge rate calculations and runtime ETAs.
public struct SystemSleepGap: Codable, Sendable, Equatable, Hashable {
    public let suspendUtc: Date
    public let resumeUtc: Date

    public init(suspendUtc: Date, resumeUtc: Date) {
        self.suspendUtc = suspendUtc
        self.resumeUtc = resumeUtc
    }

    public var duration: TimeInterval {
        max(0, resumeUtc.timeIntervalSince(suspendUtc))
    }

    private enum CodingKeys: String, CodingKey {
        case suspendUtc = "s"
        case resumeUtc = "r"
    }
}

/// Lightweight persisted metadata and last-known battery snapshot for a device observed active,
/// enabling the optional "Show Recently Inactive Devices" view (last 7 days) across restarts.
public struct RecentDeviceSnapshot: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var brand: String
    public var category: DeviceCategory
    public var connectionType: ConnectionType
    public var connectionLabel: String
    public var iconKey: String
    public var colorName: String?
    public var hardwareModelCode: String?
    public var batteryPercent: Int?
    public var leftBatteryPercent: Int?
    public var rightBatteryPercent: Int?
    public var caseBatteryPercent: Int?
    public var relativeMaxCapacityPercent: Int?
    public var chargeCycleCount: Int?
    public var designedCycleCount: Int?
    public var sortPriority: Int
    public var lastSeenUtc: Date

    public init(
        id: String,
        name: String,
        brand: String = "",
        category: DeviceCategory = .generic,
        connectionType: ConnectionType = .wirelessReceiver,
        connectionLabel: String = "",
        iconKey: String = "generic",
        colorName: String? = nil,
        hardwareModelCode: String? = nil,
        batteryPercent: Int? = nil,
        leftBatteryPercent: Int? = nil,
        rightBatteryPercent: Int? = nil,
        caseBatteryPercent: Int? = nil,
        relativeMaxCapacityPercent: Int? = nil,
        chargeCycleCount: Int? = nil,
        designedCycleCount: Int? = nil,
        sortPriority: Int = 100,
        lastSeenUtc: Date
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.category = category
        self.connectionType = connectionType
        self.connectionLabel = connectionLabel
        self.iconKey = iconKey
        self.colorName = colorName
        self.hardwareModelCode = hardwareModelCode
        self.batteryPercent = batteryPercent
        self.leftBatteryPercent = leftBatteryPercent
        self.rightBatteryPercent = rightBatteryPercent
        self.caseBatteryPercent = caseBatteryPercent
        self.relativeMaxCapacityPercent = relativeMaxCapacityPercent
        self.chargeCycleCount = chargeCycleCount
        self.designedCycleCount = designedCycleCount
        self.sortPriority = sortPriority
        self.lastSeenUtc = lastSeenUtc
    }

    private enum CodingKeys: String, CodingKey {
        case id = "id"
        case name = "name"
        case brand = "brand"
        case category = "cat"
        case connectionType = "conn"
        case connectionLabel = "connLabel"
        case iconKey = "icon"
        case colorName = "color"
        case hardwareModelCode = "model"
        case batteryPercent = "pct"
        case leftBatteryPercent = "l"
        case rightBatteryPercent = "r"
        case caseBatteryPercent = "case"
        case relativeMaxCapacityPercent = "cap"
        case chargeCycleCount = "cyc"
        case designedCycleCount = "dcyc"
        case sortPriority = "prio"
        case lastSeenUtc = "seen"
    }
}

public enum BatteryHistoryRange: String, CaseIterable, Sendable, Hashable {
    case hours24 = "24H"
    case days7 = "7D"
    case days30 = "30D"

    public var duration: TimeInterval {
        switch self {
        case .hours24: return 24 * 3600
        case .days7: return 7 * 24 * 3600
        case .days30: return 30 * 24 * 3600
        }
    }
}

/// Computed runtime, drain-rate, and charging-cadence insights derived from a device's recorded history.
public struct BatteryInsights: Sendable, Equatable {
    public let dischargeEtaText: String?
    public let drainPercentPerHour: Double?
    public let drainRateDisplayText: String
    public let drainRateSubtitle: String
    public let lastChargedUtc: Date?
    public let lastChargedDisplayText: String
    public let lastChargedSubtitle: String
    public let averageHoursBetweenCharges: Double?
    public let chargeCadenceDisplayText: String
    public let sampleCount: Int

    public init(
        dischargeEtaText: String? = nil,
        drainPercentPerHour: Double? = nil,
        drainRateDisplayText: String = "Collecting data",
        drainRateSubtitle: String = "Needs a few battery drops to estimate",
        lastChargedUtc: Date? = nil,
        lastChargedDisplayText: String = "Not recorded",
        lastChargedSubtitle: String = "Will update after next charge",
        averageHoursBetweenCharges: Double? = nil,
        chargeCadenceDisplayText: String = "Not enough data",
        sampleCount: Int = 0
    ) {
        self.dischargeEtaText = dischargeEtaText
        self.drainPercentPerHour = drainPercentPerHour
        self.drainRateDisplayText = drainRateDisplayText
        self.drainRateSubtitle = drainRateSubtitle
        self.lastChargedUtc = lastChargedUtc
        self.lastChargedDisplayText = lastChargedDisplayText
        self.lastChargedSubtitle = lastChargedSubtitle
        self.averageHoursBetweenCharges = averageHoursBetweenCharges
        self.chargeCadenceDisplayText = chargeCadenceDisplayText
        self.sampleCount = sampleCount
    }
}
