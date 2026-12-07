import Foundation

/// Records rolling 30-day battery snapshots per canonical device key, persists them
/// lazily/debounced to ~/Library/Application Support/ShowAllBatteries/battery_history.json,
/// and computes observed discharge ETA, average drain rate, last-charged timestamp, and charge cadence.
public final class BatteryHistoryService: @unchecked Sendable {
    public static let retentionWindow: TimeInterval = 30 * 24 * 3600
    private static let heartbeatSampleInterval: TimeInterval = 15 * 60
    private static let saveDebounceInterval: TimeInterval = 2 * 60
    private static let maxSamplesPerDevice = 2600

    private struct PersistedHistoryFile: Codable {
        var version: Int = 1
        var devices: [String: [BatterySample]] = [:]
    }

    private let lock = NSLock()
    public let historyFileURL: URL?
    private let persistEnabled: Bool
    private var samplesByKey: [String: [BatterySample]] = [:]
    private var insightsCache: [String: BatteryInsights] = [:]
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
    /// Returns the up-to-date computed insights for the device.
    @discardableResult
    public func recordReading(for device: DeviceInfo, utcNow: Date = Date()) -> BatteryInsights {
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)

        lock.lock()
        defer { lock.unlock() }

        ensureLoadedLocked(nowUtc: utcNow)

        guard device.hasBatteryReading, let rawPct = device.batteryPercent, !device.isInactive else {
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
            nowUtc: nowUtc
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
        } catch {
            // Ignore malformed history file gracefully
        }
    }

    private func saveLocked(nowUtc: Date) {
        guard persistEnabled, let url = historyFileURL else { return }
        do {
            let payload = PersistedHistoryFile(version: 1, devices: samplesByKey)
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
    /// from a chronologically sorted sequence of battery samples.
    public static func computeInsights(
        samples: [BatterySample],
        currentPercent: Int?,
        isCurrentlyCharging: Bool,
        nowUtc: Date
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

        // 2. Extract contiguous discharging segments within the last 14 days
        let drainWindowStart = nowUtc.addingTimeInterval(-14 * 24 * 3600)
        var segmentRates: [(ratePctPerHour: Double, weight: Double)] = []

        var segStartIdx: Int?
        for i in samples.indices {
            let s = samples[i]
            if s.timestampUtc < drainWindowStart { continue }

            let breaksSegment = s.isCharging
                || (segStartIdx != nil && i > 0 && s.percent > samples[i - 1].percent + 3)

            if breaksSegment {
                if let start = segStartIdx, i - 1 > start {
                    tryAddDischargeSegment(start: samples[start], end: samples[i - 1], nowUtc: nowUtc, into: &segmentRates)
                }
                segStartIdx = nil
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
