import CoreFoundation
import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

/// Zero-permission host HID idle-time helpers used by wireless dongle providers to avoid
/// waking sleeping peripherals over RF while the user is away or idle (even when macOS
/// display/system sleep assertions keep the host awake overnight).
public enum SystemInputIdle {
    public static func secondsSinceLastInput(for category: DeviceCategory) -> TimeInterval? {
        let eventTypes: [CGEventType]
        switch category {
        case .mouse:
            eventTypes = [
                .mouseMoved,
                .leftMouseDown,
                .rightMouseDown,
                .otherMouseDown,
                .scrollWheel,
                .leftMouseDragged,
                .rightMouseDragged
            ]
        case .keyboard:
            eventTypes = [.keyDown, .flagsChanged]
        default:
            return globalHidIdleSeconds()
        }

        var best: TimeInterval?
        for eventType in eventTypes {
            let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
            if seconds.isFinite && seconds >= 0 {
                best = best.map { min($0, seconds) } ?? seconds
            }
        }
        return best ?? globalHidIdleSeconds()
    }

    public static func globalHidIdleSeconds() -> TimeInterval? {
        guard let matching = IOServiceMatching("IOHIDSystem") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        guard let prop = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else {
            return nil
        }
        let seconds = prop.doubleValue / 1_000_000_000.0
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }
}

public struct HidUsagePair: Sendable, Equatable, Hashable {
    public let usagePage: UInt16
    public let usage: UInt16

    public init(usagePage: UInt16, usage: UInt16) {
        self.usagePage = usagePage
        self.usage = usage
    }
}

public struct HidDeviceDescriptor: Sendable, Equatable {
    public let devicePath: String
    public let registryEntryId: UInt64
    public let locationId: UInt32
    public let vendorId: UInt16
    public let productId: UInt16
    public let versionNumber: UInt16
    public let usagePage: UInt16
    public let usage: UInt16
    public let usagePairs: [HidUsagePair]
    public let inputReportByteLength: Int
    public let outputReportByteLength: Int
    public let featureReportByteLength: Int
    public let manufacturer: String
    public let product: String
    public let transport: String

    public init(
        devicePath: String,
        registryEntryId: UInt64 = 0,
        locationId: UInt32 = 0,
        vendorId: UInt16,
        productId: UInt16,
        versionNumber: UInt16 = 0,
        usagePage: UInt16,
        usage: UInt16,
        usagePairs: [HidUsagePair] = [],
        inputReportByteLength: Int = 0,
        outputReportByteLength: Int = 0,
        featureReportByteLength: Int = 0,
        manufacturer: String = "",
        product: String = "",
        transport: String = "USB"
    ) {
        self.devicePath = devicePath
        self.registryEntryId = registryEntryId
        self.locationId = locationId
        self.vendorId = vendorId
        self.productId = productId
        self.versionNumber = versionNumber
        self.usagePage = usagePage
        self.usage = usage
        self.usagePairs = usagePairs.isEmpty ? [HidUsagePair(usagePage: usagePage, usage: usage)] : usagePairs
        self.inputReportByteLength = inputReportByteLength
        self.outputReportByteLength = outputReportByteLength
        self.featureReportByteLength = featureReportByteLength
        self.manufacturer = manufacturer
        self.product = product
        self.transport = transport
    }

    public func supportsUsage(page: UInt16, usage: UInt16) -> Bool {
        (self.usagePage == page && self.usage == usage)
            || usagePairs.contains { $0.usagePage == page && $0.usage == usage }
    }

    public func supportsUsagePage(_ page: UInt16) -> Bool {
        self.usagePage == page || usagePairs.contains { $0.usagePage == page }
    }
}

public enum HidAccessStatus: String, Sendable {
    case granted = "Granted"
    case denied = "Denied"
    case unknown = "Not Determined"
}

/// Open HID device handle normalizing numbered (reportID != 0) and unnumbered (reportID == 0)
/// reports so byte 0 is always the HID report ID across providers.
public protocol HidDeviceSession: AnyObject, Sendable {
    var descriptor: HidDeviceDescriptor { get }
    func drainInput(maxPackets: Int)
    func writeOutputReport(_ report: [UInt8]) -> Bool
    func readInputReport(timeoutMs: Int) -> [UInt8]?
    func setOutputReportAndRead(
        _ outputReport: [UInt8],
        matcher: ([UInt8]) -> Bool,
        timeoutMs: Int
    ) -> [UInt8]?
    func setFeatureReport(_ report: [UInt8]) -> Bool
    func getFeatureReport(reportId: UInt8, length: Int) -> [UInt8]?
    func close()
}

public protocol HidTransport: Sendable {
    func enumerateDevices(vendorId: UInt16?) -> [HidDeviceDescriptor]
    func openReadWrite(_ descriptor: HidDeviceDescriptor) -> HidDeviceSession?
    func openFeature(_ descriptor: HidDeviceDescriptor) -> HidDeviceSession?
}

/// Real macOS `IOKit.hid` implementation. Opens devices non-exclusively (`kIOHIDOptionsTypeNone`)
/// to coexist cleanly alongside Logi Options+, Razer Synapse, and Keychron Launcher.
/// Coalesces parallel HID enumerations within a short 2 s window and caches per-attach
/// `HidDeviceDescriptor` metadata by `IORegistryEntryID` so steady-state polls across
/// Logitech, Razer, and Keychron share one `IOHIDManager` walk instead of three.
public final class IOKitHidTransport: HidTransport, @unchecked Sendable {
    public static let shared = IOKitHidTransport()
    public static let defaultCoalesceInterval: TimeInterval = 2.0

    private let cacheLock = NSLock()
    private let coalesceInterval: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let customEnumerator: (@Sendable () -> [HidDeviceDescriptor])?
    private var cachedSnapshot: [HidDeviceDescriptor]?
    private var cachedSnapshotUtc: Date = .distantPast
    private var descriptorCacheByEntryId: [UInt64: HidDeviceDescriptor] = [:]

    public init(coalesceInterval: TimeInterval = defaultCoalesceInterval) {
        self.coalesceInterval = max(0, coalesceInterval)
        self.nowProvider = Date.init
        self.customEnumerator = nil
    }

    internal init(
        coalesceInterval: TimeInterval = defaultCoalesceInterval,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        enumerator: @escaping @Sendable () -> [HidDeviceDescriptor]
    ) {
        self.coalesceInterval = max(0, coalesceInterval)
        self.nowProvider = nowProvider
        self.customEnumerator = enumerator
    }

    /// Immediately invalidates the short-lived `IOHIDManager` present-device coalesce cache
    /// on USB/Bluetooth hot-plug or OS resume.
    public func invalidateDeviceCache() {
        cacheLock.withLock {
            cachedSnapshot = nil
            cachedSnapshotUtc = .distantPast
        }
    }

    public static func inputMonitoringAccessStatus() -> HidAccessStatus {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .unknown
        }
    }

    @discardableResult
    public static func requestInputMonitoringAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    public func enumerateDevices(vendorId: UInt16? = nil) -> [HidDeviceDescriptor] {
        let snapshot = getPresentDescriptors()
        guard let vid = vendorId else { return snapshot }
        return snapshot.filter { $0.vendorId == vid }
    }

    private func getPresentDescriptors() -> [HidDeviceDescriptor] {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        let now = nowProvider()
        if coalesceInterval > 0,
           let cached = cachedSnapshot,
           now.timeIntervalSince(cachedSnapshotUtc) < coalesceInterval {
            return cached
        }

        let fresh: [HidDeviceDescriptor]
        if let customEnumerator {
            fresh = customEnumerator().sorted { $0.devicePath < $1.devicePath }
        } else {
            fresh = enumerateAllFromIOKitLocked()
        }

        cachedSnapshot = fresh
        cachedSnapshotUtc = nowProvider()
        return fresh
    }

    private func enumerateAllFromIOKitLocked() -> [HidDeviceDescriptor] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)

        // Open without seizing; enumeration works even without Input Monitoring permission
        _ = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            descriptorCacheByEntryId.removeAll(keepingCapacity: true)
            return []
        }

        var results: [HidDeviceDescriptor] = []
        results.reserveCapacity(deviceSet.count)
        var activeEntryIds: Set<UInt64> = []
        activeEntryIds.reserveCapacity(deviceSet.count)

        for device in deviceSet {
            let service = IOHIDDeviceGetService(device)
            var entryId: UInt64 = 0
            if service != IO_OBJECT_NULL {
                IORegistryEntryGetRegistryEntryID(service, &entryId)
            }
            if entryId != 0 {
                activeEntryIds.insert(entryId)
                if let cached = descriptorCacheByEntryId[entryId] {
                    results.append(cached)
                    continue
                }
            }
            if let desc = Self.makeDescriptor(from: device) {
                if entryId != 0 {
                    descriptorCacheByEntryId[entryId] = desc
                }
                results.append(desc)
            }
        }

        if descriptorCacheByEntryId.count > activeEntryIds.count {
            descriptorCacheByEntryId = descriptorCacheByEntryId.filter { activeEntryIds.contains($0.key) }
        }

        return results.sorted { $0.devicePath < $1.devicePath }
    }

    public func openReadWrite(_ descriptor: HidDeviceDescriptor) -> HidDeviceSession? {
        guard let device = findIOHIDDevice(for: descriptor) else { return nil }
        return IOKitHidSession(device: device, descriptor: descriptor, registerInputCallback: true)
    }

    public func openFeature(_ descriptor: HidDeviceDescriptor) -> HidDeviceSession? {
        guard let device = findIOHIDDevice(for: descriptor) else { return nil }
        return IOKitHidSession(device: device, descriptor: descriptor, registerInputCallback: false)
    }

    private func findIOHIDDevice(for descriptor: HidDeviceDescriptor) -> IOHIDDevice? {
        if descriptor.registryEntryId != 0,
           let matching = IORegistryEntryIDMatching(descriptor.registryEntryId) {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            if service != IO_OBJECT_NULL {
                defer { IOObjectRelease(service) }
                if let dev = IOHIDDeviceCreate(kCFAllocatorDefault, service) {
                    return dev
                }
            }
        }
        return nil
    }

    static func makeDescriptor(from device: IOHIDDevice) -> HidDeviceDescriptor? {
        let service = IOHIDDeviceGetService(device)
        var entryId: UInt64 = 0
        if service != IO_OBJECT_NULL {
            IORegistryEntryGetRegistryEntryID(service, &entryId)
        }

        let vid = UInt16(clamping: intProperty(device, kIOHIDVendorIDKey) ?? 0)
        let pid = UInt16(clamping: intProperty(device, kIOHIDProductIDKey) ?? 0)
        let ver = UInt16(clamping: intProperty(device, kIOHIDVersionNumberKey) ?? 0)
        let loc = UInt32(truncatingIfNeeded: intProperty(device, kIOHIDLocationIDKey) ?? 0)
        let usagePage = UInt16(clamping: intProperty(device, kIOHIDPrimaryUsagePageKey) ?? 0)
        let usage = UInt16(clamping: intProperty(device, kIOHIDPrimaryUsageKey) ?? 0)
        let maxIn = max(0, intProperty(device, kIOHIDMaxInputReportSizeKey) ?? 0)
        let maxOut = max(0, intProperty(device, kIOHIDMaxOutputReportSizeKey) ?? 0)
        let maxFeat = max(0, intProperty(device, kIOHIDMaxFeatureReportSizeKey) ?? 0)
        let mfg = stringProperty(device, kIOHIDManufacturerKey) ?? ""
        let prod = stringProperty(device, kIOHIDProductKey) ?? ""
        let transport = stringProperty(device, kIOHIDTransportKey) ?? ""

        var pairs: [HidUsagePair] = []
        if let rawPairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] {
            for p in rawPairs {
                if let up = p[kIOHIDDeviceUsagePageKey as String] as? Int,
                   let u = p[kIOHIDDeviceUsageKey as String] as? Int {
                    pairs.append(HidUsagePair(usagePage: UInt16(clamping: up), usage: UInt16(clamping: u)))
                }
            }
        }

        let path = String(
            format: "iokit://vid_%04x&pid_%04x&loc_%08x&up_%04x&u_%04x&id_%llx",
            vid, pid, loc, usagePage, usage, entryId
        )

        return HidDeviceDescriptor(
            devicePath: path,
            registryEntryId: entryId,
            locationId: loc,
            vendorId: vid,
            productId: pid,
            versionNumber: ver,
            usagePage: usagePage,
            usage: usage,
            usagePairs: pairs,
            inputReportByteLength: maxIn,
            outputReportByteLength: maxOut,
            featureReportByteLength: maxFeat,
            manufacturer: mfg.trimmingCharacters(in: .whitespacesAndNewlines),
            product: prod.trimmingCharacters(in: .whitespacesAndNewlines),
            transport: transport
        )
    }

    private static func intProperty(_ device: IOHIDDevice, _ key: String) -> Int? {
        guard let val = IOHIDDeviceGetProperty(device, key as CFString) else { return nil }
        return (val as? NSNumber)?.intValue
    }

    private static func stringProperty(_ device: IOHIDDevice, _ key: String) -> String? {
        IOHIDDeviceGetProperty(device, key as CFString) as? String
    }
}

private final class IOKitHidSession: HidDeviceSession, @unchecked Sendable {
    let descriptor: HidDeviceDescriptor
    private let device: IOHIDDevice
    private let registerInputCallback: Bool
    private let condition = NSCondition()
    private var queue: [[UInt8]] = []
    private var inputBuffer: UnsafeMutablePointer<UInt8>?
    private var inputBufferSize = 0
    private var runLoop: CFRunLoop?
    private var runLoopThread: Thread?
    private var closed = false
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let stoppedSemaphore = DispatchSemaphore(value: 0)
    private var isScheduled = false

    init?(device: IOHIDDevice, descriptor: HidDeviceDescriptor, registerInputCallback: Bool) {
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            return nil
        }

        self.device = device
        self.descriptor = descriptor
        self.registerInputCallback = registerInputCallback

        if registerInputCallback {
            let bufSize = max(64, descriptor.inputReportByteLength + 1)
            self.inputBufferSize = bufSize
            self.inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
            self.inputBuffer?.initialize(repeating: 0, count: bufSize)

            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(
                device,
                self.inputBuffer!,
                bufSize,
                { context, _, _, _, reportID, report, reportLength in
                    guard let context, reportLength > 0 else { return }
                    let session = Unmanaged<IOKitHidSession>.fromOpaque(context).takeUnretainedValue()
                    session.enqueueReport(reportID: reportID, pointer: report, length: reportLength)
                },
                selfPtr
            )

            let thread = Thread { [weak self] in
                guard let self else { return }
                let rl = CFRunLoopGetCurrent()!
                self.condition.lock()
                self.runLoop = rl
                self.condition.unlock()

                IOHIDDeviceScheduleWithRunLoop(self.device, rl, CFRunLoopMode.defaultMode.rawValue)
                self.isScheduled = true
                self.readySemaphore.signal()
                CFRunLoopRun()
                IOHIDDeviceUnscheduleFromRunLoop(self.device, rl, CFRunLoopMode.defaultMode.rawValue)
                self.isScheduled = false
                self.stoppedSemaphore.signal()
            }
            thread.name = "ShowAllBatteries.HID.\(String(format: "%04X", descriptor.productId))"
            thread.qualityOfService = .utility
            self.runLoopThread = thread
            thread.start()
            _ = readySemaphore.wait(timeout: .now() + .milliseconds(500))
        }
    }

    deinit {
        close()
    }

    private func enqueueReport(reportID: UInt32, pointer: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        let raw = Array(UnsafeBufferPointer(start: pointer, count: Int(length)))
        let normalized: [UInt8]
        if reportID == 0 {
            // Unnumbered report on macOS omits the leading 0x00 Report ID byte; prepend it for canonical layout.
            normalized = [0x00] + raw
        } else if let first = raw.first, first == UInt8(truncatingIfNeeded: reportID) {
            normalized = raw
        } else {
            normalized = [UInt8(truncatingIfNeeded: reportID)] + raw
        }

        condition.lock()
        if queue.count < 64 {
            queue.append(normalized)
        }
        condition.signal()
        condition.unlock()
    }

    func drainInput(maxPackets: Int) {
        condition.lock()
        if queue.count <= maxPackets {
            queue.removeAll(keepingCapacity: true)
        } else {
            queue.removeFirst(maxPackets)
        }
        condition.unlock()
    }

    func writeOutputReport(_ report: [UInt8]) -> Bool {
        guard !report.isEmpty else { return false }
        let reportId = report[0]
        if reportId == 0 {
            // Strip canonical leading 0x00 for unnumbered macOS reports when length exceeds maxOutputReportSize
            let payload: [UInt8]
            if descriptor.outputReportByteLength > 0 && report.count == descriptor.outputReportByteLength + 1 {
                payload = Array(report.dropFirst())
            } else {
                payload = report.count > 1 ? Array(report.dropFirst()) : report
            }
            return payload.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return false }
                return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, base, payload.count) == kIOReturnSuccess
            }
        } else {
            return report.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return false }
                return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportId), base, report.count) == kIOReturnSuccess
            }
        }
    }

    func readInputReport(timeoutMs: Int) -> [UInt8]? {
        let deadline = Date(timeIntervalSinceNow: Double(max(1, timeoutMs)) / 1000.0)
        condition.lock()
        defer { condition.unlock() }

        while queue.isEmpty && !closed {
            if !condition.wait(until: deadline) {
                return nil
            }
        }
        guard !queue.isEmpty else { return nil }
        return queue.removeFirst()
    }

    func setOutputReportAndRead(
        _ outputReport: [UInt8],
        matcher: ([UInt8]) -> Bool,
        timeoutMs: Int
    ) -> [UInt8]? {
        // Input callback is already continuously armed on the session's run loop thread!
        guard writeOutputReport(outputReport) else { return nil }

        let deadline = Date(timeIntervalSinceNow: Double(max(1, timeoutMs)) / 1000.0)
        for _ in 0..<8 {
            let remainingMs = Int(deadline.timeIntervalSinceNow * 1000.0)
            if remainingMs <= 0 { break }
            guard let pkt = readInputReport(timeoutMs: remainingMs) else { return nil }
            if matcher(pkt) {
                return pkt
            }
        }
        return nil
    }

    func setFeatureReport(_ report: [UInt8]) -> Bool {
        guard !report.isEmpty else { return false }
        let reportId = report[0]
        if reportId == 0 {
            // macOS Razer/unnumbered feature reports have MaxFeatureReportSize == 90 (without leading 0x00)
            let stripPrefix = descriptor.featureReportByteLength > 0
                && report.count == descriptor.featureReportByteLength + 1
            let payload = stripPrefix ? Array(report.dropFirst()) : (report.count == 91 ? Array(report.dropFirst()) : report)
            return payload.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return false }
                return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0, base, payload.count) == kIOReturnSuccess
            }
        } else {
            return report.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return false }
                return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, CFIndex(reportId), base, report.count) == kIOReturnSuccess
            }
        }
    }

    func getFeatureReport(reportId: UInt8, length: Int) -> [UInt8]? {
        guard length > 0 else { return nil }
        if reportId == 0 {
            let nativeLen = (descriptor.featureReportByteLength > 0 && length == descriptor.featureReportByteLength + 1)
                ? descriptor.featureReportByteLength
                : (length == 91 ? 90 : length)
            var raw = [UInt8](repeating: 0, count: nativeLen)
            var cfLen = CFIndex(nativeLen)
            let status = raw.withUnsafeMutableBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0, base, &cfLen)
            }
            guard status == kIOReturnSuccess else { return nil }
            if nativeLen == length - 1 {
                return [0x00] + raw
            }
            return raw
        } else {
            var raw = [UInt8](repeating: 0, count: length)
            raw[0] = reportId
            var cfLen = CFIndex(length)
            let status = raw.withUnsafeMutableBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(reportId), base, &cfLen)
            }
            guard status == kIOReturnSuccess else { return nil }
            return raw
        }
    }

    func close() {
        condition.lock()
        if closed {
            condition.unlock()
            return
        }
        closed = true
        let rl = runLoop
        condition.broadcast()
        condition.unlock()

        if registerInputCallback {
            IOHIDDeviceRegisterInputReportCallback(device, inputBuffer ?? UnsafeMutablePointer<UInt8>.allocate(capacity: 1), 0, nil, nil)
            if let rl {
                CFRunLoopStop(rl)
                _ = stoppedSemaphore.wait(timeout: .now() + .milliseconds(400))
            }
            if let buf = inputBuffer {
                buf.deallocate()
                inputBuffer = nil
            }
        }

        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}

/// Watches USB & Bluetooth HID device attach/detach events via `IOHIDManager`
/// (macOS equivalent of Win32 `WM_DEVICECHANGE`).
public final class HidHotplugMonitor: @unchecked Sendable {
    private let onChanged: @Sendable () -> Void
    private var manager: IOHIDManager?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private let lock = NSLock()
    private var started = false
    private var initialEnumerationComplete = false
    private let stoppedSemaphore = DispatchSemaphore(value: 0)

    public init(onChanged: @escaping @Sendable () -> Void) {
        self.onChanged = onChanged
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        let thread = Thread { [weak self] in
            guard let self else { return }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatching(mgr, nil)
            let ctx = Unmanaged.passUnretained(self).toOpaque()

            IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, _ in
                guard let context else { return }
                let monitor = Unmanaged<HidHotplugMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.handleEvent()
            }, ctx)

            IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, _ in
                guard let context else { return }
                let monitor = Unmanaged<HidHotplugMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.handleEvent()
            }, ctx)

            let rl = CFRunLoopGetCurrent()!
            self.lock.lock()
            self.manager = mgr
            self.runLoop = rl
            self.lock.unlock()

            IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

            // Suppress the burst of initial matching callbacks during startup enumeration
            let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 1.5, 0, 0, 0) { [weak self] _ in
                self?.markReady()
            }
            if let timer {
                CFRunLoopAddTimer(rl, timer, CFRunLoopMode.defaultMode)
            }

            CFRunLoopRun()

            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            self.stoppedSemaphore.signal()
        }
        thread.name = "ShowAllBatteries.Hotplug"
        thread.qualityOfService = .utility
        self.thread = thread
        thread.start()
    }

    private func markReady() {
        lock.lock()
        initialEnumerationComplete = true
        lock.unlock()
    }

    private func handleEvent() {
        lock.lock()
        let ready = initialEnumerationComplete
        lock.unlock()
        if ready {
            onChanged()
        }
    }

    public func stop() {
        lock.lock()
        guard started else {
            lock.unlock()
            return
        }
        started = false
        let rl = runLoop
        runLoop = nil
        manager = nil
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
            _ = stoppedSemaphore.wait(timeout: .now() + .milliseconds(400))
        }
    }
}
