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
