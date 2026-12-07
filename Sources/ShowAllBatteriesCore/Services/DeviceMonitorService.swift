import Foundation

/// Central orchestrator that polls all hardware providers in parallel, deduplicates dual-transport
/// devices (e.g. mouse switched between Logi Bolt and Bluetooth or plugged in via USB-C to charge),
/// stabilizes state/identity across brief wireless sleep cycles and polling contention,
/// updates CC/CV charging ETAs and 30-day battery history, hides inactive devices from view,
/// and adapts polling cadence between foreground (5s) and background menu-bar mode (30s).
public final class DeviceMonitorService: @unchecked Sendable {
    public static let foregroundPollInterval: TimeInterval = 5.0
    public static let backgroundPollInterval: TimeInterval = 30.0
    public static let defaultActiveToInactiveGracePeriod: TimeInterval = 3.0 * 60.0
    public static let chargingContentionGracePeriod: TimeInterval = 20.0

    private struct DeviceStabilityRecord {
        var bestName: String?
        var bestIconKey: String?
        var bestColorName: String?
        var bestHardwareModelCode: String?
        var bestCategory: DeviceCategory = .generic
        var lastBatteryPercent: Int?
        var lastLeftBatteryPercent: Int?
        var lastIsLeftCharging = false
        var lastRightBatteryPercent: Int?
        var lastIsRightCharging = false
        var lastCaseBatteryPercent: Int?
        var lastIsCaseCharging = false
        var lastRelativeMaxCapacityPercent: Int?
        var lastChargeCycleCount: Int?
        var lastDesignedCycleCount: Int?
        var lastReportedBatteryHealth: BatteryHealthLevel?
        var lastActiveUtc: Date?
        var lastChargingUtc: Date?
        var lastStatusDetail: String?
    }

    private let lock = NSLock()
    private let providerFactory: @Sendable () -> [DeviceProvider]
    private var providers: [DeviceProvider]?
    private let etaEstimator = ChargingEtaEstimator()
    public let history: BatteryHistoryService
    private let activeToInactiveGracePeriod: TimeInterval
    public let hideInactiveDevices: Bool
    private let showSleepingDongleDevices: @Sendable () -> Bool
    private let showInactiveBluetoothDevices: @Sendable () -> Bool
    private var stabilityByKey: [String: DeviceStabilityRecord] = [:]
    private var pollTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "com.vcdx71.ShowAllBatteries.monitorTimer", qos: .utility)
    private var hotplugWorkItem: DispatchWorkItem?
    private var started = false
    private var isForegroundActiveState = true
    private var isPausedState = false
    private var isPolling = false
    private var stopped = false

    private var visibleDevicesState: [DeviceInfo] = []
    private var lastDiscoveredState: [DeviceInfo] = []

    public var onDevicesUpdated: (@Sendable ([DeviceInfo], Date) -> Void)?

    public var devices: [DeviceInfo] {
        lock.lock()
        defer { lock.unlock() }
        return visibleDevicesState
    }

    public var lastDiscoveredDevices: [DeviceInfo] {
        lock.lock()
        defer { lock.unlock() }
        return lastDiscoveredState
    }

    public var isForegroundActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isForegroundActiveState
    }

    public var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPausedState
    }

    public var currentPollInterval: TimeInterval {
        isForegroundActive ? Self.foregroundPollInterval : Self.backgroundPollInterval
    }

    public init(
        providers: [DeviceProvider]? = nil,
        activeToInactiveGracePeriod: TimeInterval = defaultActiveToInactiveGracePeriod,
        hideInactiveDevices: Bool = true,
        historyService: BatteryHistoryService? = nil,
        includeMacBattery: @escaping @Sendable () -> Bool = { false },
        showSleepingDongleDevices: @escaping @Sendable () -> Bool = { false },
        showInactiveBluetoothDevices: @escaping @Sendable () -> Bool = { false }
    ) {
        self.activeToInactiveGracePeriod = activeToInactiveGracePeriod
        self.hideInactiveDevices = hideInactiveDevices
        self.showSleepingDongleDevices = showSleepingDongleDevices
        self.showInactiveBluetoothDevices = showInactiveBluetoothDevices
        self.history = historyService ?? BatteryHistoryService(persistToDisk: providers == nil)

        if let provided = providers {
            self.providers = provided
            self.providerFactory = { provided }
        } else {
            self.providerFactory = {
                [
                    LogitechHidppProvider(),
                    RazerHidProvider(),
                    KeychronHidProvider(),
                    BluetoothBatteryProvider(),
                    MacBatteryProvider(isEnabled: includeMacBattery)
                ]
            }
        }
    }

    deinit {
        stop()
    }

    private func ensureProvidersInitialized() -> [DeviceProvider] {
        lock.lock()
        defer { lock.unlock() }
        if let existing = providers { return existing }
        let created = providerFactory()
        providers = created
        return created
    }

    public func start(startInForeground: Bool = true) {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        isForegroundActiveState = startInForeground
        started = true
        let interval = startInForeground ? Self.foregroundPollInterval : Self.backgroundPollInterval
        lock.unlock()

        rescheduleTimer(
            initialDelay: startInForeground ? interval : 3.0,
            repeatingInterval: interval
        )

        if startInForeground {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.refreshNow()
            }
        }
    }

    public func setForegroundActive(_ isForeground: Bool, refreshImmediately: Bool = false) {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        let changed = isForegroundActiveState != isForeground
        isForegroundActiveState = isForeground
        let isStarted = started
        let paused = isPausedState
        let interval = isForeground ? Self.foregroundPollInterval : Self.backgroundPollInterval
        lock.unlock()

        if isStarted && changed && !paused {
            rescheduleTimer(initialDelay: interval, repeatingInterval: interval)
        }
        if refreshImmediately && isForeground && isStarted && !paused {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.refreshNow()
            }
        }
    }

    /// Pauses periodic polling and passive BLE scanning (e.g. while display sleeps or screen is locked),
    /// resuming smoothly when unlocked or awakened without hammering sleeping wireless peripherals.
    public func setPaused(_ paused: Bool, refreshOnResume: Bool = true) {
        let (changed, isStarted, interval, activeProviders): (Bool, Bool, TimeInterval, [DeviceProvider]?) = lock.withLock {
            guard !stopped else { return (false, false, Self.backgroundPollInterval, nil) }
            let diff = isPausedState != paused
            isPausedState = paused
            let iv = isForegroundActiveState ? Self.foregroundPollInterval : Self.backgroundPollInterval
            return (diff, started, iv, providers)
        }
        guard changed else { return }

        activeProviders?.forEach { $0.setScanningPaused(paused) }
        guard isStarted else { return }

        if paused {
            timerQueue.async { [weak self] in
                self?.pollTimer?.cancel()
                self?.pollTimer = nil
            }
        } else {
            rescheduleTimer(initialDelay: interval, repeatingInterval: interval)
            if refreshOnResume {
                Task.detached(priority: .utility) { [weak self] in
                    _ = await self?.refreshNow()
                }
            }
        }
    }

    public func notifyHardwareChanged() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        let btProvider = providers?.compactMap { $0 as? BluetoothBatteryProvider }.first
        hotplugWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            btProvider?.forceRefreshProfilerCache()
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.refreshNow(forceProfilerRefresh: true, forceDeviceRefresh: true)
            }
        }
        hotplugWorkItem = item
        lock.unlock()

        // 700 ms debounce so macOS finishes enumerating USB/Bluetooth HID interfaces
        timerQueue.asyncAfter(deadline: .now() + .milliseconds(700), execute: item)
    }

    private func rescheduleTimer(initialDelay: TimeInterval, repeatingInterval: TimeInterval) {
        timerQueue.async { [weak self] in
            guard let self else { return }
            self.pollTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.timerQueue)
            timer.schedule(deadline: .now() + initialDelay, repeating: repeatingInterval, leeway: .milliseconds(250))
            timer.setEventHandler { [weak self] in
                Task.detached(priority: .utility) { [weak self] in
                    _ = await self?.refreshNow()
                }
            }
            self.pollTimer = timer
            timer.resume()
        }
    }

    @discardableResult
    public func refreshNow(
        nowUtc: Date = Date(),
        forceProfilerRefresh: Bool = false,
        forceDeviceRefresh: Bool? = nil
    ) async -> [DeviceInfo] {
        let shouldForceDevice = forceDeviceRefresh ?? forceProfilerRefresh
        let skippedResult: [DeviceInfo]? = lock.withLock {
            if stopped || isPolling || (isPausedState && !shouldForceDevice) {
                return visibleDevicesState
            }
            isPolling = true
            return nil
        }
        if let skippedResult {
            return skippedResult
        }

        defer {
            lock.withLock {
                isPolling = false
            }
        }

        let activeProviders = ensureProvidersInitialized()
        if forceProfilerRefresh {
            for case let bt as BluetoothBatteryProvider in activeProviders {
                bt.forceRefreshProfilerCache()
            }
        }

        let allDiscovered: [DeviceInfo] = await withTaskGroup(of: [DeviceInfo].self) { group in
            for provider in activeProviders {
                group.addTask {
                    await Self.pollWithTimeout(provider: provider, forceRefresh: shouldForceDevice, timeoutSeconds: 8.0)
                }
            }
            var combined: [DeviceInfo] = []
            for await chunk in group {
                combined.append(contentsOf: chunk)
            }
            return combined
        }

        let merged = Self.deduplicateAndOrder(allDiscovered)

        let (stabilized, previousVisible) = lock.withLock { () -> ([DeviceInfo], [DeviceInfo]) in
            let s = stabilizeDevicesLocked(merged, nowUtc: nowUtc)
            lastDiscoveredState = s
            return (s, visibleDevicesState)
        }

        let keepSleepingDongles = showSleepingDongleDevices()
        let keepInactiveBluetooth = showInactiveBluetoothDevices()
        var visible: [DeviceInfo]
        if !hideInactiveDevices {
            visible = stabilized
        } else {
            visible = stabilized.filter { dev in
                if dev.isConnectedOrCharging { return true }
                switch dev.connectionType {
                case .logiBolt, .logiUnifying, .razerHyperPolling, .keychronUltraLink, .wirelessReceiver:
                    return keepSleepingDongles
                case .bluetooth:
                    return keepInactiveBluetooth
                case .usbWired, .builtIn:
                    return keepSleepingDongles
                }
            }
        }

        for i in visible.indices {
            visible[i].chargingEtaTooltip = etaEstimator.getChargingTooltip(for: visible[i], nowUtc: nowUtc)
            let insights = history.recordReading(for: visible[i], utcNow: nowUtc)
            visible[i].dischargeEtaText = insights.dischargeEtaText
        }

        // Preserve previous `lastUpdated` timestamp when telemetry is identical to avoid idle UI churn
        let prevByKey = Dictionary(
            previousVisible.map { (DeviceKeyNormalizer.canonicalDeviceKey(for: $0), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for i in visible.indices {
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: visible[i])
            if let old = prevByKey[key], old.hasSameTelemetry(as: visible[i]) {
                visible[i].lastUpdated = old.lastUpdated
            }
        }

        let finalVisible = visible
        let callback = lock.withLock { () -> (@Sendable ([DeviceInfo], Date) -> Void)? in
            visibleDevicesState = finalVisible
            return onDevicesUpdated
        }

        callback?(finalVisible, nowUtc)
        return finalVisible
    }

    private static func pollWithTimeout(
        provider: DeviceProvider,
        forceRefresh: Bool,
        timeoutSeconds: TimeInterval
    ) async -> [DeviceInfo] {
        await withTaskGroup(of: [DeviceInfo]?.self) { group in
            group.addTask {
                await provider.pollDevices(forceRefresh: forceRefresh)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    private func stabilizeDevicesLocked(_ input: [DeviceInfo], nowUtc: Date) -> [DeviceInfo] {
        var devices = input
        var seenKeys: Set<String> = []
        seenKeys.reserveCapacity(devices.count)

        for i in devices.indices {
            var dev = devices[i]
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: dev)
            seenKeys.insert(key)

            var rec = stabilityByKey[key] ?? DeviceStabilityRecord()

            // 1. Preserve resolved identity & icon — never downgrade to generic placeholders
            if Self.isGenericPlaceholderName(dev.name), let best = rec.bestName, !best.isEmpty {
                dev.name = best
            } else if !Self.isGenericPlaceholderName(dev.name) {
                rec.bestName = dev.name
            }

            if dev.category == .generic && rec.bestCategory != .generic {
                dev.category = rec.bestCategory
            } else if dev.category != .generic {
                rec.bestCategory = dev.category
            }

            if Self.scoreIconKeySpecificity(dev.iconKey) >= Self.scoreIconKeySpecificity(rec.bestIconKey),
               !Self.isGenericIconKey(dev.iconKey) {
                rec.bestIconKey = dev.iconKey
            } else if let bestIcon = rec.bestIconKey, !bestIcon.isEmpty {
                dev.iconKey = bestIcon
            } else if dev.isConnectedOrCharging || !hideInactiveDevices {
                let resolvedIcon = DeviceIconResolver.resolveIconKey(name: dev.name, brand: dev.brand, category: dev.category)
                dev.iconKey = resolvedIcon
                if !Self.isGenericIconKey(resolvedIcon) {
                    rec.bestIconKey = resolvedIcon
                }
            }

            if let c = dev.colorName, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rec.bestColorName = c
            } else if let bestC = rec.bestColorName {
                dev.colorName = bestC
            }

            if let m = dev.hardwareModelCode, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rec.bestHardwareModelCode = m
            } else if let bestM = rec.bestHardwareModelCode {
                dev.hardwareModelCode = bestM
            }

            // 2. Preserve health metrics if a poll temporarily omits them
            if let v = dev.relativeMaxCapacityPercent { rec.lastRelativeMaxCapacityPercent = v }
            else if let prev = rec.lastRelativeMaxCapacityPercent { dev.relativeMaxCapacityPercent = prev }

            if let v = dev.chargeCycleCount { rec.lastChargeCycleCount = v }
            else if let prev = rec.lastChargeCycleCount { dev.chargeCycleCount = prev }

            if let v = dev.designedCycleCount { rec.lastDesignedCycleCount = v }
            else if let prev = rec.lastDesignedCycleCount { dev.designedCycleCount = prev }

            if let v = dev.reportedBatteryHealth { rec.lastReportedBatteryHealth = v }
            else if let prev = rec.lastReportedBatteryHealth { dev.reportedBatteryHealth = prev }

            // 3. Stabilize Active <-> Inactive transitions with sleep hysteresis
            if dev.state == .connected || dev.state == .charging {
                rec.lastActiveUtc = nowUtc
                if let bp = dev.batteryPercent { rec.lastBatteryPercent = bp }
                else if let prev = rec.lastBatteryPercent { dev.batteryPercent = prev }

                if let lp = dev.leftBatteryPercent {
                    rec.lastLeftBatteryPercent = lp
                    rec.lastIsLeftCharging = dev.isLeftCharging
                } else if let prev = rec.lastLeftBatteryPercent {
                    dev.leftBatteryPercent = prev
                    dev.isLeftCharging = rec.lastIsLeftCharging
                }

                if let rp = dev.rightBatteryPercent {
                    rec.lastRightBatteryPercent = rp
                    rec.lastIsRightCharging = dev.isRightCharging
                } else if let prev = rec.lastRightBatteryPercent {
                    dev.rightBatteryPercent = prev
                    dev.isRightCharging = rec.lastIsRightCharging
                }

                if let cp = dev.caseBatteryPercent {
                    rec.lastCaseBatteryPercent = cp
                    rec.lastIsCaseCharging = dev.isCaseCharging
                } else if let prev = rec.lastCaseBatteryPercent {
                    dev.caseBatteryPercent = prev
                    dev.isCaseCharging = rec.lastIsCaseCharging
                }

                rec.lastChargingUtc = (dev.state == .charging) ? nowUtc : nil

                if let d = dev.statusDetail, !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    rec.lastStatusDetail = d
                }
            } else if let lastActive = rec.lastActiveUtc {
                let sinceActive = nowUtc.timeIntervalSince(lastActive)
                if sinceActive < activeToInactiveGracePeriod {
                    let holdCharging: Bool = if let lastChg = rec.lastChargingUtc {
                        nowUtc.timeIntervalSince(lastChg) < Self.chargingContentionGracePeriod
                    } else {
                        false
                    }
                    dev.state = holdCharging ? .charging : .connected
                    dev.isCharging = holdCharging

                    if let prev = rec.lastBatteryPercent { dev.batteryPercent = prev }
                    if let prev = rec.lastLeftBatteryPercent {
                        dev.leftBatteryPercent = prev
                        dev.isLeftCharging = rec.lastIsLeftCharging
                    }
                    if let prev = rec.lastRightBatteryPercent {
                        dev.rightBatteryPercent = prev
                        dev.isRightCharging = rec.lastIsRightCharging
                    }
                    if let prev = rec.lastCaseBatteryPercent {
                        dev.caseBatteryPercent = prev
                        dev.isCaseCharging = rec.lastIsCaseCharging
                    }
                    if (dev.statusDetail?.isEmpty ?? true), let prevDetail = rec.lastStatusDetail {
                        dev.statusDetail = prevDetail
                    }
                } else {
                    // Grace period expired — settle cleanly into Inactive without stale battery %
                    dev.state = .inactive
                    dev.isCharging = false
                    dev.batteryPercent = nil
                    dev.leftBatteryPercent = nil
                    dev.isLeftCharging = false
                    dev.rightBatteryPercent = nil
                    dev.isRightCharging = false
                    dev.caseBatteryPercent = nil
                    dev.isCaseCharging = false
                    rec.lastBatteryPercent = nil
                    rec.lastLeftBatteryPercent = nil
                    rec.lastIsLeftCharging = false
                    rec.lastRightBatteryPercent = nil
                    rec.lastIsRightCharging = false
                    rec.lastCaseBatteryPercent = nil
                    rec.lastIsCaseCharging = false
                    rec.lastChargingUtc = nil
                }
            } else {
                dev.batteryPercent = nil
                dev.isCharging = false
            }

            stabilityByKey[key] = rec
            devices[i] = dev
        }

        if stabilityByKey.count > seenKeys.count {
            stabilityByKey = stabilityByKey.filter { seenKeys.contains($0.key) }
        }

        return Self.sortDevices(devices)
    }

    public static func deduplicateAndOrder(_ discovered: [DeviceInfo]) -> [DeviceInfo] {
        var byCanonical: [String: DeviceInfo] = [:]
        byCanonical.reserveCapacity(discovered.count)

        for var dev in discovered {
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: dev)
            guard var existing = byCanonical[key] else {
                byCanonical[key] = dev
                continue
            }

            if scoreTransport(dev) > scoreTransport(existing) {
                if dev.batteryPercent == nil, let prev = existing.batteryPercent {
                    dev.batteryPercent = prev
                }
                mergeTelemetry(into: &dev, from: existing)
                byCanonical[key] = dev
            } else {
                if existing.batteryPercent == nil, let incoming = dev.batteryPercent {
                    existing.batteryPercent = incoming
                }
                mergeTelemetry(into: &existing, from: dev)
                byCanonical[key] = existing
            }
        }

        return sortDevices(Array(byCanonical.values))
    }

    private static func sortDevices(_ devices: [DeviceInfo]) -> [DeviceInfo] {
        devices.sorted { a, b in
            if a.sortPriority != b.sortPriority {
                return a.sortPriority < b.sortPriority
            }
            let aInactive = a.state == .inactive ? 1 : 0
            let bInactive = b.state == .inactive ? 1 : 0
            if aInactive != bInactive {
                return aInactive < bInactive
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private static func mergeTelemetry(into target: inout DeviceInfo, from source: DeviceInfo) {
        if scoreIconKeySpecificity(source.iconKey) > scoreIconKeySpecificity(target.iconKey) {
            target.iconKey = source.iconKey
        }
        if (target.colorName?.isEmpty ?? true), let c = source.colorName, !c.isEmpty {
            target.colorName = c
        }
        if (target.hardwareModelCode?.isEmpty ?? true), let m = source.hardwareModelCode, !m.isEmpty {
            target.hardwareModelCode = m
        }
        if target.relativeMaxCapacityPercent == nil { target.relativeMaxCapacityPercent = source.relativeMaxCapacityPercent }
        if target.chargeCycleCount == nil { target.chargeCycleCount = source.chargeCycleCount }
        if target.designedCycleCount == nil { target.designedCycleCount = source.designedCycleCount }
        if target.reportedBatteryHealth == nil { target.reportedBatteryHealth = source.reportedBatteryHealth }
        if target.leftBatteryPercent == nil, let l = source.leftBatteryPercent {
            target.leftBatteryPercent = l
            target.isLeftCharging = source.isLeftCharging
        }
        if target.rightBatteryPercent == nil, let r = source.rightBatteryPercent {
            target.rightBatteryPercent = r
            target.isRightCharging = source.isRightCharging
        }
        if target.caseBatteryPercent == nil, let c = source.caseBatteryPercent {
            target.caseBatteryPercent = c
            target.isCaseCharging = source.isCaseCharging
        }
    }

    private static func scoreTransport(_ d: DeviceInfo) -> Int {
        var score: Int = switch d.state {
        case .charging: 300
        case .connected: 200
        case .inactive: 50
        }
        if d.batteryPercent != nil { score += 40 }
        switch d.connectionType {
        case .logiBolt, .razerHyperPolling, .keychronUltraLink:
            score += 10
        default:
            break
        }
        return score
    }

    private static func isGenericPlaceholderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return true }
        return trimmed.hasPrefix("logitech device")
            || trimmed == "wireless device"
            || trimmed == "unknown device"
    }

    private static func isGenericIconKey(_ key: String?) -> Bool {
        guard let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return key.lowercased().hasPrefix("generic")
    }

    static func scoreIconKeySpecificity(_ iconKey: String?) -> Int {
        guard let key = iconKey, !isGenericIconKey(key) else { return 0 }
        let lower = key.lowercased()
        if lower.hasPrefix("logi:") {
            let withoutPrefix = String(key.dropFirst(5))
            let core = withoutPrefix.split(separator: "|", maxSplits: 1).first.map(String.init) ?? withoutPrefix
            if let colonIdx = core.firstIndex(of: ":"), core.index(after: colonIdx) < core.endIndex {
                return 30
            }
            return 20
        }
        if lower.hasPrefix("airpods_max:") { return 30 }
        return 10
    }

    public func getAppleBeaconDiagnostics() -> [String] {
        lock.lock()
        let bt = providers?.compactMap { $0 as? BluetoothBatteryProvider }.first
        lock.unlock()
        return bt?.getObservedAppleBeacons() ?? []
    }

    public func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        hotplugWorkItem?.cancel()
        hotplugWorkItem = nil
        let activeProviders = providers
        providers = nil
        lock.unlock()

        timerQueue.sync {
            pollTimer?.cancel()
            pollTimer = nil
        }

        activeProviders?.forEach { $0.stop() }
        history.flush()
    }
}
