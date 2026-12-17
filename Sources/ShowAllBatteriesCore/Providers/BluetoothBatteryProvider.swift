import CoreBluetooth
import Foundation
import IOBluetooth
import IOKit

/// Monitors Bluetooth Classic, Bluetooth LE, IORegistry HID batteries (Apple Magic peripherals,
/// Logitech BLE mice, Keychron BT keyboards, gamepads), and Apple Continuity BLE beacons on macOS:
///  - Reads zero-latency IORegistry `BatteryPercent` (no permissions required)
///  - Reads paired Bluetooth devices via `IOBluetoothDevice.pairedDevices()`
///  - Enriches VID/PID & exact 1%-step AirPods L/R/Case levels from throttled `system_profiler SPBluetoothDataType -json`
///  - Passively scans Apple Continuity Proximity Pairing BLE beacons (`0x004C` / `0x07 0x19`) via CoreBluetooth
///    (only started when running in an app bundle with `NSBluetoothAlwaysUsageDescription` to avoid TCC aborts)
public final class BluetoothBatteryProvider: NSObject, DeviceProvider, HardwareTelemetryProvider, @unchecked Sendable {
    public static let appleCompanyId: UInt16 = 0x004C
    public static let passiveBeaconNotifyCooldown: TimeInterval = 2.0
    public static var batteryServiceUUID: CBUUID { CBUUID(string: "180F") }
    public static var batteryLevelCharUUID: CBUUID { CBUUID(string: "2A19") }
    public static var batteryHealthStatusCharUUID: CBUUID { CBUUID(string: "2BEA") }
    public static var batteryHealthInfoCharUUID: CBUUID { CBUUID(string: "2BEB") }

    /// Disabled by default matching upstream until BT peripherals expose BAS v1.1 health characteristics.
    public static let enableBleBatteryHealthTelemetry = false

    public struct ParsedAppleAudioPayload: Sendable, Equatable {
        public let batteryPercent: Int?
        public let isCharging: Bool
        public let colorCode: UInt8?
        public let leftBatteryPercent: Int?
        public let isLeftCharging: Bool
        public let rightBatteryPercent: Int?
        public let isRightCharging: Bool
        public let caseBatteryPercent: Int?
        public let isCaseCharging: Bool

        public init(
            batteryPercent: Int? = nil,
            isCharging: Bool = false,
            colorCode: UInt8? = nil,
            leftBatteryPercent: Int? = nil,
            isLeftCharging: Bool = false,
            rightBatteryPercent: Int? = nil,
            isRightCharging: Bool = false,
            caseBatteryPercent: Int? = nil,
            isCaseCharging: Bool = false
        ) {
            self.batteryPercent = batteryPercent
            self.isCharging = isCharging
            self.colorCode = colorCode
            self.leftBatteryPercent = leftBatteryPercent
            self.isLeftCharging = isLeftCharging
            self.rightBatteryPercent = rightBatteryPercent
            self.isRightCharging = isRightCharging
            self.caseBatteryPercent = caseBatteryPercent
            self.isCaseCharging = isCaseCharging
        }
    }

    public struct ParsedBleHealthStatus: Sendable, Equatable {
        public let relativeMaxCapacityPercent: Int?
        public let chargeCycleCount: Int?
    }

    private struct AirPodsBeaconState {
        var modelId: UInt16
        var colorCode: UInt8?
        var batteryPercent: Int?
        var isCharging: Bool
        var leftBatteryPercent: Int?
        var isLeftCharging: Bool
        var rightBatteryPercent: Int?
        var isRightCharging: Bool
        var caseBatteryPercent: Int?
        var isCaseCharging: Bool
        var rssi: Int
        var rawFrame: [UInt8]?
        var rawHex: String
        var lastSeenUtc: Date
    }

    public struct ProfilerBluetoothEntry: Sendable, Equatable {
        public let name: String
        public let address: String
        public let isConnected: Bool
        public let vendorId: UInt16?
        public let productId: UInt16?
        public let minorType: String?
        public let batteryMain: Int?
        public let batteryLeft: Int?
        public let batteryRight: Int?
        public let batteryCase: Int?
    }

    private struct IORegBatteryEntry {
        let name: String
        let addressNormalized: String?
        let serial: String?
        let vendorId: UInt16?
        let productId: UInt16?
        let batteryPercent: Int
        let isCharging: Bool
        let transport: String
        let colorId: UInt8?
    }

    private let lock = NSLock()
    private let enableBleScanner: Bool
    private let identityStore: DeviceIdentityStore
    private let iconResolver: DeviceIconResolver
    private let policy = DeviceTelemetryPolicy(providerName: "BluetoothBatteryProvider")
    private var centralManager: CBCentralManager?
    private var centralQueue: DispatchQueue?
    private var watcherInitialized = false
    private var scanningPaused = false
    private var systemSuspended = false
    private var stopped = false
    private var airPodsBeacons: [UInt16: AirPodsBeaconState] = [:]
    private var lastKnownBattery: [String: Int] = [:]
    private var cachedProfilerEntries: [ProfilerBluetoothEntry] = []
    private var lastProfilerFetchUtc: Date = .distantPast
    private var lastConnectedPairedMacs: Set<String> = []
    private var profilerRefreshInFlight = false
    private var lastPassiveNotifyUtc: Date = .distantPast
    private var passiveBeaconStateChangedHandler: (@Sendable () -> Void)?

    /// Fired when a passive Apple Continuity BLE advertisement reports a brand-new audio model
    /// or a real charging/battery state transition (rate-limited by `passiveBeaconNotifyCooldown`;
    /// never fires on unchanged steady-state frames).
    public var onPassiveBeaconStateChanged: (@Sendable () -> Void)? {
        get { lock.withLock { passiveBeaconStateChangedHandler } }
        set { lock.withLock { passiveBeaconStateChangedHandler = newValue } }
    }

    public func getIoTelemetrySnapshot() -> ProviderIoSnapshot {
        policy.getSnapshot()
    }

    public func notifyWakeOrHotPlug(nowUtc: Date) {
        policy.resetBackoffs(nowUtc: nowUtc)
    }

    public func notifySystemSuspend() {
        let queue: DispatchQueue? = lock.withLock {
            systemSuspended = true
            return stopped ? nil : centralQueue
        }
        guard let queue else { return }
        queue.async { [weak self] in
            self?.syncCentralScanStateOnQueue()
        }
    }

    public func notifySystemResume(nowUtc: Date) {
        policy.resetBackoffs(nowUtc: nowUtc)
        let queue: DispatchQueue? = lock.withLock {
            systemSuspended = false
            return stopped ? nil : centralQueue
        }
        guard let queue else { return }
        queue.async { [weak self] in
            self?.syncCentralScanStateOnQueue()
        }
    }

    public init(
        enableBleScanner: Bool = true,
        identityStore: DeviceIdentityStore = .shared,
        iconResolver: DeviceIconResolver = .shared
    ) {
        self.enableBleScanner = enableBleScanner
        self.identityStore = identityStore
        self.iconResolver = iconResolver
        super.init()
    }

    public static var hasBluetoothUsageDescription: Bool {
        if let val = Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") as? String,
           !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    public static var bluetoothAuthorizationDescription: String {
        switch CBManager.authorization {
        case .allowedAlways: return "Granted"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not Determined"
        @unknown default: return "Unknown"
        }
    }

    public func ensureAppleBleWatcherStarted() {
        guard enableBleScanner, Self.hasBluetoothUsageDescription else { return }
        lock.lock()
        guard !watcherInitialized, !stopped else {
            lock.unlock()
            return
        }
        watcherInitialized = true
        let q = DispatchQueue(label: "com.vcdx71.ShowAllBatteries.ble", qos: .utility)
        centralQueue = q
        lock.unlock()

        q.async { [weak self] in
            guard let self else { return }
            let options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
            let mgr = CBCentralManager(delegate: self, queue: q, options: options)
            self.lock.lock()
            if self.stopped {
                self.lock.unlock()
                mgr.stopScan()
                return
            }
            self.centralManager = mgr
            self.lock.unlock()
        }
    }

    public func setScanningPaused(_ paused: Bool) {
        let queue: DispatchQueue? = lock.withLock {
            scanningPaused = paused
            return stopped ? nil : centralQueue
        }
        guard let queue else { return }
        queue.async { [weak self] in
            self?.syncCentralScanStateOnQueue()
        }
    }

    private func syncCentralScanStateOnQueue() {
        let (mgr, shouldPause, isStopped): (CBCentralManager?, Bool, Bool) = lock.withLock {
            (centralManager, scanningPaused || systemSuspended, stopped)
        }
        guard !isStopped, let mgr else { return }
        if shouldPause {
            if mgr.isScanning {
                mgr.stopScan()
            }
        } else if mgr.state == .poweredOn && !mgr.isScanning {
            mgr.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        }
    }

    public func stop() {
        lock.lock()
        stopped = true
        let mgr = centralManager
        centralManager = nil
        lock.unlock()
        mgr?.stopScan()
    }

    public func getObservedAppleBeacons() -> [String] {
        lock.lock()
        let values = Array(airPodsBeacons.values)
        lock.unlock()
        return values.sorted { $0.modelId < $1.modelId }.map { b in
            let variant = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: b.modelId, pnpPid: nil, colorByte: b.colorCode)
            let colorStr: String
            if let c = b.colorCode {
                let codeSuffix = variant?.modelCode.map { " / \($0)" } ?? ""
                colorStr = String(format: "0x%02X (%@%@)", c, variant?.colorName ?? "Unknown", codeSuffix)
            } else {
                colorStr = "N/A"
            }
            let subStr: String
            if b.leftBatteryPercent != nil || b.rightBatteryPercent != nil || b.caseBatteryPercent != nil {
                let l = b.leftBatteryPercent.map(String.init) ?? "--"
                let r = b.rightBatteryPercent.map(String.init) ?? "--"
                let c = b.caseBatteryPercent.map(String.init) ?? "--"
                subStr = " [L=\(l)%\(b.isLeftCharging ? "⚡" : "") R=\(r)%\(b.isRightCharging ? "⚡" : "") Case=\(c)%\(b.isCaseCharging ? "⚡" : "")]"
            } else {
                subStr = ""
            }
            let bat = b.batteryPercent.map(String.init) ?? "--"
            let hex: String = if !b.rawHex.isEmpty {
                b.rawHex
            } else if let rf = b.rawFrame, !rf.isEmpty {
                rf.prefix(27).map { String(format: "%02X", $0) }.joined(separator: "-")
            } else {
                ""
            }
            return String(format: "Model=0x%04X Color=%@ Bat=%@%%%@ Chg=%@ RSSI=%d Raw=%@",
                          b.modelId, colorStr, bat, subStr, b.isCharging ? "true" : "false", b.rssi, hex)
        }
    }

    public func forceRefreshProfilerCache() {
        lock.lock()
        lastProfilerFetchUtc = .distantPast
        lock.unlock()
    }

    public func pollDevices() async -> [DeviceInfo] {
        await pollDevices(forceRefresh: false)
    }

    public func pollDevices(forceRefresh: Bool) async -> [DeviceInfo] {
        if forceRefresh {
            forceRefreshProfilerCache()
        }
        ensureAppleBleWatcherStarted()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.pollSync())
            }
        }
    }

    private func pollSync() -> [DeviceInfo] {
        let now = Date()
        let ioregEntries = Self.readIORegistryBatteryEntries()
        let pairedIOBluetooth = Self.readIOBluetoothPairedSummary()
        let currentConnectedMacs = Set(pairedIOBluetooth.compactMap { $0.value.isConnected ? $0.key : nil })
        let profilerEntries = readSystemProfilerEntriesThrottled(now: now, connectedPairedMacs: currentConnectedMacs)
        policy.recordPassiveRead()

        // Index IORegistry entries by normalized MAC and lowercased product name
        var ioregByMac: [String: IORegBatteryEntry] = [:]
        var ioregByName: [String: IORegBatteryEntry] = [:]
        for entry in ioregEntries {
            if let mac = entry.addressNormalized { ioregByMac[mac] = entry }
            if !entry.name.isEmpty { ioregByName[entry.name.lowercased()] = entry }
        }

        // Index profiler entries by normalized MAC and lowercased name
        var profilerByMac: [String: ProfilerBluetoothEntry] = [:]
        for p in profilerEntries {
            let mac = Self.normalizeAddress(p.address)
            if !mac.isEmpty { profilerByMac[mac] = p }
        }

        var results: [DeviceInfo] = []
        var consumedMacs: Set<String> = []
        var consumedNames: Set<String> = []

        // 1. Merge IOBluetooth paired devices + system_profiler entries
        var mergedPaired: [(name: String, address: String, mac: String, isConnected: Bool, profiler: ProfilerBluetoothEntry?)] = []
        for (mac, p) in profilerByMac {
            let liveConn = pairedIOBluetooth[mac]?.isConnected ?? p.isConnected
            let name = pairedIOBluetooth[mac]?.name.nonEmpty ?? p.name
            mergedPaired.append((name, p.address, mac, liveConn, p))
        }
        for (mac, bt) in pairedIOBluetooth where profilerByMac[mac] == nil {
            mergedPaired.append((bt.name, bt.address, mac, bt.isConnected, nil))
        }

        for item in mergedPaired.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            let rawName = Self.stripSurroundingQuotes(item.name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawName.isEmpty else { continue }

            let ioreg = ioregByMac[item.mac] ?? ioregByName[rawName.lowercased()]
            let vid = item.profiler?.vendorId ?? ioreg?.vendorId
            let pid = item.profiler?.productId ?? ioreg?.productId
            let minorType = item.profiler?.minorType?.lowercased() ?? ""

            // Skip non-peripheral host devices (phones, Macs, iPads, Apple TVs) — carefully avoiding "headphones"!
            if Self.isNonPeripheralHostDevice(name: rawName, minorType: minorType) {
                continue
            }

            let isConnected = item.isConnected || (ioreg != nil)
            let isAppleVid = vid == HardwareIdentityCatalog.appleVid
            let isAirPodsMax = rawName.localizedCaseInsensitiveContains("AirPods Max")
                || (isAppleVid && pid.map(HardwareIdentityCatalog.isAirPodsMaxPnpPid) == true)
            let isAirPods = isAirPodsMax
                || rawName.localizedCaseInsensitiveContains("AirPods")
                || (isAppleVid && pid.flatMap { HardwareIdentityCatalog.resolveAppleAudio(bleModelId: nil, pnpPid: $0, colorByte: nil) } != nil)

            var batteryPct: Int? = isConnected ? (ioreg?.batteryPercent ?? item.profiler?.batteryMain) : nil
            var isCharging = isConnected && (ioreg?.isCharging ?? false)
            var leftPct: Int? = isConnected ? item.profiler?.batteryLeft : nil
            var leftChg = false
            var rightPct: Int? = isConnected ? item.profiler?.batteryRight : nil
            var rightChg = false
            var casePct: Int? = isConnected ? item.profiler?.batteryCase : nil
            var caseChg = false
            var matchedBeacon: AirPodsBeaconState?

            if isAirPods {
                let expectedBle = pid.map(HardwareIdentityCatalog.swapBytes)
                matchedBeacon = findFreshAirPodsBeacon(preferMax: isAirPodsMax, preferredBleModelId: expectedBle, now: now)
                if let beacon = matchedBeacon {
                    if isConnected || beacon.isCharging {
                        // Prefer 1%-accurate macOS profiler values when connected; fill from BLE beacon otherwise
                        if batteryPct == nil, let bp = beacon.batteryPercent { batteryPct = bp }
                        if leftPct == nil, let lp = beacon.leftBatteryPercent { leftPct = lp }
                        if rightPct == nil, let rp = beacon.rightBatteryPercent { rightPct = rp }
                        if casePct == nil, let cp = beacon.caseBatteryPercent { casePct = cp }
                        leftChg = beacon.isLeftCharging
                        rightChg = beacon.isRightCharging
                        caseChg = beacon.isCaseCharging
                    }
                    if beacon.isCharging { isCharging = true }
                }

                // Derive AirPods overall % from lowest active bud if main level omitted
                if batteryPct == nil {
                    if let l = leftPct, let r = rightPct {
                        batteryPct = min(l, r)
                    } else {
                        batteryPct = leftPct ?? rightPct ?? casePct
                    }
                }
            }

            let category = Self.classifyBluetoothDevice(name: rawName, minorType: minorType, isAirPods: isAirPods)
            if !isAirPods && batteryPct == nil && category == .generic {
                continue
            }

            let deviceId = "bt:\(item.mac.isEmpty ? rawName.lowercased() : item.mac)"
            lock.lock()
            if isConnected || isCharging {
                if let bp = batteryPct {
                    lastKnownBattery[deviceId] = bp
                } else if let cached = lastKnownBattery[deviceId] {
                    batteryPct = cached
                }
            } else {
                batteryPct = nil
                lastKnownBattery.removeValue(forKey: deviceId)
            }
            lock.unlock()

            let state: DeviceConnectionState = isCharging ? .charging : (isConnected ? .connected : .inactive)
            let cleanName = Self.cleanBluetoothDisplayName(rawName, isAirPodsMax: isAirPodsMax)
            let brand = (isAirPods || isAppleVid) ? "Apple" : Self.guessBrand(name: cleanName, pnpVid: vid)

            let variantInfo = resolveHardwareVariant(
                deviceName: cleanName,
                brand: brand,
                category: category,
                macHex: item.mac.isEmpty ? nil : item.mac,
                pnpVid: vid,
                pnpPid: pid,
                beacon: matchedBeacon,
                ioregColorByte: ioreg?.colorId
            )

            consumedMacs.insert(item.mac)
            consumedNames.insert(rawName.lowercased())
            consumedNames.insert(cleanName.lowercased())

            results.append(DeviceInfo(
                id: deviceId,
                name: cleanName,
                brand: brand,
                category: category,
                state: state,
                batteryPercent: batteryPct,
                isCharging: isCharging,
                leftBatteryPercent: leftPct,
                isLeftCharging: leftChg,
                rightBatteryPercent: rightPct,
                isRightCharging: rightChg,
                caseBatteryPercent: casePct,
                isCaseCharging: caseChg,
                connectionType: .bluetooth,
                connectionLabel: "Bluetooth",
                iconKey: variantInfo.iconKey,
                colorName: variantInfo.colorName,
                hardwareModelCode: variantInfo.modelCode,
                lastUpdated: now,
                sortPriority: isAirPodsMax ? 40 : (isAirPods ? 42 : 55)
            ))
        }

        // 2. Any connected IORegistry battery HID peripherals not listed in Bluetooth Classic pairedDevices
        //    (e.g., BLE HID mice/keyboards, Apple Magic Keyboard/Trackpad over USB-C/Lightning or BLE)
        for entry in ioregEntries {
            if let mac = entry.addressNormalized, consumedMacs.contains(mac) { continue }
            if consumedNames.contains(entry.name.lowercased()) { continue }

            let isUsb = entry.transport.localizedCaseInsensitiveContains("usb")
            let connType: ConnectionType = isUsb ? .usbWired : .bluetooth
            let connLabel = isUsb ? "USB-C Wired" : "Bluetooth"
            let category = Self.classifyBluetoothDevice(name: entry.name, minorType: "", isAirPods: false)
            let brand = Self.guessBrand(name: entry.name, pnpVid: entry.vendorId)
            let idSuffix = entry.addressNormalized ?? entry.serial?.lowercased() ?? entry.name.lowercased().replacingOccurrences(of: " ", with: "_")

            let variantInfo = resolveHardwareVariant(
                deviceName: entry.name,
                brand: brand,
                category: category,
                macHex: entry.addressNormalized,
                pnpVid: entry.vendorId,
                pnpPid: entry.productId,
                beacon: nil,
                ioregColorByte: entry.colorId
            )

            results.append(DeviceInfo(
                id: "ble:\(idSuffix)",
                name: entry.name,
                brand: brand,
                category: category,
                state: entry.isCharging ? .charging : .connected,
                batteryPercent: entry.batteryPercent,
                isCharging: entry.isCharging,
                connectionType: connType,
                connectionLabel: connLabel,
                iconKey: variantInfo.iconKey,
                colorName: variantInfo.colorName,
                hardwareModelCode: variantInfo.modelCode,
                lastUpdated: now,
                sortPriority: 52
            ))
        }

        return results
    }

    private func resolveHardwareVariant(
        deviceName: String,
        brand: String,
        category: DeviceCategory,
        macHex: String?,
        pnpVid: UInt16?,
        pnpPid: UInt16?,
        beacon: AirPodsBeaconState?,
        ioregColorByte: UInt8?
    ) -> (iconKey: String, colorName: String?, modelCode: String?) {
        let macKey = macHex.map { "bt:\($0)" }

        // 1. Apple Bluetooth / AirPods hardware identity + BLE Continuity color byte
        if brand.caseInsensitiveCompare("Apple") == .orderedSame
            || pnpVid == HardwareIdentityCatalog.appleVid
            || beacon != nil {
            let pidKey = pnpPid.map { String(format: "apple:pid:%04x", $0) }
            let remembered = identityStore.tryGet(macKey, pidKey)
            let bleModel = beacon?.modelId ?? remembered?.appleBleModelId
            let pid = pnpPid ?? remembered?.productId
            let colorByte = beacon?.colorCode ?? ioregColorByte ?? remembered?.appleColorByte

            if let variant = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: bleModel, pnpPid: pid, colorByte: colorByte) {
                // Persist newly discovered Apple model/color or refresh stale catalog mappings automatically
                let identityChanged = remembered == nil
                    || remembered?.colorName != variant.colorName
                    || remembered?.modelCode != variant.modelCode
                    || remembered?.iconVariantKey != variant.iconVariantKey
                    || (pid != nil && remembered?.productId != pid)

                if let mk = macKey, (beacon?.colorCode != nil || pid != nil || identityChanged) {
                    identityStore.remember(
                        primaryKey: mk,
                        update: DeviceIdentityStore.PersistedDeviceIdentity(
                            vendorId: HardwareIdentityCatalog.appleVid,
                            productId: pid,
                            appleBleModelId: bleModel,
                            appleColorByte: colorByte,
                            colorName: variant.colorName,
                            modelCode: variant.modelCode,
                            iconVariantKey: variant.iconVariantKey
                        ),
                        secondaryKey: pidKey
                    )
                }
                let icon = iconResolver.resolveKey(
                    name: deviceName,
                    brand: "Apple",
                    category: category,
                    deviceIdOrMac: macHex,
                    explicitIconKey: variant.iconVariantKey
                )
                return (icon, variant.colorName, variant.modelCode)
            }
        }

        // 2. Logitech Bluetooth LE / Classic identity
        if brand.caseInsensitiveCompare("Logitech") == .orderedSame
            || pnpVid == HardwareIdentityCatalog.logitechVid {
            let cached = iconResolver.lookupLogiCachedIdentity(deviceName: deviceName, pid: pnpPid, deviceIdOrMac: macHex)
            var resolvedPid = pnpPid ?? cached.pid
            let pidKey = resolvedPid.map { String(format: "logi:pid:%04x", $0) }
            let remembered = identityStore.tryGet(macKey, pidKey)
            resolvedPid = resolvedPid ?? remembered?.productId
            let resolvedExt = cached.extendedModel ?? remembered?.logiExtendedModel

            let variant = HardwareIdentityCatalog.resolveLogitech(pid: resolvedPid, extModel: resolvedExt, deviceName: deviceName)
            if let mk = macKey, let rp = resolvedPid {
                identityStore.remember(
                    primaryKey: mk,
                    update: DeviceIdentityStore.PersistedDeviceIdentity(
                        vendorId: HardwareIdentityCatalog.logitechVid,
                        productId: rp,
                        logiExtendedModel: resolvedExt,
                        colorName: variant?.colorName,
                        modelCode: variant?.modelCode
                    ),
                    secondaryKey: pidKey
                )
            }
            let icon = iconResolver.resolveKey(
                name: deviceName,
                brand: "Logitech",
                category: category,
                logiPid: resolvedPid,
                logiExtModel: resolvedExt,
                deviceIdOrMac: macHex
            )
            return (icon, variant?.colorName, variant?.modelCode)
        }

        // 3. Other Bluetooth brands
        let icon = iconResolver.resolveKey(name: deviceName, brand: brand, category: category, deviceIdOrMac: macHex)
        let code: String? = if let v = pnpVid, let p = pnpPid {
            String(format: "VID %04X • PID %04X", v, p)
        } else {
            nil
        }
        return (icon, nil, code)
    }

    private func findFreshAirPodsBeacon(
        preferMax: Bool,
        preferredBleModelId: UInt16?,
        now: Date
    ) -> AirPodsBeaconState? {
        lock.lock()
        let fresh = airPodsBeacons.values.filter { now.timeIntervalSince($0.lastSeenUtc) < 180 }
        lock.unlock()

        if let expected = preferredBleModelId {
            return fresh
                .filter { $0.modelId == expected }
                .max(by: { $0.lastSeenUtc < $1.lastSeenUtc })
        }
        if preferMax {
            return fresh
                .filter { HardwareIdentityCatalog.isAirPodsMaxBleModel($0.modelId) }
                .max(by: { $0.lastSeenUtc < $1.lastSeenUtc })
        }
        return fresh
            .filter { !HardwareIdentityCatalog.isAirPodsMaxBleModel($0.modelId) }
            .max(by: { $0.lastSeenUtc < $1.lastSeenUtc })
    }

    // MARK: - Native macOS System Queries

    private static func readIORegistryBatteryEntries() -> [IORegBatteryEntry] {
        var entries: [IORegBatteryEntry] = []
        let classes = ["AppleDeviceManagementHIDEventService", "IOHIDDevice"]
        var seenServices: Set<String> = []

        for className in classes {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while true {
                let service = IOIteratorNext(iterator)
                if service == IO_OBJECT_NULL { break }
                defer { IOObjectRelease(service) }

                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let props = propsRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }

                guard let batNum = props["BatteryPercent"] as? NSNumber else { continue }
                let battery = batNum.intValue
                guard (0...100).contains(battery) else { continue }

                let transport = (props["Transport"] as? String) ?? ""
                // Skip built-in SPI/FIFO laptop keyboard/trackpad
                if transport.caseInsensitiveCompare("FIFO") == .orderedSame
                    || transport.caseInsensitiveCompare("SPI") == .orderedSame {
                    continue
                }

                let product = ((props["Product"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !product.isEmpty else { continue }

                let rawAddr = (props["DeviceAddress"] as? String) ?? (props["SerialNumber"] as? String)
                let normalizedMac = rawAddr.flatMap { addr -> String? in
                    let n = normalizeAddress(addr)
                    return n.count == 12 ? n : nil
                }
                let serial = (props["SerialNumber"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let dedupKey = normalizedMac ?? serial?.lowercased() ?? product.lowercased()
                guard seenServices.insert(dedupKey).inserted else { continue }

                let vid = (props["VendorID"] as? NSNumber).flatMap { $0.intValue > 0 ? UInt16(clamping: $0.intValue) : nil }
                let pid = (props["ProductID"] as? NSNumber).flatMap { $0.intValue > 0 ? UInt16(clamping: $0.intValue) : nil }
                let statusFlags = (props["BatteryStatusFlags"] as? NSNumber)?.intValue ?? 0
                let isCharging = (statusFlags & 0x01) != 0 || ((props["BatteryCharging"] as? Bool) ?? false)
                let colorId = (props["ColorID"] as? NSNumber).map { UInt8(truncatingIfNeeded: $0.intValue) }

                entries.append(IORegBatteryEntry(
                    name: product,
                    addressNormalized: normalizedMac,
                    serial: serial,
                    vendorId: vid,
                    productId: pid,
                    batteryPercent: battery,
                    isCharging: isCharging,
                    transport: transport,
                    colorId: colorId
                ))
            }
        }
        return entries
    }

    private static func readIOBluetoothPairedSummary() -> [String: (name: String, address: String, isConnected: Bool)] {
        // Avoid blocking on `IOBluetoothCoreBluetoothCoordinator` TCC initialization before authorization
        // is granted or inside unbundled CLI binaries (`system_profiler` + `IORegistry` still work immediately).
        guard hasBluetoothUsageDescription, CBManager.authorization == .allowedAlways else {
            return [:]
        }
        var map: [String: (name: String, address: String, isConnected: Bool)] = [:]
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return map
        }
        for dev in paired {
            let address = dev.addressString ?? ""
            let mac = normalizeAddress(address)
            guard !mac.isEmpty else { continue }
            let name = dev.name ?? ""
            map[mac] = (name: name, address: address, isConnected: dev.isConnected())
        }
        return map
    }

    private func readSystemProfilerEntriesThrottled(now: Date, connectedPairedMacs: Set<String>) -> [ProfilerBluetoothEntry] {
        lock.lock()
        let age = now.timeIntervalSince(lastProfilerFetchUtc)
        let current = cachedProfilerEntries
        let firstLoad = lastProfilerFetchUtc == .distantPast
        let inFlight = profilerRefreshInFlight
        let connectionSetChanged = !firstLoad && connectedPairedMacs != lastConnectedPairedMacs && age >= 5
        lastConnectedPairedMacs = connectedPairedMacs
        if age < 120 && !firstLoad && !connectionSetChanged {
            lock.unlock()
            return current
        }
        if inFlight {
            lock.unlock()
            return current
        }
        profilerRefreshInFlight = true
        lock.unlock()

        if firstLoad {
            let parsed = Self.runSystemProfilerBluetooth()
            lock.lock()
            cachedProfilerEntries = parsed
            lastProfilerFetchUtc = Date()
            profilerRefreshInFlight = false
            lock.unlock()
            return parsed
        } else {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let parsed = Self.runSystemProfilerBluetooth()
                guard let self else { return }
                self.lock.lock()
                self.cachedProfilerEntries = parsed
                self.lastProfilerFetchUtc = Date()
                self.profilerRefreshInFlight = false
                self.lock.unlock()
            }
            return current
        }
    }

    private static func runSystemProfilerBluetooth() -> [ProfilerBluetoothEntry] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return [] }
        return parseSystemProfilerBluetoothJSON(data)
    }

    /// Parses `system_profiler SPBluetoothDataType -json` output (public for unit tests).
    public static func parseSystemProfilerBluetoothJSON(_ data: Data) -> [ProfilerBluetoothEntry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return []
        }

        var entries: [ProfilerBluetoothEntry] = []
        for section in list {
            if let connected = section["device_connected"] as? [[String: [String: Any]]] {
                for wrapper in connected {
                    for (name, dict) in wrapper {
                        entries.append(makeProfilerEntry(name: name, dict: dict, isConnected: true))
                    }
                }
            }
            if let disconnected = section["device_not_connected"] as? [[String: [String: Any]]] {
                for wrapper in disconnected {
                    for (name, dict) in wrapper {
                        entries.append(makeProfilerEntry(name: name, dict: dict, isConnected: false))
                    }
                }
            }
        }
        return entries
    }

    private static func makeProfilerEntry(name: String, dict: [String: Any], isConnected: Bool) -> ProfilerBluetoothEntry {
        ProfilerBluetoothEntry(
            name: stripSurroundingQuotes(name),
            address: (dict["device_address"] as? String) ?? "",
            isConnected: isConnected,
            vendorId: parseHexUInt16(dict["device_vendorID"] as? String),
            productId: parseHexUInt16(dict["device_productID"] as? String),
            minorType: dict["device_minorType"] as? String,
            batteryMain: parsePercentString(dict["device_batteryLevelMain"] as? String),
            batteryLeft: parsePercentString(dict["device_batteryLevelLeft"] as? String),
            batteryRight: parsePercentString(dict["device_batteryLevelRight"] as? String),
            batteryCase: parsePercentString(dict["device_batteryLevelCase"] as? String)
        )
    }

    private static func parseHexUInt16(_ raw: String?) -> UInt16? {
        guard let raw else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ").first.map(String.init) ?? raw
        let cleaned = token.lowercased().hasPrefix("0x") ? String(token.dropFirst(2)) : token
        return UInt16(cleaned, radix: 16).flatMap { $0 != 0 ? $0 : nil }
    }

    private static func parsePercentString(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let digits = raw.filter(\.isNumber)
        guard let value = Int(digits), (0...100).contains(value) else { return nil }
        return value
    }

    private static func stripSurroundingQuotes(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 && trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func normalizeAddress(_ address: String) -> String {
        address
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    // MARK: - Apple Continuity BLE Payload Parser (Exact Upstream Parity)

    /// Ingests raw CoreBluetooth `CBAdvertisementDataManufacturerDataKey` bytes (which begin with
    /// the 2-byte little-endian Company ID `[0x4C, 0x00]`, followed by the 27-byte Continuity payload).
    /// Inspects the buffer in place with zero heap allocation so ambient non-headphone BLE frames
    /// (`0x0F`, `0x09`, `0x10`, `0x12`, etc.) return immediately without copying bytes.
    public func ingestManufacturerData(_ mfgData: Data, rssi: Int, nowUtc: Date = Date()) {
        guard mfgData.count >= 29 else { return }
        let extracted: (modelId: UInt16, parsed: ParsedAppleAudioPayload, frame: [UInt8])? = mfgData.withUnsafeBytes { rawBuf in
            guard rawBuf.count >= 29,
                  rawBuf[0] == 0x4C,
                  rawBuf[1] == 0x00 else {
                return nil
            }
            var pos = 2
            while pos + 2 <= rawBuf.count {
                let msgType = rawBuf[pos]
                let msgLen = Int(rawBuf[pos + 1])
                let frameLen = 2 + msgLen
                if msgLen == 0 || pos + frameLen > rawBuf.count {
                    break
                }
                if msgType == 0x07 && msgLen == 0x19 {
                    let modelId = (UInt16(rawBuf[pos + 3]) << 8) | UInt16(rawBuf[pos + 4])
                    guard HardwareIdentityCatalog.isAppleAudioBleModel(modelId) else { return nil }
                    let frame = Array(rawBuf[pos..<(pos + 27)])
                    let parsed = Self.parseAppleAudioPayloadFull(data: frame, modelId: modelId)
                    return (modelId, parsed, frame)
                }
                pos += frameLen
            }
            return nil
        }

        guard let extracted else { return }
        if recordAppleBeaconFrame(
            modelId: extracted.modelId,
            parsed: extracted.parsed,
            rssi: rssi,
            rawHex: nil,
            nowUtc: nowUtc,
            rawFrame: extracted.frame
        ) {
            let handler = lock.withLock { passiveBeaconStateChangedHandler }
            handler?()
        }
    }

    /// Walks Apple Continuity TLV sub-messages (`[type][length][value...]`) so concatenated
    /// payloads (e.g. Nearby Info `0x10` + Proximity Pairing `0x07 0x19`) are parsed cleanly without
    /// mistaking standalone Nearby Info (`0x10`) or Nearby Action (`0x0F`) frames for Proximity Pairing.
    public static func extractContinuityProximityPairingFrame(_ manufacturerPayload: [UInt8]) -> [UInt8]? {
        guard manufacturerPayload.count >= 27 else { return nil }
        var pos = 0
        while pos + 2 <= manufacturerPayload.count {
            let msgType = manufacturerPayload[pos]
            let msgLen = Int(manufacturerPayload[pos + 1])
            let frameLen = 2 + msgLen
            if msgLen == 0 || pos + frameLen > manufacturerPayload.count {
                break
            }
            if msgType == 0x07 && msgLen == 0x19 {
                if pos == 0 && manufacturerPayload.count == 27 {
                    return manufacturerPayload
                }
                return Array(manufacturerPayload[pos..<(pos + 27)])
            }
            pos += frameLen
        }
        return nil
    }

    public func ingestAppleContinuityPayload(_ rawPayload: [UInt8], rssi: Int, nowUtc: Date = Date()) {
        guard let data = Self.extractContinuityProximityPairingFrame(rawPayload) else { return }
        let modelId = (UInt16(data[3]) << 8) | UInt16(data[4])
        guard HardwareIdentityCatalog.isAppleAudioBleModel(modelId) else { return }

        let parsed = Self.parseAppleAudioPayloadFull(data: data, modelId: modelId)

        // Defer hex-string formatting until `--diag` requests `getObservedAppleBeacons()` (zero steady-state churn).
        if recordAppleBeaconFrame(modelId: modelId, parsed: parsed, rssi: rssi, rawHex: nil, nowUtc: nowUtc, rawFrame: data) {
            let handler = lock.withLock { passiveBeaconStateChangedHandler }
            handler?()
        }
    }

    /// Records a parsed Apple Continuity BLE beacon frame and returns `true` only when a
    /// brand-new model or real battery/charging state transition occurred outside the 2 s cooldown.
    @discardableResult
    public func recordAppleBeaconFrame(
        modelId: UInt16,
        parsed: ParsedAppleAudioPayload,
        rssi: Int,
        rawHex: String?,
        nowUtc: Date = Date(),
        rawFrame: [UInt8]? = nil
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        var stateChanged = false

        if var existing = airPodsBeacons[modelId] {
            let stale = nowUtc.timeIntervalSince(existing.lastSeenUtc) > 20
            if stale || rssi >= existing.rssi - 8 {
                if (parsed.batteryPercent != nil && existing.batteryPercent != parsed.batteryPercent)
                    || existing.isCharging != parsed.isCharging
                    || (parsed.leftBatteryPercent != nil && existing.leftBatteryPercent != parsed.leftBatteryPercent)
                    || existing.isLeftCharging != parsed.isLeftCharging
                    || (parsed.rightBatteryPercent != nil && existing.rightBatteryPercent != parsed.rightBatteryPercent)
                    || existing.isRightCharging != parsed.isRightCharging
                    || (parsed.caseBatteryPercent != nil && existing.caseBatteryPercent != parsed.caseBatteryPercent)
                    || existing.isCaseCharging != parsed.isCaseCharging {
                    stateChanged = true
                }

                if let bp = parsed.batteryPercent { existing.batteryPercent = bp }
                if let cc = parsed.colorCode { existing.colorCode = cc }
                existing.isCharging = parsed.isCharging
                if let lp = parsed.leftBatteryPercent { existing.leftBatteryPercent = lp }
                existing.isLeftCharging = parsed.isLeftCharging
                if let rp = parsed.rightBatteryPercent { existing.rightBatteryPercent = rp }
                existing.isRightCharging = parsed.isRightCharging
                if let cp = parsed.caseBatteryPercent { existing.caseBatteryPercent = cp }
                existing.isCaseCharging = parsed.isCaseCharging
                existing.rssi = rssi
                if let rawFrame {
                    existing.rawFrame = rawFrame
                    if stateChanged {
                        existing.rawHex = ""
                    }
                }
                if let rawHex, !rawHex.isEmpty {
                    existing.rawHex = rawHex
                }
                existing.lastSeenUtc = nowUtc
                airPodsBeacons[modelId] = existing
            }
        } else {
            stateChanged = true
            airPodsBeacons[modelId] = AirPodsBeaconState(
                modelId: modelId,
                colorCode: parsed.colorCode,
                batteryPercent: parsed.batteryPercent,
                isCharging: parsed.isCharging,
                leftBatteryPercent: parsed.leftBatteryPercent,
                isLeftCharging: parsed.isLeftCharging,
                rightBatteryPercent: parsed.rightBatteryPercent,
                isRightCharging: parsed.isRightCharging,
                caseBatteryPercent: parsed.caseBatteryPercent,
                isCaseCharging: parsed.isCaseCharging,
                rssi: rssi,
                rawFrame: rawFrame,
                rawHex: rawHex ?? "",
                lastSeenUtc: nowUtc
            )
        }

        guard stateChanged else { return false }

        if lastPassiveNotifyUtc != .distantPast
            && nowUtc.timeIntervalSince(lastPassiveNotifyUtc) < Self.passiveBeaconNotifyCooldown {
            return false
        }

        lastPassiveNotifyUtc = nowUtc
        return true
    }

    public static func parseAppleAudioPayloadFull(data: [UInt8], modelId: UInt16) -> ParsedAppleAudioPayload {
        guard data.count >= 8 else { return ParsedAppleAudioPayload() }

        let hiNibble = Int((data[6] >> 4) & 0x0F)
        let loNibble = Int(data[6] & 0x0F)
        let chargeFlags = Int((data[7] >> 4) & 0x0F)
        let caseRaw = Int(data[7] & 0x0F)
        let colorCode: UInt8? = data.count >= 10 ? data[9] : nil

        if HardwareIdentityCatalog.isAirPodsMaxBleModel(modelId) {
            // AirPods Max single unified battery is always encoded in the low nibble of byte 6 (0..10),
            // regardless of byte 5 bit 5 (0x20).
            let raw = loNibble <= 10 ? loNibble : (hiNibble <= 10 ? hiNibble : 15)
            let maxPct: Int? = raw <= 10 ? (raw == 10 ? 100 : min(max(raw * 10, 0), 100)) : nil
            let maxChg = (chargeFlags & 0x03) != 0
            return ParsedAppleAudioPayload(
                batteryPercent: maxPct,
                isCharging: maxChg,
                colorCode: colorCode
            )
        }

        // Dual-earbud AirPods (Pro 3 / Pro 2 / Pro / AirPods 1-4):
        // Byte 5 bit 5 (0x20): 0 = flipped, 1 = normal
        let isFlipped = (data[5] & 0x20) == 0
        let leftRaw = isFlipped ? loNibble : hiNibble
        let rightRaw = isFlipped ? hiNibble : loNibble

        let leftPct: Int? = leftRaw <= 10 ? (leftRaw == 10 ? 100 : min(max(leftRaw * 10, 0), 100)) : nil
        let rightPct: Int? = rightRaw <= 10 ? (rightRaw == 10 ? 100 : min(max(rightRaw * 10, 0), 100)) : nil
        let casePct: Int? = caseRaw <= 10 ? (caseRaw == 10 ? 100 : min(max(caseRaw * 10, 0), 100)) : nil

        let leftChg = isFlipped ? (chargeFlags & 0x02) != 0 : (chargeFlags & 0x01) != 0
        let rightChg = isFlipped ? (chargeFlags & 0x01) != 0 : (chargeFlags & 0x02) != 0
        let caseChg = (chargeFlags & 0x04) != 0

        let overallPct: Int?
        if let l = leftPct, let r = rightPct {
            overallPct = min(l, r)
        } else {
            overallPct = leftPct ?? rightPct ?? casePct
        }

        let overallChg = leftChg || rightChg || (leftPct == nil && rightPct == nil && caseChg)

        return ParsedAppleAudioPayload(
            batteryPercent: overallPct,
            isCharging: overallChg,
            colorCode: colorCode,
            leftBatteryPercent: leftPct,
            isLeftCharging: leftChg,
            rightBatteryPercent: rightPct,
            isRightCharging: rightChg,
            caseBatteryPercent: casePct,
            isCaseCharging: caseChg
        )
    }

    /// Parses Bluetooth SIG BAS v1.1 Battery Health Status (UUID `0x2BEA`).
    public static func parseGattBatteryHealthStatus(_ data: [UInt8]) -> ParsedBleHealthStatus {
        guard !data.isEmpty else {
            return ParsedBleHealthStatus(relativeMaxCapacityPercent: nil, chargeCycleCount: nil)
        }
        let flags = data[0]
        var offset = 1
        var summaryPct: Int?
        var cycles: Int?

        if (flags & 0x01) != 0 && offset < data.count {
            let summary = Int(data[offset])
            offset += 1
            if summary <= 100 { summaryPct = summary }
        }
        if (flags & 0x02) != 0 && offset + 1 < data.count {
            let rawCycles = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            if rawCycles < 0xFFFF { cycles = Int(rawCycles) }
        }
        return ParsedBleHealthStatus(relativeMaxCapacityPercent: summaryPct, chargeCycleCount: cycles)
    }

    /// Parses Bluetooth SIG BAS v1.1 Battery Health Information (UUID `0x2BEB`).
    public static func parseGattBatteryHealthInfo(_ data: [UInt8]) -> Int? {
        guard data.count >= 3, (data[0] & 0x01) != 0 else { return nil }
        let designed = UInt16(data[1]) | (UInt16(data[2]) << 8)
        return (designed > 0 && designed < 0xFFFF) ? Int(designed) : nil
    }

    // MARK: - Classification Helpers

    private static func cleanBluetoothDisplayName(_ rawName: String, isAirPodsMax: Bool) -> String {
        var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasSuffix(" - find my") {
            cleaned = String(cleaned.dropLast(10)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if cleaned.lowercased().hasSuffix(" - find") {
            cleaned = String(cleaned.dropLast(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (cleaned.isEmpty && isAirPodsMax) ? "Apple AirPods Max" : cleaned
    }

    public static func isNonPeripheralHostDevice(name: String, minorType: String) -> Bool {
        let mt = minorType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mt == "mobile phone" || mt == "smartphone" || mt == "phone"
            || mt.contains("computer") || mt.contains("laptop") || mt.contains("tablet")
            || mt.contains("apple tv") || mt.contains("display") {
            return true
        }
        let n = name.lowercased()
        if n.contains("macbook") || n.contains("imac") || n.contains("mac mini")
            || n.contains("mac studio") || n.contains("mac pro")
            || n.contains("iphone") || n.contains("ipad") || n.contains("apple tv") {
            return true
        }
        return false
    }

    public static func classifyBluetoothDevice(name: String, minorType: String, isAirPods: Bool) -> DeviceCategory {
        if isAirPods { return .headphones }
        if minorType.contains("mouse") || minorType.contains("trackpad") || minorType.contains("pointing") { return .mouse }
        if minorType.contains("keyboard") { return .keyboard }
        if minorType.contains("headphone") || minorType.contains("headset") || minorType.contains("speaker") || minorType.contains("audio") { return .headphones }
        if minorType.contains("gamepad") || minorType.contains("joystick") { return .gamepad }

        let l = name.lowercased()
        if l.contains("mouse") || l.contains("mx master") || l.contains("mx anywhere") || l.contains("deathadder") || l.contains("viper") || l.contains("basilisk") || l.contains("trackpad") || l.contains("trackball") {
            return .mouse
        }
        if l.contains("keyboard") || l.contains("keychron") || l.contains("mx keys") || l.contains("mx mechanical") || l.contains("q11") || l.contains("ergo k") {
            return .keyboard
        }
        if l.contains("headphone") || l.contains("headset") || l.contains("airpods") || l.contains("buds") || l.contains("wh-1000") || l.contains("qc") || l.contains("bose") || l.contains("beats") || l.contains("sony") {
            return .headphones
        }
        if l.contains("controller") || l.contains("xbox") || l.contains("dualsense") || l.contains("dualshock") || l.contains("gamepad") {
            return .gamepad
        }
        return .generic
    }

    private static func guessBrand(name: String, pnpVid: UInt16?) -> String {
        if let vid = pnpVid {
            switch vid {
            case HardwareIdentityCatalog.appleVid: return "Apple"
            case HardwareIdentityCatalog.logitechVid: return "Logitech"
            case HardwareIdentityCatalog.razerVid: return "Razer"
            case HardwareIdentityCatalog.keychronVid: return "Keychron"
            case 0x054C: return "Sony"
            case 0x045E: return "Microsoft"
            default: break
            }
        }
        let l = name.lowercased()
        if l.contains("mx ") || l.contains("logi") { return "Logitech" }
        if l.contains("razer") || l.contains("deathadder") || l.contains("viper") { return "Razer" }
        if l.contains("keychron") || l.contains("q11") { return "Keychron" }
        if l.contains("airpods") || l.contains("apple") || l.contains("magic ") { return "Apple" }
        if l.contains("xbox") { return "Microsoft" }
        if l.contains("sony") || l.contains("dualsense") || l.contains("wh-") { return "Sony" }
        return "Wireless"
    }
}

extension BluetoothBatteryProvider: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let shouldScan = lock.withLock { !stopped && !scanningPaused && !systemSuspended }
        guard shouldScan, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiVal = RSSI.intValue
        guard rssiVal < 127 else { return }
        guard let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              mfg.count >= 29 else {
            return
        }
        ingestManufacturerData(mfg, rssi: rssiVal)
    }
}

private extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
