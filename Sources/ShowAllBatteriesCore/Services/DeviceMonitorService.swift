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
    public static let defaultWakeRefreshDelay: TimeInterval = 2.0
    public static let defaultRecentlyInactiveWindow: TimeInterval = 7 * 24 * 3600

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
        /// Last observed battery readings preserved across grace expiry for the 7-day Recently Inactive view.
        var lastKnownBatteryPercent: Int?
        var lastKnownLeftBatteryPercent: Int?
        var lastKnownRightBatteryPercent: Int?
        var lastKnownCaseBatteryPercent: Int?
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
    private let identityStore: DeviceIdentityStore?
    private let activeToInactiveGracePeriod: TimeInterval
    private let wakeRefreshDelay: TimeInterval
    private let recentlyInactiveWindow: TimeInterval
    public let hideInactiveDevices: Bool
    private let showSleepingDongleDevices: @Sendable () -> Bool
    private let showInactiveBluetoothDevices: @Sendable () -> Bool
    private var stabilityByKey: [String: DeviceStabilityRecord] = [:]
    private var customAliasesByKey: [String: String] = [:]
    private var showRecentlyInactiveDevicesState: Bool
    private var pollTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "com.vcdx71.ShowAllBatteries.monitorTimer", qos: .utility)
    private var hotplugWorkItem: DispatchWorkItem?
    private var wakeWorkItem: DispatchWorkItem?
    private var started = false
    private var isForegroundActiveState = true
    private var isPausedState = false
    private var isSuspendedState = false
    private var wakeRefreshPending = false
    private var wakeRefreshGeneration: UInt64 = 0
    private var hasCompletedPollState = false
    private var lastPollUtcState = Date.distantPast
    private var isPolling = false
    private var stopped = false

    private var visibleDevicesState: [DeviceInfo] = []
    private var lastDiscoveredState: [DeviceInfo] = []
    private var lastStabilizedState: [DeviceInfo] = []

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

    public var isSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isSuspendedState
    }

    public var showRecentlyInactiveDevices: Bool {
        lock.lock()
        defer { lock.unlock() }
        return showRecentlyInactiveDevicesState
    }

    public var currentPollInterval: TimeInterval {
        isForegroundActive ? Self.foregroundPollInterval : Self.backgroundPollInterval
    }

    public init(
        providers: [DeviceProvider]? = nil,
        activeToInactiveGracePeriod: TimeInterval = defaultActiveToInactiveGracePeriod,
        hideInactiveDevices: Bool = true,
        historyService: BatteryHistoryService? = nil,
        identityStore: DeviceIdentityStore? = nil,
        wakeRefreshDelay: TimeInterval = defaultWakeRefreshDelay,
        recentlyInactiveWindow: TimeInterval = defaultRecentlyInactiveWindow,
        showRecentlyInactiveDevices: Bool = false,
        includeMacBattery: @escaping @Sendable () -> Bool = { false },
        showSleepingDongleDevices: @escaping @Sendable () -> Bool = { false },
        showInactiveBluetoothDevices: @escaping @Sendable () -> Bool = { false }
    ) {
        self.activeToInactiveGracePeriod = activeToInactiveGracePeriod
        self.wakeRefreshDelay = max(0, wakeRefreshDelay)
        self.recentlyInactiveWindow = max(60, recentlyInactiveWindow)
        self.hideInactiveDevices = hideInactiveDevices
        self.showRecentlyInactiveDevicesState = showRecentlyInactiveDevices
        self.showSleepingDongleDevices = showSleepingDongleDevices
        self.showInactiveBluetoothDevices = showInactiveBluetoothDevices
        self.history = historyService ?? BatteryHistoryService(persistToDisk: providers == nil)
        self.identityStore = identityStore ?? (providers == nil ? DeviceIdentityStore.shared : nil)

        if let provided = providers {
            self.providers = provided
            self.providerFactory = { provided }
            attachPassiveProviderHooks(provided)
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
        let (result, createdToAttach): ([DeviceProvider], [DeviceProvider]?) = lock.withLock {
            if let existing = providers {
                return (existing, nil)
            }
            let created = providerFactory()
            providers = created
            return (created, created)
        }
        if let createdToAttach {
            attachPassiveProviderHooks(createdToAttach)
        }
        return result
    }

    private func attachPassiveProviderHooks(_ providerList: [DeviceProvider]) {
        for p in providerList {
            if let bt = p as? BluetoothBatteryProvider {
                bt.onPassiveBeaconStateChanged = { [weak self] in
                    self?.notifyPassiveTelemetryChanged()
                }
            }
        }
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
        let suspended = isSuspendedState
        lock.unlock()

        if !suspended {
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
        let suspended = isSuspendedState
        let wakePending = wakeRefreshPending
        let interval = isForeground ? Self.foregroundPollInterval : Self.backgroundPollInterval
        lock.unlock()

        if isStarted && changed && !paused && !suspended {
            rescheduleTimer(initialDelay: interval, repeatingInterval: interval)
        }
        if refreshImmediately && isForeground && isStarted && !paused && !suspended && !wakePending {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.refreshNow()
            }
        }
    }

    /// Pauses periodic polling and passive BLE scanning (e.g. while display sleeps or screen is locked),
    /// resuming smoothly when unlocked or awakened without hammering sleeping wireless peripherals.
    public func setPaused(_ paused: Bool, refreshOnResume: Bool = true) {
        let (changed, isStarted, suspended, wakePending, interval, activeProviders): (Bool, Bool, Bool, Bool, TimeInterval, [DeviceProvider]?) = lock.withLock {
            guard !stopped else { return (false, false, false, false, Self.backgroundPollInterval, nil) }
            let diff = isPausedState != paused
            isPausedState = paused
            let iv = isForegroundActiveState ? Self.foregroundPollInterval : Self.backgroundPollInterval
            return (diff, started, isSuspendedState, wakeRefreshPending, iv, providers)
        }
        guard changed else { return }

        if !suspended {
            activeProviders?.forEach { $0.setScanningPaused(paused) }
        }
        guard isStarted, !suspended else { return }

        if paused {
            timerQueue.async { [weak self] in
                self?.pollTimer?.cancel()
                self?.pollTimer = nil
            }
        } else {
            rescheduleTimer(initialDelay: interval, repeatingInterval: interval)
            if refreshOnResume && !wakePending {
                Task.detached(priority: .utility) { [weak self] in
                    _ = await self?.refreshNow()
                }
            }
        }
    }

    /// Called on passive OS `NSWorkspace.willSleepNotification`: pauses polling/debounced timers,
    /// records the sleep-gap start boundary in battery history, and flushes cleanly.
    public func notifySystemSuspend(nowUtc: Date = Date()) {
        let activeProviders: [DeviceProvider]? = lock.withLock {
            guard !stopped else { return nil }
            isSuspendedState = true
            wakeRefreshPending = false
            wakeRefreshGeneration &+= 1
            hotplugWorkItem?.cancel()
            hotplugWorkItem = nil
            wakeWorkItem?.cancel()
            wakeWorkItem = nil
            return providers
        }

        activeProviders?.forEach { $0.setScanningPaused(true) }
        notifyProvidersSystemSuspend()
        timerQueue.async { [weak self] in
            self?.pollTimer?.cancel()
            self?.pollTimer = nil
        }

        history.recordSystemSuspend(utcNow: nowUtc)
        history.flush()
    }

    /// Called on passive OS `NSWorkspace.didWakeNotification`: closes the battery-history sleep gap
    /// and schedules ONE coalesced hardware rescan (`wakeRefreshDelay`, default 2 s) that absorbs
    /// duplicate wake notifications and post-wake USB/Bluetooth re-enumeration storms.
    public func notifySystemResume(nowUtc: Date = Date()) {
        IOKitHidTransport.shared.invalidateDeviceCache()
        history.recordSystemResume(utcNow: nowUtc)
        notifyProvidersSystemResume(nowUtc: nowUtc)

        let (shouldSchedule, isStarted, paused, interval, activeProviders): (Bool, Bool, Bool, TimeInterval, [DeviceProvider]?) = lock.withLock {
            guard !stopped else { return (false, false, false, Self.backgroundPollInterval, nil) }
            isSuspendedState = false
            if wakeRefreshPending {
                return (false, started, isPausedState, currentPollIntervalLocked(), nil)
            }
            wakeRefreshPending = true
            wakeRefreshGeneration &+= 1
            let generation = wakeRefreshGeneration
            hotplugWorkItem?.cancel()
            hotplugWorkItem = nil
            wakeWorkItem?.cancel()

            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let (shouldRun, btProvider): (Bool, BluetoothBatteryProvider?) = self.lock.withLock {
                    guard !self.stopped && !self.isSuspendedState && self.wakeRefreshGeneration == generation else {
                        if self.wakeRefreshGeneration == generation {
                            self.wakeRefreshPending = false
                        }
                        return (false, nil)
                    }
                    let bt = self.providers?.compactMap { $0 as? BluetoothBatteryProvider }.first
                    return (true, bt)
                }
                guard shouldRun else { return }
                btProvider?.forceRefreshProfilerCache()
                Task.detached(priority: .utility) { [weak self] in
                    defer {
                        self?.lock.withLock {
                            if self?.wakeRefreshGeneration == generation {
                                self?.wakeRefreshPending = false
                            }
                        }
                    }
                    _ = await self?.refreshNow(forceProfilerRefresh: true, forceDeviceRefresh: true)
                }
            }
            wakeWorkItem = item
            return (true, started, isPausedState, currentPollIntervalLocked(), providers)
        }

        guard shouldSchedule else { return }

        if !paused {
            activeProviders?.forEach { $0.setScanningPaused(false) }
            if isStarted {
                // Push periodic polling out so it cannot collide with the single coalesced wake scan
                rescheduleTimer(initialDelay: interval, repeatingInterval: interval)
            }
        }

        let delayNs = Int64((wakeRefreshDelay * 1_000_000_000.0).rounded())
        let workItem = lock.withLock { wakeWorkItem }
        if let workItem {
            timerQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(delayNs)), execute: workItem)
        }
    }

    public func notifyHardwareChanged() {
        IOKitHidTransport.shared.invalidateDeviceCache()
        notifyProvidersWakeOrHotPlug(nowUtc: Date())
        lock.lock()
        guard !stopped, !isSuspendedState else {
            lock.unlock()
            return
        }
        // Absorb post-wake USB/BT re-enumeration storms into the single coalesced wake scan
        if wakeRefreshPending {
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

    /// Called when a passive OS/BLE event (such as an Apple Continuity charging beacon) reports a
    /// real state transition. Schedules one debounced UI/cache refresh WITHOUT resetting any hardware
    /// provider's Principle 0 rate-limits or sleep backoffs (zero extra RF/HID/GATT polls).
    public func notifyPassiveTelemetryChanged() {
        lock.lock()
        guard !stopped, !isSuspendedState, !isPausedState else {
            lock.unlock()
            return
        }
        if wakeRefreshPending {
            lock.unlock()
            return
        }
        hotplugWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.refreshNow(forceProfilerRefresh: false, forceDeviceRefresh: false)
            }
        }
        hotplugWorkItem = item
        lock.unlock()

        timerQueue.asyncAfter(deadline: .now() + .milliseconds(700), execute: item)
    }

    private func notifyProvidersWakeOrHotPlug(nowUtc: Date) {
        let activeProviders = lock.withLock { providers }
        activeProviders?.forEach { provider in
            if let telemetryProvider = provider as? HardwareTelemetryProvider {
                telemetryProvider.notifyWakeOrHotPlug(nowUtc: nowUtc)
            }
        }
    }

    private func notifyProvidersSystemSuspend() {
        let activeProviders = lock.withLock { providers }
        activeProviders?.forEach { provider in
            if let telemetryProvider = provider as? HardwareTelemetryProvider {
                telemetryProvider.notifySystemSuspend()
            }
        }
    }

    private func notifyProvidersSystemResume(nowUtc: Date) {
        let activeProviders = lock.withLock { providers }
        activeProviders?.forEach { provider in
            if let telemetryProvider = provider as? HardwareTelemetryProvider {
                telemetryProvider.notifySystemResume(nowUtc: nowUtc)
            }
        }
    }

    public func getHardwareIoTelemetrySnapshots() -> [ProviderIoSnapshot] {
        let activeProviders = lock.withLock { providers } ?? []
        return activeProviders.compactMap { ($0 as? HardwareTelemetryProvider)?.getIoTelemetrySnapshot() }
    }

    /// Updates active custom device aliases (keyed by canonical device key) and immediately
    /// applies them to all live/visible devices without altering underlying hardware names.
    public func applyCustomAliases(_ aliases: [String: String]) {
        var normalized: [String: String] = [:]
        for (rawKey, rawVal) in aliases {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, let alias = AppSettings.normalizeAlias(rawVal) else { continue }
            normalized[key] = alias
        }

        let (updatedVisible, callback, stamp): ([DeviceInfo]?, (@Sendable ([DeviceInfo], Date) -> Void)?, Date) = lock.withLock {
            let changed = customAliasesByKey != normalized
            customAliasesByKey = normalized
            guard changed || !visibleDevicesState.isEmpty || !lastDiscoveredState.isEmpty else {
                return (nil, nil, Date())
            }
            applyAliasesLocked(&lastDiscoveredState)
            applyAliasesLocked(&lastStabilizedState)
            let before = visibleDevicesState
            applyAliasesLocked(&visibleDevicesState)
            let visibleChanged = before != visibleDevicesState
            let stamp = lastPollUtcState == .distantPast ? Date() : lastPollUtcState
            return (visibleChanged ? visibleDevicesState : nil, visibleChanged ? onDevicesUpdated : nil, stamp)
        }

        if let updatedVisible {
            callback?(updatedVisible, stamp)
        }
    }

    /// Toggles surfacing recently inactive devices (seen within the last 7 days) and immediately
    /// rebuilds the visible device list with zero hardware I/O latency.
    public func setShowRecentlyInactiveDevices(_ show: Bool, nowUtc: Date? = nil) {
        let (changed, hasPoll, stabilizedSnapshot, effectiveNow): (Bool, Bool, [DeviceInfo], Date) = lock.withLock {
            guard !stopped else { return (false, false, [], Date()) }
            let diff = showRecentlyInactiveDevicesState != show
            showRecentlyInactiveDevicesState = show
            let stamp = nowUtc ?? (lastPollUtcState != .distantPast ? lastPollUtcState : Date())
            return (diff, hasCompletedPollState, lastStabilizedState, stamp)
        }
        guard changed, hasPoll else { return }

        var visible = buildVisibleDevices(stabilized: stabilizedSnapshot, includeRecentlyInactive: show, nowUtc: effectiveNow)
        let callback: (@Sendable ([DeviceInfo], Date) -> Void)? = lock.withLock {
            applyAliasesLocked(&visible)
            visibleDevicesState = visible
            return onDevicesUpdated
        }
        callback?(visible, effectiveNow)
    }

    private func currentPollIntervalLocked() -> TimeInterval {
        isForegroundActiveState ? Self.foregroundPollInterval : Self.backgroundPollInterval
    }

    private func rescheduleTimer(initialDelay: TimeInterval, repeatingInterval: TimeInterval) {
        timerQueue.async { [weak self] in
            guard let self else { return }
            self.pollTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.timerQueue)
            timer.schedule(deadline: .now() + initialDelay, repeating: repeatingInterval, leeway: .milliseconds(250))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let skip = self.lock.withLock { self.stopped || self.isSuspendedState || self.wakeRefreshPending }
                if skip { return }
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
            if stopped || isPolling || isSuspendedState || (isPausedState && !shouldForceDevice) {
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

        let (stabilized, previousVisible, includeRecentlyInactive) = lock.withLock { () -> ([DeviceInfo], [DeviceInfo], Bool) in
            var s = stabilizeDevicesLocked(merged, nowUtc: nowUtc)
            applyAliasesLocked(&s)
            lastDiscoveredState = s
            lastStabilizedState = s
            hasCompletedPollState = true
            lastPollUtcState = nowUtc
            return (s, visibleDevicesState, showRecentlyInactiveDevicesState)
        }

        // Record active devices into history first so RecentDeviceSnapshots are always fresh
        var activeInsightsByKey: [String: BatteryInsights] = [:]
        for dev in stabilized where dev.isConnectedOrCharging {
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: dev)
            activeInsightsByKey[key] = history.recordReading(for: dev, utcNow: nowUtc)
        }

        var visible = buildVisibleDevices(
            stabilized: stabilized,
            includeRecentlyInactive: includeRecentlyInactive,
            nowUtc: nowUtc
        )

        for i in visible.indices {
            if visible[i].isConnectedOrCharging {
                let key = DeviceKeyNormalizer.canonicalDeviceKey(for: visible[i])
                visible[i].chargingEtaTooltip = etaEstimator.getChargingTooltip(for: visible[i], nowUtc: nowUtc)
                if let insights = activeInsightsByKey[key] {
                    visible[i].dischargeEtaText = insights.dischargeEtaText
                } else {
                    visible[i].dischargeEtaText = history.recordReading(for: visible[i], utcNow: nowUtc).dischargeEtaText
                }
            } else {
                visible[i].chargingEtaTooltip = nil
                visible[i].dischargeEtaText = nil
                visible[i].isCharging = false
            }
        }

        // Preserve previous `lastUpdated` timestamp when telemetry is identical to avoid idle UI churn
        let prevByKey = Dictionary(
            previousVisible.map { (DeviceKeyNormalizer.canonicalDeviceKey(for: $0), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        lock.withLock {
            applyAliasesLocked(&visible)
        }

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

    private func buildVisibleDevices(
        stabilized: [DeviceInfo],
        includeRecentlyInactive: Bool,
        nowUtc: Date
    ) -> [DeviceInfo] {
        let active = stabilized.filter { $0.isConnectedOrCharging }

        if !hideInactiveDevices {
            return stabilized
        }

        let keepSleepingDongles = showSleepingDongleDevices()
        let keepInactiveBluetooth = showInactiveBluetoothDevices()

        if !includeRecentlyInactive {
            return stabilized.filter { dev in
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

        let activeKeys = Set(active.map { DeviceKeyNormalizer.canonicalDeviceKey(for: $0) })
        let cutoffUtc = nowUtc.addingTimeInterval(-recentlyInactiveWindow)
        let stabilitySnapshot = lock.withLock { stabilityByKey }
        var inactiveByKey: [String: DeviceInfo] = [:]

        // Source 1: Inactive entries returned by live hardware providers seen within the 7-day window
        // (or physically attached sleeping USB receivers when `showSleepingDongleDevices` is enabled)
        for dev in stabilized where dev.isInactive {
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: dev)
            if activeKeys.contains(key) || inactiveByKey[key] != nil { continue }

            let rec = stabilitySnapshot[key]
            let histSnap = history.tryGetRecentSnapshot(canonicalKey: key, maxAge: recentlyInactiveWindow, utcNow: nowUtc)
            let identity = identityStore?.tryGet(key, dev.id)

            let lastSeenUtc = Self.pickMostRecentValidTimestamp(
                cutoffUtc: cutoffUtc,
                candidates: [rec?.lastActiveUtc, histSnap?.lastSeenUtc, dev.lastSeenUtc, identity?.lastSeenUtc]
            )

            let isSleepingDongle = dev.connectionType != .bluetooth && keepSleepingDongles
            guard lastSeenUtc != nil || isSleepingDongle else {
                continue
            }

            let preferRecBattery: Bool = {
                guard let recActive = rec?.lastActiveUtc else { return false }
                guard let snapSeen = histSnap?.lastSeenUtc else { return true }
                return recActive >= snapSeen
            }()

            let lastPct = preferRecBattery
                ? (rec?.lastKnownBatteryPercent ?? histSnap?.batteryPercent ?? dev.batteryPercent)
                : (histSnap?.batteryPercent ?? rec?.lastKnownBatteryPercent ?? dev.batteryPercent)
            let lastLeft = preferRecBattery
                ? (rec?.lastKnownLeftBatteryPercent ?? histSnap?.leftBatteryPercent ?? dev.leftBatteryPercent)
                : (histSnap?.leftBatteryPercent ?? rec?.lastKnownLeftBatteryPercent ?? dev.leftBatteryPercent)
            let lastRight = preferRecBattery
                ? (rec?.lastKnownRightBatteryPercent ?? histSnap?.rightBatteryPercent ?? dev.rightBatteryPercent)
                : (histSnap?.rightBatteryPercent ?? rec?.lastKnownRightBatteryPercent ?? dev.rightBatteryPercent)
            let lastCase = preferRecBattery
                ? (rec?.lastKnownCaseBatteryPercent ?? histSnap?.caseBatteryPercent ?? dev.caseBatteryPercent)
                : (histSnap?.caseBatteryPercent ?? rec?.lastKnownCaseBatteryPercent ?? dev.caseBatteryPercent)

            let resolvedName: String = if !Self.isGenericPlaceholderName(dev.name) {
                dev.name
            } else if let best = rec?.bestName, !best.isEmpty {
                best
            } else {
                histSnap?.name ?? dev.name
            }
            let resolvedBrand = !dev.brand.isEmpty ? dev.brand : (histSnap?.brand ?? "")
            let resolvedCategory: DeviceCategory = if dev.category != .generic {
                dev.category
            } else if let recCat = rec?.bestCategory, recCat != .generic {
                recCat
            } else {
                histSnap?.category ?? .generic
            }
            let resolvedIcon = Self.pickBestIconKey(
                candidates: [dev.iconKey, rec?.bestIconKey, histSnap?.iconKey, identity?.iconVariantKey],
                name: resolvedName,
                brand: resolvedBrand,
                category: resolvedCategory
            )
            let resolvedConnLabel = !dev.connectionLabel.isEmpty ? dev.connectionLabel : (histSnap?.connectionLabel ?? "")

            inactiveByKey[key] = DeviceInfo(
                id: dev.id,
                name: resolvedName,
                brand: resolvedBrand,
                category: resolvedCategory,
                state: .inactive,
                batteryPercent: lastPct,
                isCharging: false,
                leftBatteryPercent: lastLeft,
                isLeftCharging: false,
                rightBatteryPercent: lastRight,
                isRightCharging: false,
                caseBatteryPercent: lastCase,
                isCaseCharging: false,
                connectionType: dev.connectionType,
                connectionLabel: resolvedConnLabel,
                iconKey: resolvedIcon,
                colorName: dev.colorName ?? rec?.bestColorName ?? histSnap?.colorName ?? identity?.colorName,
                hardwareModelCode: dev.hardwareModelCode ?? rec?.bestHardwareModelCode ?? histSnap?.hardwareModelCode ?? identity?.modelCode,
                chargingEtaTooltip: nil,
                dischargeEtaText: nil,
                statusDetail: lastSeenUtc == nil ? dev.statusDetail : nil,
                lastSeenUtc: lastSeenUtc,
                lastSeenText: lastSeenUtc.map { BatteryHistoryService.formatLastSeen($0, utcNow: nowUtc) },
                lastUpdated: lastSeenUtc ?? dev.lastUpdated,
                relativeMaxCapacityPercent: dev.relativeMaxCapacityPercent ?? rec?.lastRelativeMaxCapacityPercent ?? histSnap?.relativeMaxCapacityPercent,
                chargeCycleCount: dev.chargeCycleCount ?? rec?.lastChargeCycleCount ?? histSnap?.chargeCycleCount,
                designedCycleCount: dev.designedCycleCount ?? rec?.lastDesignedCycleCount ?? histSnap?.designedCycleCount,
                reportedBatteryHealth: dev.reportedBatteryHealth ?? rec?.lastReportedBatteryHealth,
                sortPriority: dev.sortPriority
            )
        }

        // Source 2: Persisted recent snapshots from BatteryHistoryService (e.g. disconnected BT devices or unplugged dongles)
        let recentSnapshots = history.getRecentDeviceSnapshots(maxAge: recentlyInactiveWindow, utcNow: nowUtc)
        for (key, snap) in recentSnapshots {
            if activeKeys.contains(key) || inactiveByKey[key] != nil { continue }
            guard !snap.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let identity = identityStore?.tryGet(key, snap.id)
            let resolvedIcon = Self.pickBestIconKey(
                candidates: [snap.iconKey, identity?.iconVariantKey],
                name: snap.name,
                brand: snap.brand,
                category: snap.category
            )

            inactiveByKey[key] = DeviceInfo(
                id: snap.id.isEmpty ? "recent:\(key)" : snap.id,
                name: snap.name,
                brand: snap.brand,
                category: snap.category,
                state: .inactive,
                batteryPercent: snap.batteryPercent,
                isCharging: false,
                leftBatteryPercent: snap.leftBatteryPercent,
                isLeftCharging: false,
                rightBatteryPercent: snap.rightBatteryPercent,
                isRightCharging: false,
                caseBatteryPercent: snap.caseBatteryPercent,
                isCaseCharging: false,
                connectionType: snap.connectionType,
                connectionLabel: snap.connectionLabel,
                iconKey: resolvedIcon,
                colorName: snap.colorName ?? identity?.colorName,
                hardwareModelCode: snap.hardwareModelCode ?? identity?.modelCode,
                chargingEtaTooltip: nil,
                dischargeEtaText: nil,
                statusDetail: nil,
                lastSeenUtc: snap.lastSeenUtc,
                lastSeenText: BatteryHistoryService.formatLastSeen(snap.lastSeenUtc, utcNow: nowUtc),
                lastUpdated: snap.lastSeenUtc,
                relativeMaxCapacityPercent: snap.relativeMaxCapacityPercent,
                chargeCycleCount: snap.chargeCycleCount,
                designedCycleCount: snap.designedCycleCount,
                sortPriority: snap.sortPriority
            )
        }

        guard !inactiveByKey.isEmpty else {
            return active
        }

        let sortedInactive = inactiveByKey.values.sorted { a, b in
            let aSeen = a.lastSeenUtc ?? .distantPast
            let bSeen = b.lastSeenUtc ?? .distantPast
            if aSeen != bSeen { return aSeen > bSeen }
            if a.sortPriority != b.sortPriority { return a.sortPriority < b.sortPriority }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        return active + sortedInactive
    }

    private func applyAliasesLocked(_ devices: inout [DeviceInfo]) {
        if customAliasesByKey.isEmpty {
            for i in devices.indices where devices[i].customAlias != nil {
                devices[i].customAlias = nil
            }
            return
        }
        for i in devices.indices {
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: devices[i])
            let target = customAliasesByKey[key]
            if devices[i].customAlias != target {
                devices[i].customAlias = target
            }
        }
    }

    private static func pickMostRecentValidTimestamp(cutoffUtc: Date, candidates: [Date?]) -> Date? {
        var best: Date?
        for ts in candidates {
            guard let ts, ts != .distantPast, ts >= cutoffUtc else { continue }
            if best == nil || ts > best! {
                best = ts
            }
        }
        return best
    }

    private static func pickBestIconKey(
        candidates: [String?],
        name: String,
        brand: String,
        category: DeviceCategory
    ) -> String {
        var best: String?
        var bestScore = -1
        for candidate in candidates {
            guard let c = candidate, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let score = scoreIconKeySpecificity(c)
            if score > bestScore {
                bestScore = score
                best = c
            }
        }
        if let best, bestScore > 0 {
            return best
        }
        return DeviceIconResolver.resolveIconKey(name: name, brand: brand, category: category)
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
                if let bp = dev.batteryPercent {
                    rec.lastBatteryPercent = bp
                    rec.lastKnownBatteryPercent = bp
                } else if let prev = rec.lastBatteryPercent {
                    dev.batteryPercent = prev
                }

                if let lp = dev.leftBatteryPercent {
                    rec.lastLeftBatteryPercent = lp
                    rec.lastKnownLeftBatteryPercent = lp
                    rec.lastIsLeftCharging = dev.isLeftCharging
                } else if let prev = rec.lastLeftBatteryPercent {
                    dev.leftBatteryPercent = prev
                    dev.isLeftCharging = rec.lastIsLeftCharging
                }

                if let rp = dev.rightBatteryPercent {
                    rec.lastRightBatteryPercent = rp
                    rec.lastKnownRightBatteryPercent = rp
                    rec.lastIsRightCharging = dev.isRightCharging
                } else if let prev = rec.lastRightBatteryPercent {
                    dev.rightBatteryPercent = prev
                    dev.isRightCharging = rec.lastIsRightCharging
                }

                if let cp = dev.caseBatteryPercent {
                    rec.lastCaseBatteryPercent = cp
                    rec.lastKnownCaseBatteryPercent = cp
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
                    // Grace period expired — settle cleanly into Inactive without live battery %
                    // (lastKnown* fields remain preserved on `rec` for the optional 7-day Recently Inactive view)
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
        wakeWorkItem?.cancel()
        wakeWorkItem = nil
        wakeRefreshPending = false
        wakeRefreshGeneration &+= 1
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
