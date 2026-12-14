import Foundation

/// Monitors Keychron wireless keyboards, mice, Ultra-Link 8K receivers (`0xD028`, Usage Page `0xFFC1`),
/// and Keychron Link 2.4 GHz receivers (`0xD030`, Usage Page `0xFF60`):
///  - Ultra-Link 8K (`0xFFC1`): Report `0xB5/0x03 -> 0xB6/0x03` paired slots and `0xB3/0x06 -> 0xB4/0x06` mouse battery.
///  - Keychron Link (`0xD030` / `0xFF60`): Launcher receiver commands `0xB2` (`FR_GET_STATE`) for zero-RF
///    paired-device identification (e.g. `0x0A10` = Keychron K1 Max) & live Connected/Asleep state, plus
///    `0xB3` (`FR_GET_FW_VERSION`) receiver firmware string.
///  - When awake, probes optional `0xA4` Raw HID battery command once (for custom battery-enabled QMK firmware)
///    and caches unsupported devices so Keychron Launcher on `0xFF60` stays undisturbed.
public final class KeychronHidProvider: DeviceProvider, HardwareTelemetryProvider, @unchecked Sendable {
    public static let keychronVid: UInt16 = 0x3434
    public static let ultraLink8kPid: UInt16 = 0xD028
    public static let keychronLinkPid: UInt16 = 0xD030
    private static let capRawHidBattery0xA4 = "rawhid_0xa4"

    /// Stock Keychron ZMK Ultra 8K models that do not expose `0xA4` battery telemetry over USB/2.4 GHz.
    /// Never touch their `0xFF60` Raw HID interface so ZMK firmware & Keychron Launcher remain undisturbed.
    public static let knownRawHidBatteryUnsupportedPids: Set<UInt16> = [
        0x12B0, // Keychron Q11 Ultra 8K (Left / Central)
        0x12B1  // Keychron Q11 Ultra 8K R (Right / Peripheral)
    ]

    public static let reportIdInfoCmd: UInt8 = 0xB5
    public static let reportIdInfoResp: UInt8 = 0xB6
    public static let cmdRecvState: UInt8 = 0x03

    public static let reportIdMouseCmd: UInt8 = 0xB3
    public static let reportIdMouseResp: UInt8 = 0xB4
    public static let cmdMouseStatus: UInt8 = 0x06

    // Keychron Link (0xD030 / LKBT51) receiver-local Raw HID commands on 0xFF60
    public static let cmdLinkGetProtocol: UInt8 = 0xB1
    public static let cmdLinkGetState: UInt8 = 0xB2
    public static let cmdLinkGetFwVersion: UInt8 = 0xB3

    /// Conservative RF polling defaults: `0xB2` is receiver-local (zero RF), while `0xA4` wakes
    /// the keyboard's STM32 MCU out of `PM_STOP` via `WIRELESS_TO_MCU_INT_PIN` for 3 seconds.
    /// Throttling `0xA4` to once per 15 min while typing (and 0/hr while idle) keeps active MCU
    /// overhead negligible (<=4 RF queries/hr active, 0/hr idle).
    public static let defaultDischargingPollInterval: TimeInterval = 900.0
    public static let defaultChargingPollInterval: TimeInterval = 60.0
    public static let defaultIdleSleepThreshold: TimeInterval = 60.0
    public static let defaultRawHidTimeoutMs: Int = 850
    public static let maxConsecutiveTimeoutsBeforeUnsupported: Int = 3

    private struct SlotBatteryState {
        var lastPercent: Int?
        var recentRawSamples: [Int] = []
        var lastIsCharging: Bool = false
        var wasConnected: Bool = false
        var lastRfPollUtc: Date = .distantPast
        var hasConfirmed0xA4Support: Bool = false
        var consecutive0xA4Timeouts: Int = 0
    }

    private enum RawHidBatteryProbeResult {
        case supported(percent: Int, isCharging: Bool)
        case explicitlyUnsupported
        case timedOut
    }

    public struct PairedSlotInfo: Sendable, Equatable {
        public let vendorId: UInt16
        public let productId: UInt16
        public let isConnected: Bool

        public init(vendorId: UInt16, productId: UInt16, isConnected: Bool) {
            self.vendorId = vendorId
            self.productId = productId
            self.isConnected = isConnected
        }
    }

    private struct KeychronModelMeta {
        let name: String
        let category: DeviceCategory
    }

    private static let knownModels: [UInt16: KeychronModelMeta] = [
        0x12B0: KeychronModelMeta(name: "Keychron Q11 Ultra 8K", category: .keyboard),
        // K Max Series
        0x0A10: KeychronModelMeta(name: "Keychron K1 Max", category: .keyboard),
        0x0A11: KeychronModelMeta(name: "Keychron K1 Max", category: .keyboard),
        0x0A12: KeychronModelMeta(name: "Keychron K1 Max", category: .keyboard),
        0x0A13: KeychronModelMeta(name: "Keychron K1 Max", category: .keyboard),
        0x0A20: KeychronModelMeta(name: "Keychron K2 Max", category: .keyboard),
        0x0A30: KeychronModelMeta(name: "Keychron K3 Max", category: .keyboard),
        0x0A50: KeychronModelMeta(name: "Keychron K5 Max", category: .keyboard),
        0x0A80: KeychronModelMeta(name: "Keychron K8 Max", category: .keyboard),
        0x0AA0: KeychronModelMeta(name: "Keychron K10 Max", category: .keyboard),
        // Q Max Series
        0x0810: KeychronModelMeta(name: "Keychron Q1 Max", category: .keyboard),
        0x0820: KeychronModelMeta(name: "Keychron Q2 Max", category: .keyboard),
        0x0830: KeychronModelMeta(name: "Keychron Q3 Max", category: .keyboard),
        0x0850: KeychronModelMeta(name: "Keychron Q5 Max", category: .keyboard),
        0x0860: KeychronModelMeta(name: "Keychron Q6 Max", category: .keyboard),
        // V Max Series
        0x0913: KeychronModelMeta(name: "Keychron V1 Max", category: .keyboard),
        0x0933: KeychronModelMeta(name: "Keychron V3 Max", category: .keyboard),
        0x0950: KeychronModelMeta(name: "Keychron V5 Max", category: .keyboard),
        0x0960: KeychronModelMeta(name: "Keychron V6 Max", category: .keyboard),
        // Mice
        0xD048: KeychronModelMeta(name: "Keychron M5", category: .mouse),
        0xD049: KeychronModelMeta(name: "Keychron M6 8K", category: .mouse)
    ]

    private let transport: HidTransport
    private let dischargingPollInterval: TimeInterval
    private let chargingPollInterval: TimeInterval
    private let idleSleepThreshold: TimeInterval
    private let idleSecondsProvider: @Sendable (DeviceCategory) -> TimeInterval?
    private let policy: DeviceTelemetryPolicy
    private let lock = NSLock()
    private var slotStateByPid: [UInt16: SlotBatteryState] = [:]
    private var pairedSlotPidsByReceiverPath: [String: Set<UInt16>] = [:]
    private var rawHidBatteryUnsupported: Set<UInt16> = []
    private var receiverFirmwareByPath: [String: String] = [:]

    public init(
        transport: HidTransport = IOKitHidTransport.shared,
        dischargingPollInterval: TimeInterval = defaultDischargingPollInterval,
        chargingPollInterval: TimeInterval = defaultChargingPollInterval,
        idleSleepThreshold: TimeInterval = defaultIdleSleepThreshold,
        idleSecondsProvider: @escaping @Sendable (DeviceCategory) -> TimeInterval? = SystemInputIdle.secondsSinceLastInput
    ) {
        self.transport = transport
        self.dischargingPollInterval = max(0, dischargingPollInterval)
        self.chargingPollInterval = max(0, chargingPollInterval)
        self.idleSleepThreshold = max(0, idleSleepThreshold)
        self.idleSecondsProvider = idleSecondsProvider
        self.policy = DeviceTelemetryPolicy(
            providerName: "KeychronHidProvider",
            dischargingInterval: max(0, dischargingPollInterval),
            chargingInterval: max(0, chargingPollInterval)
        )
    }

    public func getIoTelemetrySnapshot() -> ProviderIoSnapshot {
        policy.getSnapshot()
    }

    public func notifyWakeOrHotPlug(nowUtc: Date) {
        policy.resetBackoffs(nowUtc: nowUtc)
    }

    private static func lifecycleKey(forPid pid: UInt16) -> String {
        String(format: "kc:%04x", pid)
    }

    private func isRawHidBatteryUnsupported(pid: UInt16) -> Bool {
        if Self.knownRawHidBatteryUnsupportedPids.contains(pid) {
            policy.recordNegativeCacheSkip()
            return true
        }
        let cachedUnsupported = lock.withLock { rawHidBatteryUnsupported.contains(pid) }
        if cachedUnsupported {
            policy.recordNegativeCacheSkip()
            return true
        }
        return policy.isCapabilityUnsupported(lifecycleKey: Self.lifecycleKey(forPid: pid), capability: Self.capRawHidBattery0xA4)
    }

    public func pollDevices() async -> [DeviceInfo] {
        await pollDevices(forceRefresh: false)
    }

    public func pollDevices(forceRefresh: Bool) async -> [DeviceInfo] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.pollSync(now: Date(), forceRefresh: forceRefresh))
            }
        }
    }

    public func pollSync(now: Date = Date(), forceRefresh: Bool = false) -> [DeviceInfo] {
        var results: [DeviceInfo] = []
        let hidDevices = transport.enumerateDevices(vendorId: Self.keychronVid)
        policy.recordPassiveRead()

        let activePids = Set(hidDevices.map(\.productId))
        let activePaths = Set(hidDevices.map { $0.devicePath.lowercased() })
        let retainedPids: Set<UInt16> = lock.withLock {
            pairedSlotPidsByReceiverPath = pairedSlotPidsByReceiverPath.filter { activePaths.contains($0.key) }
            receiverFirmwareByPath = receiverFirmwareByPath.filter { activePaths.contains($0.key) }
            // Preserve paired slot PIDs (e.g. K1 Max 0x0A10) while their receiver (e.g. 0xD030) stays attached.
            var retained = activePids
            for slotPids in pairedSlotPidsByReceiverPath.values {
                retained.formUnion(slotPids)
            }
            slotStateByPid = slotStateByPid.filter { retained.contains($0.key) }
            rawHidBatteryUnsupported = rawHidBatteryUnsupported.filter { retained.contains($0) }
            return retained
        }
        policy.evictMissingLifecycles(activeLifecycleKeys: Set(retainedPids.map(Self.lifecycleKey(forPid:))))

        // 1. Keychron Ultra-Link 8K Receiver(s) via Usage Page 0xFFC1
        var handledReceiverPids: Set<UInt16> = []
        var ffc1ByPid: [UInt16: HidDeviceDescriptor] = [:]
        for d in hidDevices where d.supportsUsagePage(0xFFC1) && d.inputReportByteLength >= 63 {
            if ffc1ByPid[d.productId] == nil {
                ffc1ByPid[d.productId] = d
            }
        }

        for pid in ffc1ByPid.keys.sorted() {
            guard let ffc1 = ffc1ByPid[pid] else { continue }
            let isReceiver = ffc1.productId == Self.ultraLink8kPid
                || ffc1.product.localizedCaseInsensitiveContains("Ultra-Link")
            guard isReceiver else { continue }

            let slots = queryUltraLinkPairedSlots(ffc1)
            guard !slots.isEmpty else { continue }

            handledReceiverPids.insert(ffc1.productId)
            updatePairedSlots(for: ffc1.devicePath, slots: slots, activePids: activePids)

            let rawHidSibling = hidDevices.first {
                $0.productId == ffc1.productId && $0.supportsUsage(page: 0xFF60, usage: 0x0061)
            }

            for slot in slots {
                let meta = Self.resolvePairedModel(pid: slot.productId, desc: ffc1)
                var state = lock.withLock { slotStateByPid[slot.productId] ?? SlotBatteryState() }
                let wakeTransition = slot.isConnected && !state.wasConnected
                var detail: String?

                if slot.isConnected {
                    if wakeTransition {
                        state.recentRawSamples.removeAll(keepingCapacity: true)
                    }
                    let wantRf = shouldQueryRfBattery(
                        state: state,
                        category: meta.category,
                        now: now,
                        forceRefresh: forceRefresh,
                        wakeTransition: wakeTransition
                    )

                    if meta.category == .mouse {
                        if wantRf {
                            state.lastRfPollUtc = now
                            let res = queryMouseBatteryOverFfc1(ffc1)
                            if let pct = res.percent {
                                recordBatterySample(pct, isCharging: res.isCharging, smooth: false, into: &state)
                            }
                        } else {
                            policy.recordCooldownSkip()
                        }
                    } else if let sibling = rawHidSibling {
                        let knownUnsupported = Self.knownRawHidBatteryUnsupportedPids.contains(slot.productId)
                        let unsupported = knownUnsupported ? isRawHidBatteryUnsupported(pid: slot.productId) : (!forceRefresh && isRawHidBatteryUnsupported(pid: slot.productId))
                        if !unsupported {
                            if wantRf {
                                state.lastRfPollUtc = now
                                let probe = tryQueryRawHidBattery0xA4(sibling)
                                applyRawHidProbe(probe, pid: slot.productId, now: now, into: &state)
                            } else {
                                policy.recordCooldownSkip()
                            }
                        }
                    }

                    if state.lastPercent == nil && meta.category == .keyboard {
                        detail = "Active 2.4 GHz link via Ultra-Link 8K — stock ZMK firmware omits battery % over 2.4 GHz"
                    }
                }
                state.wasConnected = slot.isConnected

                lock.withLock {
                    slotStateByPid[slot.productId] = state
                }

                let finalBattery = slot.isConnected ? state.lastPercent : nil
                let finalCharging = slot.isConnected && state.lastIsCharging
                let connState: DeviceConnectionState = !slot.isConnected ? .inactive : (finalCharging ? .charging : .connected)
                let variant = HardwareIdentityCatalog.resolveKeychron(pid: slot.productId, fallbackName: meta.name)

                results.append(DeviceInfo(
                    id: String(format: "keychron:%04x:%@", slot.productId, meta.name.lowercased().replacingOccurrences(of: " ", with: "_")),
                    name: meta.name,
                    brand: "Keychron",
                    category: meta.category,
                    state: connState,
                    batteryPercent: finalBattery,
                    isCharging: finalCharging,
                    connectionType: .keychronUltraLink,
                    connectionLabel: "Keychron Ultra-Link 8K",
                    iconKey: DeviceIconResolver.resolveIconKey(
                        name: meta.name,
                        brand: "Keychron",
                        category: meta.category,
                        explicitIconKey: variant.iconVariantKey
                    ),
                    colorName: variant.colorName,
                    hardwareModelCode: variant.modelCode,
                    statusDetail: detail,
                    lastUpdated: now,
                    sortPriority: meta.category == .keyboard ? 30 : 25
                ))
            }
        }

        // 2. Keychron Link 2.4 GHz receivers (e.g. PID 0xD030) & wired QMK Raw HID (0xFF60/0x0061) devices
        var rawByPid: [UInt16: HidDeviceDescriptor] = [:]
        for d in hidDevices where d.supportsUsage(page: 0xFF60, usage: 0x0061) && !handledReceiverPids.contains(d.productId) {
            if rawByPid[d.productId] == nil {
                rawByPid[d.productId] = d
            }
        }

        for pid in rawByPid.keys.sorted() {
            guard let endpoint = rawByPid[pid] else { continue }
            let isUltraLink = endpoint.productId == Self.ultraLink8kPid
                || endpoint.product.localizedCaseInsensitiveContains("Ultra-Link")
            let isLink = isUltraLink
                || endpoint.productId == Self.keychronLinkPid
                || endpoint.product.localizedCaseInsensitiveContains("Link")

            // First try Keychron Link receiver-local FR_GET_STATE (0xB2) to resolve paired keyboard/mouse slots
            // instantaneously with zero RF packets — reusing one open HID session if 0xA4 is also due.
            if isLink {
                let pktLen = max(33, endpoint.outputReportByteLength + (endpoint.outputReportByteLength == 32 ? 1 : 0))
                if let session = transport.openReadWrite(endpoint) {
                    defer { session.close() }
                    let linkResult = queryKeychronLinkRawHidSlots(endpoint, session: session, pktLen: pktLen)
                    if !linkResult.slots.isEmpty {
                        updatePairedSlots(for: endpoint.devicePath, slots: linkResult.slots, activePids: activePids)
                        let connLabel = isUltraLink ? "Keychron Ultra-Link 8K" : "Keychron Link Receiver"
                        let fwSuffix = linkResult.firmwareShort.map { " (fw \($0))" } ?? ""

                        for slot in linkResult.slots {
                            let meta = Self.resolvePairedModel(pid: slot.productId, desc: endpoint)
                            var state = lock.withLock { slotStateByPid[slot.productId] ?? SlotBatteryState() }
                            let wakeTransition = slot.isConnected && !state.wasConnected
                            var detail: String?

                            if slot.isConnected {
                                let knownUnsupported = Self.knownRawHidBatteryUnsupportedPids.contains(slot.productId)
                                let unsupported = knownUnsupported ? isRawHidBatteryUnsupported(pid: slot.productId) : (!forceRefresh && isRawHidBatteryUnsupported(pid: slot.productId))
                                if !unsupported {
                                    if wakeTransition {
                                        state.recentRawSamples.removeAll(keepingCapacity: true)
                                    }
                                    let wantRf = shouldQueryRfBattery(
                                        state: state,
                                        category: meta.category,
                                        now: now,
                                        forceRefresh: forceRefresh,
                                        wakeTransition: wakeTransition
                                    )
                                    if wantRf {
                                        state.lastRfPollUtc = now
                                        policy.recordActiveWrite(endpointTag: "rawhid_0xa4")
                                        let probe = Self.queryRawHidBattery0xA4(session: session, pktLen: pktLen)
                                        applyRawHidProbe(probe, pid: slot.productId, now: now, into: &state)
                                    } else {
                                        policy.recordCooldownSkip()
                                    }
                                }
                                if state.lastPercent == nil && meta.category == .keyboard {
                                    detail = "Active 2.4 GHz link via Keychron Link\(fwSuffix) — stock QMK firmware omits battery % over 2.4 GHz (switch to Bluetooth for native battery % or flash a 0xA4 QMK patch)"
                                }
                            } else if state.hasConfirmed0xA4Support {
                                detail = "Paired to Keychron Link\(fwSuffix) — asleep (tap a key to wake and refresh battery)"
                            } else {
                                detail = "Paired to Keychron Link\(fwSuffix) — tap a key to wake (stock QMK omits battery % over 2.4 GHz)"
                            }
                            state.wasConnected = slot.isConnected

                            lock.withLock {
                                slotStateByPid[slot.productId] = state
                            }

                            let finalBattery = slot.isConnected ? state.lastPercent : nil
                            let finalCharging = slot.isConnected && state.lastIsCharging
                            let connState: DeviceConnectionState = !slot.isConnected ? .inactive : (finalCharging ? .charging : .connected)
                            let variant = HardwareIdentityCatalog.resolveKeychron(pid: slot.productId, fallbackName: meta.name)

                            results.append(DeviceInfo(
                                id: String(format: "keychron:%04x:%@", slot.productId, meta.name.lowercased().replacingOccurrences(of: " ", with: "_")),
                                name: meta.name,
                                brand: "Keychron",
                                category: meta.category,
                                state: connState,
                                batteryPercent: finalBattery,
                                isCharging: finalCharging,
                                connectionType: .keychronUltraLink,
                                connectionLabel: connLabel,
                                iconKey: DeviceIconResolver.resolveIconKey(
                                    name: meta.name,
                                    brand: "Keychron",
                                    category: meta.category,
                                    explicitIconKey: variant.iconVariantKey
                                ),
                                colorName: variant.colorName,
                                hardwareModelCode: variant.modelCode,
                                statusDetail: detail,
                                lastUpdated: now,
                                sortPriority: meta.category == .keyboard ? 30 : 25
                            ))
                        }
                        continue
                    }
                }
            }

            let meta = Self.resolvePairedModel(pid: endpoint.productId, desc: endpoint)
            let connType: ConnectionType = isLink ? .keychronUltraLink : .usbWired
            let connLabel = isUltraLink ? "Keychron Ultra-Link 8K" : (isLink ? "Keychron Link Receiver" : "USB-C Wired")

            var state = lock.withLock { slotStateByPid[endpoint.productId] ?? SlotBatteryState() }
            let wantPoll = shouldQueryRfBattery(
                state: state,
                category: meta.category,
                now: now,
                forceRefresh: forceRefresh,
                wakeTransition: false
            )

            var online = state.wasConnected
            var detail: String?
            if wantPoll {
                state.lastRfPollUtc = now
                let res = queryKeychronRawHidFallback(endpoint)
                online = res.online
                detail = res.detail
                if online, let pct = res.batteryPercent {
                    recordBatterySample(pct, isCharging: res.isCharging, smooth: true, into: &state)
                    state.hasConfirmed0xA4Support = true
                }
            } else if online && state.lastPercent == nil {
                detail = "Connected — stock firmware omits battery % over USB/2.4 GHz"
            }
            state.wasConnected = online

            lock.withLock {
                slotStateByPid[endpoint.productId] = state
            }

            let finalBattery = online ? state.lastPercent : nil
            let finalCharging = online && state.lastIsCharging
            let connState: DeviceConnectionState = !online ? .inactive : (finalCharging ? .charging : .connected)
            let variant = HardwareIdentityCatalog.resolveKeychron(pid: endpoint.productId, fallbackName: meta.name)

            results.append(DeviceInfo(
                id: String(format: "keychron:%04x:%@", endpoint.productId, meta.name.lowercased().replacingOccurrences(of: " ", with: "_")),
                name: meta.name,
                brand: "Keychron",
                category: meta.category,
                state: connState,
                batteryPercent: finalBattery,
                isCharging: finalCharging,
                connectionType: connType,
                connectionLabel: connLabel,
                iconKey: DeviceIconResolver.resolveIconKey(
                    name: meta.name,
                    brand: "Keychron",
                    category: meta.category,
                    explicitIconKey: variant.iconVariantKey
                ),
                colorName: variant.colorName,
                hardwareModelCode: variant.modelCode,
                statusDetail: detail,
                lastUpdated: now,
                sortPriority: 30
            ))
        }

        return results
    }

    private func updatePairedSlots(for receiverPath: String, slots: [PairedSlotInfo], activePids: Set<UInt16>) {
        let pathKey = receiverPath.lowercased()
        let newSlotPids = Set(slots.map(\.productId))
        lock.withLock {
            pairedSlotPidsByReceiverPath[pathKey] = newSlotPids
            var retained = activePids
            for pids in pairedSlotPidsByReceiverPath.values {
                retained.formUnion(pids)
            }
            slotStateByPid = slotStateByPid.filter { retained.contains($0.key) }
            rawHidBatteryUnsupported = rawHidBatteryUnsupported.filter { retained.contains($0) }
        }
    }

    private func shouldQueryRfBattery(
        state: SlotBatteryState,
        category: DeviceCategory,
        now: Date,
        forceRefresh: Bool,
        wakeTransition: Bool
    ) -> Bool {
        if forceRefresh || wakeTransition || state.lastRfPollUtc == .distantPast {
            return true
        }
        if state.lastIsCharging {
            return now.timeIntervalSince(state.lastRfPollUtc) >= chargingPollInterval
        }
        if idleSleepThreshold > 0, let idle = idleSecondsProvider(category), idle >= idleSleepThreshold {
            return false
        }
        return now.timeIntervalSince(state.lastRfPollUtc) >= dischargingPollInterval
    }

    private func applyRawHidProbe(_ probe: RawHidBatteryProbeResult, pid: UInt16, now: Date, into state: inout SlotBatteryState) {
        let lifecycleKey = Self.lifecycleKey(forPid: pid)
        let targetKey = "\(lifecycleKey):rawhid_0xa4"
        switch probe {
        case .supported(let pct, let isCharging):
            state.hasConfirmed0xA4Support = true
            state.consecutive0xA4Timeouts = 0
            recordBatterySample(pct, isCharging: isCharging, smooth: true, into: &state)
            lock.withLock { _ = rawHidBatteryUnsupported.remove(pid) }
            policy.recordOutcome(lifecycleKey: lifecycleKey, targetKey: targetKey, nowUtc: now, outcome: .success, isCharging: isCharging)
        case .explicitlyUnsupported:
            if !state.hasConfirmed0xA4Support {
                lock.withLock { _ = rawHidBatteryUnsupported.insert(pid) }
                policy.recordOutcome(
                    lifecycleKey: lifecycleKey,
                    targetKey: targetKey,
                    nowUtc: now,
                    outcome: .capabilityUnsupported,
                    unsupportedCapability: Self.capRawHidBattery0xA4
                )
            }
        case .timedOut:
            policy.recordTimeout()
            // Transient PM_STOP wakeup timeout must never permanently blacklist a 0xA4-capable keyboard.
            if !state.hasConfirmed0xA4Support {
                state.consecutive0xA4Timeouts += 1
                if state.consecutive0xA4Timeouts >= Self.maxConsecutiveTimeoutsBeforeUnsupported {
                    lock.withLock { _ = rawHidBatteryUnsupported.insert(pid) }
                    policy.recordOutcome(
                        lifecycleKey: lifecycleKey,
                        targetKey: targetKey,
                        nowUtc: now,
                        outcome: .capabilityUnsupported,
                        unsupportedCapability: Self.capRawHidBattery0xA4
                    )
                } else {
                    policy.recordOutcome(lifecycleKey: lifecycleKey, targetKey: targetKey, nowUtc: now, outcome: .asleepOrUnreachable)
                }
            } else {
                policy.recordOutcome(lifecycleKey: lifecycleKey, targetKey: targetKey, nowUtc: now, outcome: .asleepOrUnreachable)
            }
        }
    }

    private func recordBatterySample(_ rawPercent: Int, isCharging: Bool, smooth: Bool, into state: inout SlotBatteryState) {
        let clamped = min(max(rawPercent, 0), 100)
        if !smooth || state.lastIsCharging != isCharging {
            state.recentRawSamples = [clamped]
            state.lastPercent = clamped
            state.lastIsCharging = isCharging
            return
        }
        state.recentRawSamples.append(clamped)
        if state.recentRawSamples.count > 3 {
            state.recentRawSamples.removeFirst(state.recentRawSamples.count - 3)
        }
        state.lastPercent = Self.smoothedBatteryPercent(samples: state.recentRawSamples) ?? clamped
        state.lastIsCharging = isCharging
    }

    /// Dampens single-sample unsmoothed QMK ADC / RGB-duty voltage jitter (e.g. `61 → 57 → 61`
    /// cold-wake sag) using a 3-sample rolling median while tracking sustained drops without bias.
    public static func smoothedBatteryPercent(samples: [Int]) -> Int? {
        guard !samples.isEmpty else { return nil }
        let clamped = samples.suffix(3).map { min(max($0, 0), 100) }
        if clamped.count == 1 { return clamped[0] }
        if clamped.count == 2 {
            // Wait for confirmation before jumping on a small 2-sample transient dip/spike
            return Int((Double(clamped[0] + clamped[1]) / 2.0).rounded())
        }
        return clamped.sorted()[1]
    }

    // MARK: - Protocol Parsers

    public static func parseUltraLinkPairedSlots(_ resp: [UInt8]) -> [PairedSlotInfo] {
        guard resp.count >= 8, resp[0] == reportIdInfoResp, resp[1] == cmdRecvState else { return [] }
        var slots: [PairedSlotInfo] = []
        let slotOffset = 3
        let slotSize = 5
        let maxSlots = 3

        for i in 0..<maxSlots {
            let off = slotOffset + (i * slotSize)
            if off + slotSize > resp.count { break }
            let vid = UInt16(resp[off]) | (UInt16(resp[off + 1]) << 8)
            let pid = UInt16(resp[off + 2]) | (UInt16(resp[off + 3]) << 8)
            let connected = resp[off + 4] == 1
            if vid == 0 && pid == 0 { continue }
            slots.append(PairedSlotInfo(vendorId: vid, productId: pid, isConnected: connected))
        }
        return slots
    }

    public static func parseMouseBatteryResponse(_ resp: [UInt8]) -> (percent: Int?, isCharging: Bool) {
        guard resp.count > 20, resp[0] == reportIdMouseResp, resp[1] == cmdMouseStatus else {
            return (nil, false)
        }
        let raw = resp[20]
        let level = Int(raw & 0x7F)
        let charging = (raw & 0x80) != 0
        return level <= 100 ? (level, charging) : (nil, false)
    }

    /// Parses Keychron Link (`0xD030`) `FR_GET_STATE` (`0xB2`) canonical 33-byte Raw HID reply:
    /// `[0]=0x00, [1]=0xB2, [2]=slot_count, then up to 3 slots of 5 bytes starting at offset 3:`
    /// `[0..1]=VID (LE), [2..3]=PID (LE), [4]=connected (1=online, 0=asleep)`
    public static func parseLinkGetStateSlots(_ resp: [UInt8]) -> [PairedSlotInfo] {
        guard resp.count >= 8, resp[1] == cmdLinkGetState else { return [] }
        let reportedCount = Int(resp[2])
        let maxSlots = reportedCount > 0 ? min(reportedCount, 5) : 3
        var slots: [PairedSlotInfo] = []
        let slotOffset = 3
        let slotSize = 5

        for i in 0..<maxSlots {
            let off = slotOffset + (i * slotSize)
            if off + slotSize > resp.count { break }
            let vid = UInt16(resp[off]) | (UInt16(resp[off + 1]) << 8)
            let pid = UInt16(resp[off + 2]) | (UInt16(resp[off + 3]) << 8)
            let connected = resp[off + 4] == 1
            if vid == 0 && pid == 0 { continue }
            slots.append(PairedSlotInfo(vendorId: vid, productId: pid, isConnected: connected))
        }
        return slots
    }

    public static func parseLinkFirmwareVersion(_ resp: [UInt8]) -> String? {
        guard resp.count >= 4, resp[1] == cmdLinkGetFwVersion else { return nil }
        let payload = resp[2...].prefix { $0 != 0 }
        guard !payload.isEmpty,
              let full = String(bytes: payload, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !full.isEmpty else {
            return nil
        }
        // e.g. "d.3.0 Jun  7 2024 12:32:18" -> "d.3.0"
        return full.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? full
    }

    private func queryKeychronLinkRawHidSlots(
        _ rawHid: HidDeviceDescriptor,
        session: HidDeviceSession,
        pktLen: Int
    ) -> (slots: [PairedSlotInfo], firmwareShort: String?) {
        policy.recordActiveWrite(endpointTag: "rawhid_0xb2")
        guard let stateResp = Self.sendRecvRawHid(session: session, pktLen: pktLen, cmd: [0x00, Self.cmdLinkGetState], timeoutMs: 250) else {
            policy.recordTimeout()
            return ([], nil)
        }
        let slots = Self.parseLinkGetStateSlots(stateResp)
        guard !slots.isEmpty else { return ([], nil) }

        let pathKey = rawHid.devicePath.lowercased()
        var fwShort = lock.withLock { receiverFirmwareByPath[pathKey] }
        if fwShort == nil {
            policy.recordActiveWrite(endpointTag: "rawhid_0xb3")
            if let fwResp = Self.sendRecvRawHid(session: session, pktLen: pktLen, cmd: [0x00, Self.cmdLinkGetFwVersion], timeoutMs: 220),
               let parsed = Self.parseLinkFirmwareVersion(fwResp) {
                fwShort = parsed
                lock.withLock { receiverFirmwareByPath[pathKey] = parsed }
            }
        }

        return (slots, fwShort)
    }

    public static func parseRawHidBattery0xA4(_ resp: [UInt8]) -> (supported: Bool, percent: Int?, isCharging: Bool) {
        guard resp.count >= 6, resp[1] == 0xA4, resp[2] <= 100 else {
            return (false, nil, false)
        }
        return (true, Int(resp[2]), resp[5] == 1 || resp[5] == 2)
    }

    private func queryUltraLinkPairedSlots(_ ffc1: HidDeviceDescriptor) -> [PairedSlotInfo] {
        guard let session = transport.openReadWrite(ffc1) else { return [] }
        defer { session.close() }

        session.drainInput(maxPackets: 6)
        var req = [UInt8](repeating: 0, count: max(64, ffc1.outputReportByteLength))
        req[0] = Self.reportIdInfoCmd
        req[1] = Self.cmdRecvState

        policy.recordActiveWrite(endpointTag: "ffc1_0xb5")
        guard let resp = session.setOutputReportAndRead(
            req,
            matcher: { $0.count >= 8 && $0[0] == Self.reportIdInfoResp && $0[1] == Self.cmdRecvState },
            timeoutMs: 350
        ) else {
            policy.recordTimeout()
            return []
        }

        return Self.parseUltraLinkPairedSlots(resp)
    }

    private func queryMouseBatteryOverFfc1(_ ffc1: HidDeviceDescriptor) -> (percent: Int?, isCharging: Bool) {
        guard let session = transport.openReadWrite(ffc1) else { return (nil, false) }
        defer { session.close() }

        var req = [UInt8](repeating: 0, count: max(64, ffc1.outputReportByteLength))
        req[0] = Self.reportIdMouseCmd
        req[1] = Self.cmdMouseStatus

        policy.recordActiveWrite(endpointTag: "ffc1_0xb3")
        guard let resp = session.setOutputReportAndRead(
            req,
            matcher: { $0.count > 20 && $0[0] == Self.reportIdMouseResp && $0[1] == Self.cmdMouseStatus },
            timeoutMs: 350
        ) else {
            policy.recordTimeout()
            return (nil, false)
        }

        return Self.parseMouseBatteryResponse(resp)
    }

    private func tryQueryRawHidBattery0xA4(_ rawHid: HidDeviceDescriptor) -> RawHidBatteryProbeResult {
        let pktLen = max(33, rawHid.outputReportByteLength + (rawHid.outputReportByteLength == 32 ? 1 : 0))
        guard let session = transport.openReadWrite(rawHid) else { return .timedOut }
        defer { session.close() }
        policy.recordActiveWrite(endpointTag: "rawhid_0xa4")
        return Self.queryRawHidBattery0xA4(session: session, pktLen: pktLen)
    }

    private static func queryRawHidBattery0xA4(session: HidDeviceSession, pktLen: Int) -> RawHidBatteryProbeResult {
        guard let resp = sendRecvRawHid(session: session, pktLen: pktLen, cmd: [0x00, 0xA4], timeoutMs: defaultRawHidTimeoutMs) else {
            return .timedOut
        }
        let parsed = parseRawHidBattery0xA4(resp)
        if parsed.supported, let pct = parsed.percent {
            return .supported(percent: pct, isCharging: parsed.isCharging)
        }
        return .explicitlyUnsupported
    }

    private func queryKeychronRawHidFallback(_ desc: HidDeviceDescriptor) -> (online: Bool, batteryPercent: Int?, isCharging: Bool, detail: String?) {
        let pktLen = max(33, desc.outputReportByteLength + (desc.outputReportByteLength == 32 ? 1 : 0))
        guard let session = transport.openReadWrite(desc) else { return (false, nil, false, nil) }
        defer { session.close() }

        session.drainInput(maxPackets: 12)
        var online = false
        if let fwResp = Self.sendRecvRawHid(session: session, pktLen: pktLen, cmd: [0x00, 0xA1], timeoutMs: 220),
           fwResp.count > 1, fwResp[1] == 0xA1 {
            online = true
        } else if let viaResp = Self.sendRecvRawHid(session: session, pktLen: pktLen, cmd: [0x00, 0x01], timeoutMs: 220),
                  viaResp.count > 1, viaResp[1] == 0x01 {
            online = true
        }

        guard online else { return (false, nil, false, nil) }

        if let batResp = Self.sendRecvRawHid(session: session, pktLen: pktLen, cmd: [0x00, 0xA4], timeoutMs: 200) {
            let parsed = Self.parseRawHidBattery0xA4(batResp)
            if parsed.supported {
                return (true, parsed.percent, parsed.isCharging, nil)
            }
        }

        return (true, nil, false, "Connected — stock firmware omits battery % over USB/2.4 GHz")
    }

    private static func sendRecvRawHid(session: HidDeviceSession, pktLen: Int, cmd: [UInt8], timeoutMs: Int) -> [UInt8]? {
        session.drainInput(maxPackets: 4)
        var req = [UInt8](repeating: 0, count: pktLen)
        for i in 0..<min(cmd.count, pktLen) {
            req[i] = cmd[i]
        }
        guard session.writeOutputReport(req) else { return nil }

        for _ in 0..<3 {
            guard let resp = session.readInputReport(timeoutMs: timeoutMs) else { return nil }
            if cmd.count >= 2 && resp.count > 1 && resp[1] != cmd[1] && resp[1] != 0xFF {
                continue
            }
            return resp
        }
        return nil
    }

    private static func resolvePairedModel(pid: UInt16, desc: HidDeviceDescriptor) -> KeychronModelMeta {
        if let known = knownModels[pid] { return known }
        if pid == ultraLink8kPid {
            return KeychronModelMeta(name: "Keychron Q11 Ultra 8K", category: .keyboard)
        }
        let prod = desc.product.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String
        if prod.isEmpty {
            name = String(format: "Keychron Device (%04X)", pid)
        } else if prod.lowercased().hasPrefix("keychron") {
            name = prod
        } else {
            name = "Keychron \(prod)"
        }
        return KeychronModelMeta(name: name, category: .keyboard)
    }
}
