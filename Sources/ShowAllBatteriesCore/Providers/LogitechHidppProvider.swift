import Foundation

/// Queries Logitech wireless devices over HID++ 2.0 via Logi Bolt (0xC548),
/// Unifying (0xC52B/0xC532), Lightspeed receivers, and direct USB connections.
/// Reads receiver-side pairing tables (0xB5 via Short->Long reports) and caches
/// resolved device metadata and feature indices so sleep cycles or Logi Options+
/// contention never degrade device names or icons to generic placeholders.
public final class LogitechHidppProvider: DeviceProvider, HardwareTelemetryProvider, @unchecked Sendable {
    public static let logitechVid: UInt16 = 0x046D
    public static let boltPid: UInt16 = 0xC548
    public static let swId: UInt8 = 0x0A
    public static let unifyingPids: Set<UInt16> = [0xC52B, 0xC532]
    public static let lightspeedPids: Set<UInt16> = [0xC539, 0xC53F, 0xC541, 0xC545, 0xC547, 0xC54D]

    /// Conservative RF polling defaults that prevent draining wireless Logitech peripherals or
    /// waking them out of sleep overnight while keeping charging ETA and manual refreshes instant.
    public static let defaultDischargingPollInterval: TimeInterval = 300.0
    public static let defaultChargingPollInterval: TimeInterval = 60.0
    public static let defaultActiveOfflineRetryInterval: TimeInterval = 30.0
    public static let defaultOfflineRetryInterval: TimeInterval = 120.0
    public static let defaultPairingRecheckInterval: TimeInterval = 600.0
    public static let defaultEmptyReceiverRecheckInterval: TimeInterval = 30.0
    public static let defaultReceiverLinkCheckInterval: TimeInterval = DeviceTelemetryPolicy.defaultReceiverLocalInterval
    public static let defaultActiveInputWindow: TimeInterval = 15.0
    public static let defaultIdleSleepThreshold: TimeInterval = 90.0
    public static let defaultRfTimeoutMs: Int = 500

    private static let swIdLock = NSLock()
    private nonisolated(unsafe) static var swIdCursor: UInt8 = 0x09

    /// Rotates HID++ 2.0 software IDs across `0x09...0x0F` (avoiding `0x00` unsolicited device
    /// notifications and low IDs commonly used by vendor daemons) so a late reply from a timed-out
    /// request can never be misattributed to the next request on the same feature/function.
    private static func nextSwId() -> UInt8 {
        swIdLock.withLock {
            let current = swIdCursor
            swIdCursor = (current >= 0x0F) ? 0x09 : (current &+ 1)
            return current
        }
    }

    private final class CachedSlotDevice {
        let receiverPath: String
        let slot: UInt8
        var name: String = "Logitech Device"
        var hasResolvedName = false
        var category: DeviceCategory = .mouse
        var hasResolvedCategory = false
        var deviceSignature: String?
        var devicePid: UInt16?
        var extendedModel: UInt8?
        var hasQueriedIdentity = false
        let connectionType: ConnectionType
        let connectionLabel: String
        var deviceNameFeatureIdx: UInt8?
        var unifiedBatteryFeatureIdx: UInt8?
        var unifiedBatteryUnsupported = false
        var legacyBatteryFeatureIdx: UInt8?
        var lastIsOnline = false
        var lastReceiverLinkOnline: Bool?
        var lastBatteryPercent: Int?
        var lastIsCharging = false
        var lastIsFull = false
        var lastNameCheckUtc: Date = .distantPast
        var lastLinkCheckUtc: Date = .distantPast
        var lastRfPollUtc: Date = .distantPast
        var wasIdleSkipped = false

        init(receiverPath: String, slot: UInt8, connectionType: ConnectionType, connectionLabel: String) {
            self.receiverPath = receiverPath
            self.slot = slot
            self.connectionType = connectionType
            self.connectionLabel = connectionLabel
        }
    }

    private final class CachedDirectDevice {
        let devicePath: String
        var name: String = "Logitech Device"
        var hasResolvedName = false
        var category: DeviceCategory = .mouse
        var hasResolvedCategory = false
        var devicePid: UInt16?
        var extendedModel: UInt8?
        var hasQueriedIdentity = false
        var unifiedBatteryFeatureIdx: UInt8?
        var unifiedBatteryUnsupported = false
        var legacyBatteryFeatureIdx: UInt8?
        var lastIsOnline = false
        var lastBatteryPercent: Int?
        var lastIsCharging = false
        var lastIsFull = false
        var lastRfPollUtc: Date = .distantPast
        var wasIdleSkipped = false

        init(devicePath: String) {
            self.devicePath = devicePath
        }
    }

    public struct ReceiverPairingInfo: Sendable, Equatable {
        public let name: String?
        public let category: DeviceCategory?
        public let signature: String?
        public let pid: UInt16?
        public let isSlotOccupied: Bool
        public let isLinkOnline: Bool?

        public init(
            name: String?,
            category: DeviceCategory?,
            signature: String?,
            pid: UInt16?,
            isSlotOccupied: Bool,
            isLinkOnline: Bool? = nil
        ) {
            self.name = name
            self.category = category
            self.signature = signature
            self.pid = pid
            self.isSlotOccupied = isSlotOccupied
            self.isLinkOnline = isLinkOnline
        }
    }

    private let transport: HidTransport
    private let identityStore: DeviceIdentityStore
    private let dischargingPollInterval: TimeInterval
    private let chargingPollInterval: TimeInterval
    private let offlineRetryInterval: TimeInterval
    private let pairingRecheckInterval: TimeInterval
    private let idleSleepThreshold: TimeInterval
    private let idleSecondsProvider: @Sendable (DeviceCategory) -> TimeInterval?
    private let nowProvider: @Sendable () -> Date
    private let policy: DeviceTelemetryPolicy
    private let lock = NSLock()
    private var knownSlotDevices: [String: CachedSlotDevice] = [:]
    private var emptySlotCheckedUtc: [String: Date] = [:]
    private var knownDirectDevices: [String: CachedDirectDevice] = [:]

    public init(
        transport: HidTransport = IOKitHidTransport.shared,
        identityStore: DeviceIdentityStore = .shared,
        dischargingPollInterval: TimeInterval = defaultDischargingPollInterval,
        chargingPollInterval: TimeInterval = defaultChargingPollInterval,
        offlineRetryInterval: TimeInterval = defaultOfflineRetryInterval,
        pairingRecheckInterval: TimeInterval = defaultPairingRecheckInterval,
        idleSleepThreshold: TimeInterval = defaultIdleSleepThreshold,
        idleSecondsProvider: @escaping @Sendable (DeviceCategory) -> TimeInterval? = SystemInputIdle.secondsSinceLastInput,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.transport = transport
        self.identityStore = identityStore
        self.dischargingPollInterval = max(0, dischargingPollInterval)
        self.chargingPollInterval = max(0, chargingPollInterval)
        self.offlineRetryInterval = max(0, offlineRetryInterval)
        self.pairingRecheckInterval = max(0, pairingRecheckInterval)
        self.idleSleepThreshold = max(0, idleSleepThreshold)
        self.idleSecondsProvider = idleSecondsProvider
        self.nowProvider = nowProvider
        self.policy = DeviceTelemetryPolicy(
            providerName: "LogitechHidppProvider",
            dischargingInterval: max(0, dischargingPollInterval),
            chargingInterval: max(0, chargingPollInterval)
        )
    }

    public func getIoTelemetrySnapshot() -> ProviderIoSnapshot {
        policy.getSnapshot()
    }

    public func notifyWakeOrHotPlug(nowUtc: Date) {
        lock.withLock {
            emptySlotCheckedUtc.removeAll(keepingCapacity: true)
        }
        policy.resetBackoffs(nowUtc: nowUtc)
    }

    public func pollDevices() async -> [DeviceInfo] {
        await pollDevices(forceRefresh: false)
    }

    public func pollDevices(forceRefresh: Bool) async -> [DeviceInfo] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.pollSync(now: self.nowProvider(), forceRefresh: forceRefresh))
            }
        }
    }

    public func pollSync(now: Date = Date(), forceRefresh: Bool = false) -> [DeviceInfo] {
        var results: [DeviceInfo] = []
        let hidDevices = transport.enumerateDevices(vendorId: Self.logitechVid)
        policy.recordPassiveRead()

        // HID++ 2.0 Long Report (UsagePage 0xFF00, Usage 0x0002, or 20-byte output report)
        var longByPath: [String: HidDeviceDescriptor] = [:]
        var shortByPath: [String: HidDeviceDescriptor] = [:]
        for d in hidDevices where d.supportsUsagePage(0xFF00) {
            if d.supportsUsage(page: 0xFF00, usage: 0x0002) || d.outputReportByteLength == 20 {
                longByPath[d.devicePath.lowercased()] = d
            }
            if d.supportsUsage(page: 0xFF00, usage: 0x0001) || d.outputReportByteLength == 7 {
                shortByPath[d.devicePath.lowercased()] = d
            }
        }

        let longInterfaces = Array(longByPath.values).sorted { $0.devicePath < $1.devicePath }
        let shortInterfaces = Array(shortByPath.values).sorted { $0.devicePath < $1.devicePath }
        let activeReceiverPaths = Set(longInterfaces.map { $0.devicePath.lowercased() })

        lock.lock()
        knownSlotDevices = knownSlotDevices.filter { activeReceiverPaths.contains($0.value.receiverPath.lowercased()) }
        emptySlotCheckedUtc = emptySlotCheckedUtc.filter { key, _ in
            guard let hashIdx = key.lastIndex(of: "#") else { return false }
            return activeReceiverPaths.contains(String(key[..<hashIdx]))
        }
        knownDirectDevices = knownDirectDevices.filter { activeReceiverPaths.contains($0.key.lowercased()) }
        lock.unlock()
        policy.evictMissingLifecycles(activeLifecycleKeys: activeReceiverPaths)

        for iface in longInterfaces {
            let isReceiver = iface.productId == Self.boltPid
                || Self.unifyingPids.contains(iface.productId)
                || Self.lightspeedPids.contains(iface.productId)
                || iface.product.localizedCaseInsensitiveContains("Receiver")

            let connType: ConnectionType
            if iface.productId == Self.boltPid {
                connType = .logiBolt
            } else if Self.unifyingPids.contains(iface.productId) {
                connType = .logiUnifying
            } else if isReceiver {
                connType = .wirelessReceiver
            } else {
                connType = .usbWired
            }

            let connLabel: String = switch connType {
            case .logiBolt: "Logi Bolt Receiver"
            case .logiUnifying: "Logi Unifying Receiver"
            case .wirelessReceiver: "Logi Wireless Receiver"
            default: "USB-C Wired"
            }

            if isReceiver {
                let maxSlots: UInt8 = (iface.productId == Self.boltPid || Self.unifyingPids.contains(iface.productId)) ? 6 : 2
                let receiverPrefix = iface.devicePath.lowercased()
                let supportsPairingTable = connType == .logiBolt || connType == .logiUnifying

                // When a receiver currently has 0 discovered paired slots, recheck its zero-RF
                // local pairing table sooner (30s) so newly paired or transiently missed devices
                // appear promptly without waking any peripherals over RF.
                let receiverHasKnownDevice = lock.withLock {
                    knownSlotDevices.values.contains { $0.receiverPath.lowercased() == receiverPrefix }
                }
                let effectiveEmptyRecheck = receiverHasKnownDevice
                    ? pairingRecheckInterval
                    : min(pairingRecheckInterval, Self.defaultEmptyReceiverRecheckInterval)

                // Decide upfront which slots actually need USB or RF I/O so throttled/idle ticks
                // avoid opening IOHIDDevice or spawning a CFRunLoop thread completely.
                var slotPlan: [(slot: UInt8, cached: CachedSlotDevice?, needPairing: Bool, needRf: Bool)] = []
                slotPlan.reserveCapacity(Int(maxSlots))
                var anySlotNeedsIO = false

                for slot in UInt8(1)...maxSlots {
                    let slotKey = "\(receiverPrefix)#slot\(slot)"
                    let rfTarget = "\(slotKey):rf"
                    let (cached, emptyChecked) = lock.withLock {
                        (knownSlotDevices[slotKey], emptySlotCheckedUtc[slotKey])
                    }

                    let needPairing: Bool
                    let needRf: Bool
                    if let cached {
                        needRf = shouldPollSlotRf(cached, rfTarget: rfTarget, now: now, forceRefresh: forceRefresh)
                        if supportsPairingTable {
                            if forceRefresh
                                || !cached.hasResolvedName
                                || now.timeIntervalSince(cached.lastNameCheckUtc) >= pairingRecheckInterval {
                                needPairing = true
                            } else if connType == .logiBolt {
                                let idle = idleSecondsProvider(cached.category)
                                let hostIdle = idleSleepThreshold > 0 && idle != nil && idle! >= idleSleepThreshold
                                if hostIdle && !(cached.lastIsOnline && cached.lastIsCharging) {
                                    cached.wasIdleSkipped = true
                                    needPairing = false
                                } else {
                                    let linkStale = now.timeIntervalSince(cached.lastLinkCheckUtc) >= Self.defaultReceiverLinkCheckInterval
                                    let isOfflineOrLinkDown = !cached.lastIsOnline || cached.lastReceiverLinkOnline == false
                                    let needsWakeOrContentionCheck = isOfflineOrLinkDown
                                        || policy.isTargetInContentionBackoff(targetKey: rfTarget)
                                    // On Logi Bolt, 0xB5 (0x50 + slot) is a 1-packet zero-RF receiver-local read
                                    // reporting live encrypted link presence (bit 6: 0 = online, 1 = offline).
                                    // Check it before any RF probe (zero-RF sleep gate) and every 15s while
                                    // offline/asleep/in contention backoff while keeping idle and throttled-online
                                    // ticks at 0 IOHIDDevice opens.
                                    needPairing = (linkStale && (needsWakeOrContentionCheck || needRf))
                                        || (cached.wasIdleSkipped && isOfflineOrLinkDown)
                                }
                            } else {
                                needPairing = false
                            }
                        } else {
                            needPairing = false
                        }
                    } else {
                        if supportsPairingTable {
                            if let emptyChecked {
                                needPairing = forceRefresh || now.timeIntervalSince(emptyChecked) >= effectiveEmptyRecheck
                            } else {
                                needPairing = true
                            }
                        } else {
                            needPairing = false
                        }

                        if supportsPairingTable && !needPairing {
                            // Confirmed empty slot within recheck window — zero I/O needed.
                            needRf = false
                        } else if !supportsPairingTable, let emptyChecked, !forceRefresh,
                                  now.timeIntervalSince(emptyChecked) < pairingRecheckInterval {
                            needRf = false
                        } else {
                            needRf = true
                        }
                    }

                    if needPairing || needRf {
                        anySlotNeedsIO = true
                    }
                    slotPlan.append((slot, cached, needPairing, needRf))
                }

                if !anySlotNeedsIO {
                    for entry in slotPlan {
                        if let cached = entry.cached {
                            if cached.lastReceiverLinkOnline != false {
                                policy.recordCooldownSkip()
                            }
                            let effectiveOnline = cached.lastReceiverLinkOnline ?? cached.lastIsOnline
                            cached.lastIsOnline = effectiveOnline
                            results.append(buildSlotDeviceInfo(cached, isOnline: effectiveOnline, now: now))
                        }
                    }
                    continue
                }

                guard let longSession = transport.openReadWrite(iface) else {
                    for entry in slotPlan {
                        if let cached = entry.cached {
                            let effectiveOnline = cached.lastReceiverLinkOnline ?? cached.lastIsOnline
                            cached.lastIsOnline = effectiveOnline
                            results.append(buildSlotDeviceInfo(cached, isOnline: effectiveOnline, now: now))
                        }
                    }
                    continue
                }
                defer { longSession.close() }

                // On macOS, a single IOHIDDevice frequently exposes both 0x0001 (short) and 0x0002 (long)
                // report collections on one handle; otherwise match the sibling short interface by locationId.
                let separateShortDesc = Self.findMatchingShortInterface(for: iface, among: shortInterfaces)
                let separateShortSession: HidDeviceSession? = if let sd = separateShortDesc,
                                                                 sd.devicePath.caseInsensitiveCompare(iface.devicePath) != .orderedSame {
                    transport.openReadWrite(sd)
                } else {
                    nil
                }
                defer { separateShortSession?.close() }

                let shortSession: HidDeviceSession? = separateShortSession
                    ?? (iface.supportsUsage(page: 0xFF00, usage: 0x0001) ? longSession : nil)

                longSession.drainInput(maxPackets: 12)
                separateShortSession?.drainInput(maxPackets: 12)

                for entry in slotPlan {
                    if !entry.needPairing && !entry.needRf {
                        if let cached = entry.cached {
                            if cached.lastReceiverLinkOnline != false {
                                policy.recordCooldownSkip()
                            }
                            let effectiveOnline = cached.lastReceiverLinkOnline ?? cached.lastIsOnline
                            cached.lastIsOnline = effectiveOnline
                            results.append(buildSlotDeviceInfo(cached, isOnline: effectiveOnline, now: now))
                        }
                        continue
                    }
                    if let dev = querySlot(
                        longSession: longSession,
                        shortSession: shortSession,
                        receiverPath: iface.devicePath,
                        slot: entry.slot,
                        connType: connType,
                        connLabel: connLabel,
                        now: now,
                        forceRefresh: forceRefresh,
                        needPairingRead: entry.needPairing,
                        needRfPoll: entry.needRf
                    ) {
                        results.append(dev)
                    }
                }
            } else {
                let key = iface.devicePath.lowercased()
                let existing = lock.withLock { knownDirectDevices[key] }
                if let existing, !shouldPollDirectRf(existing, now: now, forceRefresh: forceRefresh) {
                    policy.recordCooldownSkip()
                    if let info = buildDirectDeviceInfo(existing, connType: connType, connLabel: connLabel, now: now) {
                        results.append(info)
                    }
                    continue
                }
                policy.recordActiveWrite(endpointTag: "hidpp_direct")

                guard let longSession = transport.openReadWrite(iface) else { continue }
                defer { longSession.close() }
                longSession.drainInput(maxPackets: 12)

                if let dev = queryDirectDevice(
                    session: longSession,
                    desc: iface,
                    connType: connType,
                    connLabel: connLabel,
                    now: now
                ) {
                    results.append(dev)
                }
            }
        }

        return Self.deduplicateSameIdDevices(results)
    }

    /// Merges duplicate receiver-slot entries sharing the same hardware serial signature (`DeviceInfo.id`),
    /// preferring the active/charging slot while preserving last-known battery if the winner lacks one.
    private static func deduplicateSameIdDevices(_ discovered: [DeviceInfo]) -> [DeviceInfo] {
        guard discovered.count > 1 else { return discovered }

        var indexById: [String: Int] = [:]
        var merged: [DeviceInfo] = []
        merged.reserveCapacity(discovered.count)

        for var dev in discovered {
            let key = dev.id.lowercased()
            guard let existingIdx = indexById[key] else {
                indexById[key] = merged.count
                merged.append(dev)
                continue
            }

            var existing = merged[existingIdx]
            let newScore = slotPreferenceScore(dev)
            let oldScore = slotPreferenceScore(existing)
            if newScore > oldScore {
                if dev.batteryPercent == nil, let prev = existing.batteryPercent {
                    dev.batteryPercent = prev
                }
                merged[existingIdx] = dev
            } else if existing.batteryPercent == nil, let incoming = dev.batteryPercent {
                existing.batteryPercent = incoming
                merged[existingIdx] = existing
            }
        }

        return merged
    }

    private static func slotPreferenceScore(_ dev: DeviceInfo) -> Int {
        let stateScore: Int = switch dev.state {
        case .charging: 300
        case .connected: 200
        case .inactive: 50
        }
        return stateScore + (dev.batteryPercent != nil ? 40 : 0) - dev.sortPriority
    }

    private func shouldPollSlotRf(_ cached: CachedSlotDevice, rfTarget: String, now: Date, forceRefresh: Bool) -> Bool {
        if forceRefresh || cached.lastRfPollUtc == .distantPast {
            return true
        }
        // While plugged in & charging, keep polling on the shorter interval even if idle so
        // charging progress and Full Charge Notices stay accurate.
        if cached.lastIsOnline && cached.lastIsCharging {
            if policy.isTargetInContentionBackoff(targetKey: rfTarget) {
                return policy.peekCanPollActive(targetKey: rfTarget, nowUtc: now)
            }
            return now.timeIntervalSince(cached.lastRfPollUtc) >= chargingPollInterval
        }
        let idle = idleSecondsProvider(cached.category)
        // When running on battery and the user has not interacted with this input class recently,
        // skip all RF queries so the peripheral sleeps undisturbed (even overnight if host display stays awake).
        if idleSleepThreshold > 0, let idle, idle >= idleSleepThreshold {
            cached.wasIdleSkipped = true
            return false
        }
        // Zero-RF sleep gate: wait for the receiver-local Bolt 0xB5 link-presence check to report link-up.
        if cached.lastReceiverLinkOnline == false {
            return false
        }
        // Bounded companion-app contention backoff (15s -> 30s -> 60s cap) when Bolt receiver link is online.
        if policy.isTargetInContentionBackoff(targetKey: rfTarget) {
            return policy.peekCanPollActive(targetKey: rfTarget, nowUtc: now)
        }
        if !cached.lastIsOnline {
            if cached.wasIdleSkipped {
                return true
            }
            // Recover quickly (~30s) when the user actively moves/powers on a previously offline device.
            let retryInterval: TimeInterval = (idle != nil && idle! < Self.defaultActiveInputWindow)
                ? min(offlineRetryInterval, Self.defaultActiveOfflineRetryInterval)
                : offlineRetryInterval
            return now.timeIntervalSince(cached.lastRfPollUtc) >= retryInterval
        }
        if cached.lastBatteryPercent == nil {
            let retryInterval: TimeInterval = (idle != nil && idle! < Self.defaultActiveInputWindow)
                ? min(offlineRetryInterval, Self.defaultActiveOfflineRetryInterval)
                : offlineRetryInterval
            return now.timeIntervalSince(cached.lastRfPollUtc) >= retryInterval
        }
        return now.timeIntervalSince(cached.lastRfPollUtc) >= dischargingPollInterval
    }

    private func shouldPollDirectRf(_ cached: CachedDirectDevice, now: Date, forceRefresh: Bool) -> Bool {
        if forceRefresh || cached.lastRfPollUtc == .distantPast {
            return true
        }
        if cached.lastIsOnline && cached.lastIsCharging {
            return now.timeIntervalSince(cached.lastRfPollUtc) >= chargingPollInterval
        }
        if idleSleepThreshold > 0, let idle = idleSecondsProvider(cached.category), idle >= idleSleepThreshold {
            cached.wasIdleSkipped = true
            return false
        }
        if !cached.lastIsOnline {
            if cached.wasIdleSkipped { return true }
            return now.timeIntervalSince(cached.lastRfPollUtc) >= offlineRetryInterval
        }
        return now.timeIntervalSince(cached.lastRfPollUtc) >= dischargingPollInterval
    }

    private func querySlot(
        longSession: HidDeviceSession,
        shortSession: HidDeviceSession?,
        receiverPath: String,
        slot: UInt8,
        connType: ConnectionType,
        connLabel: String,
        now: Date,
        forceRefresh: Bool,
        needPairingRead: Bool,
        needRfPoll: Bool
    ) -> DeviceInfo? {
        let lifecycleKey = receiverPath.lowercased()
        let slotKey = "\(lifecycleKey)#slot\(slot)"
        let rfTarget = "\(slotKey):rf"
        lock.lock()
        var cached = knownSlotDevices[slotKey]
        lock.unlock()

        var effectiveNeedRf = needRfPoll

        if needPairingRead, let shortSession, connType == .logiBolt || connType == .logiUnifying {
            policy.recordActiveWrite(endpointTag: "hidpp_b5")
            let existingResolvedSig = (cached?.hasResolvedName == true) ? cached?.deviceSignature : nil
            var pairing = connType == .logiBolt
                ? Self.tryReadBoltPairingInfo(
                    shortSession: shortSession,
                    longSession: longSession,
                    slot: slot,
                    existingResolvedSignature: existingResolvedSig
                )
                : Self.tryReadUnifyingPairingInfo(shortSession: shortSession, longSession: longSession, slot: slot)

            // Confirm `0x08` (unoccupied) once on slot 1 or any previously-known occupied slot so a
            // leftover `10 FF 8F 83 B5 08 00` error frame from another slot/app never hides a paired mouse.
            if let p = pairing, !p.isSlotOccupied, (cached != nil || slot == 1) {
                pairing = connType == .logiBolt
                    ? Self.tryReadBoltPairingInfo(
                        shortSession: shortSession,
                        longSession: longSession,
                        slot: slot,
                        existingResolvedSignature: existingResolvedSig
                    )
                    : Self.tryReadUnifyingPairingInfo(shortSession: shortSession, longSession: longSession, slot: slot)
            }

            if let pairing {
                if !pairing.isSlotOccupied {
                    lock.lock()
                    knownSlotDevices.removeValue(forKey: slotKey)
                    emptySlotCheckedUtc[slotKey] = now
                    lock.unlock()
                    policy.clearTargetBackoff(targetKey: rfTarget, nowUtc: now)
                    return nil
                }

                let wasOffline = cached.map { !$0.lastIsOnline } ?? false
                let wasLinkDown = cached?.lastReceiverLinkOnline == false

                if let existing = cached,
                   let newSig = pairing.signature, !newSig.isEmpty,
                   let oldSig = existing.deviceSignature, !oldSig.isEmpty,
                   newSig.caseInsensitiveCompare(oldSig) != .orderedSame {
                    existing.hasResolvedName = false
                    existing.hasResolvedCategory = false
                    existing.hasQueriedIdentity = false
                    existing.devicePid = nil
                    existing.extendedModel = nil
                    existing.deviceNameFeatureIdx = nil
                    existing.unifiedBatteryFeatureIdx = nil
                    existing.unifiedBatteryUnsupported = false
                    existing.legacyBatteryFeatureIdx = nil
                    existing.lastIsOnline = false
                    existing.lastReceiverLinkOnline = nil
                    existing.lastBatteryPercent = nil
                    existing.lastIsCharging = false
                    existing.lastIsFull = false
                    existing.lastRfPollUtc = .distantPast
                    existing.wasIdleSkipped = false
                    policy.clearTargetBackoff(targetKey: rfTarget, nowUtc: now)
                    effectiveNeedRf = true
                }

                let isNewlyDiscovered = cached == nil
                let target = cached ?? CachedSlotDevice(
                    receiverPath: receiverPath,
                    slot: slot,
                    connectionType: connType,
                    connectionLabel: connLabel
                )
                cached = target

                if let sig = pairing.signature, !sig.isEmpty { target.deviceSignature = sig }
                if let pid = pairing.pid, pid != 0 { target.devicePid = pid }
                if let name = pairing.name, Self.isValidDeviceName(name) {
                    target.name = name
                    target.hasResolvedName = true
                    target.lastNameCheckUtc = now
                } else if !target.hasResolvedName, let pid = target.devicePid {
                    let catalogVariant = HardwareIdentityCatalog.resolveLogitech(pid: pid, extModel: target.extendedModel)
                    if let displayName = catalogVariant?.displayModelName, Self.isValidDeviceName(displayName) {
                        target.name = displayName
                        target.hasResolvedName = true
                        target.lastNameCheckUtc = now
                    }
                }
                if let cat = pairing.category {
                    target.category = cat
                    target.hasResolvedCategory = true
                }
                if let linkOnline = pairing.isLinkOnline {
                    target.lastReceiverLinkOnline = linkOnline
                }
                target.lastLinkCheckUtc = now
                if target.hasResolvedName && target.lastNameCheckUtc == .distantPast {
                    target.lastNameCheckUtc = now
                }
                if isNewlyDiscovered {
                    effectiveNeedRf = true
                }
                // Instant wake recovery: when Bolt receiver link flips to online after wireless sleep,
                // immediately clear any lingering sleep backoff so battery refreshes without waiting.
                if pairing.isLinkOnline == true && (wasOffline || wasLinkDown || policy.isTargetInSleepBackoff(targetKey: rfTarget)) {
                    policy.clearTargetBackoff(targetKey: rfTarget, nowUtc: now)
                    effectiveNeedRf = true
                }
                lock.lock()
                knownSlotDevices[slotKey] = target
                emptySlotCheckedUtc.removeValue(forKey: slotKey)
                lock.unlock()
            }
        }

        // Zero-RF sleep gate: when Bolt receiver confirms slot radio link is currently disconnected/asleep
        // (bit 6 = 1), skip wireless RF probing completely without stalling on a 500 ms timeout.
        if let existing = cached, existing.lastReceiverLinkOnline == false {
            existing.lastIsOnline = false
            existing.wasIdleSkipped = false
            return buildSlotDeviceInfo(existing, isOnline: false, now: now)
        }

        if !effectiveNeedRf {
            if let existing = cached {
                let effectiveOnline = existing.lastReceiverLinkOnline ?? existing.lastIsOnline
                existing.lastIsOnline = effectiveOnline
                policy.recordCooldownSkip()
                return buildSlotDeviceInfo(existing, isOnline: effectiveOnline, now: now)
            }
            return nil
        }

        policy.recordActiveWrite(endpointTag: "hidpp_rf")

        // Fast-path steady-state poll using cached battery feature index
        var isOnline = false
        var batteryPct: Int?
        var isCharging = false
        var isFull = false
        var gotFreshBattery = false

        if let existing = cached, (existing.unifiedBatteryFeatureIdx != nil || existing.legacyBatteryFeatureIdx != nil) {
            let fast = Self.queryBatteryWithCachedIndex(session: longSession, devIdx: slot, cache: existing)
            if let pct = fast.percent {
                isOnline = true
                batteryPct = pct
                isCharging = fast.isCharging
                isFull = fast.isFull
                gotFreshBattery = true
            }
        }

        if !isOnline {
            let allowRetry = forceRefresh || (cached?.lastIsOnline == true && cached?.lastReceiverLinkOnline == nil)
            var ping = Self.hidppRequest(
                session: longSession,
                devIdx: slot,
                featIdx: 0x00,
                funcId: 0x10,
                p0: 0x00, p1: 0x00, p2: 0x5A,
                timeoutMs: (cached != nil || slot == 1) ? Self.defaultRfTimeoutMs : 140
            )
            if ping == nil && allowRetry {
                ping = Self.hidppRequest(
                    session: longSession,
                    devIdx: slot,
                    featIdx: 0x00,
                    funcId: 0x10,
                    p0: 0x00, p1: 0x00, p2: 0x5A,
                    timeoutMs: Self.defaultRfTimeoutMs
                )
            }
            isOnline = Self.isHidppPingAlive(ping, devIdx: slot)
        }

        if !isOnline {
            if let existing = cached {
                // If the Bolt receiver's own link register confirms the peripheral IS encrypted & online,
                // an RF miss is HID++ bus/companion contention — keep it Connected with cached battery
                // and retry on bounded 15s -> 30s -> 60s contention backoff.
                if existing.lastReceiverLinkOnline == true {
                    policy.recordOutcome(
                        lifecycleKey: lifecycleKey,
                        targetKey: rfTarget,
                        nowUtc: now,
                        outcome: .busyContention
                    )
                    existing.lastIsOnline = true
                    existing.lastRfPollUtc = now
                    existing.wasIdleSkipped = false
                    return buildSlotDeviceInfo(existing, isOnline: true, now: now)
                }

                policy.recordTimeout()
                policy.recordOutcome(
                    lifecycleKey: lifecycleKey,
                    targetKey: rfTarget,
                    nowUtc: now,
                    outcome: .asleepOrUnreachable
                )
                existing.lastIsOnline = false
                existing.lastRfPollUtc = now
                existing.wasIdleSkipped = false
                return buildSlotDeviceInfo(existing, isOnline: false, now: now)
            }
            // For Bolt/Unifying receivers with a pairing table (`0xB5`), ONLY cache `emptySlotCheckedUtc`
            // on an explicit `infoErr == 0x08` reply above — never on a transient timeout (`pairing == nil`),
            // so a temporarily contended startup read never hides a paired device for 10 minutes.
            if connType != .logiBolt && connType != .logiUnifying {
                lock.withLock {
                    emptySlotCheckedUtc[slotKey] = now
                }
            }
            return nil
        }

        let slotCache: CachedSlotDevice
        if let existing = cached {
            slotCache = existing
        } else {
            let created = CachedSlotDevice(
                receiverPath: receiverPath,
                slot: slot,
                connectionType: connType,
                connectionLabel: connLabel
            )
            created.name = "Logitech Device #\(slot)"
            lock.lock()
            knownSlotDevices[slotKey] = created
            emptySlotCheckedUtc.removeValue(forKey: slotKey)
            lock.unlock()
            slotCache = created
        }

        slotCache.lastIsOnline = true
        slotCache.lastRfPollUtc = now
        slotCache.wasIdleSkipped = false

        if !slotCache.hasResolvedName {
            if let queried = Self.queryDeviceName(session: longSession, devIdx: slot, cache: slotCache),
               Self.isValidDeviceName(queried) {
                slotCache.name = queried
                slotCache.hasResolvedName = true
                slotCache.lastNameCheckUtc = now
            } else if let shortSession, connType == .logiBolt || connType == .logiUnifying {
                let fallback = connType == .logiBolt
                    ? Self.tryReadBoltPairingInfo(shortSession: shortSession, longSession: longSession, slot: slot)
                    : Self.tryReadUnifyingPairingInfo(shortSession: shortSession, longSession: longSession, slot: slot)
                if let name = fallback?.name, Self.isValidDeviceName(name) {
                    slotCache.name = name
                    slotCache.hasResolvedName = true
                    slotCache.lastNameCheckUtc = now
                }
                if let cat = fallback?.category, !slotCache.hasResolvedCategory {
                    slotCache.category = cat
                    slotCache.hasResolvedCategory = true
                }
            }
        }

        if !slotCache.hasResolvedCategory {
            if let cat = Self.queryDeviceCategory(session: longSession, devIdx: slot, cache: slotCache) {
                slotCache.category = cat
                slotCache.hasResolvedCategory = true
            } else if slotCache.hasResolvedName {
                slotCache.category = Self.guessCategory(name: slotCache.name)
                slotCache.hasResolvedCategory = true
            }
        }

        if !slotCache.hasQueriedIdentity {
            let identity = Self.queryDeviceIdentity(session: longSession, devIdx: slot)
            if let pid = identity.pid, pid != 0 { slotCache.devicePid = pid }
            if let ext = identity.extModel { slotCache.extendedModel = ext }
            if identity.pid != nil || identity.extModel != nil {
                slotCache.hasQueriedIdentity = true
                rememberIdentity(pid: slotCache.devicePid, extModel: slotCache.extendedModel, signature: slotCache.deviceSignature, name: slotCache.name)
            }
        }

        if !gotFreshBattery {
            let bat = Self.queryBattery(session: longSession, devIdx: slot, cache: slotCache)
            if let pct = bat.percent {
                batteryPct = pct
                isCharging = bat.isCharging
                isFull = bat.isFull
                gotFreshBattery = true
            }
        }

        // Confirm anomalous single-poll drops (>= 25% drop in one step) with one verification read
        // so transient RF/firmware glitches never pollute 30-day history or false-trigger low alerts.
        if gotFreshBattery,
           let newPct = batteryPct,
           let prevPct = slotCache.lastBatteryPercent,
           prevPct >= 30,
           newPct + 25 <= prevPct {
            let confirm = Self.queryBatteryWithCachedIndex(session: longSession, devIdx: slot, cache: slotCache)
            if let confirmPct = confirm.percent {
                batteryPct = confirmPct
                isCharging = confirm.isCharging
                isFull = confirm.isFull
            } else {
                gotFreshBattery = false
            }
        }

        if gotFreshBattery {
            slotCache.lastBatteryPercent = batteryPct
            slotCache.lastIsCharging = isCharging
            slotCache.lastIsFull = isFull
            policy.recordOutcome(
                lifecycleKey: lifecycleKey,
                targetKey: rfTarget,
                nowUtc: now,
                outcome: .success,
                isCharging: isCharging
            )
        } else if slotCache.lastReceiverLinkOnline == true {
            policy.recordOutcome(
                lifecycleKey: lifecycleKey,
                targetKey: rfTarget,
                nowUtc: now,
                outcome: .busyContention
            )
        }

        return buildSlotDeviceInfo(slotCache, isOnline: true, now: now)
    }

    private func buildSlotDeviceInfo(_ cached: CachedSlotDevice, isOnline: Bool, now: Date) -> DeviceInfo {
        let isCharging = isOnline && cached.lastIsCharging
        let state: DeviceConnectionState = !isOnline ? .inactive : (isCharging ? .charging : .connected)
        let idSuffix = (cached.deviceSignature?.isEmpty == false)
            ? cached.deviceSignature!.lowercased()
            : "slot\(cached.slot)"

        let resolvedPid = cached.devicePid
        var resolvedExt = cached.extendedModel
        if resolvedExt == nil, let pid = resolvedPid {
            let sigKey = cached.deviceSignature.flatMap { $0.isEmpty ? nil : "logi:\($0.lowercased())" }
            let pidKey = String(format: "logi:pid:%04x", pid)
            resolvedExt = identityStore.tryGet(sigKey, pidKey)?.logiExtendedModel
        }

        let variant = HardwareIdentityCatalog.resolveLogitech(pid: resolvedPid, extModel: resolvedExt, deviceName: cached.name)

        return DeviceInfo(
            id: "logi:\(cached.connectionType.rawValue):\(idSuffix)",
            name: cached.name,
            brand: "Logitech",
            category: cached.category,
            state: state,
            batteryPercent: cached.lastBatteryPercent,
            isCharging: isCharging,
            connectionType: cached.connectionType,
            connectionLabel: cached.connectionLabel,
            iconKey: DeviceIconResolver.resolveIconKey(
                name: cached.name,
                brand: "Logitech",
                category: cached.category,
                logiPid: resolvedPid,
                logiExtModel: resolvedExt
            ),
            colorName: variant?.colorName,
            hardwareModelCode: variant?.modelCode,
            statusDetail: isOnline
                ? (cached.lastIsFull ? "Fully Charged" : nil)
                : "Paired to \(cached.connectionLabel) — wake device to read live battery",
            lastUpdated: now,
            sortPriority: 10 + Int(cached.slot)
        )
    }

    private func buildDirectDeviceInfo(
        _ direct: CachedDirectDevice,
        connType: ConnectionType,
        connLabel: String,
        now: Date
    ) -> DeviceInfo? {
        let variant = HardwareIdentityCatalog.resolveLogitech(pid: direct.devicePid, extModel: direct.extendedModel, deviceName: direct.name)
        if !direct.lastIsOnline {
            return DeviceInfo(
                id: "logi:usb:\(direct.name.lowercased().replacingOccurrences(of: " ", with: "_"))",
                name: direct.name,
                brand: "Logitech",
                category: direct.category,
                state: .inactive,
                batteryPercent: direct.lastBatteryPercent,
                isCharging: false,
                connectionType: connType,
                connectionLabel: connLabel,
                iconKey: DeviceIconResolver.resolveIconKey(
                    name: direct.name,
                    brand: "Logitech",
                    category: direct.category,
                    logiPid: direct.devicePid,
                    logiExtModel: direct.extendedModel
                ),
                colorName: variant?.colorName,
                hardwareModelCode: variant?.modelCode,
                lastUpdated: now,
                sortPriority: 10
            )
        }
        guard let finalPct = direct.lastBatteryPercent else { return nil }
        return DeviceInfo(
            id: "logi:usb:\(direct.name.lowercased().replacingOccurrences(of: " ", with: "_"))",
            name: direct.name,
            brand: "Logitech",
            category: direct.category,
            state: direct.lastIsCharging ? .charging : .connected,
            batteryPercent: finalPct,
            isCharging: direct.lastIsCharging,
            connectionType: connType,
            connectionLabel: connLabel,
            iconKey: DeviceIconResolver.resolveIconKey(
                name: direct.name,
                brand: "Logitech",
                category: direct.category,
                logiPid: direct.devicePid,
                logiExtModel: direct.extendedModel
            ),
            colorName: variant?.colorName,
            hardwareModelCode: variant?.modelCode,
            statusDetail: direct.lastIsFull ? "Fully Charged" : nil,
            lastUpdated: now,
            sortPriority: 10
        )
    }

    private func queryDirectDevice(
        session: HidDeviceSession,
        desc: HidDeviceDescriptor,
        connType: ConnectionType,
        connLabel: String,
        now: Date
    ) -> DeviceInfo? {
        let key = desc.devicePath.lowercased()
        lock.lock()
        var cached = knownDirectDevices[key]
        lock.unlock()

        let ping = Self.hidppRequest(
            session: session,
            devIdx: 0xFF,
            featIdx: 0x00,
            funcId: 0x10,
            p0: 0x00, p1: 0x00, p2: 0x5A,
            timeoutMs: Self.defaultRfTimeoutMs
        )

        if Self.isHidppError(ping) {
            guard let existing = cached else { return nil }
            existing.lastIsOnline = false
            existing.lastRfPollUtc = now
            existing.wasIdleSkipped = false
            return buildDirectDeviceInfo(existing, connType: connType, connLabel: connLabel, now: now)
        }

        if cached == nil {
            let created = CachedDirectDevice(devicePath: desc.devicePath)
            let validProd = Self.isValidDeviceName(desc.product)
            created.name = validProd ? desc.product.trimmingCharacters(in: .whitespacesAndNewlines) : "Logitech Device"
            created.hasResolvedName = validProd
            created.category = Self.guessCategory(name: desc.product)
            created.devicePid = desc.productId != 0 ? desc.productId : nil
            lock.lock()
            knownDirectDevices[key] = created
            lock.unlock()
            cached = created
        }

        let direct = cached!
        direct.lastIsOnline = true
        direct.lastRfPollUtc = now
        direct.wasIdleSkipped = false

        if !direct.hasResolvedName, let queried = Self.queryDeviceName(session: session, devIdx: 0xFF, cache: nil), Self.isValidDeviceName(queried) {
            direct.name = queried
            direct.hasResolvedName = true
        }
        if !direct.hasResolvedCategory {
            direct.category = Self.queryDeviceCategory(session: session, devIdx: 0xFF, cache: nil) ?? Self.guessCategory(name: direct.name)
            direct.hasResolvedCategory = true
        }
        if !direct.hasQueriedIdentity {
            let identity = Self.queryDeviceIdentity(session: session, devIdx: 0xFF)
            if let pid = identity.pid, pid != 0 { direct.devicePid = pid }
            if let ext = identity.extModel { direct.extendedModel = ext }
            if identity.pid != nil || identity.extModel != nil {
                direct.hasQueriedIdentity = true
                rememberIdentity(pid: direct.devicePid, extModel: direct.extendedModel, signature: nil, name: direct.name)
            }
        }

        let bat = Self.queryBatteryDirect(session: session, cache: direct)
        if let pct = bat.percent {
            direct.lastBatteryPercent = pct
            direct.lastIsCharging = bat.isCharging
            direct.lastIsFull = bat.isFull
        }

        return buildDirectDeviceInfo(direct, connType: connType, connLabel: connLabel, now: now)
    }

    private func rememberIdentity(pid: UInt16?, extModel: UInt8?, signature: String?, name: String) {
        guard let pid else { return }
        let variant = HardwareIdentityCatalog.resolveLogitech(pid: pid, extModel: extModel, deviceName: name)
        let pidKey = String(format: "logi:pid:%04x", pid)
        let primaryKey = (signature?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? "logi:\(signature!.lowercased())"
            : pidKey

        identityStore.remember(
            primaryKey: primaryKey,
            update: DeviceIdentityStore.PersistedDeviceIdentity(
                vendorId: Self.logitechVid,
                productId: pid,
                logiExtendedModel: extModel,
                colorName: variant?.colorName,
                modelCode: variant?.modelCode
            ),
            secondaryKey: pidKey
        )
    }

    // MARK: - Protocol Helpers (Exposed `public static` for Deterministic Testing)

    /// Parses HID++ 2.0 `x1004` Unified Battery `func 0x10` (`get_status`) response.
    /// Rejects `func 0x00` (`get_capabilities`, e.g. `11 01 09 0A 0F 03 00` whose `0x0F` supported-levels
    /// mask would otherwise masquerade as `15%`), multi-bit level masks, invalid charging codes, and >100%.
    public static func parseUnifiedBattery(_ resp: [UInt8]) -> (percent: Int?, isCharging: Bool, isFull: Bool) {
        guard resp.count >= 7 else { return (nil, false, false) }
        if (resp[0] == 0x11 || resp[0] == 0x10) && (resp[3] & 0xF0) != 0x10 {
            return (nil, false, false)
        }
        let pct = Int(resp[4])
        guard pct <= 100 else { return (nil, false, false) }
        let levelMask = resp[5]
        // `get_status` reports at most one discrete level bit (0x01=crit, 0x02=low, 0x04=good, 0x08=full) or 0x00.
        if levelMask > 0x0F || levelMask.nonzeroBitCount > 1 {
            return (nil, false, false)
        }
        if pct == 0 && levelMask > 0x01 {
            return (nil, false, false)
        }
        let status = resp[6]
        // 0x00=Discharging, 0x01=Charging, 0x02=ChargingFinal, 0x03=ChargeComplete, 0x04=SlowCharge
        // 0x05=InvalidBattery, 0x06=ThermalError (reject unreliable telemetry)
        guard status <= 0x04 else { return (nil, false, false) }
        let charging = status == 0x01 || status == 0x02 || status == 0x03 || status == 0x04
        return (pct, charging, status == 0x03)
    }

    /// Parses HID++ 2.0 `x1000` Battery Status `func 0x00` (`get_battery_level_status`) response.
    public static func parseLegacyBattery(_ resp: [UInt8]) -> (percent: Int?, isCharging: Bool, isFull: Bool) {
        guard resp.count >= 7 else { return (nil, false, false) }
        if (resp[0] == 0x11 || resp[0] == 0x10) && (resp[3] & 0xF0) != 0x00 {
            return (nil, false, false)
        }
        let pct = Int(resp[4])
        let nextLevel = Int(resp[5])
        let status = resp[6]
        guard pct <= 100, nextLevel <= 100, status <= 0x04 else { return (nil, false, false) }
        let charging = status == 0x01 || status == 0x02 || status == 0x03 || status == 0x04
        return (pct, charging, status == 0x03)
    }

    public static func parseBoltPairingInfoResponse(
        _ infoResp: [UInt8]
    ) -> (category: DeviceCategory?, signature: String, wpid: UInt16, isLinkOnline: Bool)? {
        guard infoResp.count >= 12 else { return nil }
        // Bolt 0xB5 (0x50 + slot) byte 5:
        //   bits 0..3 = device_type (1=keyboard, 2=mouse, 3=numpad, 4=presenter, 8=trackball, 9=touchpad)
        //   bit 6 (0x40) = LINK_NOT_ESTABLISHED (0 = encrypted radio link active, 1 = link disconnected/asleep)
        let kindCode = infoResp[5] & 0x0F
        let isLinkOnline = (infoResp[5] & 0x40) == 0
        let category: DeviceCategory? = switch kindCode {
        case 0x01, 0x03: .keyboard
        case 0x02, 0x04, 0x08, 0x09: .mouse
        default: nil
        }
        let wpid = UInt16(infoResp[6]) | (UInt16(infoResp[7]) << 8)
        let signature = String(
            format: "%04X:%02X%02X%02X%02X",
            wpid, infoResp[8], infoResp[9], infoResp[10], infoResp[11]
        )
        return (category, signature, wpid, isLinkOnline)
    }

    public static func isHidppError(_ resp: [UInt8]?) -> Bool {
        guard let resp, resp.count >= 5 else { return true }
        return resp[2] == 0xFF || resp[2] == 0x8F
    }

    /// Returns `true` if a HID++ 2.0 ping response proves the wireless peripheral itself is awake over radio.
    /// A 20-byte HID++ 2.0 protocol error (`0x11 <slot> 0xFF`, e.g. `ERR_BUSY`) originates from the
    /// peripheral itself (unlike receiver-generated 7-byte `0x10 <slot> 0x8F` radio-unreachable errors).
    public static func isHidppPingAlive(_ resp: [UInt8]?, devIdx: UInt8) -> Bool {
        if !isHidppError(resp) { return true }
        guard let resp, resp.count >= 5 else { return false }
        return resp[0] == 0x11 && resp[1] == devIdx && resp[2] == 0xFF
    }

    private static func queryDeviceName(session: HidDeviceSession, devIdx: UInt8, cache: CachedSlotDevice?) -> String? {
        let featIdx: UInt8
        if let cached = cache?.deviceNameFeatureIdx, cached > 0 {
            featIdx = cached
        } else {
            let feat = hidppRequest(session: session, devIdx: devIdx, featIdx: 0x00, funcId: 0x00, p0: 0x00, p1: 0x05, p2: 0x00)
            guard !isHidppError(feat), let f = feat, f[4] > 0 else { return nil }
            featIdx = f[4]
            cache?.deviceNameFeatureIdx = featIdx
        }

        let lenResp = hidppRequest(session: session, devIdx: devIdx, featIdx: featIdx, funcId: 0x00, p0: 0, p1: 0, p2: 0)
        guard !isHidppError(lenResp), let lr = lenResp else { return nil }

        let len = min(max(Int(lr[4]), 0), 64)
        guard len > 0 else { return nil }

        var chars: [UInt8] = []
        chars.reserveCapacity(len)
        var offset = 0
        while offset < len {
            let chunk = hidppRequest(session: session, devIdx: devIdx, featIdx: featIdx, funcId: 0x10, p0: UInt8(offset), p1: 0, p2: 0)
            guard !isHidppError(chunk), let ch = chunk else { return nil }
            let take = min(16, min(len - offset, max(0, ch.count - 4)))
            chars.append(contentsOf: ch[4..<(4 + take)])
            offset += 16
        }

        let name = (String(bytes: chars, encoding: .ascii) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        return isValidDeviceName(name) ? name : nil
    }

    private static func queryDeviceCategory(session: HidDeviceSession, devIdx: UInt8, cache: CachedSlotDevice?) -> DeviceCategory? {
        let featIdx: UInt8
        if let cached = cache?.deviceNameFeatureIdx, cached > 0 {
            featIdx = cached
        } else {
            let feat = hidppRequest(session: session, devIdx: devIdx, featIdx: 0x00, funcId: 0x00, p0: 0x00, p1: 0x05, p2: 0x00)
            guard !isHidppError(feat), let f = feat, f[4] > 0 else { return nil }
            featIdx = f[4]
            cache?.deviceNameFeatureIdx = featIdx
        }

        let typeResp = hidppRequest(session: session, devIdx: devIdx, featIdx: featIdx, funcId: 0x20, p0: 0, p1: 0, p2: 0)
        guard !isHidppError(typeResp), let tr = typeResp else { return nil }
        return switch tr[4] {
        case 0, 1, 2: .keyboard
        case 3, 4, 5: .mouse
        case 6: .gamepad
        case 8: .headphones
        default: nil
        }
    }

    private static func queryDeviceIdentity(session: HidDeviceSession, devIdx: UInt8) -> (pid: UInt16?, extModel: UInt8?) {
        let feat = hidppRequest(session: session, devIdx: devIdx, featIdx: 0x00, funcId: 0x00, p0: 0x00, p1: 0x03, p2: 0x00, timeoutMs: 350)
        guard !isHidppError(feat), let f = feat, f[4] > 0 else { return (nil, nil) }

        let info = hidppRequest(session: session, devIdx: devIdx, featIdx: f[4], funcId: 0x00, p0: 0, p1: 0, p2: 0, timeoutMs: 350)
        guard !isHidppError(info), let inf = info, inf.count >= 18 else { return (nil, nil) }

        let pid = (UInt16(inf[11]) << 8) | UInt16(inf[12])
        let extModel = inf[17]
        return (pid != 0 ? pid : nil, extModel)
    }

    private static func queryBatteryWithCachedIndex(
        session: HidDeviceSession,
        devIdx: UInt8,
        cache: CachedSlotDevice
    ) -> (percent: Int?, isCharging: Bool, isFull: Bool) {
        if let uIdx = cache.unifiedBatteryFeatureIdx, uIdx > 0 {
            let resp = hidppRequest(session: session, devIdx: devIdx, featIdx: uIdx, funcId: 0x10, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseUnifiedBattery(r) }
            // Never fall through to legacy func 0x00 once Unified Battery (0x1004) is known.
            return (nil, false, false)
        }
        if cache.unifiedBatteryUnsupported, let lIdx = cache.legacyBatteryFeatureIdx, lIdx > 0 {
            let resp = hidppRequest(session: session, devIdx: devIdx, featIdx: lIdx, funcId: 0x00, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseLegacyBattery(r) }
        }
        return (nil, false, false)
    }

    private static func queryBattery(
        session: HidDeviceSession,
        devIdx: UInt8,
        cache: CachedSlotDevice
    ) -> (percent: Int?, isCharging: Bool, isFull: Bool) {
        if let uIdx = cache.unifiedBatteryFeatureIdx, uIdx > 0 {
            let resp = hidppRequest(session: session, devIdx: devIdx, featIdx: uIdx, funcId: 0x10, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseUnifiedBattery(r) }
            return (nil, false, false)
        }

        if !cache.unifiedBatteryUnsupported {
            let unifiedFeat = hidppRequest(session: session, devIdx: devIdx, featIdx: 0x00, funcId: 0x00, p0: 0x10, p1: 0x04, p2: 0x00, timeoutMs: defaultRfTimeoutMs)
            // Only probe legacy 0x1000 when IRoot explicitly answers `0x00` (unsupported) — NEVER on timeout/error,
            // preventing a delayed 0x1004 reply from poisoning `legacyBatteryFeatureIdx`.
            guard !isHidppError(unifiedFeat), let uf = unifiedFeat else {
                return (nil, false, false)
            }
            if uf[4] > 0 {
                cache.unifiedBatteryFeatureIdx = uf[4]
                cache.legacyBatteryFeatureIdx = nil
                let resp = hidppRequest(session: session, devIdx: devIdx, featIdx: uf[4], funcId: 0x10, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
                if !isHidppError(resp), let r = resp { return parseUnifiedBattery(r) }
                return (nil, false, false)
            }
            cache.unifiedBatteryUnsupported = true
        }

        if let lIdx = cache.legacyBatteryFeatureIdx, lIdx > 0, lIdx != cache.unifiedBatteryFeatureIdx {
            let resp = hidppRequest(session: session, devIdx: devIdx, featIdx: lIdx, funcId: 0x00, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseLegacyBattery(r) }
            return (nil, false, false)
        }

        let legacyFeat = hidppRequest(session: session, devIdx: devIdx, featIdx: 0x00, funcId: 0x00, p0: 0x10, p1: 0x00, p2: 0x00, timeoutMs: defaultRfTimeoutMs)
        if !isHidppError(legacyFeat), let lf = legacyFeat, lf[4] > 0, lf[4] != cache.unifiedBatteryFeatureIdx {
            cache.legacyBatteryFeatureIdx = lf[4]
            let resp = hidppRequest(session: session, devIdx: devIdx, featIdx: lf[4], funcId: 0x00, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseLegacyBattery(r) }
        }

        return (nil, false, false)
    }

    private static func queryBatteryDirect(
        session: HidDeviceSession,
        cache: CachedDirectDevice
    ) -> (percent: Int?, isCharging: Bool, isFull: Bool) {
        if let uIdx = cache.unifiedBatteryFeatureIdx, uIdx > 0 {
            let resp = hidppRequest(session: session, devIdx: 0xFF, featIdx: uIdx, funcId: 0x10, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseUnifiedBattery(r) }
            return (nil, false, false)
        }

        if !cache.unifiedBatteryUnsupported {
            let unifiedFeat = hidppRequest(session: session, devIdx: 0xFF, featIdx: 0x00, funcId: 0x00, p0: 0x10, p1: 0x04, p2: 0x00, timeoutMs: defaultRfTimeoutMs)
            guard !isHidppError(unifiedFeat), let uf = unifiedFeat else {
                return (nil, false, false)
            }
            if uf[4] > 0 {
                cache.unifiedBatteryFeatureIdx = uf[4]
                cache.legacyBatteryFeatureIdx = nil
                let resp = hidppRequest(session: session, devIdx: 0xFF, featIdx: uf[4], funcId: 0x10, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
                if !isHidppError(resp), let r = resp { return parseUnifiedBattery(r) }
                return (nil, false, false)
            }
            cache.unifiedBatteryUnsupported = true
        }

        if let lIdx = cache.legacyBatteryFeatureIdx, lIdx > 0, lIdx != cache.unifiedBatteryFeatureIdx {
            let resp = hidppRequest(session: session, devIdx: 0xFF, featIdx: lIdx, funcId: 0x00, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseLegacyBattery(r) }
            return (nil, false, false)
        }

        let legacyFeat = hidppRequest(session: session, devIdx: 0xFF, featIdx: 0x00, funcId: 0x00, p0: 0x10, p1: 0x00, p2: 0x00, timeoutMs: defaultRfTimeoutMs)
        if !isHidppError(legacyFeat), let lf = legacyFeat, lf[4] > 0, lf[4] != cache.unifiedBatteryFeatureIdx {
            cache.legacyBatteryFeatureIdx = lf[4]
            let resp = hidppRequest(session: session, devIdx: 0xFF, featIdx: lf[4], funcId: 0x00, p0: 0, p1: 0, p2: 0, timeoutMs: defaultRfTimeoutMs)
            if !isHidppError(resp), let r = resp { return parseLegacyBattery(r) }
        }

        return (nil, false, false)
    }

    private static func tryReadBoltPairingInfo(
        shortSession: HidDeviceSession,
        longSession: HidDeviceSession,
        slot: UInt8,
        existingResolvedSignature: String? = nil
    ) -> ReceiverPairingInfo? {
        let pairSubReg = 0x50 &+ slot
        var (infoResp, infoErr) = queryReceiverLongRegister(
            shortSession: shortSession,
            longSession: longSession,
            register: 0xB5,
            p0: pairSubReg,
            p1: 0x00
        )
        // Receiver-local USB query (zero RF): retry once on transient timeout for slot 1.
        if infoResp == nil && infoErr == nil && slot == 1 {
            (infoResp, infoErr) = queryReceiverLongRegister(
                shortSession: shortSession,
                longSession: longSession,
                register: 0xB5,
                p0: pairSubReg,
                p1: 0x00
            )
        }

        if infoErr == 0x08 {
            return ReceiverPairingInfo(
                name: nil,
                category: nil,
                signature: nil,
                pid: nil,
                isSlotOccupied: false,
                isLinkOnline: false
            )
        }
        guard let infoResp, let parsed = parseBoltPairingInfoResponse(infoResp) else {
            return nil
        }

        // Skip multi-packet 0x60 + slot ASCII name reads when we already resolved the name for this exact serial.
        if let existingSig = existingResolvedSignature,
           !existingSig.isEmpty,
           existingSig.caseInsensitiveCompare(parsed.signature) == .orderedSame {
            return ReceiverPairingInfo(
                name: nil,
                category: parsed.category,
                signature: parsed.signature,
                pid: parsed.wpid != 0 ? parsed.wpid : nil,
                isSlotOccupied: true,
                isLinkOnline: parsed.isLinkOnline
            )
        }

        var category = parsed.category
        let nameSubReg = 0x60 &+ slot
        var name: String?
        let (namePart1, _) = queryReceiverLongRegister(
            shortSession: shortSession,
            longSession: longSession,
            register: 0xB5,
            p0: nameSubReg,
            p1: 0x01
        )
        if let p1 = namePart1, p1.count >= 8, p1[5] == 0x01 {
            let totalLen = min(max(Int(p1[6]), 0), 50)
            if totalLen > 0 {
                var bytes: [UInt8] = []
                let firstTake = min(13, min(totalLen, p1.count - 7))
                bytes.append(contentsOf: p1[7..<(7 + firstTake)])

                var part: UInt8 = 2
                while bytes.count < totalLen && part <= 4 {
                    let (nextPart, _) = queryReceiverLongRegister(
                        shortSession: shortSession,
                        longSession: longSession,
                        register: 0xB5,
                        p0: nameSubReg,
                        p1: part
                    )
                    guard let np = nextPart, np.count >= 7, np[5] == part else { break }
                    let take = min(14, min(totalLen - bytes.count, np.count - 6))
                    bytes.append(contentsOf: np[6..<(6 + take)])
                    part += 1
                }

                let decoded = (String(bytes: bytes, encoding: .ascii) ?? "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
                if isValidDeviceName(decoded) {
                    name = decoded
                    category = category ?? guessCategory(name: decoded)
                }
            }
        }

        return ReceiverPairingInfo(
            name: name,
            category: category,
            signature: parsed.signature,
            pid: parsed.wpid != 0 ? parsed.wpid : nil,
            isSlotOccupied: true,
            isLinkOnline: parsed.isLinkOnline
        )
    }

    private static func tryReadUnifyingPairingInfo(
        shortSession: HidDeviceSession,
        longSession: HidDeviceSession,
        slot: UInt8
    ) -> ReceiverPairingInfo? {
        let nameSubReg = 0x40 &+ (slot - 1)
        let (nameResp, err) = queryReceiverLongRegister(
            shortSession: shortSession,
            longSession: longSession,
            register: 0xB5,
            p0: nameSubReg,
            p1: 0x00
        )

        if err == 0x08 {
            return ReceiverPairingInfo(name: nil, category: nil, signature: nil, pid: nil, isSlotOccupied: false)
        }
        guard let nameResp, nameResp.count >= 6 else { return nil }

        let len = min(max(Int(nameResp[5]), 0), min(14, nameResp.count - 6))
        var name: String? = len > 0
            ? (String(bytes: nameResp[6..<(6 + len)], encoding: .ascii) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            : nil
        if let n = name, !isValidDeviceName(n) { name = nil }

        return ReceiverPairingInfo(
            name: name,
            category: name.map { guessCategory(name: $0) },
            signature: nil,
            pid: nil,
            isSlotOccupied: true
        )
    }

    private static func queryReceiverLongRegister(
        shortSession: HidDeviceSession,
        longSession: HidDeviceSession,
        register: UInt8,
        p0: UInt8,
        p1: UInt8
    ) -> (longResp: [UInt8]?, errorCode: UInt8?) {
        let sameSession = shortSession === longSession
        // Drain the full input queue (up to 64 buffered frames) so leftover `0x8F 0x83 0xB5 0x08`
        // empty-slot errors (which do not echo `p0`) cannot bleed into subsequent slot reads.
        shortSession.drainInput(maxPackets: 64)
        if !sameSession { longSession.drainInput(maxPackets: 64) }

        var req = [UInt8](repeating: 0, count: 7)
        req[0] = 0x10 // Short report
        req[1] = 0xFF // Receiver itself
        req[2] = 0x83 // GET_LONG_REGISTER
        req[3] = register
        req[4] = p0
        req[5] = p1

        guard shortSession.writeOutputReport(req) else { return (nil, nil) }

        let deadline = Date(timeIntervalSinceNow: 0.28)
        while Date() < deadline {
            let remaining = max(40, Int(deadline.timeIntervalSinceNow * 1000.0))
            let readTimeout = sameSession ? remaining : min(remaining, 90)
            if let resp = longSession.readInputReport(timeoutMs: readTimeout) {
                if resp.count >= 5 && resp[0] == 0x11 && resp[1] == 0xFF && resp[2] == 0x83 && resp[3] == register && resp[4] == p0 {
                    return (resp, nil)
                }
                if sameSession && resp.count >= 6 && resp[0] == 0x10 && resp[1] == 0xFF && resp[2] == 0x8F && resp[3] == 0x83 && resp[4] == register {
                    return (nil, resp[5])
                }
            } else {
                if !sameSession, let err = shortSession.readInputReport(timeoutMs: 35),
                   err.count >= 6 && err[0] == 0x10 && err[1] == 0xFF && err[2] == 0x8F && err[3] == 0x83 && err[4] == register {
                    return (nil, err[5])
                }
                break
            }
        }
        return (nil, nil)
    }

    private static func hidppRequest(
        session: HidDeviceSession,
        devIdx: UInt8,
        featIdx: UInt8,
        funcId: UInt8,
        p0: UInt8,
        p1: UInt8,
        p2: UInt8,
        timeoutMs: Int = defaultRfTimeoutMs
    ) -> [UInt8]? {
        session.drainInput(maxPackets: 16)
        let funcAndSw = (funcId & 0xF0) | nextSwId()

        var req = [UInt8](repeating: 0, count: 20)
        req[0] = 0x11
        req[1] = devIdx
        req[2] = featIdx
        req[3] = funcAndSw
        req[4] = p0
        req[5] = p1
        req[6] = p2

        guard session.writeOutputReport(req) else { return nil }

        let deadline = Date(timeIntervalSinceNow: Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            let remaining = max(40, Int(deadline.timeIntervalSinceNow * 1000.0))
            guard let resp = session.readInputReport(timeoutMs: remaining) else { return nil }
            guard resp.count >= 5 else { continue }

            if (resp[0] == 0x11 || resp[0] == 0x10) && resp[1] == devIdx {
                if resp[2] == featIdx && resp[3] == funcAndSw {
                    return resp
                }
                if (resp[2] == 0xFF || resp[2] == 0x8F) && resp[3] == featIdx && resp[4] == funcAndSw {
                    return resp
                }
            }
        }
        return nil
    }

    private static func findMatchingShortInterface(
        for longIface: HidDeviceDescriptor,
        among shortInterfaces: [HidDeviceDescriptor]
    ) -> HidDeviceDescriptor? {
        if longIface.locationId != 0,
           let byLocation = shortInterfaces.first(where: {
               $0.locationId == longIface.locationId && $0.productId == longIface.productId
           }) {
            return byLocation
        }
        return shortInterfaces.first(where: { $0.productId == longIface.productId })
    }

    static func isValidDeviceName(_ name: String?) -> Bool {
        guard let name else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        if trimmed.lowercased().hasPrefix("logitech device") { return false }
        return trimmed.contains { $0.isLetter || $0.isNumber }
    }

    private static func guessCategory(name: String) -> DeviceCategory {
        let lower = name.lowercased()
        if lower.contains("key") || lower.contains("craft") || lower.contains("ergo k") || lower.contains("g915") || lower.contains("g715") {
            return .keyboard
        }
        if lower.contains("headset") || lower.contains("zone") || lower.contains("pro x") || lower.contains("g733") {
            return .headphones
        }
        return .mouse
    }
}
