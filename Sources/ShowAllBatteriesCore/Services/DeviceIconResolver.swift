import Foundation

/// Locked-in studio artwork perspective standard across Show All Batteries:
/// - `standard`: Straight-on / top-down view when the device is in use on the dashboard (and tray flyout / notices).
/// - `charging`: Three-quarter perspective when the device is actively charging (dashboard & detail view).
/// - `detail`: Three-quarter hero perspective when viewing a device's detail page while not charging
///   (falls back cleanly to `charging` for devices that share one 3/4 asset).
public enum DeviceArtworkPose: String, Sendable, Equatable, Hashable {
    case standard
    case charging
    case detail
}

/// Resolves device icon keys and local artwork file URLs.
/// Supports local Logi Options+ macOS depots & `devio_cache` XML when present (including native ImageIO WebP!),
/// color-graded Apple AirPods Max PNGs, and bundled studio PNG resources.
public final class DeviceIconResolver: @unchecked Sendable {
    public static let shared = DeviceIconResolver()

    private let lock = NSLock()
    private lazy var logiCatalog = LogiOptionsCatalog.load()
    private var urlCache: [String: URL?] = [:]
    private let artworkCache: DeviceArtworkCache

    public init(artworkCache: DeviceArtworkCache = .shared) {
        self.artworkCache = artworkCache
    }

    public static func resolveIconKey(
        name: String,
        brand: String,
        category: DeviceCategory,
        logiPid: UInt16? = nil,
        logiExtModel: UInt8? = nil,
        deviceIdOrMac: String? = nil,
        explicitIconKey: String? = nil
    ) -> String {
        shared.resolveKey(
            name: name,
            brand: brand,
            category: category,
            logiPid: logiPid,
            logiExtModel: logiExtModel,
            deviceIdOrMac: deviceIdOrMac,
            explicitIconKey: explicitIconKey
        )
    }

    public func resolveKey(
        name: String,
        brand: String,
        category: DeviceCategory,
        logiPid: UInt16? = nil,
        logiExtModel: UInt8? = nil,
        deviceIdOrMac: String? = nil,
        explicitIconKey: String? = nil
    ) -> String {
        if let explicit = explicitIconKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           !explicit.lowercased().hasPrefix("generic") {
            return explicit
        }

        let n = name.lowercased()
        let isLogitech = brand.caseInsensitiveCompare("Logitech") == .orderedSame
            || logiPid != nil
            || n.contains("mx master")
            || n.contains("mx anywhere")
            || n.contains("mx keys")
            || n.contains("mx vertical")
            || n.contains("mx ergo")
            || n.contains("mx mechanical")
            || n.contains("logi")

        if isLogitech {
            let fallback = Self.resolveBundledLogitechFallback(n)
            lock.lock()
            let catalog = logiCatalog
            lock.unlock()
            if let match = catalog.resolve(deviceName: name, pid: logiPid, extModel: logiExtModel, deviceIdOrMac: deviceIdOrMac) {
                let extPart = match.extendedModel.map(String.init) ?? ""
                return "logi:\(match.depot):\(extPart)|\(fallback)"
            }
            if !fallback.isEmpty {
                return fallback
            }
        }

        if n.contains("deathadder") { return "deathadder_v4_pro" }
        if n.contains("q11") { return "keychron_q11_ultra" }
        if n.contains("keychron") { return category == .mouse ? "generic_mouse" : "keychron_k_series" }
        if n.contains("airpods max") { return "airpods_max:silver" }
        if n.contains("airpods pro") { return "airpods_pro_3" }

        switch category {
        case .mouse: return "generic_mouse"
        case .keyboard: return "generic_keyboard"
        case .headphones: return "generic_headphones"
        case .gamepad: return "generic_gamepad"
        case .laptop: return "generic_laptop"
        case .generic: return "generic_wireless"
        }
    }

    public func lookupLogiCachedIdentity(
        deviceName: String,
        pid: UInt16?,
        deviceIdOrMac: String?
    ) -> (pid: UInt16?, extendedModel: UInt8?) {
        lock.lock()
        let catalog = logiCatalog
        lock.unlock()
        return catalog.lookupCachedIdentity(deviceName: deviceName, pid: pid, deviceIdOrMac: deviceIdOrMac)
    }

    public func imageURL(for iconKey: String, isCharging: Bool) -> URL? {
        imageURL(for: iconKey, pose: isCharging ? .charging : .standard)
    }

    public func imageURL(for iconKey: String, pose: DeviceArtworkPose) -> URL? {
        let trimmed = iconKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cacheKey = "\(trimmed)|\(pose.rawValue)"

        lock.lock()
        if let entry = urlCache[cacheKey] {
            lock.unlock()
            return entry
        }
        lock.unlock()

        let resolved = resolveImageURLCore(iconKey: trimmed, pose: pose)

        lock.lock()
        urlCache[cacheKey] = resolved
        lock.unlock()
        return resolved
    }

    private func resolveImageURLCore(iconKey: String, pose: DeviceArtworkPose) -> URL? {
        let lower = iconKey.lowercased()
        let useThreeQuarter = pose != .standard

        if lower.hasPrefix("logi:") {
            var payload = String(iconKey.dropFirst(5))
            var fallbackKey = ""
            if let pipeIdx = payload.firstIndex(of: "|") {
                fallbackKey = String(payload[payload.index(after: pipeIdx)...])
                payload = String(payload[..<pipeIdx])
            }
            var depot = payload
            var ext: Int?
            if let colonIdx = payload.firstIndex(of: ":") {
                depot = String(payload[..<colonIdx])
                ext = Int(payload[payload.index(after: colonIdx)...])
            }

            lock.lock()
            let catalog = logiCatalog
            lock.unlock()

            if let local = catalog.findImageFile(depot: depot, ext: ext, isCharging: useThreeQuarter) {
                return local
            }
            if useThreeQuarter {
                if let bundled3Q = Self.resolveBundledDeviceURL(iconKey: fallbackKey, pose: pose, allowStandardFallback: false) {
                    return bundled3Q
                }
                if let localTop = catalog.findImageFile(depot: depot, ext: ext, isCharging: false) {
                    return localTop
                }
            }
            return Self.resolveBundledDeviceURL(iconKey: fallbackKey, pose: pose, allowStandardFallback: true)
        }

        if lower.hasPrefix("airpods_max:") {
            let colorway = String(iconKey.dropFirst("airpods_max:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let graded = artworkCache.ensureAirPodsMaxColorPNG(colorway: colorway, isCharging: useThreeQuarter) {
                return graded
            }
            return Self.resolveBundledDeviceURL(iconKey: "airpods_max", pose: pose, allowStandardFallback: true)
        }

        lock.lock()
        let catalog = logiCatalog
        lock.unlock()
        if let logiPreview = Self.tryResolveBundledKeyFromLogiOptions(catalog: catalog, iconKey: iconKey, isCharging: useThreeQuarter) {
            return logiPreview
        }

        return Self.resolveBundledDeviceURL(iconKey: iconKey, pose: pose, allowStandardFallback: true)
    }

    private static func tryResolveBundledKeyFromLogiOptions(
        catalog: LogiOptionsCatalog,
        iconKey: String,
        isCharging: Bool
    ) -> URL? {
        switch iconKey {
        case "mx_master_4":
            return catalog.findImageFile(depot: "2334eaeb-eeeb-4249-abfd-67002f421230", ext: 2, isCharging: isCharging)
        case "mx_master_3":
            return catalog.findImageFile(depot: "mx_master_3", ext: 2, isCharging: isCharging)
        case "mx_master_3_mac":
            return catalog.findImageFile(depot: "mx_master_3", ext: 3, isCharging: isCharging)
        default:
            return nil
        }
    }

    private static func resolveBundledLogitechFallback(_ lowerName: String) -> String {
        if lowerName.contains("mx master 4") { return "mx_master_4" }
        if lowerName.contains("mx master 3") && lowerName.contains("mac") { return "mx_master_3_mac" }
        if lowerName.contains("mx master 3") { return "mx_master_3" }
        if lowerName.contains("mx master") { return "mx_master_4" }
        return ""
    }

    public static func bundledDeviceURL(iconKey: String, isCharging: Bool) -> URL? {
        bundledDeviceURL(iconKey: iconKey, pose: isCharging ? .charging : .standard)
    }

    public static func bundledDeviceURL(iconKey: String, pose: DeviceArtworkPose) -> URL? {
        let filename: String? = switch pose {
        case .detail:
            switch iconKey {
            case "airpods_pro_3": "airpods_pro_3_detail.png"
            default: nil
            }
        case .charging:
            switch iconKey {
            case "mx_master_4": "mx_master_4_charging.png"
            case "mx_master_3": "mx_master_3_charging.png"
            case "mx_master_3_mac": "mx_master_3_mac_charging.png"
            case "deathadder_v4_pro": "deathadder_v4_pro_charging.png"
            case "keychron_q11_ultra": "keychron_q11_ultra_charging.png"
            case "airpods_max": "airpods_max_charging.png"
            case "airpods_pro_3": "airpods_pro_3_charging.png"
            default: nil
            }
        case .standard:
            switch iconKey {
            case "mx_master_4": "mx_master_4.png"
            case "mx_master_3": "mx_master_3.png"
            case "mx_master_3_mac": "mx_master_3_mac.png"
            case "deathadder_v4_pro": "deathadder_v4_pro.png"
            case "keychron_q11_ultra": "keychron_q11_ultra.png"
            case "airpods_max": "airpods_max.png"
            case "airpods_pro_3": "airpods_pro_3.png"
            default: nil
            }
        }
        guard let filename else { return nil }
        return AppResources.deviceImageURL(filename: filename)
    }

    private static func resolveBundledDeviceURL(
        iconKey: String,
        pose: DeviceArtworkPose,
        allowStandardFallback: Bool
    ) -> URL? {
        guard !iconKey.isEmpty else { return nil }
        switch pose {
        case .detail:
            return bundledDeviceURL(iconKey: iconKey, pose: .detail)
                ?? bundledDeviceURL(iconKey: iconKey, pose: .charging)
                ?? (allowStandardFallback ? bundledDeviceURL(iconKey: iconKey, pose: .standard) : nil)
        case .charging:
            return bundledDeviceURL(iconKey: iconKey, pose: .charging)
                ?? (allowStandardFallback ? bundledDeviceURL(iconKey: iconKey, pose: .standard) : nil)
        case .standard:
            return bundledDeviceURL(iconKey: iconKey, pose: .standard)
        }
    }

    public static func sfSymbolFallback(for category: DeviceCategory) -> String {
        switch category {
        case .mouse: return "computermouse.fill"
        case .keyboard: return "keyboard.fill"
        case .headphones: return "headphones"
        case .gamepad: return "gamecontroller.fill"
        case .laptop: return "laptopcomputer"
        case .generic: return "wave.3.right.circle.fill"
        }
    }
}

/// Reads optional local macOS Logi Options+ metadata depots and `devio_cache` XML files when installed.
private final class LogiOptionsCatalog: @unchecked Sendable {
    struct ResolvedDevice {
        let depot: String
        let extendedModel: Int?
    }

    private struct DeviceEntry {
        let depot: String
        let displayName: String
        let extendedDisplayName: String
        let defaultThumbnail: String?
        var derivativeThumbnails: [Int: String] = [:]
        var derivativeNameToExt: [String: Int] = [:]
    }

    private struct CachedIdentity {
        let pid: UInt16
        let extendedModel: UInt8?
        let firmwareName: String?
    }

    private let depotBaseDir: URL?
    private var byPid: [UInt16: DeviceEntry] = [:]
    private var allEntries: [DeviceEntry] = []
    private var byDepot: [String: DeviceEntry] = [:]
    private var cacheByMac: [String: CachedIdentity] = [:]
    private var cacheByName: [String: CachedIdentity] = [:]
    private var cacheByPid: [UInt16: CachedIdentity] = [:]

    private static var rootCandidates: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Users/Shared/LogiOptionsPlus"),
            URL(fileURLWithPath: "/Library/Application Support/Logitech.localized/LogiOptionsPlus"),
            URL(fileURLWithPath: "/Library/Application Support/LogiOptionsPlus"),
            home.appendingPathComponent("Library/Application Support/LogiOptionsPlus")
        ]
    }

    private init(depotBaseDir: URL?) {
        self.depotBaseDir = depotBaseDir
    }

    static func load() -> LogiOptionsCatalog {
        let fm = FileManager.default
        let dataRoot = rootCandidates.first {
            fm.fileExists(atPath: $0.appendingPathComponent("devices.json").path)
                || fm.fileExists(atPath: $0.appendingPathComponent("depots").path)
        }
        let depotBase = dataRoot.flatMap(findActiveDepotDirectory(under:))
        let catalog = LogiOptionsCatalog(depotBaseDir: depotBase)
        if let root = dataRoot {
            catalog.loadDevicesJson(at: root.appendingPathComponent("devices.json"))
        }
        catalog.loadDevioCache()
        return catalog
    }

    func lookupCachedIdentity(
        deviceName: String,
        pid initialPid: UInt16?,
        deviceIdOrMac: String?
    ) -> (pid: UInt16?, extendedModel: UInt8?) {
        var pid = initialPid
        var extModel: UInt8?
        if let mac = Self.extractMacHex(deviceIdOrMac), let hit = cacheByMac[mac] {
            pid = pid ?? hit.pid
            extModel = extModel ?? hit.extendedModel
        }
        if pid == nil || extModel == nil {
            let norm = Self.normalizeName(deviceName)
            if let hit = cacheByName[norm] {
                pid = pid ?? hit.pid
                extModel = extModel ?? hit.extendedModel
            } else if let p = pid, let hit = cacheByPid[p] {
                extModel = extModel ?? hit.extendedModel
            }
        }
        return (pid, extModel)
    }

    func resolve(
        deviceName: String,
        pid initialPid: UInt16?,
        extModel initialExt: UInt8?,
        deviceIdOrMac: String?
    ) -> ResolvedDevice? {
        guard depotBaseDir != nil else { return nil }
        let cached = lookupCachedIdentity(deviceName: deviceName, pid: initialPid, deviceIdOrMac: deviceIdOrMac)
        let pid = initialPid ?? cached.pid
        let extModel = (initialExt ?? cached.extendedModel).map(Int.init)

        if let p = pid, let entry = byPid[p] {
            let resolvedExt = extModel ?? Self.matchDerivativeExtByName(entry, deviceName: deviceName)
            return ResolvedDevice(depot: entry.depot, extendedModel: resolvedExt)
        }

        let targetNorm = Self.normalizeName(deviceName)
        var bestEntry: DeviceEntry?
        var bestExt = extModel
        var bestScore = 0

        for entry in allEntries {
            for (dName, dExt) in entry.derivativeNameToExt {
                let score = Self.scoreNameMatch(targetNorm, Self.normalizeName(dName))
                if score > bestScore {
                    bestScore = score
                    bestEntry = entry
                    bestExt = extModel ?? dExt
                }
            }
            let s = max(
                Self.scoreNameMatch(targetNorm, Self.normalizeName(entry.displayName)),
                Self.scoreNameMatch(targetNorm, Self.normalizeName(entry.extendedDisplayName))
            )
            if s > bestScore {
                bestScore = s
                bestEntry = entry
                bestExt = extModel ?? Self.matchDerivativeExtByName(entry, deviceName: deviceName)
            }
        }

        if let bestEntry, bestScore >= 60 {
            return ResolvedDevice(depot: bestEntry.depot, extendedModel: bestExt)
        }
        return nil
    }

    func findImageFile(depot: String, ext: Int?, isCharging: Bool) -> URL? {
        guard let base = depotBaseDir, !depot.isEmpty else { return nil }
        let fm = FileManager.default
        let deviceDir = base.appendingPathComponent(depot)
        let prefix = isCharging ? "side" : "front"

        if fm.fileExists(atPath: deviceDir.path) {
            if let ext, ext > 0 {
                for extName in ["png", "webp"] {
                    let u = deviceDir.appendingPathComponent("\(prefix)_ext_\(ext).\(extName)")
                    if fm.fileExists(atPath: u.path) { return u }
                }
            }
            for candidate in ["\(prefix)_core.png", "\(prefix).png", "\(prefix)_core.webp", "\(prefix).webp"] {
                let u = deviceDir.appendingPathComponent(candidate)
                if fm.fileExists(atPath: u.path) { return u }
            }
        }

        if !isCharging, let entry = byDepot[depot.lowercased()] {
            let thumbDir = base.appendingPathComponent("logioptionsplus/thumbnails")
            if let ext, let dThumb = entry.derivativeThumbnails[ext] {
                let u = thumbDir.appendingPathComponent(dThumb)
                if fm.fileExists(atPath: u.path) { return u }
            }
            if let thumb = entry.defaultThumbnail {
                let u = thumbDir.appendingPathComponent(thumb)
                if fm.fileExists(atPath: u.path) { return u }
            }
        }

        return nil
    }

    private static func findActiveDepotDirectory(under root: URL) -> URL? {
        let fm = FileManager.default
        let currentJson = root.appendingPathComponent("current.json")
        if let data = try? Data(contentsOf: currentJson),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let buildId = obj["buildId"] as? String, !buildId.isEmpty {
            let candidate = root.appendingPathComponent("depots").appendingPathComponent(buildId)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        let depotsRoot = root.appendingPathComponent("depots")
        if let items = try? fm.contentsOfDirectory(at: depotsRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
            return items
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedDescending }
                .first
        }
        return nil
    }

    private func loadDevicesJson(at url: URL) {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = root["devices"] as? [[String: Any]] else { return }

        for dev in devices {
            guard let depot = dev["depot"] as? String, !depot.isEmpty else { continue }
            let displayName = dev["displayName"] as? String ?? ""
            let extDisplayName = dev["extendedDisplayName"] as? String ?? ""
            let rawThumb = dev["thumbnail"] as? String
            let thumb = rawThumb.flatMap { $0.split(separator: "/").last.map(String.init) }

            var entry = DeviceEntry(
                depot: depot,
                displayName: displayName,
                extendedDisplayName: extDisplayName,
                defaultThumbnail: thumb
            )

            var pids: [UInt16] = []
            if let modes = dev["modes"] as? [[String: Any]] {
                for mode in modes {
                    guard let ifaces = mode["interfaces"] as? [[String: Any]] else { continue }
                    for iface in ifaces {
                        if let idStr = iface["id"] as? String,
                           let idx = idStr.firstIndex(of: "_"),
                           let parsedPid = UInt16(idStr[idStr.index(after: idx)...], radix: 16) {
                            pids.append(parsedPid)
                        }
                        if let derivs = iface["derivatives"] as? [[String: Any]] {
                            for d in derivs {
                                guard let extId = d["extendedModel"] as? Int else { continue }
                                if let dRaw = d["thumbnail"] as? String,
                                   let dThumb = dRaw.split(separator: "/").last.map(String.init),
                                   entry.derivativeThumbnails[extId] == nil {
                                    entry.derivativeThumbnails[extId] = dThumb
                                }
                                if let dName = d["displayName"] as? String, !dName.isEmpty,
                                   entry.derivativeNameToExt[dName] == nil {
                                    entry.derivativeNameToExt[dName] = extId
                                }
                            }
                        }
                    }
                }
            }

            for p in pids where byPid[p] == nil {
                byPid[p] = entry
            }
            allEntries.append(entry)
            if byDepot[depot.lowercased()] == nil {
                byDepot[depot.lowercased()] = entry
            }
        }
    }

    private func loadDevioCache() {
        let fm = FileManager.default
        let cacheDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LogiOptionsPlus/devio_cache")
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) else { return }

        for xmlFile in files where xmlFile.pathExtension.lowercased() == "xml" {
            let base = xmlFile.deletingPathExtension().lastPathComponent
            let parts = base.split(separator: "_", maxSplits: 1)
            guard parts.count == 2, parts[0].count == 4, let filePid = UInt16(parts[0], radix: 16) else { continue }
            guard let doc = try? XMLDocument(contentsOf: xmlFile, options: []),
                  let root = doc.rootElement(),
                  root.name == "cache" else { continue }

            let mac = Self.extractMacHex(root.attribute(forName: "path")?.stringValue)
            var extModel: UInt8?
            var parsedPid = filePid
            var devInfoFeatIdx: UInt8?
            var devNameFeatIdx: UInt8?
            var nameChunks: [Int: String] = [:]

            for cmdEl in root.elements(forName: "command") {
                guard let cmdHex = cmdEl.attribute(forName: "cmd")?.stringValue,
                      let rspHex = cmdEl.attribute(forName: "rsp")?.stringValue,
                      let cmd = Self.parseHex(cmdHex),
                      let rsp = Self.parseHex(rspHex),
                      cmd.count >= 4, rsp.count >= 5 else { continue }

                if cmd[2] == 0x00 && (cmd[3] & 0xF0) == 0x00 && cmd.count >= 6 {
                    let featId = (UInt16(cmd[4]) << 8) | UInt16(cmd[5])
                    if featId == 0x0003 && rsp[4] > 0 { devInfoFeatIdx = rsp[4] }
                    else if featId == 0x0005 && rsp[4] > 0 { devNameFeatIdx = rsp[4] }
                } else if let idx = devInfoFeatIdx, cmd[2] == idx && (cmd[3] & 0xF0) == 0x00 && rsp.count >= 18 {
                    let hwPid = (UInt16(rsp[11]) << 8) | UInt16(rsp[12])
                    if hwPid != 0 { parsedPid = hwPid }
                    extModel = rsp[17]
                } else if let idx = devNameFeatIdx, cmd[2] == idx && (cmd[3] & 0xF0) == 0x10 && cmd.count >= 5 && rsp.count >= 20 {
                    let offset = Int(cmd[4])
                    nameChunks[offset] = String(bytes: rsp[4..<20], encoding: .ascii) ?? ""
                }
            }

            let fwName: String? = if !nameChunks.isEmpty {
                nameChunks.keys.sorted().compactMap { nameChunks[$0] }.joined()
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
                    .nonEmptyOrNil
            } else {
                nil
            }

            let identity = CachedIdentity(pid: parsedPid, extendedModel: extModel, firmwareName: fwName)
            if let mac { cacheByMac[mac] = identity }
            if let fwName { cacheByName[Self.normalizeName(fwName)] = identity }
            cacheByPid[parsedPid] = identity
        }
    }

    private static func matchDerivativeExtByName(_ entry: DeviceEntry, deviceName: String) -> Int? {
        guard deviceName.lowercased().contains("mac") else { return nil }
        return entry.derivativeNameToExt.first { $0.key.lowercased().contains("mac") }?.value
    }

    private static func scoreNameMatch(_ deviceNorm: String, _ candidateNorm: String) -> Int {
        guard !deviceNorm.isEmpty, !candidateNorm.isEmpty else { return 0 }
        if deviceNorm == candidateNorm { return 100 }
        let devMac = deviceNorm.contains("mac")
        let candMac = candidateNorm.contains("mac")
        if devMac != candMac {
            return (deviceNorm.contains(candidateNorm) || candidateNorm.contains(deviceNorm)) ? 65 : 0
        }
        if deviceNorm.contains(candidateNorm) || candidateNorm.contains(deviceNorm) {
            return 80 + min(15, candidateNorm.count / 2)
        }
        let devTokens = Set(deviceNorm.split(separator: " ").map(String.init))
        let stopWords: Set<String> = ["for", "wireless", "mouse", "keyboard"]
        let candTokens = candidateNorm.split(separator: " ").map(String.init).filter { !stopWords.contains($0) }
        guard !candTokens.isEmpty else { return 0 }
        let matched = candTokens.filter { devTokens.contains($0) }.count
        return (matched == candTokens.count && matched >= 2) ? (85 + matched) : 0
    }

    private static func normalizeName(_ name: String) -> String {
        let mapped = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(mapped).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func extractMacHex(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let ns = text as NSString
        if let rx = try? NSRegularExpression(pattern: "([0-9a-fA-F]{2}(?:[:-][0-9a-fA-F]{2}){5})") {
            let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if let last = matches.last {
                return ns.substring(with: last.range(at: 1))
                    .replacingOccurrences(of: ":", with: "")
                    .replacingOccurrences(of: "-", with: "")
                    .lowercased()
            }
        }
        return nil
    }

    private static func parseHex(_ hex: String) -> [UInt8]? {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        return bytes
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}
