import Foundation

/// Records rolling 30-day battery snapshots per canonical device key, persists them
/// lazily/debounced to ~/Library/Application Support/ShowAllBatteries/battery_history.json,
/// and computes observed discharge ETA, average drain rate, last-charged timestamp, and charge cadence.
public final class BatteryHistoryService: @unchecked Sendable {
    public static let retentionWindow: TimeInterval = 30 * 24 * 3600
    private static let heartbeatSampleInterval: TimeInterval = 15 * 60
    private static let saveDebounceInterval: TimeInterval = 2 * 60
    public static let minSleepGapDuration: TimeInterval = 30.0
    private static let maxSamplesPerDevice = 2600
    private static let maxSleepGaps = 500

    private struct PersistedHistoryFile: Codable {
        var version: Int = 1
        var devices: [String: [BatterySample]] = [:]
        var sleepGaps: [SystemSleepGap]?
        var snapshots: [String: RecentDeviceSnapshot]?
    }

    private let lock = NSLock()
    public let historyFileURL: URL?
    private let persistEnabled: Bool
    private var samplesByKey: [String: [BatterySample]] = [:]
    private var snapshotsByKey: [String: RecentDeviceSnapshot] = [:]
    private var insightsCache: [String: BatteryInsights] = [:]
    private var sleepGaps: [SystemSleepGap] = []
    private var activeSuspendUtc: Date?
    private var loaded = false
    private var dirty = false
    private var lastSaveUtc = Date.distantPast

    public init(persistToDisk: Bool = true, customFileURL: URL? = nil) {
        self.persistEnabled = persistToDisk
        self.historyFileURL = persistToDisk ? (customFileURL ?? AppPaths.historyFileURL) : nil
    }

    deinit {
        flush()
    }

    /// Records a live device reading if battery %, charging state, or heartbeat interval changed.
    /// Also persists a lightweight `RecentDeviceSnapshot` for active devices so recently inactive
    /// devices can be surfaced for up to 7 days across restarts.
    @discardableResult
    public func recordReading(for device: DeviceInfo, utcNow: Date = Date()) -> BatteryInsights {
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)

        lock.lock()
        defer { lock.unlock() }

        ensureLoadedLocked(nowUtc: utcNow)

        if device.isInactive {
            return getOrComputeInsightsLocked(key: key, device: device, nowUtc: utcNow)
        }

        if updateRecentSnapshotLocked(key: key, device: device, nowUtc: utcNow) {
            dirty = true
        }

        guard device.hasBatteryReading, let rawPct = device.batteryPercent else {
            if dirty && persistEnabled && utcNow.timeIntervalSince(lastSaveUtc) >= Self.saveDebounceInterval {
                saveLocked(nowUtc: utcNow)
            }
            return getOrComputeInsightsLocked(key: key, device: device, nowUtc: utcNow)
        }

        let pct = min(max(rawPct, 0), 100)
        let isCharging = device.isChargingState
        var list = samplesByKey[key] ?? []

        var shouldAppend = false
        if let last = list.last {
            if utcNow >= last.timestampUtc {
                if last.percent != pct || last.isCharging != isCharging {
                    shouldAppend = true
                } else if utcNow.timeIntervalSince(last.timestampUtc) >= Self.heartbeatSampleInterval {
                    shouldAppend = true
                } else if let lastGap = sleepGaps.last, last.timestampUtc < lastGap.resumeUtc {
                    // Anchor a fresh post-wake sample immediately after Mac sleep so discharge tracking restarts cleanly
                    shouldAppend = true
                }
            }
        } else {
            shouldAppend = true
        }

        if shouldAppend {
            list.append(BatterySample(timestampUtc: utcNow, percent: pct, isCharging: isCharging))
            Self.pruneList(&list, nowUtc: utcNow)
            samplesByKey[key] = list
            dirty = true
            insightsCache.removeValue(forKey: key)
        }

        let insights = getOrComputeInsightsLocked(key: key, device: device, nowUtc: utcNow)

        if dirty && persistEnabled && utcNow.timeIntervalSince(lastSaveUtc) >= Self.saveDebounceInterval {
            saveLocked(nowUtc: utcNow)
        }

        return insights
    }

    public func getSamples(for device: DeviceInfo, range: BatteryHistoryRange, utcNow: Date = Date()) -> [BatterySample] {
        if device.isPreview {
            return Self.generatePreviewSamples(for: device, range: range, nowUtc: utcNow)
        }

        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)
        let cutoff = utcNow.addingTimeInterval(-range.duration)

        lock.lock()
        defer { lock.unlock() }

        ensureLoadedLocked(nowUtc: utcNow)
        guard let list = samplesByKey[key], !list.isEmpty else {
            return []
        }

        guard let firstInRange = list.firstIndex(where: { $0.timestampUtc >= cutoff }) else {
            return []
        }

        let startIdx = firstInRange > 0 ? firstInRange - 1 : firstInRange
        return Array(list[startIdx...])
    }

    public func getInsights(for device: DeviceInfo, utcNow: Date = Date()) -> BatteryInsights {
        if device.isPreview {
            let previewSamples = Self.generatePreviewSamples(for: device, range: .days30, nowUtc: utcNow)
            return Self.computeInsights(
                samples: previewSamples,
                currentPercent: device.batteryPercent,
                isCurrentlyCharging: device.isChargingState,
                nowUtc: utcNow
            )
        }

        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)
        lock.lock()
        defer { lock.unlock() }

        ensureLoadedLocked(nowUtc: utcNow)
        return getOrComputeInsightsLocked(key: key, device: device, nowUtc: utcNow)
    }

    /// Marks the start of a Mac sleep/suspend cycle so multi-hour sleep gaps can be recorded on resume.
    public func recordSystemSuspend(utcNow: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked(nowUtc: utcNow)
        if activeSuspendUtc == nil {
            activeSuspendUtc = utcNow
        }
    }

    /// Closes an active Mac sleep/suspend cycle and records a persisted sleep-gap marker.
    /// Idempotent when back-to-back wake notifications arrive.
    public func recordSystemResume(utcNow: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked(nowUtc: utcNow)
        guard let suspendUtc = activeSuspendUtc else { return }
        activeSuspendUtc = nil

        guard utcNow > suspendUtc, utcNow.timeIntervalSince(suspendUtc) >= Self.minSleepGapDuration else {
            return
        }

        addSleepGapLocked(SystemSleepGap(suspendUtc: suspendUtc, resumeUtc: utcNow), nowUtc: utcNow)
        dirty = true
        insightsCache.removeAll()
    }

    /// Returns chronologically sorted Mac sleep gaps within retention.
    public func getSleepGaps(utcNow: Date = Date()) -> [SystemSleepGap] {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked(nowUtc: utcNow)
        return sleepGaps
    }

    /// Returns the most recent persisted snapshot for a canonical device key if observed within `maxAge`.
    /// Falls back to synthesizing a snapshot from recorded samples for legacy v1 history files.
    public func tryGetRecentSnapshot(
        canonicalKey: String,
        maxAge: TimeInterval,
        utcNow: Date = Date()
    ) -> RecentDeviceSnapshot? {
        let key = canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let cutoff = utcNow.addingTimeInterval(-maxAge)

        lock.lock()
        defer { lock.unlock() }

        ensureLoadedLocked(nowUtc: utcNow)
        if let snap = snapshotsByKey[key], snap.lastSeenUtc >= cutoff {
            return snap
        }
        if let samples = samplesByKey[key], let last = samples.last, last.timestampUtc >= cutoff {
            return Self.trySynthesizeLegacySnapshot(canonicalKey: key, lastSample: last)
        }
        return nil
    }

    /// Returns all persisted recently-seen device snapshots within `maxAge` (e.g. 7 days),
    /// including legacy v1 sample-only entries for known canonical keys.
    public func getRecentDeviceSnapshots(
        maxAge: TimeInterval,
        utcNow: Date = Date()
    ) -> [String: RecentDeviceSnapshot] {
        let cutoff = utcNow.addingTimeInterval(-maxAge)

        lock.lock()
        defer { lock.unlock() }

        ensureLoadedLocked(nowUtc: utcNow)
        var results: [String: RecentDeviceSnapshot] = [:]

        for (key, snap) in snapshotsByKey where snap.lastSeenUtc >= cutoff {
            results[key] = snap
        }

        for (key, samples) in samplesByKey {
            if results[key] != nil { continue }
            guard let last = samples.last, last.timestampUtc >= cutoff else { continue }
            if let synthesized = Self.trySynthesizeLegacySnapshot(canonicalKey: key, lastSample: last) {
                results[key] = synthesized
            }
        }

        return results
    }

    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        if dirty && persistEnabled {
            saveLocked(nowUtc: Date())
        }
    }

    private func getOrComputeInsightsLocked(key: String, device: DeviceInfo, nowUtc: Date) -> BatteryInsights {
        if let cached = insightsCache[key] {
            return cached
        }
        let list = samplesByKey[key] ?? []
        let computed = Self.computeInsights(
            samples: list,
            currentPercent: device.batteryPercent,
            isCurrentlyCharging: device.isChargingState,
            nowUtc: nowUtc,
            sleepGaps: sleepGaps
        )
        insightsCache[key] = computed
        return computed
    }

    private func ensureLoadedLocked(nowUtc: Date) {
        guard !loaded else { return }
        loaded = true

        guard persistEnabled, let url = historyFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let parsed = try decoder.decode(PersistedHistoryFile.self, from: data)
            for (rawKey, rawSamples) in parsed.devices where !rawSamples.isEmpty {
                var sorted = rawSamples.sorted { $0.timestampUtc < $1.timestampUtc }
                Self.pruneList(&sorted, nowUtc: nowUtc)
                if !sorted.isEmpty {
                    samplesByKey[rawKey.lowercased()] = sorted
                }
            }
            if let loadedGaps = parsed.sleepGaps, !loadedGaps.isEmpty {
                let valid = loadedGaps
                    .filter { $0.resumeUtc > $0.suspendUtc && $0.duration >= Self.minSleepGapDuration }
                    .sorted { $0.suspendUtc < $1.suspendUtc }
                for gap in valid {
                    addSleepGapLocked(gap, nowUtc: nowUtc)
                }
            }
            if let loadedSnaps = parsed.snapshots, !loadedSnaps.isEmpty {
                let cutoff = nowUtc.addingTimeInterval(-Self.retentionWindow)
                for (rawKey, snap) in loadedSnaps {
                    let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !key.isEmpty, !snap.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    guard snap.lastSeenUtc >= cutoff else { continue }
                    snapshotsByKey[key] = snap
                }
            }
        } catch {
            // Ignore malformed history file gracefully
        }
    }

    private func saveLocked(nowUtc: Date) {
        guard persistEnabled, let url = historyFileURL else { return }
        do {
            let payload = PersistedHistoryFile(
                version: 1,
                devices: samplesByKey,
                sleepGaps: sleepGaps.isEmpty ? nil : sleepGaps,
                snapshots: snapshotsByKey.isEmpty ? nil : snapshotsByKey
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(payload)
            try AppPaths.atomicWrite(data, to: url)
            dirty = false
            lastSaveUtc = nowUtc
        } catch {
            // Best-effort persistence; never disrupt live monitoring
        }
    }

    private func updateRecentSnapshotLocked(key: String, device: DeviceInfo, nowUtc: Date) -> Bool {
        let trimmedName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }

        let pct = device.batteryPercent.map { min(max($0, 0), 100) }
        let left = device.leftBatteryPercent.map { min(max($0, 0), 100) }
        let right = device.rightBatteryPercent.map { min(max($0, 0), 100) }
        let casePct = device.caseBatteryPercent.map { min(max($0, 0), 100) }

        guard var existing = snapshotsByKey[key] else {
            snapshotsByKey[key] = RecentDeviceSnapshot(
                id: device.id,
                name: device.name,
                brand: device.brand,
                category: device.category,
                connectionType: device.connectionType,
                connectionLabel: device.connectionLabel,
                iconKey: device.iconKey,
                colorName: device.colorName,
                hardwareModelCode: device.hardwareModelCode,
                batteryPercent: pct,
                leftBatteryPercent: left,
                rightBatteryPercent: right,
                caseBatteryPercent: casePct,
                relativeMaxCapacityPercent: device.relativeMaxCapacityPercent,
                chargeCycleCount: device.chargeCycleCount,
                designedCycleCount: device.designedCycleCount,
                sortPriority: device.sortPriority,
                lastSeenUtc: nowUtc
            )
            return true
        }

        let changed = existing.id != device.id
            || existing.name != device.name
            || existing.brand != device.brand
            || existing.category != device.category
            || existing.connectionType != device.connectionType
            || existing.connectionLabel != device.connectionLabel
            || existing.iconKey != device.iconKey
            || existing.colorName != (device.colorName ?? existing.colorName)
            || existing.hardwareModelCode != (device.hardwareModelCode ?? existing.hardwareModelCode)
            || existing.batteryPercent != (pct ?? existing.batteryPercent)
            || existing.leftBatteryPercent != (left ?? existing.leftBatteryPercent)
            || existing.rightBatteryPercent != (right ?? existing.rightBatteryPercent)
            || existing.caseBatteryPercent != (casePct ?? existing.caseBatteryPercent)
            || existing.relativeMaxCapacityPercent != (device.relativeMaxCapacityPercent ?? existing.relativeMaxCapacityPercent)
            || existing.chargeCycleCount != (device.chargeCycleCount ?? existing.chargeCycleCount)
            || existing.designedCycleCount != (device.designedCycleCount ?? existing.designedCycleCount)
            || existing.sortPriority != device.sortPriority

        let heartbeatElapsed = nowUtc > existing.lastSeenUtc
            && nowUtc.timeIntervalSince(existing.lastSeenUtc) >= Self.heartbeatSampleInterval

        existing.id = device.id
        existing.name = device.name
        existing.brand = device.brand
        existing.category = device.category
        existing.connectionType = device.connectionType
        existing.connectionLabel = device.connectionLabel
        existing.iconKey = device.iconKey
        if let c = device.colorName, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            existing.colorName = c
        }
        if let m = device.hardwareModelCode, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            existing.hardwareModelCode = m
        }
        if let pct { existing.batteryPercent = pct }
        if let left { existing.leftBatteryPercent = left }
        if let right { existing.rightBatteryPercent = right }
        if let casePct { existing.caseBatteryPercent = casePct }
        if let cap = device.relativeMaxCapacityPercent { existing.relativeMaxCapacityPercent = cap }
        if let cyc = device.chargeCycleCount { existing.chargeCycleCount = cyc }
        if let dcyc = device.designedCycleCount { existing.designedCycleCount = dcyc }
        existing.sortPriority = device.sortPriority
        if nowUtc >= existing.lastSeenUtc { existing.lastSeenUtc = nowUtc }

        snapshotsByKey[key] = existing
        return changed || heartbeatElapsed
    }

    private func addSleepGapLocked(_ gap: SystemSleepGap, nowUtc: Date) {
        if let last = sleepGaps.last, gap.suspendUtc <= last.resumeUtc {
            let mergedStart = min(gap.suspendUtc, last.suspendUtc)
            let mergedEnd = max(gap.resumeUtc, last.resumeUtc)
            sleepGaps[sleepGaps.count - 1] = SystemSleepGap(suspendUtc: mergedStart, resumeUtc: mergedEnd)
        } else {
            sleepGaps.append(gap)
            if sleepGaps.count >= 2 && sleepGaps[sleepGaps.count - 2].suspendUtc > gap.suspendUtc {
                sleepGaps.sort { $0.suspendUtc < $1.suspendUtc }
            }
        }
        pruneSleepGapsLocked(nowUtc: nowUtc)
    }

    private func pruneSleepGapsLocked(nowUtc: Date) {
        let cutoff = nowUtc.addingTimeInterval(-Self.retentionWindow)
        if let firstValid = sleepGaps.firstIndex(where: { $0.resumeUtc >= cutoff }) {
            if firstValid > 0 {
                sleepGaps.removeFirst(firstValid)
            }
        } else {
            sleepGaps.removeAll()
        }
        if sleepGaps.count > Self.maxSleepGaps {
            sleepGaps.removeFirst(sleepGaps.count - Self.maxSleepGaps)
        }
    }

    private static func trySynthesizeLegacySnapshot(canonicalKey: String, lastSample: BatterySample) -> RecentDeviceSnapshot? {
        switch canonicalKey.lowercased() {
        case "logi_mx_master_4":
            return RecentDeviceSnapshot(
                id: "recent:logi_mx_master_4",
                name: "MX Master 4",
                brand: "Logitech",
                category: .mouse,
                connectionType: .logiBolt,
                connectionLabel: "Logi Bolt Receiver",
                iconKey: "mx_master_4",
                batteryPercent: lastSample.percent,
                sortPriority: 10,
                lastSeenUtc: lastSample.timestampUtc
            )
        case "razer_deathadder_v4_pro":
            return RecentDeviceSnapshot(
                id: "recent:razer_deathadder_v4_pro",
                name: "Razer DeathAdder V4 Pro",
                brand: "Razer",
                category: .mouse,
                connectionType: .razerHyperPolling,
                connectionLabel: "Razer HyperPolling Dongle",
                iconKey: "deathadder_v4_pro",
                batteryPercent: lastSample.percent,
                sortPriority: 20,
                lastSeenUtc: lastSample.timestampUtc
            )
        case "keychron_q11_ultra_8k":
            return RecentDeviceSnapshot(
                id: "recent:keychron_q11_ultra_8k",
                name: "Keychron Q11 Ultra 8K",
                brand: "Keychron",
                category: .keyboard,
                connectionType: .keychronUltraLink,
                connectionLabel: "Keychron Ultra-Link 8K",
                iconKey: "keychron_q11_ultra",
                batteryPercent: lastSample.percent,
                sortPriority: 30,
                lastSeenUtc: lastSample.timestampUtc
            )
        case "keychron_k1_max":
            return RecentDeviceSnapshot(
                id: "recent:keychron_k1_max",
                name: "Keychron K1 Max",
                brand: "Keychron",
                category: .keyboard,
                connectionType: .keychronUltraLink,
                connectionLabel: "Keychron Link Receiver",
                iconKey: "keychron_k_series",
                batteryPercent: lastSample.percent,
                sortPriority: 30,
                lastSeenUtc: lastSample.timestampUtc
            )
        case "apple_airpods_max":
            return RecentDeviceSnapshot(
                id: "recent:apple_airpods_max",
                name: "AirPods Max",
                brand: "Apple",
                category: .headphones,
                connectionType: .bluetooth,
                connectionLabel: "Bluetooth",
                iconKey: "airpods_max",
                batteryPercent: lastSample.percent,
                sortPriority: 40,
                lastSeenUtc: lastSample.timestampUtc
            )
        default:
            return nil
        }
    }

    public static func formatLastSeen(_ lastSeenUtc: Date, utcNow: Date = Date()) -> String {
        let elapsed = max(0, utcNow.timeIntervalSince(lastSeenUtc))
        let minutes = elapsed / 60.0
        if minutes < 1 { return "Last seen just now" }
        if minutes < 60 {
            let mins = max(1, Int(minutes))
            return "Last seen \(mins) min ago"
        }
        let hours = elapsed / 3600.0
        if hours < 24 {
            let hrs = max(1, Int(hours.rounded()))
            if hrs >= 24 { return "Last seen 1 day ago" }
            return hrs == 1 ? "Last seen 1 hr ago" : "Last seen \(hrs) hrs ago"
        }
        let days = max(1, Int((elapsed / 86400.0).rounded()))
        return days == 1 ? "Last seen 1 day ago" : "Last seen \(days) days ago"
    }

    private static func pruneList(_ list: inout [BatterySample], nowUtc: Date) {
        let cutoff = nowUtc.addingTimeInterval(-retentionWindow)
        if let firstValid = list.firstIndex(where: { $0.timestampUtc >= cutoff }) {
            if firstValid > 0 {
                list.removeFirst(firstValid)
            }
        } else {
            list.removeAll()
        }

        if list.count > maxSamplesPerDevice {
            list.removeFirst(list.count - maxSamplesPerDevice)
        }
    }

    /// Computes discharge ETA, observed drain rate, last charged time, and average charge cadence
    /// from a chronologically sorted sequence of battery samples, cleanly splitting active discharge
    /// segments across any recorded Mac sleep gaps in O(N + G) time.
    public static func computeInsights(
        samples: [BatterySample],
        currentPercent: Int?,
        isCurrentlyCharging: Bool,
        nowUtc: Date,
        sleepGaps: [SystemSleepGap]? = nil
    ) -> BatteryInsights {
        guard !samples.isEmpty else {
            return BatteryInsights()
        }

        // 1. Find Last Charged timestamp and distinct charge sessions
        var lastChargedUtc: Date?
        var chargeSessionStarts: [Date] = []
        var inChargeSession = false

        for i in samples.indices {
            let s = samples[i]
            let jumpedUpSignificantly = i > 0 && !s.isCharging && (s.percent - samples[i - 1].percent) >= 8

            if s.isCharging || jumpedUpSignificantly {
                lastChargedUtc = s.timestampUtc
                if !inChargeSession {
                    if let prev = chargeSessionStarts.last {
                        if s.timestampUtc.timeIntervalSince(prev) / 3600.0 >= 4.0 {
                            chargeSessionStarts.append(s.timestampUtc)
                        }
                    } else {
                        chargeSessionStarts.append(s.timestampUtc)
                    }
                    inChargeSession = true
                }
            } else if inChargeSession, let lastChg = lastChargedUtc {
                if s.timestampUtc.timeIntervalSince(lastChg) / 60.0 >= 30.0 {
                    inChargeSession = false
                }
            }
        }

        var avgHoursBetweenCharges: Double?
        if chargeSessionStarts.count >= 2 {
            var totalGapHours = 0.0
            var gaps = 0
            for i in 1..<chargeSessionStarts.count {
                let gapH = chargeSessionStarts[i].timeIntervalSince(chargeSessionStarts[i - 1]) / 3600.0
                if gapH >= 4.0 {
                    totalGapHours += gapH
                    gaps += 1
                }
            }
            if gaps > 0 {
                avgHoursBetweenCharges = totalGapHours / Double(gaps)
            }
        }

        // 2. Extract contiguous discharging segments within the last 14 days, splitting across sleep gaps in O(N + G)
        let drainWindowStart = nowUtc.addingTimeInterval(-14 * 24 * 3600)
        var segmentRates: [(ratePctPerHour: Double, weight: Double)] = []

        var segStartIdx: Int?
        var gapIdx = 0
        let gaps = sleepGaps ?? []

        for i in samples.indices {
            let s = samples[i]
            if s.timestampUtc < drainWindowStart { continue }

            var crossedSleepGap = false
            if !gaps.isEmpty, segStartIdx != nil, i > 0 {
                let prevT = samples[i - 1].timestampUtc
                let currT = s.timestampUtc
                while gapIdx < gaps.count && gaps[gapIdx].resumeUtc <= prevT {
                    gapIdx += 1
                }
                if gapIdx < gaps.count && gaps[gapIdx].suspendUtc < currT && gaps[gapIdx].resumeUtc > prevT {
                    crossedSleepGap = true
                }
            }

            if s.isCharging {
                if let start = segStartIdx, i - 1 > start {
                    tryAddDischargeSegment(start: samples[start], end: samples[i - 1], nowUtc: nowUtc, into: &segmentRates)
                }
                segStartIdx = nil
            } else if let start = segStartIdx, i > 0, (crossedSleepGap || s.percent > samples[i - 1].percent + 3) {
                if i - 1 > start {
                    tryAddDischargeSegment(start: samples[start], end: samples[i - 1], nowUtc: nowUtc, into: &segmentRates)
                }
                // Start the fresh post-wake (or post-off-Mac-charge) discharging segment right at this sample
                segStartIdx = i
            } else if segStartIdx == nil {
                segStartIdx = i
            }
        }

        if let start = segStartIdx, samples.count - 1 > start {
            tryAddDischargeSegment(start: samples[start], end: samples[samples.count - 1], nowUtc: nowUtc, into: &segmentRates)
        }

        var drainPctPerHour: Double?
        if !segmentRates.isEmpty {
            let weightedSum = segmentRates.reduce(0.0) { $0 + ($1.ratePctPerHour * $1.weight) }
            let totalWeight = segmentRates.reduce(0.0) { $0 + $1.weight }
            if totalWeight > 0 {
                drainPctPerHour = weightedSum / totalWeight
            }
        }

        // 3. Discharge ETA
        var dischargeEtaText: String?
        if !isCurrentlyCharging, let pct = currentPercent, pct > 0, let rate = drainPctPerHour, rate > 0 {
            let hoursRemaining = Double(pct) / rate
            dischargeEtaText = formatRemainingDuration(hours: hoursRemaining)
        }

        // 4. Human-readable Drain Rate, Last Charged, Charge Cadence
        let flatAtFull = !isCurrentlyCharging && currentPercent == 100 && samples.allSatisfy { $0.percent == 100 }
        var drainRateText = flatAtFull ? "No drain observed" : "Collecting data"
        var drainRateSubtitle = flatAtFull
            ? "Battery has stayed at 100% (idle or charge complete)"
            : "Needs at least 2% discharge over 15+ min"

        if let rate = drainPctPerHour {
            let perDay = rate * 24.0
            if perDay < 30.0 {
                drainRateText = "~\(formatUpToOneDecimal(perDay))% / day"
                drainRateSubtitle = "Observed ~\(formatUpToTwoDecimals(rate))% per hour average drain"
            } else {
                drainRateText = "~\(formatUpToOneDecimal(rate))% / hr"
                drainRateSubtitle = "Full 100% cycle lasts ~\(formatShortSpan(hours: 100.0 / rate))"
            }
        }

        var lastChargedText = isCurrentlyCharging ? "Charging now" : "Not recorded"
        var lastChargedSubtitle = isCurrentlyCharging
            ? "Active charging session in progress"
            : "Will update once a charge cycle is seen"

        if !isCurrentlyCharging, let lastChg = lastChargedUtc {
            lastChargedText = formatRelativeTimeAgo(elapsed: nowUtc.timeIntervalSince(lastChg))
            lastChargedSubtitle = lastChargedDateFormatter.string(from: lastChg)
        }

        let cadenceText = avgHoursBetweenCharges.map { "Every \(formatShortSpan(hours: $0))" } ?? "Needs 2+ charges"

        return BatteryInsights(
            dischargeEtaText: dischargeEtaText,
            drainPercentPerHour: drainPctPerHour,
            drainRateDisplayText: drainRateText,
            drainRateSubtitle: drainRateSubtitle,
            lastChargedUtc: lastChargedUtc,
            lastChargedDisplayText: lastChargedText,
            lastChargedSubtitle: lastChargedSubtitle,
            averageHoursBetweenCharges: avgHoursBetweenCharges,
            chargeCadenceDisplayText: cadenceText,
            sampleCount: samples.count
        )
    }

    private static func tryAddDischargeSegment(
        start: BatterySample,
        end: BatterySample,
        nowUtc: Date,
        into results: inout [(ratePctPerHour: Double, weight: Double)]
    ) {
        let elapsedHours = end.timestampUtc.timeIntervalSince(start.timestampUtc) / 3600.0
        let drop = start.percent - end.percent

        guard elapsedHours >= 0.25, drop >= 2 else { return }

        let rate = Double(drop) / elapsedHours
        guard rate >= 0.03, rate <= 65.0 else { return }

        let ageDays = max(0.0, nowUtc.timeIntervalSince(end.timestampUtc) / (24.0 * 3600.0))
        let recencyWeight = exp(-ageDays / 4.0)
        let confidenceWeight = min(3.0, Double(drop) / 5.0)
        results.append((rate, recencyWeight * confidenceWeight))
    }

    public static func formatRemainingDuration(hours: Double) -> String {
        if hours < 1.0 {
            let mins = max(1, Int((hours * 60.0).rounded()))
            return "~\(mins) min left"
        }
        if hours < 10.0 {
            var wholeHrs = Int(floor(hours))
            var remMins = Int(((hours - Double(wholeHrs)) * 60.0).rounded())
            if remMins == 60 {
                wholeHrs += 1
                remMins = 0
            }
            return remMins > 0 ? "~\(wholeHrs) hr \(remMins) min left" : "~\(wholeHrs) hrs left"
        }
        if hours < 48.0 {
            return "~\(Int(hours.rounded())) hrs left"
        }
        let days = hours / 24.0
        if days < 10.0 {
            return "~\(formatUpToOneDecimal(days)) days left"
        }
        return "~\(Int(days.rounded())) days left"
    }

    private static func formatShortSpan(hours: Double) -> String {
        if hours < 1.0 { return "\(max(1, Int((hours * 60.0).rounded()))) min" }
        if hours < 48.0 { return "\(formatUpToOneDecimal(hours)) hrs" }
        let days = hours / 24.0
        return days < 10.0 ? "\(formatUpToOneDecimal(days)) days" : "\(Int(days.rounded())) days"
    }

    private static func formatRelativeTimeAgo(elapsed: TimeInterval) -> String {
        let minutes = elapsed / 60.0
        if minutes < 2 { return "Just now" }
        if minutes < 60 { return "\(Int(minutes)) min ago" }
        let hours = elapsed / 3600.0
        if hours < 24 {
            let h = Int(hours.rounded())
            return h == 1 ? "1 hr ago" : "\(h) hrs ago"
        }
        let d = Int((elapsed / (24.0 * 3600.0)).rounded())
        return d == 1 ? "Yesterday" : "\(d) days ago"
    }

    private static func formatUpToOneDecimal(_ value: Double) -> String {
        let rounded = (value * 10.0).rounded() / 10.0
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }

    private static func formatUpToTwoDecimals(_ value: Double) -> String {
        let rounded = (value * 100.0).rounded() / 100.0
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        if (rounded * 10.0) == (rounded * 10.0).rounded() {
            return String(format: "%.1f", rounded)
        }
        return String(format: "%.2f", rounded)
    }

    private static let lastChargedDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f
    }()

    /// Generates realistic deterministic sample history for Preview Mode devices.
    public static func generatePreviewSamples(
        for device: DeviceInfo,
        range: BatteryHistoryRange,
        nowUtc: Date
    ) -> [BatterySample] {
        let drainPerHour: Double = switch device.category {
        case .headphones: 3.2
        case .keyboard: 0.45
        case .laptop: 8.5
        default: 0.55
        }

        let targetEndPct = device.batteryPercent ?? 65
        let endCharging = device.isChargingState
        let totalHours = range.duration / 3600.0
        let points: Int = switch range {
        case .hours24: 36
        case .days7: 56
        case .days30: 72
        }

        var reversed: [BatterySample] = []
        reversed.reserveCapacity(points + 1)

        var pct = Double(targetEndPct)
        var charging = endCharging
        let stepHours = totalHours / Double(points)

        reversed.append(BatterySample(timestampUtc: nowUtc, percent: Int(pct.rounded()), isCharging: charging))

        for i in 1...points {
            let t = nowUtc.addingTimeInterval(-stepHours * Double(i) * 3600.0)
            if charging {
                pct -= max(8.0, stepHours * 38.0)
                if pct <= 20.0 {
                    pct = 18.0 + Double((i * 7) % 8)
                    charging = false
                }
            } else {
                pct += drainPerHour * stepHours
                if pct >= 99.0 {
                    pct = 100.0
                    charging = true
                }
            }
            pct = min(max(pct, 12.0), 100.0)
            reversed.append(BatterySample(timestampUtc: t, percent: Int(pct.rounded()), isCharging: charging))
        }

        reversed.reverse()
        return reversed
    }
}
