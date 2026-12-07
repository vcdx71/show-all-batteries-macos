import Foundation

/// Estimates remaining time until 100% charge using a realistic Li-ion CC/CV
/// charge curve baseline per device, dynamically refined by observed live charge rate.
public final class ChargingEtaEstimator: @unchecked Sendable {
    private struct ChargeTracker {
        var startPercent: Int
        var startTimeUtc: Date
        var lastPercent: Int
        var lastChangeTimeUtc: Date
        var observedPercentPerMinute: Double?
    }

    private let lock = NSLock()
    private var trackers: [String: ChargeTracker] = [:]

    public init() {}

    public func getChargingTooltip(for device: DeviceInfo, nowUtc: Date = Date()) -> String? {
        lock.lock()
        defer { lock.unlock() }

        guard device.isChargingState else {
            trackers.removeValue(forKey: device.id)
            return nil
        }

        guard let rawPct = device.batteryPercent else {
            return "Charging — estimating time remaining..."
        }

        let pct = min(max(rawPct, 0), 100)
        if pct >= 100 {
            return "Fully charged (100%)"
        }

        var tracker = trackers[device.id] ?? ChargeTracker(
            startPercent: pct,
            startTimeUtc: nowUtc,
            lastPercent: pct,
            lastChangeTimeUtc: nowUtc,
            observedPercentPerMinute: nil
        )

        if trackers[device.id] != nil {
            if pct > tracker.lastPercent {
                let elapsedMin = nowUtc.timeIntervalSince(tracker.startTimeUtc) / 60.0
                let gained = pct - tracker.startPercent
                if elapsedMin >= 0.5 && gained >= 1 {
                    tracker.observedPercentPerMinute = Double(gained) / elapsedMin
                }
                tracker.lastPercent = pct
                tracker.lastChangeTimeUtc = nowUtc
            } else if pct < tracker.lastPercent - 2 {
                tracker.startPercent = pct
                tracker.startTimeUtc = nowUtc
                tracker.lastPercent = pct
                tracker.lastChangeTimeUtc = nowUtc
                tracker.observedPercentPerMinute = nil
            }
        }

        trackers[device.id] = tracker

        let estimatedMinutes = Self.estimateMinutesRemaining(
            device: device,
            currentPct: pct,
            observedRate: tracker.observedPercentPerMinute
        )
        let rounded = max(1, Int(estimatedMinutes.rounded()))

        if rounded >= 60 {
            let hours = rounded / 60
            let mins = rounded % 60
            return mins > 0
                ? "~\(hours) hr \(mins) min until fully charged"
                : "~\(hours) hr until fully charged"
        }

        return "~\(rounded) min until fully charged"
    }

    public static func estimateMinutesRemaining(
        device: DeviceInfo,
        currentPct: Int,
        observedRate: Double?
    ) -> Double {
        let remainingPct = 100 - currentPct
        let baselineFullChargeMinutes = baselineFullChargeMinutes(for: device)

        // Li-ion CC/CV taper: 0-80% takes ~60% of total time; 80-100% trickle takes ~40% of total time.
        let baselineMinutes: Double
        if currentPct < 80 {
            let ccPortion = Double(80 - currentPct) / 80.0 * (baselineFullChargeMinutes * 0.60)
            let cvPortion = baselineFullChargeMinutes * 0.40
            baselineMinutes = ccPortion + cvPortion
        } else {
            baselineMinutes = Double(100 - currentPct) / 20.0 * (baselineFullChargeMinutes * 0.40)
        }

        if let rate = observedRate, rate > 0.05, rate < 10.0 {
            let cvFactor = currentPct < 80 ? 1.15 : 1.0
            let liveEstimate = (Double(remainingPct) / rate) * cvFactor
            return (liveEstimate * 0.65) + (baselineMinutes * 0.35)
        }

        return baselineMinutes
    }

    private static func baselineFullChargeMinutes(for device: DeviceInfo) -> Double {
        let name = device.name.lowercased()
        if name.contains("mx master") { return 120 }
        if name.contains("deathadder") { return 90 }
        if name.contains("keychron") || name.contains("q11") { return 180 }
        if name.contains("airpods pro") { return 60 }
        if name.contains("airpods max") { return 120 }
        switch device.category {
        case .mouse: return 105
        case .keyboard: return 180
        case .headphones: return 120
        case .laptop: return 110
        case .gamepad, .generic: return 120
        }
    }
}
