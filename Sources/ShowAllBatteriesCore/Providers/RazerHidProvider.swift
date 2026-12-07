import Foundation

/// Queries Razer wireless mice and HyperPolling Wireless Dongles (including DeathAdder V4 Pro 0x00BF/0x00BE)
/// using the Razer 90-byte USB HID Feature Report protocol (Power Class 0x07: Battery 0x80, Charging 0x84).
/// Strictly validates echoed transaction/class/command IDs and XOR CRC to prevent Synapse crosstalk
/// from being misread as 0% battery, and ignores wireless 0x00 sleep/no-telemetry sentinel values.
public final class RazerHidProvider: DeviceProvider, @unchecked Sendable {
    public static let razerVid: UInt16 = 0x1532
    public static let defaultDischargingPollInterval: TimeInterval = 300.0
    public static let defaultChargingPollInterval: TimeInterval = 60.0
    public static let defaultOfflineRetryInterval: TimeInterval = 120.0
    public static let defaultIdleSleepThreshold: TimeInterval = 90.0

    private struct RazerModelSpec {
        let name: String
        let isWired: Bool
        let preferredTxId: UInt8
        let connectionType: ConnectionType
        let connectionLabel: String
    }

    private struct CachedRazerState {
        var lastIsOnline = false
        var lastBatteryPercent: Int?
        var lastIsCharging = false
        var lastRfPollUtc: Date = .distantPast
        var wasIdleSkipped = false
    }

    private static let knownModels: [UInt16: RazerModelSpec] = [
        // DeathAdder V4 Pro
        0x00BF: RazerModelSpec(name: "Razer DeathAdder V4 Pro", isWired: false, preferredTxId: 0x1F, connectionType: .razerHyperPolling, connectionLabel: "Razer HyperPolling Dongle"),
        0x00BE: RazerModelSpec(name: "Razer DeathAdder V4 Pro", isWired: true, preferredTxId: 0x1F, connectionType: .usbWired, connectionLabel: "USB-C Wired"),
        // Standalone HyperPolling Wireless Dongle
        0x00B3: RazerModelSpec(name: "Razer Wireless Mouse", isWired: false, preferredTxId: 0x1F, connectionType: .razerHyperPolling, connectionLabel: "Razer HyperPolling Dongle"),
        // DeathAdder V3 Pro
        0x00B7: RazerModelSpec(name: "Razer DeathAdder V3 Pro", isWired: false, preferredTxId: 0x1F, connectionType: .razerHyperPolling, connectionLabel: "Razer Wireless Dongle"),
        0x00B6: RazerModelSpec(name: "Razer DeathAdder V3 Pro", isWired: true, preferredTxId: 0x1F, connectionType: .usbWired, connectionLabel: "USB-C Wired"),
        // Viper V3 Pro
        0x00C1: RazerModelSpec(name: "Razer Viper V3 Pro", isWired: false, preferredTxId: 0x1F, connectionType: .razerHyperPolling, connectionLabel: "Razer HyperPolling Dongle"),
        0x00C0: RazerModelSpec(name: "Razer Viper V3 Pro", isWired: true, preferredTxId: 0x1F, connectionType: .usbWired, connectionLabel: "USB-C Wired"),
        // Viper V2 Pro
        0x00A6: RazerModelSpec(name: "Razer Viper V2 Pro", isWired: false, preferredTxId: 0x1F, connectionType: .razerHyperPolling, connectionLabel: "Razer Wireless Dongle"),
        0x00A5: RazerModelSpec(name: "Razer Viper V2 Pro", isWired: true, preferredTxId: 0x1F, connectionType: .usbWired, connectionLabel: "USB-C Wired"),
        // Basilisk V3 Pro
        0x00AB: RazerModelSpec(name: "Razer Basilisk V3 Pro", isWired: false, preferredTxId: 0x1F, connectionType: .razerHyperPolling, connectionLabel: "Razer Wireless Dongle"),
        0x00AA: RazerModelSpec(name: "Razer Basilisk V3 Pro", isWired: true, preferredTxId: 0x1F, connectionType: .usbWired, connectionLabel: "USB-C Wired")
    ]

    private let transport: HidTransport
    private let retryDelayMs: Int
    private let dischargingPollInterval: TimeInterval
    private let chargingPollInterval: TimeInterval
    private let offlineRetryInterval: TimeInterval
    private let idleSleepThreshold: TimeInterval
    private let idleSecondsProvider: @Sendable (DeviceCategory) -> TimeInterval?
    private let lock = NSLock()
    private var cachedState: [UInt16: CachedRazerState] = [:]
    private var workingTxId: [UInt16: UInt8] = [:]

    public init(
        transport: HidTransport = IOKitHidTransport.shared,
        retryDelayMs: Int = 55,
        dischargingPollInterval: TimeInterval = defaultDischargingPollInterval,
        chargingPollInterval: TimeInterval = defaultChargingPollInterval,
        offlineRetryInterval: TimeInterval = defaultOfflineRetryInterval,
        idleSleepThreshold: TimeInterval = defaultIdleSleepThreshold,
        idleSecondsProvider: @escaping @Sendable (DeviceCategory) -> TimeInterval? = SystemInputIdle.secondsSinceLastInput
    ) {
        self.transport = transport
        self.retryDelayMs = retryDelayMs
        self.dischargingPollInterval = max(0, dischargingPollInterval)
        self.chargingPollInterval = max(0, chargingPollInterval)
        self.offlineRetryInterval = max(0, offlineRetryInterval)
        self.idleSleepThreshold = max(0, idleSleepThreshold)
        self.idleSecondsProvider = idleSecondsProvider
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
        let hidDevices = transport.enumerateDevices(vendorId: Self.razerVid)

        // On macOS unnumbered Razer feature reports report MaxFeatureReportSize == 90 (91 if Report ID included).
        var endpointByPid: [UInt16: HidDeviceDescriptor] = [:]
        for d in hidDevices where d.featureReportByteLength == 90 || d.featureReportByteLength == 91 {
            if endpointByPid[d.productId] == nil {
                endpointByPid[d.productId] = d
            }
        }

        let activePids = Set(endpointByPid.keys)
        lock.lock()
        cachedState = cachedState.filter { activePids.contains($0.key) }
        workingTxId = workingTxId.filter { activePids.contains($0.key) }
        lock.unlock()

        for pid in endpointByPid.keys.sorted() {
            guard let endpoint = endpointByPid[pid] else { continue }
            let spec = Self.knownModels[pid]
            let displayName = spec?.name ?? Self.normalizeRazerName(endpoint.product)
            let isWired = spec?.isWired ?? false
            let connType = spec?.connectionType ?? .razerHyperPolling
            let connLabel = spec?.connectionLabel ?? "Razer Wireless Dongle"

            lock.lock()
            var cache = cachedState[pid] ?? CachedRazerState()
            let cachedTx = workingTxId[pid]
            lock.unlock()

            let wantRf = shouldPollRazerRf(cache: &cache, now: now, forceRefresh: forceRefresh)
            var online = cache.lastIsOnline
            var batteryPct: Int?
            var isCharging: Bool?
            var usedTx: UInt8?

            if wantRf {
                let res = queryRazerPower(
                    endpoint: endpoint,
                    preferredTx: spec?.preferredTxId ?? 0x1F,
                    cachedTx: cachedTx,
                    isWired: isWired,
                    lastBatteryPercent: cache.lastBatteryPercent
                )
                online = res.online
                batteryPct = res.batteryPercent
                isCharging = res.isCharging
                usedTx = res.workingTx

                cache.lastIsOnline = online
                cache.lastRfPollUtc = now
                cache.wasIdleSkipped = false

                if online, let pct = batteryPct {
                    cache.lastBatteryPercent = pct
                }
                if online && isWired, let pct = batteryPct, pct < 100 {
                    isCharging = true
                }
                if online, let chg = isCharging {
                    cache.lastIsCharging = chg
                }
            }

            lock.lock()
            cachedState[pid] = cache
            if let usedTx { workingTxId[pid] = usedTx }
            lock.unlock()

            let finalBattery = online ? (batteryPct ?? cache.lastBatteryPercent) : nil
            let finalCharging = online && (isCharging ?? cache.lastIsCharging)
            let state: DeviceConnectionState = !online ? .inactive : (finalCharging ? .charging : .connected)
            let variant = HardwareIdentityCatalog.resolveRazer(pid: pid, fallbackName: displayName)

            results.append(DeviceInfo(
                id: "razer:\(displayName.lowercased().replacingOccurrences(of: " ", with: "_"))",
                name: displayName,
                brand: "Razer",
                category: .mouse,
                state: state,
                batteryPercent: finalBattery,
                isCharging: finalCharging,
                connectionType: connType,
                connectionLabel: connLabel,
                iconKey: DeviceIconResolver.resolveIconKey(
                    name: displayName,
                    brand: "Razer",
                    category: .mouse,
                    explicitIconKey: variant.iconVariantKey
                ),
                colorName: variant.colorName,
                hardwareModelCode: variant.modelCode,
                lastUpdated: now,
                sortPriority: 20
            ))
        }

        return results
    }

    private func shouldPollRazerRf(cache: inout CachedRazerState, now: Date, forceRefresh: Bool) -> Bool {
        if forceRefresh || cache.lastRfPollUtc == .distantPast {
            return true
        }
        if cache.lastIsOnline && cache.lastIsCharging {
            return now.timeIntervalSince(cache.lastRfPollUtc) >= chargingPollInterval
        }
        if idleSleepThreshold > 0, let idle = idleSecondsProvider(.mouse), idle >= idleSleepThreshold {
            cache.wasIdleSkipped = true
            return false
        }
        if !cache.lastIsOnline {
            if cache.wasIdleSkipped { return true }
            return now.timeIntervalSince(cache.lastRfPollUtc) >= offlineRetryInterval
        }
        return now.timeIntervalSince(cache.lastRfPollUtc) >= dischargingPollInterval
    }

    private func queryRazerPower(
        endpoint: HidDeviceDescriptor,
        preferredTx: UInt8,
        cachedTx: UInt8?,
        isWired: Bool,
        lastBatteryPercent: Int?
    ) -> (online: Bool, batteryPercent: Int?, isCharging: Bool?, workingTx: UInt8?) {
        guard let session = transport.openFeature(endpoint) else {
            return (false, nil, nil, nil)
        }
        defer { session.close() }

        var candidates: [UInt8] = []
        for tx in [cachedTx, preferredTx, 0x1F, 0x3F, 0xFF].compactMap({ $0 }) {
            if !candidates.contains(tx) { candidates.append(tx) }
        }

        for tx in candidates {
            guard let batResp = sendRazerCommand(session: session, txId: tx, commandClass: 0x07, commandId: 0x80, dataSize: 0x02) else {
                continue
            }

            let status = batResp[1]
            if status == 0x02 {
                var rawLevel = Self.extractRawBatteryLevel(batResp)

                if !isWired && rawLevel == 0 {
                    sleepMs(min(100, retryDelayMs * 2))
                    if let retryResp = sendRazerCommand(session: session, txId: tx, commandClass: 0x07, commandId: 0x80, dataSize: 0x02),
                       retryResp[1] == 0x02 {
                        rawLevel = Self.extractRawBatteryLevel(retryResp)
                    }
                    if rawLevel == 0 {
                        return (false, nil, nil, nil)
                    }
                }

                var pct = min(max(Int((Double(rawLevel) * 100.0 / 255.0).rounded()), 0), 100)

                if let prev = lastBatteryPercent, pct + 15 < prev {
                    sleepMs(min(90, retryDelayMs * 2))
                    if let confirmResp = sendRazerCommand(session: session, txId: tx, commandClass: 0x07, commandId: 0x80, dataSize: 0x02),
                       confirmResp[1] == 0x02 {
                        let confirmRaw = Self.extractRawBatteryLevel(confirmResp)
                        if !isWired && confirmRaw == 0 {
                            return (false, nil, nil, nil)
                        }
                        pct = min(max(Int((Double(confirmRaw) * 100.0 / 255.0).rounded()), 0), 100)
                    } else {
                        pct = prev
                    }
                }

                var charging: Bool?
                if let chgResp = sendRazerCommand(session: session, txId: tx, commandClass: 0x07, commandId: 0x84, dataSize: 0x02),
                   chgResp[1] == 0x02 {
                    charging = chgResp[10] == 0x01 || chgResp[9] == 0x01
                }

                return (true, pct, charging, tx)
            }

            if status == 0x04 && tx == preferredTx {
                continue
            }
        }

        return (false, nil, nil, nil)
    }

    private func sendRazerCommand(
        session: HidDeviceSession,
        txId: UInt8,
        commandClass: UInt8,
        commandId: UInt8,
        dataSize: UInt8
    ) -> [UInt8]? {
        let req = Self.buildRequest(txId: txId, commandClass: commandClass, commandId: commandId, dataSize: dataSize)

        for sendTry in 0..<3 {
            if sendTry > 0 { sleepMs(min(60, retryDelayMs)) }
            guard session.setFeatureReport(req) else { return nil }

            var mismatched = false
            for attempt in 0..<4 {
                sleepMs(attempt == 0 ? retryDelayMs : Int(Double(retryDelayMs) * 1.45))
                guard let resp = session.getFeatureReport(reportId: 0x00, length: 91), resp.count >= 91 else {
                    return nil
                }

                // 0x01 = Busy -> wait and retry
                if resp[1] == 0x01 { continue }

                if !Self.isValidResponse(resp, expectedTxId: txId, commandClass: commandClass, commandId: commandId) {
                    mismatched = true
                    break
                }
                return resp
            }

            if !mismatched { return nil }
        }
        return nil
    }

    private func sleepMs(_ ms: Int) {
        guard ms > 0 else { return }
        Thread.sleep(forTimeInterval: Double(ms) / 1000.0)
    }

    // MARK: - Protocol Helpers

    public static func buildRequest(txId: UInt8, commandClass: UInt8, commandId: UInt8, dataSize: UInt8) -> [UInt8] {
        var req = [UInt8](repeating: 0, count: 91)
        req[0] = 0x00 // HID Report ID (canonical layout)
        req[1] = 0x00 // Status: new command
        req[2] = txId
        req[6] = dataSize
        req[7] = commandClass
        req[8] = commandId
        req[89] = computeCrc(req)
        return req
    }

    public static func isValidResponse(
        _ resp: [UInt8],
        expectedTxId: UInt8,
        commandClass: UInt8,
        commandId: UInt8
    ) -> Bool {
        guard resp.count >= 90 else { return false }
        return resp[2] == expectedTxId
            && resp[7] == commandClass
            && resp[8] == commandId
            && resp[89] == computeCrc(resp)
    }

    public static func extractRawBatteryLevel(_ batResp: [UInt8]) -> Int {
        guard batResp.count > 10 else { return 0 }
        let arg1 = Int(batResp[10])
        return (arg1 == 0 && batResp[9] > 0) ? Int(batResp[9]) : arg1
    }

    public static func computeCrc(_ report: [UInt8]) -> UInt8 {
        guard report.count >= 89 else { return 0 }
        var crc: UInt8 = 0
        for i in 3...88 {
            crc ^= report[i]
        }
        return crc
    }

    private static func normalizeRazerName(_ product: String) -> String {
        let trimmed = product.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Razer Wireless Mouse" }
        return trimmed.lowercased().hasPrefix("razer") ? trimmed : "Razer \(trimmed)"
    }
}
