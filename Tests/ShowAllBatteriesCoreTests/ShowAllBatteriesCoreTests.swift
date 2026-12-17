import AppKit
import Foundation
@testable import ShowAllBatteriesCore
import Testing

// MARK: - Core Helpers & Mocks

private final class SimulatedDeviceProvider: DeviceProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var nextDevices: [DeviceInfo] = []

    func set(_ devices: [DeviceInfo]) {
        lock.lock()
        nextDevices = devices
        lock.unlock()
    }

    func pollDevices() async -> [DeviceInfo] {
        lock.withLock { nextDevices }
    }
}

private final class MockCompanionBackend: CompanionNotificationBackend, @unchecked Sendable {
    var supportsDirectSystemMute: Bool = true
    var installedTokens: Set<String> = []
    private let lock = NSLock()
    private var muted: Set<String> = []

    func isSourceMuted(sourceId: String, bundleIdentifiers: [String]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return muted.contains(sourceId)
    }

    func setSourceMuted(sourceId: String, bundleIdentifiers: [String], muted isMuted: Bool) -> Result<Void, CompanionAlertError> {
        lock.lock()
        if isMuted { muted.insert(sourceId) } else { muted.remove(sourceId) }
        lock.unlock()
        return .success(())
    }

    func isInstalled(applicationPaths: [String], bundleIdentifiers: [String], processNameTokens: [String]) -> (installed: Bool, launchAppPath: String?) {
        for t in processNameTokens where installedTokens.contains(t.lowercased()) {
            return (true, applicationPaths.first)
        }
        return (false, nil)
    }
}

private final class MockHidSession: HidDeviceSession, @unchecked Sendable {
    let descriptor: HidDeviceDescriptor
    var outputHandler: (([UInt8]) -> [[UInt8]])?
    var featureSetHandler: (([UInt8]) -> Bool)?
    var featureGetHandler: ((UInt8, Int) -> [UInt8]?)?
    private var incomingQueue: [[UInt8]] = []
    private(set) var writtenOutputs: [[UInt8]] = []

    init(descriptor: HidDeviceDescriptor) {
        self.descriptor = descriptor
    }

    func drainInput(maxPackets: Int) {
        incomingQueue.removeAll()
    }

    func writeOutputReport(_ report: [UInt8]) -> Bool {
        writtenOutputs.append(report)
        if let replies = outputHandler?(report) {
            incomingQueue.append(contentsOf: replies)
        }
        return true
    }

    func readInputReport(timeoutMs: Int) -> [UInt8]? {
        incomingQueue.isEmpty ? nil : incomingQueue.removeFirst()
    }

    func setOutputReportAndRead(_ outputReport: [UInt8], matcher: ([UInt8]) -> Bool, timeoutMs: Int) -> [UInt8]? {
        guard writeOutputReport(outputReport) else { return nil }
        while !incomingQueue.isEmpty {
            let pkt = incomingQueue.removeFirst()
            if matcher(pkt) { return pkt }
        }
        return nil
    }

    func setFeatureReport(_ report: [UInt8]) -> Bool {
        featureSetHandler?(report) ?? true
    }

    func getFeatureReport(reportId: UInt8, length: Int) -> [UInt8]? {
        featureGetHandler?(reportId, length)
    }

    func close() {}
}

private final class MockHidTransport: HidTransport, @unchecked Sendable {
    var descriptors: [HidDeviceDescriptor] = []
    var sessionFactory: ((HidDeviceDescriptor) -> MockHidSession?)?

    func enumerateDevices(vendorId: UInt16?) -> [HidDeviceDescriptor] {
        guard let vid = vendorId else { return descriptors }
        return descriptors.filter { $0.vendorId == vid }
    }

    func openReadWrite(_ descriptor: HidDeviceDescriptor) -> HidDeviceSession? {
        sessionFactory?(descriptor)
    }

    func openFeature(_ descriptor: HidDeviceDescriptor) -> HidDeviceSession? {
        sessionFactory?(descriptor)
    }
}

// MARK: - Test Suite

@Suite("ShowAllBatteriesCore Tests")
struct ShowAllBatteriesCoreTests {
    @Test("Settings normalization enforces clamps and 5-point Critical < Gentle gap")
    func settingsNormalizationAndPersistence() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let svc = SettingsService(customFileURL: tmp)
        var s = AppSettings(
            startAtLogin: true,
            dynamicTrayIconEnabled: false,
            gentleThresholdPercent: 12,
            criticalThresholdPercent: 25,
            gentleCooldownMinutes: 999,
            criticalCooldownMinutes: 1,
            fullChargeTargetPercent: 50,
            themeMode: "light"
        )
        s.normalize()
        #expect(s.gentleThresholdPercent == 12)
        #expect(s.criticalThresholdPercent == 7)
        #expect(s.gentleCooldownMinutes == 240)
        #expect(s.criticalCooldownMinutes == 5)
        #expect(s.fullChargeTargetPercent == 70)
        #expect(s.themeMode == "Light")

        #expect(svc.save(s))
        let loaded = svc.load()
        #expect(loaded == s)

        // Legacy `startWithWindows` JSON field compatibility
        let legacyJSON = #"{"startWithWindows":true,"themeMode":"DARK","gentleThresholdPercent":30,"criticalThresholdPercent":10}"#
        try legacyJSON.write(to: tmp, atomically: true, encoding: .utf8)
        let fromLegacy = svc.load()
        #expect(fromLegacy.startAtLogin == true)
        #expect(fromLegacy.themeMode == "Dark")
    }

    @Test("TrayIconState quantizes 5% buckets and keeps charging-only low devices normal")
    func trayIconStateBucketing() {
        let chargingLow = DeviceInfo(id: "d1", name: "MX Master 4", state: .charging, batteryPercent: 8, isCharging: true)
        let s1 = TrayIconState.compute(devices: [chargingLow], dynamicEnabled: true)
        #expect(!s1.isStaticDefault)
        #expect(s1.tier == .normal)
        #expect(s1.fillBucket == 10)
        #expect(s1.anyCharging)

        let disLow = DeviceInfo(id: "d2", name: "Razer DeathAdder V4 Pro", state: .connected, batteryPercent: 22)
        let s2 = TrayIconState.compute(devices: [chargingLow, disLow], dynamicEnabled: true, gentleThreshold: 25, criticalThreshold: 10)
        #expect(s2.tier == .low)
        #expect(s2.fillBucket == 20)

        let disCrit = DeviceInfo(id: "d3", name: "AirPods Pro 3", state: .connected, batteryPercent: 4)
        let s3 = TrayIconState.compute(devices: [disLow, disCrit], dynamicEnabled: true)
        #expect(s3.tier == .critical)
        #expect(s3.fillBucket == 5)

        let staticState = TrayIconState.compute(devices: [disCrit], dynamicEnabled: false)
        #expect(staticState == .staticDefault)

        let tooltip = TrayIconState.formatTooltip(devices: [chargingLow, disLow, disCrit])
        #expect(tooltip == "MX4: 8%⚡ | DAv4: 22% | AirPodsPro: 4%")
    }

    @Test("Monitor filters inactive devices, applies sleep hysteresis, and deduplicates dual transports")
    func monitorFilteringHysteresisAndDedup() async {
        let provider = SimulatedDeviceProvider()
        let monitor = DeviceMonitorService(
            providers: [provider],
            activeToInactiveGracePeriod: 180,
            hideInactiveDevices: true,
            historyService: BatteryHistoryService(persistToDisk: false)
        )
        defer { monitor.stop() }

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        // MX Master 4 appears on both Bluetooth (inactive) and Logi Bolt (connected 75%)
        let mxBt = DeviceInfo(
            id: "bt:mx4", name: "MX Master 4", brand: "Logitech", category: .mouse,
            state: .inactive, batteryPercent: 70, connectionType: .bluetooth, connectionLabel: "Bluetooth",
            relativeMaxCapacityPercent: 95, chargeCycleCount: 40
        )
        let mxBolt = DeviceInfo(
            id: "logi:bolt:mx4", name: "MX Master 4", brand: "Logitech", category: .mouse,
            state: .connected, batteryPercent: 75, connectionType: .logiBolt, connectionLabel: "Logi Bolt Receiver",
            colorName: "Black", hardwareModelCode: "910-007560"
        )
        let idleDevice = DeviceInfo(
            id: "bt:idle", name: "Sleeping Keyboard", brand: "Keychron", category: .keyboard,
            state: .inactive, batteryPercent: 90, connectionType: .bluetooth, connectionLabel: "Bluetooth"
        )
        provider.set([mxBt, mxBolt, idleDevice])

        let visible0 = await monitor.refreshNow(nowUtc: t0)
        #expect(visible0.count == 1)
        #expect(visible0[0].connectionType == .logiBolt)
        #expect(visible0[0].batteryPercent == 75)
        // Merged health telemetry from secondary transport
        #expect(visible0[0].relativeMaxCapacityPercent == 95)
        #expect(visible0[0].chargeCycleCount == 40)

        // Device drops to Inactive briefly (60s < 180s grace) -> held as Connected with cached 75%
        var mxSleeping = mxBolt
        mxSleeping.state = .inactive
        mxSleeping.batteryPercent = nil
        provider.set([mxSleeping])

        let visible1 = await monitor.refreshNow(nowUtc: t0.addingTimeInterval(60))
        #expect(visible1.count == 1)
        #expect(visible1[0].state == .connected)
        #expect(visible1[0].batteryPercent == 75)

        // Grace period expires at +181s -> hidden cleanly with nil battery in snapshot
        let visible2 = await monitor.refreshNow(nowUtc: t0.addingTimeInterval(181))
        #expect(visible2.isEmpty)
        #expect(monitor.lastDiscoveredDevices.first?.batteryPercent == nil)
    }

    @Test("Scale workload (10 and 15 devices) polls well under 50ms budget and keeps adaptive intervals")
    func scaleWorkloadPerformanceAndAdaptivePolling() async {
        let provider = SimulatedDeviceProvider()
        let monitor = DeviceMonitorService(
            providers: [provider],
            activeToInactiveGracePeriod: 60,
            hideInactiveDevices: true,
            historyService: BatteryHistoryService(persistToDisk: false)
        )
        defer { monitor.stop() }

        #expect(monitor.currentPollInterval == 5.0)
        monitor.setForegroundActive(false)
        #expect(monitor.currentPollInterval == 30.0)
        monitor.setForegroundActive(true)
        #expect(monitor.currentPollInterval == 5.0)

        func makeBatch(count: Int, charging: Int) -> [DeviceInfo] {
            (0..<count).map { i in
                let isChg = i < charging
                return DeviceInfo(
                    id: "sim:\(i)",
                    name: "Simulated Peripheral #\(i + 1)",
                    brand: "Logitech",
                    category: i % 3 == 0 ? .mouse : (i % 3 == 1 ? .keyboard : .headphones),
                    state: isChg ? .charging : .connected,
                    batteryPercent: 20 + (i * 5) % 80,
                    isCharging: isChg,
                    connectionType: .bluetooth,
                    connectionLabel: "Bluetooth",
                    sortPriority: 10 + i
                )
            }
        }

        // Warm up one-time lazy Logi Options+ catalog load before timing the 50 ms steady-state poll budget
        _ = DeviceIconResolver.resolveIconKey(name: "MX Master 4", brand: "Logitech", category: .mouse)

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        for (total, chg) in [(10, 3), (15, 5)] {
            provider.set(makeBatch(count: total, charging: chg))
            let start = CFAbsoluteTimeGetCurrent()
            let res = await monitor.refreshNow(nowUtc: base.addingTimeInterval(Double(total)))
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            #expect(res.count == total)
            #expect(elapsedMs < 50.0, "Poll for \(total) devices took \(elapsedMs) ms (budget 50 ms)")
        }

        // Unchanged telemetry keeps `lastUpdated` identical across repeated polls
        let firstSnapshot = await monitor.refreshNow(nowUtc: base.addingTimeInterval(100))
        let secondSnapshot = await monitor.refreshNow(nowUtc: base.addingTimeInterval(105))
        #expect(firstSnapshot[0].lastUpdated == secondSnapshot[0].lastUpdated)
    }

    @Test("BatteryHistoryService persists 30-day samples and computes drain rate, ETA & cadence")
    func batteryHistoryPersistenceAndInsights() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-hist-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let now = Date(timeIntervalSince1970: 1_760_500_000)
        let dev = DeviceInfo(id: "logi:mx4", name: "MX Master 4", category: .mouse, state: .connected, batteryPercent: 80)

        let svc = BatteryHistoryService(persistToDisk: true, customFileURL: tmp)
        // Old sample beyond 30d retention should be pruned
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 50), utcNow: now.addingTimeInterval(-35 * 86400))
        // Charge session 1 (5 days ago)
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .charging, batteryPercent: 100, isCharging: true), utcNow: now.addingTimeInterval(-5 * 86400))
        // Discharge over 2 days
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 60), utcNow: now.addingTimeInterval(-3 * 86400))
        // Charge session 2 (1 day ago)
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .charging, batteryPercent: 100, isCharging: true), utcNow: now.addingTimeInterval(-24 * 3600))
        // Steady discharge: 100% -> 80% over 20 hours (1.0%/hr)
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 90), utcNow: now.addingTimeInterval(-10 * 3600))
        let insights = svc.recordReading(for: dev, utcNow: now)
        svc.flush()

        #expect(insights.drainPercentPerHour != nil)
        #expect(insights.dischargeEtaText != nil)
        #expect(insights.averageHoursBetweenCharges != nil)
        #expect(insights.lastChargedUtc != nil)

        // Reload from disk and verify anchor sample slicing
        let reloaded = BatteryHistoryService(persistToDisk: true, customFileURL: tmp)
        let s30 = reloaded.getSamples(for: dev, range: .days30, utcNow: now)
        #expect(s30.count == 5) // 35-day-old sample was pruned
        let s24 = reloaded.getSamples(for: dev, range: .hours24, utcNow: now)
        #expect(s24.count >= 3)
    }

    @Test("ChargingEtaEstimator models CC/CV taper and blends observed charge rate")
    func chargingEtaEstimatorCurve() {
        let est = ChargingEtaEstimator()
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let dev50 = DeviceInfo(id: "c:mx4", name: "MX Master 4", category: .mouse, state: .charging, batteryPercent: 50, isCharging: true)
        let tip1 = est.getChargingTooltip(for: dev50, nowUtc: base)
        #expect(tip1 != nil && tip1!.contains("until fully charged"))

        // Observed 10% gain in 10 minutes (1.0%/min)
        let dev60 = DeviceInfo(id: "c:mx4", name: "MX Master 4", category: .mouse, state: .charging, batteryPercent: 60, isCharging: true)
        let tip2 = est.getChargingTooltip(for: dev60, nowUtc: base.addingTimeInterval(600))
        #expect(tip2 != nil && tip2!.contains("min until fully charged"))

        let dev100 = DeviceInfo(id: "c:mx4", name: "MX Master 4", category: .mouse, state: .charging, batteryPercent: 100, isCharging: true)
        #expect(est.getChargingTooltip(for: dev100, nowUtc: base.addingTimeInterval(1200)) == "Fully charged (100%)")
    }

    @Test("CompanionAlertService detects vendor apps, toggles mute, and isolates preview devices")
    func companionAlertDetectionAndMute() {
        let backend = MockCompanionBackend()
        backend.installedTokens = ["logioptionsplus"]
        let svc = CompanionAlertService(backend: backend)

        let liveMx4 = DeviceInfo(id: "bt:mx4", name: "MX Master 4", brand: "Logitech", category: .mouse, state: .connected, batteryPercent: 75, connectionType: .bluetooth)
        var detected = svc.detectForDevice(liveMx4)
        #expect(detected.count == 2) // Logi Options+ and macOS Bluetooth Notifications
        #expect(detected.allSatisfy { !$0.isMuted })

        #expect(svc.setSourceMuted(&detected[0], muted: true))
        #expect(detected[0].isMuted)
        #expect(backend.isSourceMuted(sourceId: detected[0].id, bundleIdentifiers: []))

        let preview = PreviewDevices.makeAll().first { $0.id == "preview:mx4" }!
        var previewSources = svc.detectForDevice(preview)
        #expect(previewSources.count == 1 && previewSources[0].isPreviewSimulated)
        #expect(svc.setSourceMuted(&previewSources[0], muted: true))
        #expect(previewSources[0].statusMessage?.contains("Preview:") == true)
    }

    @Test("Apple Continuity BLE decoding, CoreBluetooth 0x004C ingestion, BAS v1.1 GATT, and system_profiler JSON")
    func bluetoothAndAppleContinuityParsing() {
        let bt = BluetoothBatteryProvider(enableBleScanner: false)
        // CoreBluetooth prepends little-endian Apple company ID [0x4C, 0x00] before the 27-byte payload
        var mfg = [UInt8](repeating: 0, count: 29)
        mfg[0] = 0x4C; mfg[1] = 0x00
        mfg[2] = 0x07; mfg[3] = 0x19
        mfg[5] = 0x27; mfg[6] = 0x20 // AirPods Pro 3 (0x2720)
        mfg[7] = 0x20                // bit 5 = 1 (normal L=hi, R=lo)
        mfg[8] = 0x98                // L=90%, R=80%
        mfg[9] = 0x47                // Case charging (bit 2), Case=70%
        mfg[11] = 0x00               // Color byte
        bt.ingestManufacturerData(Data(mfg), rssi: -48)

        let diag = bt.getObservedAppleBeacons()
        #expect(diag.count == 1)
        #expect(diag[0].contains("Model=0x2720"))
        #expect(diag[0].contains("L=90%"))
        #expect(diag[0].contains("R=80%"))
        #expect(diag[0].contains("Case=70%⚡"))

        // BAS v1.1 0x2BEA (flags=0x03: summary=92%, cycles=145)
        let health = BluetoothBatteryProvider.parseGattBatteryHealthStatus([0x03, 92, 145, 0x00])
        #expect(health.relativeMaxCapacityPercent == 92)
        #expect(health.chargeCycleCount == 145)
        // BAS v1.1 0x2BEB (flags=0x01: designed=500)
        #expect(BluetoothBatteryProvider.parseGattBatteryHealthInfo([0x01, 0xF4, 0x01]) == 500)

        // Real macOS system_profiler SPBluetoothDataType -json snippet
        let sampleJSON = Data("""
        {
          "SPBluetoothDataType": [{
            "device_connected": [{
              "Alex’s AirPods Pro": {
                "device_address": "AA:BB:CC:DD:EE:01",
                "device_vendorID": "0x004C",
                "device_productID": "0x2027",
                "device_minorType": "Headphones",
                "device_batteryLevelLeft": "92%",
                "device_batteryLevelRight": "88%",
                "device_batteryLevelCase": "74%"
              }
            }],
            "device_not_connected": [{
              "\\"Keychron K5 Pro\\"": {
                "device_address": "AA:BB:CC:DD:EE:02",
                "device_vendorID": "0x3434",
                "device_productID": "0x0253",
                "device_minorType": "Keyboard"
              }
            }]
          }]
        }
        """.utf8)
        let entries = BluetoothBatteryProvider.parseSystemProfilerBluetoothJSON(sampleJSON)
        #expect(entries.count == 2)
        #expect(entries[0].isConnected && entries[0].productId == 0x2027)
        #expect(entries[0].batteryLeft == 92 && entries[0].batteryRight == 88 && entries[0].batteryCase == 74)
        #expect(entries[1].name == "Keychron K5 Pro" && !entries[1].isConnected && entries[1].vendorId == 0x3434)

        // Ensure "Headphones" is never filtered as a phone, while Mobile Phone & MacBook Pro are excluded
        #expect(!BluetoothBatteryProvider.isNonPeripheralHostDevice(name: "Alex’s AirPods Pro", minorType: "Headphones"))
        #expect(BluetoothBatteryProvider.isNonPeripheralHostDevice(name: "Pixel 11 Pro XL", minorType: "Mobile Phone"))
        #expect(BluetoothBatteryProvider.isNonPeripheralHostDevice(name: "Alex’s MacBook Pro", minorType: ""))
        #expect(BluetoothBatteryProvider.classifyBluetoothDevice(name: "Alex’s MacBook Pro", minorType: "", isAirPods: false) == .generic)
    }

    @Test("Logitech HID++ 2.0 Bolt receiver pairing table, identity & fast-path cached battery poll")
    func logitechHidppMockProtocol() {
        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://bolt_1",
            locationId: 0x01100000,
            vendorId: 0x046D,
            productId: 0xC548,
            usagePage: 0xFF00,
            usage: 0x0002,
            usagePairs: [
                HidUsagePair(usagePage: 0xFF00, usage: 0x0001),
                HidUsagePair(usagePage: 0xFF00, usage: 0x0002)
            ],
            inputReportByteLength: 20,
            outputReportByteLength: 20,
            product: "USB Receiver"
        )
        transport.descriptors = [desc]

        var roundTripsPoll2 = 0
        var isSecondPoll = false
        transport.sessionFactory = { d in
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if isSecondPoll { roundTripsPoll2 += 1 }
                // Short 0x10 receiver 0xB5 GET_LONG_REGISTER
                if req[0] == 0x10 && req[1] == 0xFF && req[2] == 0x83 && req[3] == 0xB5 {
                    let sub = req[4]
                    if sub == 0x51 { // slot 1 pairing info
                        var r = [UInt8](repeating: 0, count: 20)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x51
                        r[5] = 0x02 // mouse
                        r[6] = 0x42; r[7] = 0xB0 // WPID 0xB042 (LE)
                        r[8] = 0xAA; r[9] = 0xBB; r[10] = 0xCC; r[11] = 0xDD
                        return [r]
                    }
                    if sub == 0x61 && req[5] == 0x01 { // slot 1 name
                        var r = [UInt8](repeating: 0, count: 20)
                        let nameBytes = Array("MX Master 4".utf8)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x61
                        r[5] = 0x01; r[6] = UInt8(nameBytes.count)
                        for (i, b) in nameBytes.enumerated() { r[7 + i] = b }
                        return [r]
                    }
                    // Slots 2..6 unpaired -> 0x8F error 0x08
                    return [[0x10, 0xFF, 0x8F, 0x83, 0xB5, 0x08, 0x00]]
                }

                // Long 0x11 HID++ 2.0 requests for slot 1
                if req[0] == 0x11 && req[1] == 0x01 {
                    // Inject unrelated Logi Options+ crosstalk packet (different SwId 0x05) before our reply!
                    let noise: [UInt8] = [0x11, 0x01, req[2], (req[3] & 0xF0) | 0x05, 0x01, 0x00, 0x00] + [UInt8](repeating: 0, count: 13)
                    var r = [UInt8](repeating: 0, count: 20)
                    r[0] = 0x11; r[1] = 0x01; r[2] = req[2]; r[3] = req[3]

                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x10 { // Ping
                        r[4] = 0x04; r[5] = 0x05; r[6] = 0x5A
                        return [noise, r]
                    }
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x00 { // GetFeature
                        let feat = (UInt16(req[4]) << 8) | UInt16(req[5])
                        if feat == 0x0003 { r[4] = 0x03 }
                        else if feat == 0x1004 { r[4] = 0x08 }
                        return [r]
                    }
                    if req[2] == 0x03 { // DeviceInfo 0x0003 -> PID 0xB042, extModel 2 (Black)
                        r[11] = 0xB0; r[12] = 0x42; r[17] = 0x02
                        return [r]
                    }
                    if req[2] == 0x08 { // UnifiedBattery 0x1004 -> 78%, charging
                        r[4] = 78; r[6] = 0x01
                        return [r]
                    }
                }
                return []
            }
            return s
        }

        let idStore = DeviceIdentityStore(persistToDisk: false)
        let provider = LogitechHidppProvider(transport: transport, identityStore: idStore)

        let first = provider.pollSync()
        #expect(first.count == 1)
        #expect(first[0].name == "MX Master 4")
        #expect(first[0].batteryPercent == 78)
        #expect(first[0].isCharging)
        #expect(first[0].colorName == "Black")
        #expect(first[0].hardwareModelCode == "910-007560")

        // Second poll uses cached UnifiedBattery feature index (0x08) directly on slot 1
        isSecondPoll = true
        let second = provider.pollSync()
        #expect(second.count == 1 && second[0].batteryPercent == 78)
        // Slot 1 battery (1 req) + slots 2..6 empty pairing check (5 req) = 6 total
        #expect(roundTripsPoll2 <= 6)
    }

    @Test("Razer 90-byte HID protocol validates CRC, retries crosstalk, and rejects wireless 0x00 sleep sentinel")
    func razerHidMockProtocol() {
        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://razer_bf",
            vendorId: 0x1532,
            productId: 0x00BF,
            usagePage: 0x0001,
            usage: 0x0002,
            featureReportByteLength: 90, // macOS reports 90 bytes (without leading 0x00)
            product: "Razer DeathAdder V4 Pro"
        )
        transport.descriptors = [desc]

        func makeResp(tx: UInt8, cmd: UInt8, status: UInt8, arg1: UInt8, corruptCrc: Bool = false) -> [UInt8] {
            var r = [UInt8](repeating: 0, count: 91)
            r[0] = 0x00; r[1] = status; r[2] = tx; r[6] = 0x02; r[7] = 0x07; r[8] = cmd; r[10] = arg1
            r[89] = RazerHidProvider.computeCrc(r) ^ (corruptCrc ? 0xFF : 0x00)
            return r
        }

        var lastCmd: UInt8 = 0
        var lastTx: UInt8 = 0
        var injectBadCrcOnce = true
        var rawBatteryToReturn: UInt8 = 191 // ~75%

        transport.sessionFactory = { d in
            let s = MockHidSession(descriptor: d)
            s.featureSetHandler = { req in
                lastTx = req[2]
                lastCmd = req[8]
                return true
            }
            s.featureGetHandler = { _, _ in
                if lastCmd == 0x80 && injectBadCrcOnce {
                    injectBadCrcOnce = false
                    return makeResp(tx: lastTx, cmd: 0x80, status: 0x02, arg1: 0x00, corruptCrc: true)
                }
                if lastCmd == 0x80 {
                    return makeResp(tx: lastTx, cmd: 0x80, status: 0x02, arg1: rawBatteryToReturn)
                }
                if lastCmd == 0x84 {
                    return makeResp(tx: lastTx, cmd: 0x84, status: 0x02, arg1: 0x00)
                }
                return nil
            }
            return s
        }

        let provider = RazerHidProvider(transport: transport, retryDelayMs: 0, idleSecondsProvider: { _ in 0 })
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let first = provider.pollSync(now: t0)
        #expect(first.count == 1)
        #expect(first[0].name == "Razer DeathAdder V4 Pro")
        #expect(first[0].state == .connected)
        #expect(first[0].batteryPercent == 75)
        #expect(first[0].colorName == "Black")

        // Throttled poll within 300s reuses cached state without hitting RF
        rawBatteryToReturn = 0x00
        let cached = provider.pollSync(now: t0.addingTimeInterval(15))
        #expect(cached.count == 1 && cached[0].state == .connected && cached[0].batteryPercent == 75)

        // Forced poll (or after throttle window) reads wireless 0x00 sentinel -> Inactive with nil battery (never 0%!)
        let second = provider.pollSync(now: t0.addingTimeInterval(16), forceRefresh: true)
        #expect(second.count == 1)
        #expect(second[0].state == .inactive)
        #expect(second[0].batteryPercent == nil)
    }

    @Test("Keychron Ultra-Link 8K 0xFFC1 slot parsing, mouse 0xB4/0x06, Raw HID 0xA4 & sleep timers")
    func keychronHidAndSleepTimers() throws {
        var slotResp = [UInt8](repeating: 0, count: 64)
        slotResp[0] = 0xB6; slotResp[1] = 0x03; slotResp[2] = 0x02
        // Slot 0: VID 0x3434, PID 0x12B0 (Q11 Ultra 8K), connected=1
        slotResp[3] = 0x34; slotResp[4] = 0x34; slotResp[5] = 0xB0; slotResp[6] = 0x12; slotResp[7] = 0x01
        // Slot 1: VID 0x3434, PID 0xD049 (M6 8K), connected=0
        slotResp[8] = 0x34; slotResp[9] = 0x34; slotResp[10] = 0x49; slotResp[11] = 0xD0; slotResp[12] = 0x00

        let slots = KeychronHidProvider.parseUltraLinkPairedSlots(slotResp)
        #expect(slots.count == 2)
        #expect(slots[0].productId == 0x12B0 && slots[0].isConnected)
        #expect(slots[1].productId == 0xD049 && !slots[1].isConnected)

        var mouseResp = [UInt8](repeating: 0, count: 64)
        mouseResp[0] = 0xB4; mouseResp[1] = 0x06; mouseResp[20] = 0x80 | 63 // 63% charging
        let mouse = KeychronHidProvider.parseMouseBatteryResponse(mouseResp)
        #expect(mouse.percent == 63 && mouse.isCharging)

        let rawBat = KeychronHidProvider.parseRawHidBattery0xA4([0x00, 0xA4, 84, 0x00, 0x00, 0x01])
        #expect(rawBat.supported && rawBat.percent == 84 && rawBat.isCharging)

        // Sleep timers validation & packet encode/decode
        let (idle, sleep) = try KeychronSleepTimers.validate(idleSeconds: 120, sleepSeconds: 1200)
        let pkt = KeychronSleepTimers.buildWritePacket(idleSeconds: idle, sleepSeconds: sleep)
        #expect(pkt[1] == 0xA7 && pkt[2] == 0x0C && pkt[3] == 120 && pkt[4] == 0)
        #expect(pkt[5] == 0xB0 && pkt[6] == 0x04) // 1200 = 0x04B0 LE

        #expect(throws: KeychronSleepTimers.TimerError.self) {
            _ = try KeychronSleepTimers.validate(idleSeconds: 300, sleepSeconds: 120)
        }
    }

    @Test("Keychron Link 0xD030 FR_GET_STATE (0xB2) & FR_GET_FW_VERSION (0xB3) resolves paired K1 Max")
    func keychronLinkD030MockProtocol() {
        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://keychron_d030",
            vendorId: 0x3434,
            productId: 0xD030,
            usagePage: 0xFF60,
            usage: 0x0061,
            inputReportByteLength: 32,
            outputReportByteLength: 32,
            product: "Keychron Link"
        )
        transport.descriptors = [desc]

        var connectedFlag: UInt8 = 0x00
        transport.sessionFactory = { d in
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if req[1] == KeychronHidProvider.cmdLinkGetState {
                    // Matches live capture: B2 01 34 34 10 0A <connected>
                    var r = [UInt8](repeating: 0, count: 33)
                    r[0] = 0x00; r[1] = 0xB2; r[2] = 0x01
                    r[3] = 0x34; r[4] = 0x34
                    r[5] = 0x10; r[6] = 0x0A // 0x0A10 = Keychron K1 Max (ANSI RGB)
                    r[7] = connectedFlag
                    return [r]
                }
                if req[1] == KeychronHidProvider.cmdLinkGetFwVersion {
                    var r = [UInt8](repeating: 0, count: 33)
                    r[0] = 0x00; r[1] = 0xB3
                    let fw = Array("d.3.0 Jun  7 2024 12:32:18".utf8)
                    for (i, b) in fw.enumerated() { r[2 + i] = b }
                    return [r]
                }
                return []
            }
            return s
        }

        let provider = KeychronHidProvider(transport: transport)
        let sleeping = provider.pollSync()
        #expect(sleeping.count == 1)
        #expect(sleeping[0].name == "Keychron K1 Max")
        #expect(sleeping[0].colorName == "ANSI RGB")
        #expect(sleeping[0].hardwareModelCode == "PID 0A10")
        #expect(sleeping[0].iconKey == "keychron_k_series")
        #expect(sleeping[0].connectionLabel == "Keychron Link Receiver")
        #expect(sleeping[0].state == .inactive)
        #expect(sleeping[0].statusDetail?.contains("d.3.0") == true)

        connectedFlag = 0x01
        let awake = provider.pollSync()
        #expect(awake.count == 1)
        #expect(awake[0].state == .connected)
        #expect(awake[0].batteryPercent == nil)
        #expect(awake[0].statusDetail?.contains("stock QMK") == true)
    }

    @Test("Monitor shows sleeping USB receiver devices while hiding disconnected Bluetooth devices")
    func monitorShowsSleepingDonglesOnly() async {
        let provider = SimulatedDeviceProvider()
        let monitor = DeviceMonitorService(
            providers: [provider],
            hideInactiveDevices: true,
            historyService: BatteryHistoryService(persistToDisk: false),
            showSleepingDongleDevices: { true },
            showInactiveBluetoothDevices: { false }
        )
        defer { monitor.stop() }

        let boltSleeping = DeviceInfo(id: "logi:bolt:1", name: "MX Master 4", brand: "Logitech", category: .mouse, state: .inactive, connectionType: .logiBolt, connectionLabel: "Logi Bolt Receiver")
        let linkSleeping = DeviceInfo(id: "keychron:0a10", name: "Keychron K1 Max", brand: "Keychron", category: .keyboard, state: .inactive, connectionType: .keychronUltraLink, connectionLabel: "Keychron Link Receiver")
        let btDisconnected = DeviceInfo(id: "bt:airpods", name: "AirPods Pro", brand: "Apple", category: .headphones, state: .inactive, connectionType: .bluetooth, connectionLabel: "Bluetooth")
        provider.set([boltSleeping, linkSleeping, btDisconnected])

        let visible = await monitor.refreshNow()
        #expect(visible.count == 2)
        #expect(visible.contains { $0.name == "MX Master 4" })
        #expect(visible.contains { $0.name == "Keychron K1 Max" })
        #expect(!visible.contains { $0.name == "AirPods Pro" })
        #expect(TrayIconState.formatTooltip(devices: visible).contains("2 USB receiver devices asleep"))
    }

    @Test("AirPods Max Lightning 0x10 maps to Silver and Continuity TLV parser extracts 0x07 0x19")
    func airPodsMaxSilverAndContinuityTlv() {
        let silver06 = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: 0x200A, colorByte: 0x06)
        let silver10 = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: 0x200A, colorByte: 0x10)
        let green11 = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: 0x200A, colorByte: 0x11)
        let unknown0F = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: 0x200A, colorByte: 0x0F)
        #expect(silver06?.colorName == "Silver" && silver06?.modelCode == "MGYJ3AM (A2096)" && silver06?.iconVariantKey == "airpods_max:silver")
        #expect(silver10?.colorName == "Silver" && silver10?.modelCode == "MGYJ3AM (A2096)" && silver10?.iconVariantKey == "airpods_max:silver")
        #expect(green11?.colorName == "Green" && green11?.modelCode == "MGYN3AM (A2096)" && green11?.iconVariantKey == "airpods_max:green")
        #expect(unknown0F?.colorName == nil && unknown0F?.modelCode == "A2096")

        let nearbyInfoOnly: [UInt8] = [0x10, 0x05, 0x01, 0x18, 0x00, 0x00, 0x00]
        let nearbyActionOnly: [UInt8] = [0x0F, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00]
        #expect(BluetoothBatteryProvider.extractContinuityProximityPairingFrame(nearbyInfoOnly) == nil)
        #expect(BluetoothBatteryProvider.extractContinuityProximityPairingFrame(nearbyActionOnly) == nil)

        var concat = nearbyInfoOnly + [UInt8](repeating: 0, count: 27)
        concat[7] = 0x07
        concat[8] = 0x19
        concat[9] = 0x01
        concat[10] = 0x0A
        concat[11] = 0x20
        concat[13] = 0x0A
        concat[14] = 0x90
        concat[16] = 0x10 // Live Silver color byte
        let extracted = BluetoothBatteryProvider.extractContinuityProximityPairingFrame(concat)
        #expect(extracted?.count == 27)
        #expect(extracted?[0] == 0x07 && extracted?[1] == 0x19 && extracted?[9] == 0x10)
    }

    @Test("3-pose artwork resolves distinct AirPods Pro 3 assets and falls back for single-3/4 devices")
    func threePoseArtworkResolution() {
        let resolver = DeviceIconResolver()
        let std = resolver.imageURL(for: "airpods_pro_3", pose: .standard)
        let chg = resolver.imageURL(for: "airpods_pro_3", pose: .charging)
        let det = resolver.imageURL(for: "airpods_pro_3", pose: .detail)
        #expect(std?.lastPathComponent == "airpods_pro_3.png")
        #expect(chg?.lastPathComponent == "airpods_pro_3_charging.png")
        #expect(det?.lastPathComponent == "airpods_pro_3_detail.png")
        #expect(std != chg && chg != det && std != det)
        #expect(det.map { FileManager.default.fileExists(atPath: $0.path) } == true)

        let mxChg = resolver.imageURL(for: "mx_master_4", pose: .charging)
        let mxDet = resolver.imageURL(for: "mx_master_4", pose: .detail)
        #expect(mxChg != nil && mxChg == mxDet)
    }

    @Test("AppSettings and TrayIconState handle RetroCells, FluentSpectrum, and ClassicRainbow styles")
    func trayIconStylesNormalizationAndState() throws {
        let legacyJson = Data(#"{"dynamicTrayIconEnabled":true,"themeMode":"Dark"}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJson)
        #expect(decoded.trayIconStyle == AppSettings.trayStyleRetroCells)

        #expect(AppSettings(trayIconStyle: "fluentspectrum").normalized().trayIconStyle == AppSettings.trayStyleFluentSpectrum)
        #expect(AppSettings(trayIconStyle: "CLASSICRAINBOW").normalized().trayIconStyle == AppSettings.trayStyleClassicRainbow)
        #expect(AppSettings(trayIconStyle: "unknown").normalized().trayIconStyle == AppSettings.trayStyleRetroCells)

        let dev = DeviceInfo(id: "mx4", name: "MX Master 4", state: .connected, batteryPercent: 75)
        for style in TrayIconStyleKind.allCases {
            let dark = TrayIconState.compute(devices: [dev], dynamicEnabled: true, style: style, isLightMenuBar: false)
            let light = TrayIconState.compute(devices: [dev], dynamicEnabled: true, style: style, isLightMenuBar: true)
            let staticSt = TrayIconState.compute(devices: [dev], dynamicEnabled: false, style: style, isLightMenuBar: true)
            #expect(dark.style == style && !dark.isLightMenuBar)
            #expect(light.style == style && light.isLightMenuBar)
            #expect(staticSt.isStaticDefault && staticSt.style == style && staticSt.isLightMenuBar)
            #expect(dark != light)
        }
    }

    @Test("Built-in CLI --test-alerts self-test runner passes all checks")
    func alertSelfTestRunnerPasses() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-alert-selftest-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let result = AlertSelfTestRunner.run(outputURL: tmp)
        #expect(result.allPassed, "Self-test failures:\n\(result.report)")
        #expect(result.writtenURL == tmp)
        #expect(FileManager.default.fileExists(atPath: tmp.path))
    }

    @Test("AirPods Max colorway cache grades all 9 finishes and bypasses silver")
    func airPodsMaxColorwayGrading() {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-artwork-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = DeviceArtworkCache(cacheDirectory: tmpDir)
        #expect(cache.ensureAirPodsMaxColorPNG(colorway: "silver", isCharging: false) == nil)
        let spaceGray = cache.ensureAirPodsMaxColorPNG(colorway: "space_gray", isCharging: false)
        let midnight = cache.ensureAirPodsMaxColorPNG(colorway: "midnight", isCharging: true)
        #expect(spaceGray != nil && FileManager.default.fileExists(atPath: spaceGray!.path))
        #expect(midnight != nil && FileManager.default.fileExists(atPath: midnight!.path))

        // Cached hit returns identical file URL
        #expect(cache.ensureAirPodsMaxColorPNG(colorway: "space_gray", isCharging: false) == spaceGray)
    }

    @Test("Logitech HID++ rejects 0x1004 get_capabilities 0x0F (phantom 15%) and prevents late-reply legacy poisoning")
    func logitechRejectsPhantom15AndLegacyPoisoning() {
        // Exact live-captured MX Master 4 `0x1004` func `0x00` (`get_capabilities`) packet: 0x0F = 15%, flags = 0x03
        let getCapabilitiesFrame: [UInt8] = [
            0x11, 0x01, 0x09, 0x0B, 0x0F, 0x03, 0x00,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        ]
        #expect(LogitechHidppProvider.parseUnifiedBattery(getCapabilitiesFrame).percent == nil)

        // Even with func nibble 0x10, multi-bit level mask 0x03 is invalid for `get_status`
        var forgedMultiBit = getCapabilitiesFrame
        forgedMultiBit[3] = 0x1A
        #expect(LogitechHidppProvider.parseUnifiedBattery(forgedMultiBit).percent == nil)

        // Out-of-range percentage & invalid/thermal charging status codes rejected
        let over100: [UInt8] = [0x11, 0x01, 0x09, 0x1A, 0xFF, 0x08, 0x00]
        let thermalErr: [UInt8] = [0x11, 0x01, 0x09, 0x1A, 0x32, 0x04, 0x06]
        #expect(LogitechHidppProvider.parseUnifiedBattery(over100).percent == nil)
        #expect(LogitechHidppProvider.parseUnifiedBattery(thermalErr).percent == nil)

        // Valid live-captured MX Master 4 `0x1004` func `0x10` (`get_status`): 100%, level=0x08 (full), discharging
        let validFull: [UInt8] = [0x11, 0x01, 0x09, 0x1A, 0x64, 0x08, 0x00]
        let parsed = LogitechHidppProvider.parseUnifiedBattery(validFull)
        #expect(parsed.percent == 100 && !parsed.isCharging && !parsed.isFull)

        // End-to-end race: first IRoot.getFeature(0x1004) times out -> must NOT probe 0x1000 or call func 0x00 on 0x09!
        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://bolt_race",
            vendorId: 0x046D,
            productId: 0xC548,
            usagePage: 0xFF00,
            usage: 0x0002,
            usagePairs: [
                HidUsagePair(usagePage: 0xFF00, usage: 0x0001),
                HidUsagePair(usagePage: 0xFF00, usage: 0x0002)
            ],
            inputReportByteLength: 20,
            outputReportByteLength: 20,
            product: "USB Receiver"
        )
        transport.descriptors = [desc]

        var failFirstUnifiedDiscovery = true
        var probedLegacy0x1000 = false
        var calledCapabilitiesFunc0 = false
        var injectSingleDropGlitch = false
        var observedSwIds: [UInt8] = []

        transport.sessionFactory = { d in
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if req[0] == 0x10 && req[1] == 0xFF && req[2] == 0x83 && req[3] == 0xB5 {
                    if req[4] == 0x51 {
                        var r = [UInt8](repeating: 0, count: 20)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x51
                        r[5] = 0x02; r[6] = 0x42; r[7] = 0xB0
                        r[8] = 0x11; r[9] = 0x22; r[10] = 0x33; r[11] = 0x44
                        return [r]
                    }
                    if req[4] == 0x61 && req[5] == 0x01 {
                        var r = [UInt8](repeating: 0, count: 20)
                        let n = Array("MX Master 4".utf8)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x61
                        r[5] = 0x01; r[6] = UInt8(n.count)
                        for (i, b) in n.enumerated() { r[7 + i] = b }
                        return [r]
                    }
                    return [[0x10, 0xFF, 0x8F, 0x83, 0xB5, 0x08, 0x00]]
                }
                if req[0] == 0x11 && req[1] == 0x01 {
                    observedSwIds.append(req[3] & 0x0F)
                    var r = [UInt8](repeating: 0, count: 20)
                    r[0] = 0x11; r[1] = 0x01; r[2] = req[2]; r[3] = req[3]
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x10 {
                        r[4] = 0x04; r[5] = 0x05; r[6] = 0x5A
                        return [r]
                    }
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x00 {
                        let feat = (UInt16(req[4]) << 8) | UInt16(req[5])
                        if feat == 0x0003 { r[4] = 0x03; return [r] }
                        if feat == 0x1004 {
                            if failFirstUnifiedDiscovery {
                                failFirstUnifiedDiscovery = false
                                return [] // Simulate idle sniff timeout
                            }
                            r[4] = 0x09
                            return [r]
                        }
                        if feat == 0x1000 {
                            probedLegacy0x1000 = true
                            r[4] = 0x09 // Late reply would masquerade as legacy index!
                            return [r]
                        }
                    }
                    if req[2] == 0x03 {
                        r[11] = 0xB0; r[12] = 0x42; r[17] = 0x02
                        return [r]
                    }
                    if req[2] == 0x09 {
                        if (req[3] & 0xF0) == 0x00 {
                            calledCapabilitiesFunc0 = true
                            r[4] = 0x0F; r[5] = 0x03; r[6] = 0x00
                            return [r]
                        }
                        if injectSingleDropGlitch {
                            injectSingleDropGlitch = false
                            r[4] = 15; r[5] = 0x02; r[6] = 0x00
                            return [r]
                        }
                        r[4] = 100; r[5] = 0x08; r[6] = 0x00
                        return [r]
                    }
                }
                return []
            }
            return s
        }

        let provider = LogitechHidppProvider(
            transport: transport,
            identityStore: DeviceIdentityStore(persistToDisk: false),
            idleSecondsProvider: { _ in 0 }
        )
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let p1 = provider.pollSync(now: t0)
        #expect(p1.count == 1)
        #expect(p1[0].batteryPercent == nil)
        #expect(!probedLegacy0x1000)
        #expect(!calledCapabilitiesFunc0)

        let p2 = provider.pollSync(now: t0.addingTimeInterval(130))
        #expect(p2.count == 1 && p2[0].batteryPercent == 100)
        #expect(!probedLegacy0x1000 && !calledCapabilitiesFunc0)
        // Rotating swId should emit multiple distinct IDs in 0x09...0x0F
        #expect(Set(observedSwIds).count >= 2)
        #expect(observedSwIds.allSatisfy { (0x09...0x0F).contains($0) })

        // Single-poll sudden drop (>= 25% drop) triggers confirmation read and preserves real 100%
        injectSingleDropGlitch = true
        let p3 = provider.pollSync(now: t0.addingTimeInterval(500))
        #expect(p3.count == 1 && p3[0].batteryPercent == 100)
    }

    @Test("Logitech RF throttling skips I/O when throttled or host-idle, polls charging at 60s, and honors forceRefresh")
    func logitechRfThrottleAndIdleSleepGuard() {
        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://bolt_throttle",
            vendorId: 0x046D,
            productId: 0xC548,
            usagePage: 0xFF00,
            usage: 0x0002,
            usagePairs: [
                HidUsagePair(usagePage: 0xFF00, usage: 0x0001),
                HidUsagePair(usagePage: 0xFF00, usage: 0x0002)
            ],
            inputReportByteLength: 20,
            outputReportByteLength: 20,
            product: "USB Receiver"
        )
        transport.descriptors = [desc]

        var sessionOpens = 0
        var rfBatteryQueries = 0
        var pairingQueries = 0
        var linkCheckQueries = 0
        var namePairingQueries = 0
        var emptySlotPairingQueries = 0
        var currentPct: UInt8 = 80
        var currentStatus: UInt8 = 0x00 // discharging

        transport.sessionFactory = { d in
            sessionOpens += 1
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if req[0] == 0x10 && req[1] == 0xFF && req[2] == 0x83 && req[3] == 0xB5 {
                    pairingQueries += 1
                    if req[4] == 0x51 {
                        linkCheckQueries += 1
                        var r = [UInt8](repeating: 0, count: 20)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x51
                        r[5] = 0x02; r[6] = 0x42; r[7] = 0xB0
                        r[8] = 0x01; r[9] = 0x02; r[10] = 0x03; r[11] = 0x04
                        return [r]
                    }
                    if req[4] == 0x61 && req[5] == 0x01 {
                        namePairingQueries += 1
                        var r = [UInt8](repeating: 0, count: 20)
                        let n = Array("MX Master 4".utf8)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x61
                        r[5] = 0x01; r[6] = UInt8(n.count)
                        for (i, b) in n.enumerated() { r[7 + i] = b }
                        return [r]
                    }
                    emptySlotPairingQueries += 1
                    return [[0x10, 0xFF, 0x8F, 0x83, 0xB5, 0x08, 0x00]]
                }
                if req[0] == 0x11 && req[1] == 0x01 {
                    var r = [UInt8](repeating: 0, count: 20)
                    r[0] = 0x11; r[1] = 0x01; r[2] = req[2]; r[3] = req[3]
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x10 { r[4] = 4; r[5] = 5; r[6] = 0x5A; return [r] }
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x00 {
                        let feat = (UInt16(req[4]) << 8) | UInt16(req[5])
                        r[4] = (feat == 0x0003) ? 0x03 : (feat == 0x1004 ? 0x09 : 0x00)
                        return [r]
                    }
                    if req[2] == 0x03 { r[11] = 0xB0; r[12] = 0x42; r[17] = 0x02; return [r] }
                    if req[2] == 0x09 && (req[3] & 0xF0) == 0x10 {
                        rfBatteryQueries += 1
                        r[4] = currentPct; r[5] = 0x08; r[6] = currentStatus
                        return [r]
                    }
                }
                return []
            }
            return s
        }

        final class IdleBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval = 0
            func set(_ v: TimeInterval) { lock.withLock { value = v } }
            func get() -> TimeInterval { lock.withLock { value } }
        }
        let idleBox = IdleBox()
        let provider = LogitechHidppProvider(
            transport: transport,
            identityStore: DeviceIdentityStore(persistToDisk: false),
            dischargingPollInterval: 300,
            chargingPollInterval: 60,
            pairingRecheckInterval: 600,
            idleSleepThreshold: 90,
            idleSecondsProvider: { _ in idleBox.get() }
        )

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        #expect(provider.pollSync(now: t0).first?.batteryPercent == 80)
        #expect(sessionOpens == 1 && rfBatteryQueries == 1)

        // Within 300s throttle window -> 0 session opens, 0 USB pairing checks, 0 RF queries!
        sessionOpens = 0; rfBatteryQueries = 0; pairingQueries = 0
        linkCheckQueries = 0; namePairingQueries = 0; emptySlotPairingQueries = 0
        let t60 = provider.pollSync(now: t0.addingTimeInterval(60))
        #expect(t60.first?.batteryPercent == 80)
        #expect(sessionOpens == 0 && rfBatteryQueries == 0 && pairingQueries == 0)

        // Past 300s BUT mouse is idle (120s >= 90s) -> 0 RF queries & 0 session opens (let mouse sleep!)
        idleBox.set(120)
        currentPct = 75
        let t350Idle = provider.pollSync(now: t0.addingTimeInterval(350))
        #expect(t350Idle.first?.batteryPercent == 80)
        #expect(sessionOpens == 0 && rfBatteryQueries == 0 && pairingQueries == 0)

        // User moves mouse (idle=1s) -> 1 zero-RF 0x51 link check + 1 fast-path RF read,
        // 0 name re-reads (serial unchanged), and 0 empty-slot 0xB5 checks (still < 600s)
        idleBox.set(1)
        let t355Active = provider.pollSync(now: t0.addingTimeInterval(355))
        #expect(t355Active.first?.batteryPercent == 75)
        #expect(sessionOpens == 1 && rfBatteryQueries == 1)
        #expect(linkCheckQueries == 1 && namePairingQueries == 0 && emptySlotPairingQueries == 0)

        // Manual forceRefresh bypasses both throttle and idle guard immediately
        idleBox.set(500)
        currentPct = 85; currentStatus = 0x01 // now charging
        sessionOpens = 0; rfBatteryQueries = 0
        let forced = provider.pollSync(now: t0.addingTimeInterval(360), forceRefresh: true)
        #expect(forced.first?.batteryPercent == 85 && forced.first?.isCharging == true)
        #expect(rfBatteryQueries == 1)

        // While charging, polls every 60s even when host is idle (so Full Charge Notice stays live)
        currentPct = 90
        rfBatteryQueries = 0
        #expect(provider.pollSync(now: t0.addingTimeInterval(400)).first?.batteryPercent == 85)
        #expect(rfBatteryQueries == 0)
        #expect(provider.pollSync(now: t0.addingTimeInterval(425)).first?.batteryPercent == 90)
        #expect(rfBatteryQueries == 1)
    }

    @Test("Keychron Link retains paired slot cache, throttles 0xA4 RF when idle, handles wake/timeouts, and smooths ADC jitter")
    func keychronSlotCacheThrottleAndSmoothing() {
        // Default Keychron discharging interval is 15 min (900s) to minimize STM32 wakeups
        #expect(KeychronHidProvider.defaultDischargingPollInterval == 900.0)

        // Rolling 3-sample median smoothing removes isolated cold-wake ADC sag while tracking real drops
        #expect(KeychronHidProvider.smoothedBatteryPercent(samples: [61]) == 61)
        #expect(KeychronHidProvider.smoothedBatteryPercent(samples: [61, 61, 57]) == 61)
        #expect(KeychronHidProvider.smoothedBatteryPercent(samples: [61, 57, 57]) == 57)
        #expect(KeychronHidProvider.smoothedBatteryPercent(samples: [75, 74, 72]) == 74)

        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://keychron_d030_cache",
            vendorId: 0x3434,
            productId: 0xD030,
            usagePage: 0xFF60,
            usage: 0x0061,
            inputReportByteLength: 32,
            outputReportByteLength: 32,
            product: "Keychron Link"
        )
        transport.descriptors = [desc]

        var connectedFlag: UInt8 = 0x01
        var rawPct: UInt8 = 61
        var chgFlag: UInt8 = 0x00
        var timeoutA4 = false
        var sessionOpens = 0
        var b2Queries = 0
        var a4Queries = 0

        transport.sessionFactory = { d in
            sessionOpens += 1
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if req[1] == KeychronHidProvider.cmdLinkGetState {
                    b2Queries += 1
                    var r = [UInt8](repeating: 0, count: 33)
                    r[0] = 0x00; r[1] = 0xB2; r[2] = 0x01
                    r[3] = 0x34; r[4] = 0x34; r[5] = 0x10; r[6] = 0x0A; r[7] = connectedFlag
                    return [r]
                }
                if req[1] == KeychronHidProvider.cmdLinkGetFwVersion {
                    var r = [UInt8](repeating: 0, count: 33)
                    r[0] = 0x00; r[1] = 0xB3
                    for (i, b) in Array("d.3.0".utf8).enumerated() { r[2 + i] = b }
                    return [r]
                }
                if req[1] == 0xA4 {
                    a4Queries += 1
                    if timeoutA4 { return [] }
                    var r = [UInt8](repeating: 0, count: 33)
                    r[0] = 0x00; r[1] = 0xA4; r[2] = rawPct; r[3] = 0xE4; r[4] = 0x0E; r[5] = chgFlag
                    return [r]
                }
                return []
            }
            return s
        }

        final class IdleBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval = 0
            func set(_ v: TimeInterval) { lock.withLock { value = v } }
            func get() -> TimeInterval { lock.withLock { value } }
        }
        let idleBox = IdleBox()
        let provider = KeychronHidProvider(
            transport: transport,
            dischargingPollInterval: 300,
            chargingPollInterval: 60,
            idleSleepThreshold: 60,
            idleSecondsProvider: { _ in idleBox.get() }
        )

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let p0 = provider.pollSync(now: t0)
        #expect(p0.first?.batteryPercent == 61)
        // Single open session reused for 0xB2 + 0xB3 + 0xA4!
        #expect(sessionOpens == 1 && b2Queries == 1 && a4Queries == 1)

        // Second poll within 300s retains paired slot 0x0A10 cache even though only receiver 0xD030 is in activePids
        sessionOpens = 0; a4Queries = 0
        rawPct = 57
        let p1 = provider.pollSync(now: t0.addingTimeInterval(5))
        #expect(p1.first?.batteryPercent == 61)
        #expect(sessionOpens == 1 && a4Queries == 0)

        // Past 300s while keyboard is idle (90s >= 60s) -> 0xB2 checks state, 0xA4 is SKIPPED (0 RF wakeups!)
        idleBox.set(90)
        a4Queries = 0
        let p2 = provider.pollSync(now: t0.addingTimeInterval(320))
        #expect(p2.first?.batteryPercent == 61)
        #expect(a4Queries == 0)

        // Keyboard resumes typing (idle=2s); sample #2 = 61, sample #3 = transient 57 sag -> median stays 61!
        idleBox.set(2)
        rawPct = 61
        #expect(provider.pollSync(now: t0.addingTimeInterval(330)).first?.batteryPercent == 61)
        #expect(a4Queries == 1)
        rawPct = 57
        #expect(provider.pollSync(now: t0.addingTimeInterval(640)).first?.batteryPercent == 61)

        // Transient 0xA4 timeout after confirmed support must NOT clear cache or blacklist 0xA4
        timeoutA4 = true
        let pTimeout = provider.pollSync(now: t0.addingTimeInterval(950))
        #expect(pTimeout.first?.batteryPercent == 61)
        timeoutA4 = false

        // Sleep (0xB2 = 0) shows accurate asleep text (NOT "stock QMK omits battery")
        connectedFlag = 0x00
        let pSleep = provider.pollSync(now: t0.addingTimeInterval(960))
        #expect(pSleep.first?.state == .inactive)
        #expect(pSleep.first?.statusDetail?.contains("stock QMK") == false)

        // Wake transition (0 -> 1) queries 0xA4 immediately and resets smoothing window to fresh reading
        connectedFlag = 0x01
        rawPct = 55
        a4Queries = 0
        let pWake = provider.pollSync(now: t0.addingTimeInterval(965))
        #expect(a4Queries == 1)
        #expect(pWake.first?.batteryPercent == 55)

        // Charging state transition resets smoothing window immediately (no lag on plug/unplug) & polls every 60s when idle
        idleBox.set(300)
        chgFlag = 0x01
        rawPct = 94
        let pChg = provider.pollSync(now: t0.addingTimeInterval(970), forceRefresh: true)
        #expect(pChg.first?.batteryPercent == 94 && pChg.first?.isCharging == true)
        chgFlag = 0x00
        rawPct = 82
        a4Queries = 0
        let pUnplug = provider.pollSync(now: t0.addingTimeInterval(1035))
        #expect(a4Queries == 1)
        #expect(pUnplug.first?.batteryPercent == 82 && pUnplug.first?.isCharging == false)

        // Receiver unplugged -> evicts paired slot cache cleanly
        transport.descriptors = []
        #expect(provider.pollSync(now: t0.addingTimeInterval(1040)).isEmpty)
        transport.descriptors = [desc]
        rawPct = 70
        a4Queries = 0
        #expect(provider.pollSync(now: t0.addingTimeInterval(1045)).first?.batteryPercent == 70)
        #expect(a4Queries == 1)
    }

    @Test("DeviceMonitorService pauses periodic polling and notifies providers on screen sleep/lock")
    func monitorPauseAndForceRefresh() async {
        final class TrackingProvider: DeviceProvider, @unchecked Sendable {
            private let lock = NSLock()
            var pollCount = 0
            var forcedCount = 0
            var lastPaused: Bool?

            func pollDevices() async -> [DeviceInfo] {
                await pollDevices(forceRefresh: false)
            }

            func pollDevices(forceRefresh: Bool) async -> [DeviceInfo] {
                lock.withLock {
                    pollCount += 1
                    if forceRefresh { forcedCount += 1 }
                }
                return [DeviceInfo(id: "t:1", name: "MX Master 4", state: .connected, batteryPercent: 80)]
            }

            func setScanningPaused(_ paused: Bool) {
                lock.withLock { lastPaused = paused }
            }
        }

        let provider = TrackingProvider()
        let monitor = DeviceMonitorService(
            providers: [provider],
            historyService: BatteryHistoryService(persistToDisk: false)
        )
        defer { monitor.stop() }

        _ = await monitor.refreshNow()
        #expect(provider.pollCount == 1 && provider.forcedCount == 0)

        monitor.setPaused(true, refreshOnResume: false)
        #expect(monitor.isPaused && provider.lastPaused == true)

        // Regular refresh is skipped while paused
        _ = await monitor.refreshNow()
        #expect(provider.pollCount == 1)

        // Explicit forced refresh still works even if paused
        _ = await monitor.refreshNow(forceProfilerRefresh: true)
        #expect(provider.pollCount == 2 && provider.forcedCount == 1)

        monitor.setPaused(false, refreshOnResume: false)
        #expect(!monitor.isPaused && provider.lastPaused == false)
    }

    @Test("Logi Bolt transient 0xB5 timeout or stale 0x08 never hides slot 1, and active mouse recovers in 30s")
    func logitechBoltTransientTimeoutAndStale0x08NeverHideSlot1() {
        let transport = MockHidTransport()
        let desc = HidDeviceDescriptor(
            devicePath: "iokit://bolt_recovery",
            vendorId: 0x046D,
            productId: 0xC548,
            usagePage: 0xFF00,
            usage: 0x0002,
            usagePairs: [
                HidUsagePair(usagePage: 0xFF00, usage: 0x0001),
                HidUsagePair(usagePage: 0xFF00, usage: 0x0002)
            ],
            inputReportByteLength: 20,
            outputReportByteLength: 20,
            product: "USB Receiver"
        )
        transport.descriptors = [desc]

        var failAllSlot1Initially = true
        var injectOneStale0x08ForSlot1 = false
        var mousePoweredOn = true

        transport.sessionFactory = { d in
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if req[0] == 0x10 && req[1] == 0xFF && req[2] == 0x83 && req[3] == 0xB5 {
                    if req[4] == 0x51 {
                        if failAllSlot1Initially { return [] } // transient startup USB timeout
                        if injectOneStale0x08ForSlot1 {
                            injectOneStale0x08ForSlot1 = false
                            return [[0x10, 0xFF, 0x8F, 0x83, 0xB5, 0x08, 0x00]]
                        }
                        var r = [UInt8](repeating: 0, count: 20)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x51
                        r[5] = mousePoweredOn ? 0x02 : 0x42
                        r[6] = 0x42; r[7] = 0xB0
                        r[8] = 0x11; r[9] = 0x22; r[10] = 0x33; r[11] = 0x44
                        return [r]
                    }
                    if req[4] == 0x61 && req[5] == 0x01 {
                        var r = [UInt8](repeating: 0, count: 20)
                        let n = Array("MX Master 4".utf8)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x61
                        r[5] = 0x01; r[6] = UInt8(n.count)
                        for (i, b) in n.enumerated() { r[7 + i] = b }
                        return [r]
                    }
                    return [[0x10, 0xFF, 0x8F, 0x83, 0xB5, 0x08, 0x00]]
                }
                if req[0] == 0x11 && req[1] == 0x01 {
                    if failAllSlot1Initially || !mousePoweredOn { return [] }
                    var r = [UInt8](repeating: 0, count: 20)
                    r[0] = 0x11; r[1] = 0x01; r[2] = req[2]; r[3] = req[3]
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x10 { r[4] = 4; r[5] = 5; r[6] = 0x5A; return [r] }
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x00 {
                        let feat = (UInt16(req[4]) << 8) | UInt16(req[5])
                        r[4] = (feat == 0x0003) ? 0x03 : (feat == 0x1004 ? 0x09 : 0x00)
                        return [r]
                    }
                    if req[2] == 0x03 { r[11] = 0xB0; r[12] = 0x42; r[17] = 0x02; return [r] }
                    if req[2] == 0x09 && (req[3] & 0xF0) == 0x10 { r[4] = 100; r[5] = 0x08; r[6] = 0x00; return [r] }
                }
                return []
            }
            return s
        }

        final class IdleBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval = 2.0
            func set(_ v: TimeInterval) { lock.withLock { value = v } }
            func get() -> TimeInterval { lock.withLock { value } }
        }
        let idleBox = IdleBox()
        let provider = LogitechHidppProvider(
            transport: transport,
            identityStore: DeviceIdentityStore(persistToDisk: false),
            idleSecondsProvider: { _ in idleBox.get() }
        )

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        // Poll 1: transient startup timeout must NOT blacklist slot 1 for 600s!
        #expect(provider.pollSync(now: t0).isEmpty)

        // Poll 2 (just 5s later) with a single stale 0x08 error frame -> confirmation retry finds MX Master 4!
        failAllSlot1Initially = false
        injectOneStale0x08ForSlot1 = true
        let recovered = provider.pollSync(now: t0.addingTimeInterval(5))
        #expect(recovered.count == 1)
        #expect(recovered[0].name == "MX Master 4" && recovered[0].batteryPercent == 100)

        // Mouse powered off on forced refresh -> reported inactive, then recovers in 30s once moved actively
        mousePoweredOn = false
        let off = provider.pollSync(now: t0.addingTimeInterval(10), forceRefresh: true)
        #expect(off.count == 1 && off[0].state == .inactive)

        mousePoweredOn = true
        // When host is idle (120s >= 90s), do not wake/probe even after 40s
        idleBox.set(120)
        #expect(provider.pollSync(now: t0.addingTimeInterval(50)).first?.state == .inactive)

        // When user actively moves mouse (idle=1s) after 30s offline interval, recovers immediately
        idleBox.set(1)
        let backOnline = provider.pollSync(now: t0.addingTimeInterval(55))
        #expect(backOnline.count == 1 && backOnline[0].state == .connected && backOnline[0].batteryPercent == 100)
    }

    @Test("TrayIconState excludes Mac internal battery from menu bar icon and AppSettings persists the flag")
    func trayIconExcludesMacBatteryWhenEnabled() throws {
        let legacyData = Data(#"{"includeMacBattery":true,"trayIconStyle":"FluentSpectrum"}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: legacyData)
        #expect(legacyDecoded.includeMacBattery == true)
        #expect(legacyDecoded.excludeMacBatteryFromTrayIcon == false)

        let macDocked = DeviceInfo(
            id: "mac:internal_battery",
            name: "MacBook Pro",
            brand: "Apple",
            category: .laptop,
            state: .charging,
            batteryPercent: 100,
            isCharging: true,
            connectionType: .builtIn,
            connectionLabel: "Built-in • AC Power"
        )
        let keyboard = DeviceInfo(
            id: "keychron:0a10",
            name: "Keychron K1 Max",
            brand: "Keychron",
            category: .keyboard,
            state: .connected,
            batteryPercent: 61,
            isCharging: false,
            connectionType: .keychronUltraLink,
            connectionLabel: "Keychron Link Receiver"
        )

        // Included -> docked Mac forces charging bolt
        let withMac = TrayIconState.compute(
            devices: [macDocked, keyboard],
            dynamicEnabled: true,
            style: .fluentSpectrum,
            excludeMacBattery: false
        )
        #expect(withMac.anyCharging == true && withMac.fillBucket == 60 && withMac.style == .fluentSpectrum)

        // Excluded -> wireless devices only, no charging bolt, style preserved
        for style in TrayIconStyleKind.allCases {
            let withoutMac = TrayIconState.compute(
                devices: [macDocked, keyboard],
                dynamicEnabled: true,
                style: style,
                excludeMacBattery: true
            )
            #expect(!withoutMac.isStaticDefault)
            #expect(withoutMac.anyCharging == false)
            #expect(withoutMac.fillBucket == 60)
            #expect(withoutMac.style == style)

            // If only Mac is active while excluded -> clean static icon in selected style without charging bolt
            let macOnly = TrayIconState.compute(
                devices: [macDocked],
                dynamicEnabled: true,
                style: style,
                excludeMacBattery: true
            )
            #expect(macOnly.isStaticDefault && !macOnly.anyCharging && macOnly.style == style)
        }
    }

    @Test("Sleep gaps persist, split discharge segments in O(N+G), and wake coalesces hotplug bursts")
    func sleepGapContinuityAndWakeCoalescing() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-sleep-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let svc = BatteryHistoryService(persistToDisk: true, customFileURL: tmp)
        let t0 = Date(timeIntervalSince1970: 1_760_600_000)
        let dev = DeviceInfo(id: "logi:mx4", name: "MX Master 4", category: .mouse, state: .connected, batteryPercent: 90)

        // Active discharge before sleep: 90% -> 86% over 2 hours (2.0%/hr)
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 90), utcNow: t0)
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 86), utcNow: t0.addingTimeInterval(2 * 3600))

        // 10-hour Mac sleep gap (duplicate suspend/resume calls are idempotent; <30s ignored)
        svc.recordSystemSuspend(utcNow: t0.addingTimeInterval(2.1 * 3600))
        svc.recordSystemSuspend(utcNow: t0.addingTimeInterval(2.5 * 3600)) // keeps earliest
        svc.recordSystemResume(utcNow: t0.addingTimeInterval(12.1 * 3600))
        svc.recordSystemResume(utcNow: t0.addingTimeInterval(12.2 * 3600)) // idempotent duplicate

        // Brief 10s sleep ignored
        svc.recordSystemSuspend(utcNow: t0.addingTimeInterval(12.3 * 3600))
        svc.recordSystemResume(utcNow: t0.addingTimeInterval(12.3 * 3600 + 10))

        // Post-wake immediate reading at same 86% anchors a fresh post-wake sample!
        svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 86), utcNow: t0.addingTimeInterval(12.2 * 3600))
        // Post-wake active discharge: 86% -> 82% over 2 hours (2.0%/hr)
        let insights = svc.recordReading(for: DeviceInfo(id: dev.id, name: dev.name, state: .connected, batteryPercent: 82), utcNow: t0.addingTimeInterval(14.2 * 3600))
        svc.flush()

        // Without sleep-gap splitting, 8% drop over 14.2h would look like ~0.56%/hr; with sleep gap split it stays ~2.0%/hr!
        #expect(insights.drainPercentPerHour != nil)
        #expect(abs((insights.drainPercentPerHour ?? 0) - 2.0) < 0.15)

        // Reload from disk and verify sleep gap persisted cleanly
        let reloaded = BatteryHistoryService(persistToDisk: true, customFileURL: tmp)
        let gaps = reloaded.getSleepGaps(utcNow: t0.addingTimeInterval(14.5 * 3600))
        #expect(gaps.count == 1)
        #expect(abs(gaps[0].duration - 10 * 3600) < 1.0)
        #expect(reloaded.getSamples(for: dev, range: .hours24, utcNow: t0.addingTimeInterval(14.5 * 3600)).count == 4)

        // Verify DeviceMonitorService coalesces duplicate wake + hotplug bursts into a SINGLE scan
        final class CountingProvider: DeviceProvider, @unchecked Sendable {
            private let lock = NSLock()
            private var _count = 0
            var count: Int { lock.withLock { _count } }
            func pollDevices() async -> [DeviceInfo] {
                lock.withLock { _count += 1 }
                return [DeviceInfo(id: "logi:mx4", name: "MX Master 4", state: .connected, batteryPercent: 80)]
            }
        }

        let counter = CountingProvider()
        let monitor = DeviceMonitorService(
            providers: [counter],
            historyService: BatteryHistoryService(persistToDisk: false),
            wakeRefreshDelay: 0.08
        )
        defer { monitor.stop() }

        monitor.notifySystemSuspend(nowUtc: t0)
        #expect(monitor.isSuspended)
        monitor.notifySystemResume(nowUtc: t0.addingTimeInterval(600))
        monitor.notifySystemResume(nowUtc: t0.addingTimeInterval(601)) // duplicate wake
        monitor.notifyHardwareChanged() // absorbed USB/BT hotplug burst
        monitor.notifyHardwareChanged()

        try await Task.sleep(for: .milliseconds(250))
        #expect(!monitor.isSuspended)
        #expect(counter.count == 1, "Expected 1 coalesced wake scan, got \(counter.count)")
    }

    @Test("Custom device aliases normalize, persist, keep hardware canonical key, and show in tray tooltip")
    func customDeviceAliasesNormalizationAndPropagation() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-alias-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        #expect(AppSettings.normalizeAlias("   ") == nil)
        #expect(AppSettings.normalizeAlias("  Desk\t\n  Mouse  ") == "Desk Mouse")
        let overLong = String(repeating: "A", count: 60)
        #expect(AppSettings.normalizeAlias(overLong)?.count == AppSettings.maxDeviceAliasLength)

        var settings = AppSettings.createDefaults()
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: DeviceInfo(id: "logi:mx4", name: "MX Master 4"))
        let aliasChanged = settings.setDeviceAlias("  Work   Mouse  ", for: key)
        #expect(aliasChanged)
        #expect(settings.getDeviceAlias(for: key.uppercased()) == "Work Mouse")

        let svc = SettingsService(customFileURL: tmp)
        #expect(svc.save(settings))
        let loaded = svc.load()
        #expect(loaded.getDeviceAlias(for: key) == "Work Mouse")

        // Alias equal to hardware name is ignored cleanly
        let sameNameDev = DeviceInfo(id: "logi:mx4", name: "MX Master 4", customAlias: "MX Master 4", state: .connected, batteryPercent: 75)
        #expect(!sameNameDev.hasCustomAlias && sameNameDev.displayName == "MX Master 4")

        // Live monitor propagation without altering hardwareName or canonical key
        let provider = SimulatedDeviceProvider()
        provider.set([DeviceInfo(id: "logi:mx4", name: "MX Master 4", brand: "Logitech", category: .mouse, state: .connected, batteryPercent: 72)])
        let monitor = DeviceMonitorService(
            providers: [provider],
            historyService: BatteryHistoryService(persistToDisk: false)
        )
        defer { monitor.stop() }

        _ = await monitor.refreshNow()
        monitor.applyCustomAliases([key: "Office Mouse"])
        let updated = monitor.devices
        #expect(updated.count == 1)
        #expect(updated[0].displayName == "Office Mouse")
        #expect(updated[0].hardwareName == "MX Master 4")
        #expect(DeviceKeyNormalizer.canonicalDeviceKey(for: updated[0]) == key)
        #expect(TrayIconState.formatTooltip(devices: updated) == "Office Mouse: 72%")

        // Long custom alias truncates cleanly at 13 chars + ellipsis in compact menu bar tooltip
        monitor.applyCustomAliases([key: "Super Long Custom Mouse Alias"])
        #expect(TrayIconState.formatTooltip(devices: monitor.devices) == "Super Long Cu…: 72%")
    }

    @Test("Show Recently Inactive hydrates 7-day snapshots + legacy history while keeping alerts & tray active-only")
    func recentlyInactiveSevenDayHydrationAndGuardrails() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-recent-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let now = Date(timeIntervalSince1970: 1_761_000_000)
        let hist = BatteryHistoryService(persistToDisk: true, customFileURL: tmp)

        // Device seen 2 days ago (within 7-day window) with low 5% battery
        let recentAirPods = DeviceInfo(
            id: "bt:airpods_pro",
            name: "AirPods Pro 3",
            brand: "Apple",
            category: .headphones,
            state: .connected,
            batteryPercent: 5,
            leftBatteryPercent: 5,
            rightBatteryPercent: 10,
            caseBatteryPercent: 60,
            connectionType: .bluetooth,
            connectionLabel: "Bluetooth",
            iconKey: "airpods_pro_3",
            sortPriority: 42
        )
        hist.recordReading(for: recentAirPods, utcNow: now.addingTimeInterval(-2 * 86400))

        // Ancient device seen 10 days ago (outside 7-day window)
        let oldMouse = DeviceInfo(
            id: "bt:old_mouse",
            name: "Old Travel Mouse",
            brand: "Logitech",
            category: .mouse,
            state: .connected,
            batteryPercent: 40,
            connectionType: .bluetooth,
            connectionLabel: "Bluetooth"
        )
        hist.recordReading(for: oldMouse, utcNow: now.addingTimeInterval(-10 * 86400))
        hist.flush()

        // Fresh monitor restart with no live AirPods present (reloads snapshots from disk)
        let reloadedHist = BatteryHistoryService(persistToDisk: true, customFileURL: tmp)
        let provider = SimulatedDeviceProvider()
        let activeMx4 = DeviceInfo(id: "logi:mx4", name: "MX Master 4", brand: "Logitech", category: .mouse, state: .connected, batteryPercent: 85)
        provider.set([activeMx4])

        let monitor = DeviceMonitorService(
            providers: [provider],
            hideInactiveDevices: true,
            historyService: reloadedHist,
            showRecentlyInactiveDevices: false
        )
        defer { monitor.stop() }

        let offVisible = await monitor.refreshNow(nowUtc: now)
        #expect(offVisible.count == 1 && offVisible[0].name == "MX Master 4")

        // Enabling Show Recently Inactive immediately hydrates 2-day-old AirPods without hardware I/O and excludes 10-day-old mouse
        monitor.setShowRecentlyInactiveDevices(true, nowUtc: now)
        let onVisible = monitor.devices
        #expect(onVisible.count == 2)
        #expect(onVisible[0].name == "MX Master 4" && onVisible[0].isConnectedOrCharging)
        let hydrated = onVisible[1]
        #expect(hydrated.name == "AirPods Pro 3")
        #expect(hydrated.isInactive)
        #expect(hydrated.batteryPercent == 5)
        #expect(hydrated.leftBatteryPercent == 5 && hydrated.rightBatteryPercent == 10 && hydrated.caseBatteryPercent == 60)
        #expect(hydrated.lastSeenText == "Last seen 2 days ago")
        #expect(hydrated.chargeLevelCaptionText == "Last Known Charge")
        #expect(!hydrated.isChargingState && !hydrated.isLowBattery() && !hydrated.isCriticalBattery())

        // Strict guardrails: 5% inactive device NEVER triggers low-battery alert or lowers tray icon!
        let alertSvc = LowBatteryAlertService()
        #expect(alertSvc.evaluate(devices: onVisible, utcNow: now).isEmpty)

        let tray = TrayIconState.compute(devices: onVisible, dynamicEnabled: true)
        #expect(tray.tier == .normal && tray.fillBucket == 85 && !tray.anyCharging)
        #expect(TrayIconState.formatTooltip(devices: onVisible) == "MX4: 85%")

        // Legacy v1 history file (samples only, no `snapshots` object) synthesizes known devices
        let legacyTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-legacy-v1-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: legacyTmp) }
        let iso = ISO8601DateFormatter().string(from: now.addingTimeInterval(-3600))
        let legacyJson = #"{"version":1,"devices":{"keychron_k1_max":[{"t":"\#(iso)","p":64,"c":false}]}}"#
        try legacyJson.write(to: legacyTmp, atomically: true, encoding: .utf8)
        let legacySvc = BatteryHistoryService(persistToDisk: true, customFileURL: legacyTmp)
        let synth = legacySvc.tryGetRecentSnapshot(canonicalKey: "keychron_k1_max", maxAge: 7 * 86400, utcNow: now)
        #expect(synth?.name == "Keychron K1 Max" && synth?.batteryPercent == 64)
    }

    @Test("MonochromeCells style and InlineBatteryStrip settings normalize and decode legacy JSON safely")
    func monochromeCellsAndInlineStripSettings() throws {
        // Legacy settings JSON without v1.4/v1.5 keys decodes with safe defaults
        let legacyData = Data(#"{"trayIconStyle":"monochromecells"}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyData)
        #expect(decoded.trayIconStyle == AppSettings.trayStyleMonochromeCells)
        #expect(decoded.showRecentlyInactiveDevices == false)
        #expect(decoded.customDeviceAliases.isEmpty)
        #expect(decoded.inlineBatteryStripEnabled == false)
        #expect(decoded.inlineStripClickAction == AppSettings.stripClickToggleFlyout)
        #expect(decoded.inlineStripAutoHideInFullscreen == true)
        #expect(decoded.inlineStripRightOffsetDip == nil)

        var s = AppSettings(
            trayIconStyle: "MONOCHROMECELLS",
            inlineBatteryStripEnabled: true,
            inlineStripClickAction: "opendashboard",
            inlineStripRightOffsetDip: -50
        )
        s.normalize()
        #expect(s.trayIconStyle == AppSettings.trayStyleMonochromeCells)
        #expect(s.inlineStripClickAction == AppSettings.stripClickOpenDashboard)
        #expect(s.inlineStripRightOffsetDip == nil)

        s.inlineStripRightOffsetDip = 240.5
        s.normalize()
        #expect(s.inlineStripRightOffsetDip == 240.5)

        let dev = DeviceInfo(id: "mx4", name: "MX Master 4", state: .connected, batteryPercent: 75)
        let monoDark = TrayIconState.compute(devices: [dev], dynamicEnabled: true, style: .monochromeCells, isLightMenuBar: false)
        let monoLight = TrayIconState.compute(devices: [dev], dynamicEnabled: true, style: .monochromeCells, isLightMenuBar: true)
        #expect(monoDark.style == .monochromeCells && monoLight.style == .monochromeCells && monoDark != monoLight)
    }

    @Test("SettingsService saveAsync coalesces latest-wins writes off-thread and flushes on load/save")
    func settingsServiceAsyncLatestWinsAndFlush() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-settings-async-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let svc = SettingsService(customFileURL: tmp)
        for pct in 15...35 {
            var s = AppSettings.createDefaults()
            s.gentleThresholdPercent = pct
            s.trayIconStyle = AppSettings.trayStyleMonochromeCells
            svc.saveAsync(s)
        }

        // load() flushes queued background saves so the final latest-wins mutation is always observed
        let loaded = svc.load()
        #expect(loaded.gentleThresholdPercent == 35)
        #expect(loaded.trayIconStyle == AppSettings.trayStyleMonochromeCells)

        // Synchronous save() after saveAsync() flushes first and commits the synchronous value
        var asyncPending = AppSettings.createDefaults()
        asyncPending.gentleThresholdPercent = 20
        svc.saveAsync(asyncPending)

        var syncFinal = AppSettings.createDefaults()
        syncFinal.gentleThresholdPercent = 28
        #expect(svc.save(syncFinal))
        #expect(svc.load().gentleThresholdPercent == 28)
    }

    @Test("DeviceMonitorService keeps wakeRefreshPending active across wake scan to absorb trailing hotplug storms")
    func wakeRefreshAbsorbsTrailingHotplugStormDuringExecution() async throws {
        final class SlowCountingProvider: DeviceProvider, @unchecked Sendable {
            let providerName = "SlowWakeTest"
            private let lock = NSLock()
            private var count = 0

            var pollCount: Int {
                lock.withLock { count }
            }

            func pollDevices() async -> [DeviceInfo] {
                lock.withLock { count += 1 }
                try? await Task.sleep(for: .milliseconds(200))
                return [
                    DeviceInfo(id: "wake:mx4", name: "MX Master 4", brand: "Logitech", category: .mouse, state: .connected, batteryPercent: 80)
                ]
            }
        }

        let provider = SlowCountingProvider()
        let monitor = DeviceMonitorService(
            providers: [provider],
            hideInactiveDevices: true,
            historyService: BatteryHistoryService(persistToDisk: false),
            wakeRefreshDelay: 0.05
        )
        defer { monitor.stop() }

        let now = Date()
        monitor.notifySystemSuspend(nowUtc: now)
        monitor.notifySystemResume(nowUtc: now.addingTimeInterval(10))

        // Wait (without blocking the cooperative thread pool) until the coalesced wake scan enters pollDevices()
        let deadline = Date().addingTimeInterval(2.0)
        while provider.pollCount == 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(provider.pollCount == 1)

        // Fire trailing USB/BT hotplug storms while the wake scan is still in flight
        monitor.notifyHardwareChanged()
        monitor.notifyHardwareChanged()
        monitor.notifyHardwareChanged()

        // Wait well past both the 200ms poll duration and the 700ms hotplug debounce
        try await Task.sleep(for: .milliseconds(1050))
        #expect(provider.pollCount == 1)
    }

    @Test("DeviceTelemetryPolicy enforces bounded contention/sleep backoffs, wake reset, and attach-scoped negative cache")
    func deviceTelemetryPolicyBackoffAndNegativeCache() {
        let policy = DeviceTelemetryPolicy(providerName: "TestProvider")
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        // Initial poll allowed
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t0))

        // Discharging success enforces 180s cooldown
        policy.recordOutcome(lifecycleKey: "dev:1", targetKey: "dev:1:power", nowUtc: t0, outcome: .success, isCharging: false)
        #expect(!policy.canPollActive(targetKey: "dev:1:power", nowUtc: t0.addingTimeInterval(60)))
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t0.addingTimeInterval(180)))

        // Force bypass still honors 10s anti-spam floor
        #expect(!policy.canPollActive(targetKey: "dev:1:power", nowUtc: t0.addingTimeInterval(5), forceBypassCooldown: true))
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t0.addingTimeInterval(10), forceBypassCooldown: true))

        // Bounded contention backoff: 15s -> 30s -> 60s cap
        let t1 = t0.addingTimeInterval(200)
        policy.recordOutcome(lifecycleKey: "dev:1", targetKey: "dev:1:power", nowUtc: t1, outcome: .busyContention)
        #expect(!policy.canPollActive(targetKey: "dev:1:power", nowUtc: t1.addingTimeInterval(14)))
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t1.addingTimeInterval(15)))

        let t2 = t1.addingTimeInterval(15)
        policy.recordOutcome(lifecycleKey: "dev:1", targetKey: "dev:1:power", nowUtc: t2, outcome: .busyContention)
        #expect(!policy.canPollActive(targetKey: "dev:1:power", nowUtc: t2.addingTimeInterval(29)))
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t2.addingTimeInterval(30)))

        // Bounded sleep backoff: 60s -> 120s -> 240s -> 300s cap
        let t3 = t2.addingTimeInterval(40)
        policy.recordOutcome(lifecycleKey: "dev:1", targetKey: "dev:1:power", nowUtc: t3, outcome: .asleepOrUnreachable)
        #expect(!policy.canPollActive(targetKey: "dev:1:power", nowUtc: t3.addingTimeInterval(59)))
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t3.addingTimeInterval(60)))

        // Negative capability cache persists across wake backoff reset, clears only on lifecycle eviction
        policy.markCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4")
        #expect(policy.isCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4"))

        policy.resetBackoffs(nowUtc: t3.addingTimeInterval(15))
        #expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: t3.addingTimeInterval(15)))
        #expect(policy.isCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4"))

        policy.evictMissingLifecycles(activeLifecycleKeys: [])
        #expect(!policy.isCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4"))

        policy.recordPassiveRead(count: 2)
        policy.recordActiveWrite(endpointTag: "hidpp_rf", count: 3)
        policy.recordTimeout()
        let snap = policy.getSnapshot()
        #expect(snap.activeWrites == 3)
        #expect(snap.passiveReads == 2)
        #expect(snap.contentionYields == 2)
        #expect(snap.sleepBackoffs == 1)
        #expect(snap.negativeCacheSkips == 2)
        #expect(snap.timeouts == 1)
        #expect(snap.formatDiagnosticLine().contains("TestProvider: activeWrites=3 (endpoints: hidpp_rf=3)"))
    }

    @Test("Passive Apple Continuity BLE hook fires on state transitions, rate-limits bursts, and preserves provider backoffs")
    func passiveAppleBleHookAndBackoffPreservation() async throws {
        let bt = BluetoothBatteryProvider(enableBleScanner: false)
        defer { bt.stop() }

        let base = Date(timeIntervalSince1970: 1_765_010_000)
        let discharging = BluetoothBatteryProvider.ParsedAppleAudioPayload(batteryPercent: 80, isCharging: false, colorCode: 0x06)
        let charging = BluetoothBatteryProvider.ParsedAppleAudioPayload(batteryPercent: 80, isCharging: true, colorCode: 0x06)

        // First-seen fires
        #expect(bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: discharging, rssi: -45, rawHex: "00", nowUtc: base))
        // Steady-state duplicate does NOT fire
        #expect(!bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: discharging, rssi: -46, rawHex: "00", nowUtc: base.addingTimeInterval(5)))
        // Real charging transition outside 2s cooldown fires
        #expect(bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: charging, rssi: -45, rawHex: "01", nowUtc: base.addingTimeInterval(10)))
        // Rapid burst within 2s cooldown is suppressed
        #expect(!bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: discharging, rssi: -45, rawHex: "00", nowUtc: base.addingTimeInterval(11)))

        final class BackoffTrackingProvider: DeviceProvider, HardwareTelemetryProvider, @unchecked Sendable {
            private let lock = NSLock()
            private var _wakeCount = 0
            private var _forceRefreshCount = 0
            private var _pollCount = 0

            var wakeCount: Int { lock.withLock { _wakeCount } }
            var forceRefreshCount: Int { lock.withLock { _forceRefreshCount } }
            var pollCount: Int { lock.withLock { _pollCount } }

            func pollDevices() async -> [DeviceInfo] { await pollDevices(forceRefresh: false) }
            func pollDevices(forceRefresh: Bool) async -> [DeviceInfo] {
                lock.withLock {
                    _pollCount += 1
                    if forceRefresh { _forceRefreshCount += 1 }
                }
                return []
            }
            func getIoTelemetrySnapshot() -> ProviderIoSnapshot {
                ProviderIoSnapshot(providerName: "BackoffTracker", activeWrites: 0, passiveReads: 1, cooldownSkips: 0, negativeCacheSkips: 0, contentionYields: 0, sleepBackoffs: 0, timeouts: 0, writesByEndpoint: [:])
            }
            func notifyWakeOrHotPlug(nowUtc: Date) {
                lock.withLock { _wakeCount += 1 }
            }
        }

        let tracker = BackoffTrackingProvider()
        let monitor = DeviceMonitorService(
            providers: [bt, tracker],
            hideInactiveDevices: true,
            historyService: BatteryHistoryService(persistToDisk: false)
        )
        defer { monitor.stop() }

        // Passive BLE transition schedules a non-forced refresh and does NOT reset provider backoffs
        monitor.notifyPassiveTelemetryChanged()
        try await Task.sleep(for: .milliseconds(900))
        #expect(tracker.pollCount >= 1)
        #expect(tracker.forceRefreshCount == 0)
        #expect(tracker.wakeCount == 0)
        #expect(monitor.getHardwareIoTelemetrySnapshots().count == 2)
    }

    @Test("KeychronHidProvider skips 0xFF60 Raw HID for known stock ZMK Q11 Ultra 8K PIDs and reports Principle 0 telemetry")
    func keychronKnownUnsupportedZmkNegativeCache() {
        let ffc1Desc = HidDeviceDescriptor(
            devicePath: "iokit:3434:d028:ffc1",
            vendorId: 0x3434,
            productId: 0xD028,
            usagePage: 0xFFC1,
            usage: 0x0001,
            inputReportByteLength: 64,
            outputReportByteLength: 64,
            featureReportByteLength: 0,
            product: "Keychron Ultra-Link 8K"
        )
        let rawDesc = HidDeviceDescriptor(
            devicePath: "iokit:3434:d028:ff60",
            vendorId: 0x3434,
            productId: 0xD028,
            usagePage: 0xFF60,
            usage: 0x0061,
            inputReportByteLength: 32,
            outputReportByteLength: 32,
            featureReportByteLength: 0,
            product: "Keychron Ultra-Link 8K"
        )

        // Paired Q11 Ultra 8K (PID 0x12B0) connected on Ultra-Link 8K
        var slotsResp = [UInt8](repeating: 0, count: 64)
        slotsResp[0] = 0xB6
        slotsResp[1] = 0x03
        slotsResp[3] = 0x34; slotsResp[4] = 0x34 // VID 0x3434
        slotsResp[5] = 0xB0; slotsResp[6] = 0x12 // PID 0x12B0 (Q11 Ultra 8K)
        slotsResp[7] = 1                         // Connected

        let ffc1Session = MockHidSession(descriptor: ffc1Desc)
        ffc1Session.outputHandler = { req in
            req.count >= 2 && req[0] == 0xB5 && req[1] == 0x03 ? [slotsResp] : []
        }
        let rawSession = MockHidSession(descriptor: rawDesc)
        rawSession.outputHandler = { _ in [] }

        let transport = MockHidTransport()
        transport.descriptors = [ffc1Desc, rawDesc]
        transport.sessionFactory = { desc in
            if desc.devicePath == ffc1Desc.devicePath { return ffc1Session }
            if desc.devicePath == rawDesc.devicePath { return rawSession }
            return nil
        }

        let provider = KeychronHidProvider(transport: transport, idleSecondsProvider: { _ in 0 })
        let devices = provider.pollSync(now: Date(), forceRefresh: true)
        #expect(devices.count == 1)
        #expect(devices[0].name == "Keychron Q11 Ultra 8K")
        #expect(rawSession.writtenOutputs.isEmpty)

        let snap = provider.getIoTelemetrySnapshot()
        #expect(snap.passiveReads == 1)
        #expect(snap.negativeCacheSkips >= 1)
        #expect(snap.writesByEndpoint["rawhid_0xa4"] == nil)
    }

    @Test("Logi Bolt 0xB5 link-presence gate, dual-slot + BT dedup, 1-poll wake recovery & contention resilience")
    func logitechBoltWakeRecoveryDedupAndContentionResilience() async {
        // Verify parseBoltPairingInfoResponse bit 6 (LINK_NOT_ESTABLISHED) and isHidppPingAlive semantics
        var onlineFrame = [UInt8](repeating: 0, count: 20)
        onlineFrame[5] = 0x02; onlineFrame[6] = 0x42; onlineFrame[7] = 0xB0
        onlineFrame[8] = 0x11; onlineFrame[9] = 0x22; onlineFrame[10] = 0x33; onlineFrame[11] = 0x44
        let parsedOnline = LogitechHidppProvider.parseBoltPairingInfoResponse(onlineFrame)
        #expect(parsedOnline?.isLinkOnline == true && parsedOnline?.wpid == 0xB042 && parsedOnline?.signature == "B042:11223344")

        var offlineFrame = onlineFrame
        offlineFrame[5] = 0x42
        let parsedOffline = LogitechHidppProvider.parseBoltPairingInfoResponse(offlineFrame)
        #expect(parsedOffline?.isLinkOnline == false && parsedOffline?.signature == "B042:11223344")

        // 20-byte HID++ 2.0 peripheral error (0x11 <slot> 0xFF) proves device is awake; 7-byte 0x8F is receiver unreachable
        #expect(LogitechHidppProvider.isHidppPingAlive([0x11, 0x01, 0xFF, 0x00, 0x1A, 0x08], devIdx: 0x01))
        #expect(!LogitechHidppProvider.isHidppPingAlive([0x10, 0x01, 0x8F, 0x00, 0x1A, 0x04, 0x00], devIdx: 0x01))
        #expect(!LogitechHidppProvider.isHidppPingAlive(nil, devIdx: 0x01))

        final class SimState: @unchecked Sendable {
            private let lock = NSLock()
            var now = Date(timeIntervalSince1970: 1_765_890_000)
            var slot1LinkOnline = true
            var slot1RfReachable = true
            var slot1Battery: UInt8 = 65
            var slot1NameQueries = 0
            var slot2NameQueries = 0
            var slot1RfProbes = 0
            var otherSlotRfProbes = 0
            var failSlot1NameOnce = true

            func withState<T>(_ body: (SimState) -> T) -> T {
                lock.withLock { body(self) }
            }
        }
        let state = SimState()

        let transport = MockHidTransport()
        transport.descriptors = [
            HidDeviceDescriptor(
                devicePath: "iokit://bolt_gate22",
                vendorId: 0x046D,
                productId: 0xC548,
                usagePage: 0xFF00,
                usage: 0x0002,
                usagePairs: [
                    HidUsagePair(usagePage: 0xFF00, usage: 0x0001),
                    HidUsagePair(usagePage: 0xFF00, usage: 0x0002)
                ],
                inputReportByteLength: 20,
                outputReportByteLength: 20,
                product: "USB Receiver"
            )
        ]

        transport.sessionFactory = { d in
            let s = MockHidSession(descriptor: d)
            s.outputHandler = { req in
                if req[0] == 0x10 && req[1] == 0xFF && req[2] == 0x83 && req[3] == 0xB5 {
                    let sub = req[4]
                    if sub == 0x51 {
                        var r = [UInt8](repeating: 0, count: 20)
                        let online = state.withState { $0.slot1LinkOnline }
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x51
                        r[5] = online ? 0x02 : 0x42
                        r[6] = 0x42; r[7] = 0xB0
                        r[8] = 0x11; r[9] = 0x22; r[10] = 0x33; r[11] = 0x44
                        return [r]
                    }
                    if sub == 0x61 && req[5] == 0x01 {
                        let shouldFail = state.withState { st -> Bool in
                            st.slot1NameQueries += 1
                            if st.failSlot1NameOnce {
                                st.failSlot1NameOnce = false
                                return true
                            }
                            return false
                        }
                        if shouldFail { return [] }
                        var r = [UInt8](repeating: 0, count: 20)
                        let n = Array("MX Master 4".utf8)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x61
                        r[5] = 0x01; r[6] = UInt8(n.count)
                        for (i, b) in n.enumerated() { r[7 + i] = b }
                        return [r]
                    }
                    if sub == 0x52 {
                        // Stale duplicate pairing of the exact same serial, link DOWN (0x42)
                        var r = [UInt8](repeating: 0, count: 20)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x52
                        r[5] = 0x42
                        r[6] = 0x42; r[7] = 0xB0
                        r[8] = 0x11; r[9] = 0x22; r[10] = 0x33; r[11] = 0x44
                        return [r]
                    }
                    if sub == 0x62 && req[5] == 0x01 {
                        state.withState { $0.slot2NameQueries += 1 }
                        var r = [UInt8](repeating: 0, count: 20)
                        let n = Array("MX Master 4".utf8)
                        r[0] = 0x11; r[1] = 0xFF; r[2] = 0x83; r[3] = 0xB5; r[4] = 0x62
                        r[5] = 0x01; r[6] = UInt8(n.count)
                        for (i, b) in n.enumerated() { r[7 + i] = b }
                        return [r]
                    }
                    return [[0x10, 0xFF, 0x8F, 0x83, 0xB5, 0x08, 0x00]]
                }
                if req[0] == 0x11 {
                    let slot = req[1]
                    if slot != 0x01 {
                        state.withState { $0.otherSlotRfProbes += 1 }
                        return []
                    }
                    let isPing = req[2] == 0x00 && (req[3] & 0xF0) == 0x10
                    let isBattery = req[2] == 0x09 && (req[3] & 0xF0) == 0x10
                    let (reachable, pct) = state.withState { st -> (Bool, UInt8) in
                        if isBattery || (isPing && !st.slot1RfReachable) {
                            st.slot1RfProbes += 1
                        }
                        return (st.slot1RfReachable, st.slot1Battery)
                    }
                    if !reachable { return [] }
                    var r = [UInt8](repeating: 0, count: 20)
                    r[0] = 0x11; r[1] = 0x01; r[2] = req[2]; r[3] = req[3]
                    if isPing { r[4] = 0x04; r[5] = 0x05; r[6] = 0x5A; return [r] }
                    if req[2] == 0x00 && (req[3] & 0xF0) == 0x00 {
                        let feat = (UInt16(req[4]) << 8) | UInt16(req[5])
                        r[4] = (feat == 0x0003) ? 0x03 : (feat == 0x1004 ? 0x09 : 0x00)
                        return [r]
                    }
                    if req[2] == 0x03 { r[11] = 0xB0; r[12] = 0x42; r[17] = 0x02; return [r] }
                    if isBattery { r[4] = pct; r[5] = 0x04; r[6] = 0x00; return [r] }
                }
                return []
            }
            return s
        }

        let btFallback = SimulatedDeviceProvider()
        btFallback.set([
            DeviceInfo(
                id: "ble:mx_master_4_bt",
                name: "MX Master 4",
                brand: "Logitech",
                category: .mouse,
                state: .inactive,
                batteryPercent: nil,
                connectionType: .bluetooth,
                connectionLabel: "Bluetooth",
                iconKey: "mx_master_4",
                sortPriority: 55
            )
        ])

        let logi = LogitechHidppProvider(
            transport: transport,
            identityStore: DeviceIdentityStore(persistToDisk: false),
            idleSecondsProvider: { _ in 0 },
            nowProvider: { state.withState { $0.now } }
        )
        let monitor = DeviceMonitorService(
            providers: [logi, btFallback],
            activeToInactiveGracePeriod: 180,
            hideInactiveDevices: true,
            historyService: BatteryHistoryService(persistToDisk: false)
        )
        defer { monitor.stop() }

        // Phase 1: 6 x 5s active polls -> Slot 1 resolves "MX Master 4" via PID 0xB042 catalog fallback
        // despite transient 0x61 failure, deduplicates offline Slot 2 + inactive BT, and sends 0 RF to slots 2..6.
        for _ in 0..<6 {
            let now = state.withState { $0.now }
            let devs = await monitor.refreshNow(nowUtc: now)
            #expect(devs.count == 1)
            #expect(devs[0].name == "MX Master 4")
            #expect(devs[0].state == .connected)
            #expect(devs[0].connectionType == .logiBolt)
            #expect(devs[0].batteryPercent == 65)
            state.withState { $0.now = $0.now.addingTimeInterval(5) }
        }
        #expect(state.withState { $0.slot1RfProbes == 1 })
        #expect(state.withState { $0.otherSlotRfProbes == 0 })
        #expect(state.withState { $0.slot2NameQueries == 1 })

        // Phase 2: Mouse sleeps for 12 min (Slot 1 flips 0xB5 link bit to 0x42) -> 0 RF pings, settles hidden!
        state.withState {
            $0.slot1RfProbes = 0
            $0.otherSlotRfProbes = 0
            $0.slot1LinkOnline = false
            $0.slot1RfReachable = false
        }
        for _ in 0..<24 {
            let now = state.withState { st -> Date in
                st.now = st.now.addingTimeInterval(30)
                return st.now
            }
            _ = await monitor.refreshNow(nowUtc: now)
        }
        #expect(state.withState { $0.slot1RfProbes == 0 && $0.otherSlotRfProbes == 0 })
        #expect(monitor.devices.isEmpty)
        // Name 0x60+slot was never re-read once serial was resolved
        #expect(state.withState { $0.slot1NameQueries == 1 && $0.slot2NameQueries == 1 })

        // Phase 3: Mouse wakes -> Slot 1 flips 0xB5 link bit to 0x02 (no hotplug/resume!) -> 1-poll recovery!
        let wakeNow = state.withState { st -> Date in
            st.slot1LinkOnline = true
            st.slot1RfReachable = true
            st.slot1Battery = 64
            st.slot1RfProbes = 0
            st.now = st.now.addingTimeInterval(30)
            return st.now
        }
        let woke = await monitor.refreshNow(nowUtc: wakeNow)
        #expect(woke.count == 1 && woke[0].state == .connected && woke[0].batteryPercent == 64)

        // Phase 4: Advance past 300s discharging interval, fail all RF probes for 10 min while 0xB5 link stays online
        state.withState {
            $0.now = $0.now.addingTimeInterval(305)
            $0.slot1RfReachable = false
            $0.slot1RfProbes = 0
        }
        for _ in 0..<20 {
            let now = state.withState { $0.now }
            let devs = await monitor.refreshNow(nowUtc: now)
            #expect(devs.count == 1 && devs[0].state == .connected && devs[0].batteryPercent == 64)
            state.withState { $0.now = $0.now.addingTimeInterval(30) }
        }
        let snap = logi.getIoTelemetrySnapshot()
        #expect(snap.contentionYields > 0 && snap.contentionYields <= 13)
        #expect(snap.sleepBackoffs == 0)

        // Contention clears -> next poll refreshes battery to 63%
        let recoveredNow = state.withState { st -> Date in
            st.now = st.now.addingTimeInterval(65)
            st.slot1RfReachable = true
            st.slot1Battery = 63
            return st.now
        }
        let recovered = await monitor.refreshNow(nowUtc: recoveredNow)
        #expect(recovered.count == 1 && recovered[0].batteryPercent == 63)
    }

    @Test("CanonicalDeviceKey normalizes MX Master 3S and MX Anywhere 3S")
    func canonicalDeviceKeyLogitech3S() {
        #expect(DeviceKeyNormalizer.canonicalDeviceKey(for: DeviceInfo(id: "ble:1", name: "MX Master 3S")) == "logi_mx_master_3s")
        #expect(DeviceKeyNormalizer.canonicalDeviceKey(for: DeviceInfo(id: "ble:2", name: "MX Master 3S for Mac")) == "logi_mx_master_3s")
        #expect(DeviceKeyNormalizer.canonicalDeviceKey(for: DeviceInfo(id: "ble:3", name: "MX Anywhere 3S")) == "logi_mx_anywhere_3s")
    }

    @Test("DeviceTelemetryPolicy target backoff queries, clearTargetBackoff & suspend/resume dispatch")
    func deviceTelemetryPolicyTargetBackoffAndSuspendResume() {
        let policy = DeviceTelemetryPolicy(providerName: "Test")
        let t0 = Date(timeIntervalSince1970: 1_765_020_000)

        #expect(!policy.isTargetInSleepBackoff(targetKey: "slot1:rf"))
        #expect(!policy.isTargetInContentionBackoff(targetKey: "slot1:rf"))
        #expect(policy.peekCanPollActive(targetKey: "slot1:rf", nowUtc: t0))

        policy.recordOutcome(lifecycleKey: "recv1", targetKey: "slot1:rf", nowUtc: t0, outcome: .asleepOrUnreachable)
        #expect(policy.isTargetInSleepBackoff(targetKey: "slot1:rf"))
        #expect(!policy.peekCanPollActive(targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(5)))
        // peekCanPollActive must NOT increment cooldownSkips
        #expect(policy.getSnapshot().cooldownSkips == 0)

        // clearTargetBackoff with respectAntiSpamFloor honors 10s floor
        policy.clearTargetBackoff(targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(2), respectAntiSpamFloor: true)
        #expect(!policy.isTargetInSleepBackoff(targetKey: "slot1:rf"))
        #expect(!policy.peekCanPollActive(targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(5)))
        #expect(policy.peekCanPollActive(targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(10)))

        // clearTargetBackoff without anti-spam floor clears immediately for instant Bolt link-up recovery
        policy.recordOutcome(lifecycleKey: "recv1", targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(10), outcome: .busyContention)
        #expect(policy.isTargetInContentionBackoff(targetKey: "slot1:rf"))
        policy.clearTargetBackoff(targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(11))
        #expect(!policy.isTargetInContentionBackoff(targetKey: "slot1:rf"))
        #expect(policy.peekCanPollActive(targetKey: "slot1:rf", nowUtc: t0.addingTimeInterval(11)))

        final class LifecycleProvider: DeviceProvider, HardwareTelemetryProvider, @unchecked Sendable {
            private let lock = NSLock()
            private var _suspended = 0
            private var _resumed = 0
            var suspended: Int { lock.withLock { _suspended } }
            var resumed: Int { lock.withLock { _resumed } }
            func pollDevices() async -> [DeviceInfo] { [] }
            func getIoTelemetrySnapshot() -> ProviderIoSnapshot {
                ProviderIoSnapshot(providerName: "LC", activeWrites: 0, passiveReads: 0, cooldownSkips: 0, negativeCacheSkips: 0, contentionYields: 0, sleepBackoffs: 0, timeouts: 0, writesByEndpoint: [:])
            }
            func notifyWakeOrHotPlug(nowUtc: Date) {}
            func notifySystemSuspend() { lock.withLock { _suspended += 1 } }
            func notifySystemResume(nowUtc: Date) { lock.withLock { _resumed += 1 } }
        }

        let lp = LifecycleProvider()
        let monitor = DeviceMonitorService(providers: [lp], historyService: BatteryHistoryService(persistToDisk: false))
        defer { monitor.stop() }
        monitor.notifySystemSuspend(nowUtc: t0)
        #expect(lp.suspended == 1 && lp.resumed == 0)
        monitor.notifySystemResume(nowUtc: t0.addingTimeInterval(60))
        #expect(lp.suspended == 1 && lp.resumed == 1)
    }

    @Test("Apple Continuity BLE steady-state burst emits once and formats diagnostic hex lazily")
    func appleBleLazyHexAndBurstDeduplication() {
        let bt = BluetoothBatteryProvider(enableBleScanner: false)
        defer { bt.stop() }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var _value = 0
            func inc() { lock.withLock { _value += 1 } }
            var value: Int { lock.withLock { _value } }
        }
        let triggers = Counter()
        bt.onPassiveBeaconStateChanged = { triggers.inc() }

        // Ambient non-Proximity-Pairing frame (Apple Nearby Info 0x10) must be ignored cleanly
        let ambient = Data([0x4C, 0x00, 0x10, 0x05, 0x01, 0x02, 0x03, 0x04, 0x05] + [UInt8](repeating: 0, count: 22))
        let base = Date(timeIntervalSince1970: 1_765_900_000)
        bt.ingestManufacturerData(ambient, rssi: -45, nowUtc: base)
        #expect(triggers.value == 0 && bt.getObservedAppleBeacons().isEmpty)

        // 1,000 identical Proximity Pairing (0x07 0x19) AirPods Max frames -> strictly 1 first-seen event
        let steadyPayload: [UInt8] = [
            0x07, 0x19, 0x01, 0x0A, 0x20, 0x00, 0x0A, 0x80, 0x00, 0x10,
            0x04, 0x43, 0x25, 0x10, 0x7C, 0x0C, 0x58, 0xBC, 0x2D, 0x21,
            0xF0, 0xDA, 0xDE, 0x68, 0xB3, 0x19, 0x98
        ]
        let mfg = Data([0x4C, 0x00] + steadyPayload)
        for i in 0..<1000 {
            bt.ingestManufacturerData(mfg, rssi: -48, nowUtc: base.addingTimeInterval(Double(i) * 0.1))
        }
        #expect(triggers.value == 1)
        let diag = bt.getObservedAppleBeacons()
        #expect(diag.count == 1 && diag[0].contains("Raw=07-19-01-0A-20"))
    }

    @Test("IOKitHidTransport coalesces enumerations within TTL and clears on invalidateDeviceCache")
    func ioKitHidTransportCoalesceAndInvalidate() {
        final class ClockAndCount: @unchecked Sendable {
            private let lock = NSLock()
            var now = Date(timeIntervalSince1970: 1_765_910_000)
            var walks = 0
            func withLock<T>(_ body: (ClockAndCount) -> T) -> T { lock.withLock { body(self) } }
        }
        let cc = ClockAndCount()
        let sample = [
            HidDeviceDescriptor(devicePath: "iokit://logi", registryEntryId: 1, vendorId: 0x046D, productId: 0xC548, usagePage: 0xFF00, usage: 0x0002),
            HidDeviceDescriptor(devicePath: "iokit://kc", registryEntryId: 2, vendorId: 0x3434, productId: 0xD030, usagePage: 0xFF60, usage: 0x0061)
        ]
        let transport = IOKitHidTransport(
            coalesceInterval: 2.0,
            nowProvider: { cc.withLock { $0.now } },
            enumerator: {
                cc.withLock { $0.walks += 1 }
                return sample
            }
        )

        #expect(transport.enumerateDevices(vendorId: 0x046D).count == 1)
        #expect(transport.enumerateDevices(vendorId: 0x3434).count == 1)
        #expect(transport.enumerateDevices(vendorId: 0x1532).isEmpty)
        #expect(cc.withLock { $0.walks == 1 })

        // Past 2s TTL triggers a fresh walk
        cc.withLock { $0.now = $0.now.addingTimeInterval(2.5) }
        #expect(transport.enumerateDevices(vendorId: nil).count == 2)
        #expect(cc.withLock { $0.walks == 2 })

        // Explicit invalidation forces immediate refresh even inside 2s window
        transport.invalidateDeviceCache()
        #expect(transport.enumerateDevices(vendorId: 0x046D).count == 1)
        #expect(cc.withLock { $0.walks == 3 })
    }

    @Test("DeviceArtworkCache downscales images exceeding maxPixelSize while preserving aspect ratio")
    func deviceArtworkCacheDownscales() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sab-art-scale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let imgURL = tmpDir.appendingPathComponent("large.png")
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 800,
            pixelsHigh: 400,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let pngData = rep.representation(using: .png, properties: [:])!
        try pngData.write(to: imgURL)

        let cache = DeviceArtworkCache(cacheDirectory: tmpDir)
        let scaled = cache.loadImage(from: imgURL, maxPixelSize: 200)
        #expect(scaled != nil)
        #expect(Int(scaled!.size.width) == 200 && Int(scaled!.size.height) == 100)
    }
}
