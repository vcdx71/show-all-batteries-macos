import Foundation

/// Outcome of an active hardware telemetry attempt, used by `DeviceTelemetryPolicy`
/// to schedule the next poll window without hammering busy endpoints or waking sleeping peripherals.
public enum TelemetryProbeOutcome: Sendable, Equatable {
    /// Device responded cleanly with fresh telemetry (normal discharge/charge cadence).
    case success
    /// Shared endpoint was busy or collided with a companion app (bounded short backoff: 15s -> 30s -> 60s).
    case busyContention
    /// Wireless peripheral is asleep or unreachable (bounded sleep backoff: 60s -> 120s -> 240s -> 300s cap).
    case asleepOrUnreachable
    /// Optional capability is unsupported by this firmware/device (negatively cached for attach lifetime).
    case capabilityUnsupported
}

/// Immutable snapshot of a hardware provider's I/O counters for diagnostics (`--diag`) and tests.
public struct ProviderIoSnapshot: Sendable, Equatable {
    public let providerName: String
    public let activeWrites: Int64
    public let passiveReads: Int64
    public let cooldownSkips: Int64
    public let negativeCacheSkips: Int64
    public let contentionYields: Int64
    public let sleepBackoffs: Int64
    public let timeouts: Int64
    public let writesByEndpoint: [String: Int64]

    public init(
        providerName: String,
        activeWrites: Int64,
        passiveReads: Int64,
        cooldownSkips: Int64,
        negativeCacheSkips: Int64,
        contentionYields: Int64,
        sleepBackoffs: Int64,
        timeouts: Int64,
        writesByEndpoint: [String: Int64]
    ) {
        self.providerName = providerName
        self.activeWrites = activeWrites
        self.passiveReads = passiveReads
        self.cooldownSkips = cooldownSkips
        self.negativeCacheSkips = negativeCacheSkips
        self.contentionYields = contentionYields
        self.sleepBackoffs = sleepBackoffs
        self.timeouts = timeouts
        self.writesByEndpoint = writesByEndpoint
    }

    public func formatDiagnosticLine() -> String {
        let endpoints: String
        if writesByEndpoint.isEmpty {
            endpoints = "none"
        } else {
            endpoints = writesByEndpoint
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
        }
        return "\(providerName): activeWrites=\(activeWrites) (endpoints: \(endpoints)), passiveReads=\(passiveReads), cooldownSkips=\(cooldownSkips), negCacheSkips=\(negativeCacheSkips), contentionYields=\(contentionYields), sleepBackoffs=\(sleepBackoffs), timeouts=\(timeouts)"
    }
}

/// Optional protocol implemented by hardware providers to expose runtime I/O telemetry
/// for `--diag` and to reset bounded sleep/contention backoffs cleanly on OS wake, suspend, or hot-plug.
public protocol HardwareTelemetryProvider: Sendable {
    func getIoTelemetrySnapshot() -> ProviderIoSnapshot
    func notifyWakeOrHotPlug(nowUtc: Date)
    func notifySystemSuspend()
    func notifySystemResume(nowUtc: Date)
}

public extension HardwareTelemetryProvider {
    func notifySystemSuspend() {}
    func notifySystemResume(nowUtc: Date) {
        notifyWakeOrHotPlug(nowUtc: nowUtc)
    }
}

/// Shared "Principle 0" hardware stewardship policy owned centrally across all device providers:
/// "Don't harm the battery (or the device) to learn about the battery."
///
/// Centralizes:
///  - Decoupled active telemetry cadences (discharging / charging / receiver-local).
///  - Bounded contention backoff (15 s -> 30 s -> 60 s cap) so busy endpoints are never blasted yet recover cleanly.
///  - Bounded sleep backoff (60 s -> 120 s -> 240 s -> 300 s cap) so sleeping peripherals are never nagged yet never wedge.
///  - Instant backoff reset on OS wake / hot-plug (still guarded by a 10 s anti-spam floor).
///  - Attach-scoped negative capability caching keyed by physical lifecycle so unsupported commands are never re-sent.
///  - Thread-safe I/O telemetry counters surfaced in `--diag`.
public final class DeviceTelemetryPolicy: @unchecked Sendable {
    public static let defaultDischargingInterval: TimeInterval = 180.0
    public static let defaultChargingInterval: TimeInterval = 60.0
    public static let defaultReceiverLocalInterval: TimeInterval = 15.0
    public static let defaultAntiSpamFloor: TimeInterval = 10.0

    private static let contentionBackoffSteps: [TimeInterval] = [15.0, 30.0, 60.0]
    private static let sleepBackoffSteps: [TimeInterval] = [60.0, 120.0, 240.0, 300.0]

    private struct TargetScheduleState {
        let lifecycleKey: String
        var lastAttemptUtc: Date = .distantPast
        var nextAllowedUtc: Date = .distantPast
        var consecutiveContention: Int = 0
        var consecutiveSleep: Int = 0

        var isBackedOff: Bool {
            consecutiveContention > 0 || consecutiveSleep > 0
        }
    }

    private let lock = NSLock()
    private let providerName: String
    private let dischargingInterval: TimeInterval
    private let chargingInterval: TimeInterval
    private let antiSpamFloor: TimeInterval

    private var schedules: [String: TargetScheduleState] = [:]
    private var unsupportedCapabilitiesByLifecycle: [String: Set<String>] = [:]
    private var writesByEndpoint: [String: Int64] = [:]

    private var activeWrites: Int64 = 0
    private var passiveReads: Int64 = 0
    private var cooldownSkips: Int64 = 0
    private var negativeCacheSkips: Int64 = 0
    private var contentionYields: Int64 = 0
    private var sleepBackoffs: Int64 = 0
    private var timeouts: Int64 = 0

    public init(
        providerName: String,
        dischargingInterval: TimeInterval = defaultDischargingInterval,
        chargingInterval: TimeInterval = defaultChargingInterval,
        antiSpamFloor: TimeInterval = defaultAntiSpamFloor
    ) {
        self.providerName = providerName
        self.dischargingInterval = max(0, dischargingInterval)
        self.chargingInterval = max(0, chargingInterval)
        self.antiSpamFloor = max(0, antiSpamFloor)
    }

    /// Returns `true` if an active hardware probe is allowed for `targetKey` at `nowUtc`.
    /// When `false`, increments `cooldownSkips` so callers can serve cached telemetry with zero hardware I/O.
    public func canPollActive(
        targetKey: String,
        nowUtc: Date,
        forceBypassCooldown: Bool = false
    ) -> Bool {
        let key = targetKey.lowercased()
        return lock.withLock {
            guard let state = schedules[key] else { return true }

            if forceBypassCooldown {
                if state.lastAttemptUtc != .distantPast && nowUtc.timeIntervalSince(state.lastAttemptUtc) < antiSpamFloor {
                    cooldownSkips += 1
                    return false
                }
                return true
            }

            if nowUtc < state.nextAllowedUtc {
                cooldownSkips += 1
                return false
            }

            return true
        }
    }

    /// Records the result of an active probe and computes the next allowed poll timestamp.
    public func recordOutcome(
        lifecycleKey: String,
        targetKey: String,
        nowUtc: Date,
        outcome: TelemetryProbeOutcome,
        isCharging: Bool = false,
        customSuccessInterval: TimeInterval? = nil,
        unsupportedCapability: String? = nil
    ) {
        let normLifecycle = lifecycleKey.lowercased()
        let normTarget = targetKey.lowercased()
        lock.withLock {
            var state = schedules[normTarget] ?? TargetScheduleState(lifecycleKey: normLifecycle)
            state.lastAttemptUtc = nowUtc

            switch outcome {
            case .success:
                state.consecutiveContention = 0
                state.consecutiveSleep = 0
                let interval = customSuccessInterval ?? (isCharging ? chargingInterval : dischargingInterval)
                state.nextAllowedUtc = nowUtc.addingTimeInterval(max(0, interval))

            case .busyContention:
                let idx = min(state.consecutiveContention, Self.contentionBackoffSteps.count - 1)
                state.consecutiveContention += 1
                state.nextAllowedUtc = nowUtc.addingTimeInterval(Self.contentionBackoffSteps[idx])
                contentionYields += 1

            case .asleepOrUnreachable:
                let idx = min(state.consecutiveSleep, Self.sleepBackoffSteps.count - 1)
                state.consecutiveSleep += 1
                state.consecutiveContention = 0
                state.nextAllowedUtc = nowUtc.addingTimeInterval(Self.sleepBackoffSteps[idx])
                sleepBackoffs += 1

            case .capabilityUnsupported:
                state.consecutiveContention = 0
                state.consecutiveSleep = 0
                state.nextAllowedUtc = .distantFuture
                if let cap = unsupportedCapability, !cap.isEmpty {
                    unsupportedCapabilitiesByLifecycle[normLifecycle, default: []].insert(cap.lowercased())
                }
            }

            schedules[normTarget] = state
        }
    }

    /// Checks whether `capability` was negatively cached for `lifecycleKey`.
    /// Increments `negativeCacheSkips` when suppressed.
    public func isCapabilityUnsupported(lifecycleKey: String, capability: String) -> Bool {
        let normLifecycle = lifecycleKey.lowercased()
        let normCap = capability.lowercased()
        return lock.withLock {
            if let caps = unsupportedCapabilitiesByLifecycle[normLifecycle], caps.contains(normCap) {
                negativeCacheSkips += 1
                return true
            }
            return false
        }
    }

    public func markCapabilityUnsupported(lifecycleKey: String, capability: String) {
        let normLifecycle = lifecycleKey.lowercased()
        let normCap = capability.lowercased()
        lock.withLock {
            _ = unsupportedCapabilitiesByLifecycle[normLifecycle, default: []].insert(normCap)
        }
    }

    public func recordCooldownSkip(count: Int64 = 1) {
        guard count > 0 else { return }
        lock.withLock { cooldownSkips += count }
    }

    public func recordNegativeCacheSkip(count: Int64 = 1) {
        guard count > 0 else { return }
        lock.withLock { negativeCacheSkips += count }
    }

    public func recordActiveWrite(endpointTag: String, count: Int64 = 1) {
        guard count > 0 else { return }
        let tag = endpointTag.lowercased()
        lock.withLock {
            activeWrites += count
            writesByEndpoint[tag, default: 0] += count
        }
    }

    public func recordPassiveRead(count: Int64 = 1) {
        guard count > 0 else { return }
        lock.withLock { passiveReads += count }
    }

    public func recordTimeout(count: Int64 = 1) {
        guard count > 0 else { return }
        lock.withLock { timeouts += count }
    }

    /// Returns `true` if `targetKey` is currently in bounded wireless sleep backoff.
    public func isTargetInSleepBackoff(targetKey: String) -> Bool {
        let key = targetKey.lowercased()
        return lock.withLock { (schedules[key]?.consecutiveSleep ?? 0) > 0 }
    }

    /// Returns `true` if `targetKey` is currently in bounded companion-app contention backoff.
    public func isTargetInContentionBackoff(targetKey: String) -> Bool {
        let key = targetKey.lowercased()
        return lock.withLock { (schedules[key]?.consecutiveContention ?? 0) > 0 }
    }

    /// Non-mutating check of whether `targetKey` is eligible to poll at `nowUtc` (does not increment `cooldownSkips`).
    public func peekCanPollActive(targetKey: String, nowUtc: Date) -> Bool {
        let key = targetKey.lowercased()
        return lock.withLock {
            guard let state = schedules[key] else { return true }
            return nowUtc >= state.nextAllowedUtc
        }
    }

    /// Clears sleep/contention backoff for a single target when a zero-RF receiver-local link register
    /// (such as Logi Bolt `0xB5 0x50+slot` bit 6) authoritatively confirms the peripheral just woke up.
    public func clearTargetBackoff(targetKey: String, nowUtc: Date, respectAntiSpamFloor: Bool = false) {
        let key = targetKey.lowercased()
        lock.withLock {
            guard var state = schedules[key] else { return }
            state.consecutiveContention = 0
            state.consecutiveSleep = 0
            if respectAntiSpamFloor && state.lastAttemptUtc != .distantPast {
                let floorTime = state.lastAttemptUtc.addingTimeInterval(antiSpamFloor)
                state.nextAllowedUtc = max(floorTime, nowUtc)
            } else {
                state.nextAllowedUtc = nowUtc
            }
            schedules[key] = state
        }
    }

    /// Resets bounded sleep & contention backoffs on OS wake or USB/Bluetooth hot-plug so devices
    /// recover immediately on real hardware events while still honoring the anti-spam floor.
    /// Does NOT clear negative capability caches (those clear only on physical unplug/eviction).
    public func resetBackoffs(nowUtc: Date) {
        lock.withLock {
            for key in schedules.keys {
                guard var state = schedules[key], state.isBackedOff else { continue }
                state.consecutiveContention = 0
                state.consecutiveSleep = 0
                let floorTime = state.lastAttemptUtc == .distantPast
                    ? nowUtc
                    : state.lastAttemptUtc.addingTimeInterval(antiSpamFloor)
                state.nextAllowedUtc = max(floorTime, nowUtc)
                schedules[key] = state
            }
        }
    }

    /// Evicts schedule states and negative capability caches strictly for physical lifecycles
    /// that are no longer present in `activeLifecycleKeys`.
    public func evictMissingLifecycles(activeLifecycleKeys: Set<String>) {
        let normalized = Set(activeLifecycleKeys.map { $0.lowercased() })
        lock.withLock {
            schedules = schedules.filter { normalized.contains($0.value.lifecycleKey) }
            unsupportedCapabilitiesByLifecycle = unsupportedCapabilitiesByLifecycle.filter { normalized.contains($0.key) }
        }
    }

    public func getSnapshot() -> ProviderIoSnapshot {
        lock.withLock {
            ProviderIoSnapshot(
                providerName: providerName,
                activeWrites: activeWrites,
                passiveReads: passiveReads,
                cooldownSkips: cooldownSkips,
                negativeCacheSkips: negativeCacheSkips,
                contentionYields: contentionYields,
                sleepBackoffs: sleepBackoffs,
                timeouts: timeouts,
                writesByEndpoint: writesByEndpoint
            )
        }
    }
}
