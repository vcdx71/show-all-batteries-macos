import Foundation

public enum LowBatteryAlertSeverity: String, Sendable, Equatable {
    case gentle
    case critical
    case fullCharge
}

public struct LowBatteryAlert: Sendable, Equatable, Identifiable {
    public let id: String
    public let device: DeviceInfo
    public let batteryPercent: Int
    public let severity: LowBatteryAlertSeverity
    public let timestampUtc: Date
    public let thresholdPercent: Int?
    public let cooldownMinutes: Int?

    public init(
        device: DeviceInfo,
        batteryPercent: Int,
        severity: LowBatteryAlertSeverity,
        timestampUtc: Date,
        thresholdPercent: Int? = nil,
        cooldownMinutes: Int? = nil
    ) {
        self.id = "\(DeviceKeyNormalizer.canonicalDeviceKey(for: device)):\(severity.rawValue):\(Int(timestampUtc.timeIntervalSince1970))"
        self.device = device
        self.batteryPercent = batteryPercent
        self.severity = severity
        self.timestampUtc = timestampUtc
        self.thresholdPercent = thresholdPercent
        self.cooldownMinutes = cooldownMinutes
    }
}

/// Evaluates connected devices and emits throttled battery notices:
///  - Gentle low-battery warning (default < 25%, every 60 min).
///  - Stronger critical low-battery warning (default < 10%, every 15 min) with immediate escalation.
///  - Full-charge / target-charge notice (default >= 100%, once per charging session, no startup spam).
///  - Supports fullscreen / Do Not Disturb suppression without losing pending notices.
public final class LowBatteryAlertService: @unchecked Sendable {
    public static let gentleThresholdPercent = AppSettings.defaultGentleThresholdPercent
    public static let criticalThresholdPercent = AppSettings.defaultCriticalThresholdPercent
    public static let recoveryResetMarginPercent = 3
    public static let gentleCooldown: TimeInterval = TimeInterval(AppSettings.defaultGentleCooldownMinutes * 60)
    public static let criticalCooldown: TimeInterval = TimeInterval(AppSettings.defaultCriticalCooldownMinutes * 60)

    private struct DeviceAlertState {
        var lastSeverity: LowBatteryAlertSeverity
        var lastNotifiedUtc: Date
    }

    private struct ChargeSessionState {
        var wasEverObserved = false
        var armedForFullCharge = false
        var notifiedThisSession = false
    }

    private let lock = NSLock()
    private var lowStateByKey: [String: DeviceAlertState] = [:]
    private var chargeStateByKey: [String: ChargeSessionState] = [:]

    public private(set) var lowBatteryNoticesEnabled = true
    public private(set) var activeGentleThresholdPercent = gentleThresholdPercent
    public private(set) var activeCriticalThresholdPercent = criticalThresholdPercent
    public private(set) var activeGentleCooldown: TimeInterval = gentleCooldown
    public private(set) var activeCriticalCooldown: TimeInterval = criticalCooldown
    public private(set) var fullChargeNoticesEnabled = true
    public private(set) var activeFullChargeTargetPercent = AppSettings.defaultFullChargeTargetPercent

    public init() {}

    public func applySettings(_ settings: AppSettings) {
        let normalized = settings.normalized()
        lock.lock()
        defer { lock.unlock() }
        lowBatteryNoticesEnabled = normalized.lowBatteryNoticesEnabled
        activeGentleThresholdPercent = normalized.gentleThresholdPercent
        activeCriticalThresholdPercent = normalized.criticalThresholdPercent
        activeGentleCooldown = TimeInterval(normalized.gentleCooldownMinutes * 60)
        activeCriticalCooldown = TimeInterval(normalized.criticalCooldownMinutes * 60)
        fullChargeNoticesEnabled = normalized.fullChargeNoticesEnabled
        activeFullChargeTargetPercent = normalized.fullChargeTargetPercent
    }

    public func evaluate(
        devices: [DeviceInfo],
        utcNow: Date = Date(),
        suppressDueToFullscreenOrDnd: Bool = false
    ) -> [LowBatteryAlert] {
        lock.lock()
        defer { lock.unlock() }

        var alerts: [LowBatteryAlert] = []
        let gentleThreshold = activeGentleThresholdPercent
        let criticalThreshold = activeCriticalThresholdPercent
        let recoveryReset = min(100, gentleThreshold + Self.recoveryResetMarginPercent)
        let fullChargeTarget = activeFullChargeTargetPercent

        for device in devices {
            guard device.hasBatteryReading, let rawPct = device.batteryPercent else {
                continue
            }

            let pct = min(max(rawPct, 0), 100)
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)

            if device.state == .inactive {
                if var inactiveCharge = chargeStateByKey[key] {
                    inactiveCharge.armedForFullCharge = true
                    inactiveCharge.notifiedThisSession = false
                    chargeStateByKey[key] = inactiveCharge
                }
                continue
            }

            if device.isChargingState {
                lowStateByKey.removeValue(forKey: key)

                var chargeState = chargeStateByKey[key] ?? ChargeSessionState()
                if pct < fullChargeTarget {
                    chargeState.wasEverObserved = true
                    chargeState.armedForFullCharge = true
                    if pct <= fullChargeTarget - Self.recoveryResetMarginPercent {
                        chargeState.notifiedThisSession = false
                    }
                } else {
                    if !chargeState.wasEverObserved {
                        // Already sitting plugged in at >= target when monitoring began: avoid startup spam
                        chargeState.wasEverObserved = true
                        chargeState.armedForFullCharge = false
                        chargeState.notifiedThisSession = true
                    } else if fullChargeNoticesEnabled && chargeState.armedForFullCharge && !chargeState.notifiedThisSession {
                        if !suppressDueToFullscreenOrDnd {
                            chargeState.notifiedThisSession = true
                            chargeState.armedForFullCharge = false
                            alerts.append(LowBatteryAlert(
                                device: device,
                                batteryPercent: pct,
                                severity: .fullCharge,
                                timestampUtc: utcNow,
                                thresholdPercent: fullChargeTarget,
                                cooldownMinutes: nil
                            ))
                        }
                    }
                }
                chargeStateByKey[key] = chargeState
                continue
            }

            // Discharging connected device: re-arm full-charge tracking
            if !chargeStateByKey.isEmpty || fullChargeNoticesEnabled {
                var dischargeState = chargeStateByKey[key] ?? ChargeSessionState()
                dischargeState.wasEverObserved = true
                dischargeState.armedForFullCharge = true
                dischargeState.notifiedThisSession = false
                chargeStateByKey[key] = dischargeState
            }

            if pct >= gentleThreshold {
                if pct >= recoveryReset {
                    lowStateByKey.removeValue(forKey: key)
                }
                continue
            }

            if !lowBatteryNoticesEnabled || suppressDueToFullscreenOrDnd {
                continue
            }

            let severity: LowBatteryAlertSeverity = pct < criticalThreshold ? .critical : .gentle

            if shouldNotifyLowLocked(key: key, targetSeverity: severity, nowUtc: utcNow) {
                lowStateByKey[key] = DeviceAlertState(lastSeverity: severity, lastNotifiedUtc: utcNow)
                alerts.append(LowBatteryAlert(
                    device: device,
                    batteryPercent: pct,
                    severity: severity,
                    timestampUtc: utcNow,
                    thresholdPercent: severity == .critical ? criticalThreshold : gentleThreshold,
                    cooldownMinutes: severity == .critical
                        ? Int((activeCriticalCooldown / 60.0).rounded())
                        : Int((activeGentleCooldown / 60.0).rounded())
                ))
            }
        }

        return alerts
    }

    private func shouldNotifyLowLocked(
        key: String,
        targetSeverity: LowBatteryAlertSeverity,
        nowUtc: Date
    ) -> Bool {
        guard let existing = lowStateByKey[key] else { return true }

        // Escalate immediately when crossing from Gentle down into Critical
        if targetSeverity == .critical && existing.lastSeverity == .gentle {
            return true
        }

        let elapsed = nowUtc.timeIntervalSince(existing.lastNotifiedUtc)
        let requiredCooldown = targetSeverity == .critical ? activeCriticalCooldown : activeGentleCooldown
        return elapsed >= requiredCooldown
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        lowStateByKey.removeAll()
        chargeStateByKey.removeAll()
    }
}
