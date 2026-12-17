import AppKit
import Foundation

/// Abstraction over macOS companion-app detection and notification silencing state
/// so unit tests run deterministically without inspecting the host filesystem.
public protocol CompanionNotificationBackend: Sendable {
    var supportsDirectSystemMute: Bool { get }
    func isSourceMuted(sourceId: String, bundleIdentifiers: [String]) -> Bool
    func setSourceMuted(sourceId: String, bundleIdentifiers: [String], muted: Bool) -> Result<Void, CompanionAlertError>
    func isInstalled(
        applicationPaths: [String],
        bundleIdentifiers: [String],
        processNameTokens: [String]
    ) -> (installed: Bool, launchAppPath: String?)
}

public struct CompanionAlertError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Real macOS backend: detects installed/running companion apps safely via `/Applications`,
/// `NSWorkspace`, and `Library/Application Support`. Because macOS protects per-app Notification
/// Center preferences (`com.apple.ncprefs.plist`) at the system level, user mute marks are persisted
/// cleanly inside Show All Batteries' own settings while providing 1-click links to System Settings
/// → Notifications and to launch each companion app.
public final class MacCompanionNotificationBackend: CompanionNotificationBackend, @unchecked Sendable {
    private struct RunningAppEntry: Sendable {
        let lowerName: String
        let lowerBundleId: String
        let appBundlePath: String?
    }

    private static let processCacheTTL: TimeInterval = 30.0
    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var cachedRunningApps: [RunningAppEntry]?
    private nonisolated(unsafe) static var cachedRunningAppsUtc: Date = .distantPast
    private nonisolated(unsafe) static var cachedBundlePaths: [String: (path: String?, checkedUtc: Date)] = [:]

    private let lock = NSLock()
    private var mutedIds: Set<String>
    private let onMutedIdsChanged: @Sendable ([String]) -> Void

    public let supportsDirectSystemMute = false

    public init(
        initialMutedIds: [String] = [],
        onMutedIdsChanged: @escaping @Sendable ([String]) -> Void = { _ in }
    ) {
        self.mutedIds = Set(initialMutedIds.map { $0.lowercased() })
        self.onMutedIdsChanged = onMutedIdsChanged
    }

    public func syncMutedIds(_ ids: [String]) {
        lock.lock()
        mutedIds = Set(ids.map { $0.lowercased() })
        lock.unlock()
    }

    public func isSourceMuted(sourceId: String, bundleIdentifiers: [String]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return mutedIds.contains(sourceId.lowercased())
    }

    public func setSourceMuted(
        sourceId: String,
        bundleIdentifiers: [String],
        muted: Bool
    ) -> Result<Void, CompanionAlertError> {
        lock.lock()
        let key = sourceId.lowercased()
        if muted {
            mutedIds.insert(key)
        } else {
            mutedIds.remove(key)
        }
        let snapshot = Array(mutedIds).sorted()
        lock.unlock()

        onMutedIdsChanged(snapshot)
        return .success(())
    }

    public func isInstalled(
        applicationPaths: [String],
        bundleIdentifiers: [String],
        processNameTokens: [String]
    ) -> (installed: Bool, launchAppPath: String?) {
        let fm = FileManager.default
        var found = false
        var launchPath: String?

        for raw in applicationPaths {
            let expanded = (raw as NSString).expandingTildeInPath
            if fm.fileExists(atPath: expanded) {
                found = true
                if launchPath == nil && expanded.lowercased().hasSuffix(".app") {
                    launchPath = expanded
                }
            }
        }

        let now = Date()
        if launchPath == nil {
            for bundleId in bundleIdentifiers {
                if let path = Self.cachedApplicationPath(forBundleIdentifier: bundleId, now: now) {
                    found = true
                    launchPath = path
                    break
                }
            }
        }

        if !found && !processNameTokens.isEmpty {
            let lowerTokens = processNameTokens.map { $0.lowercased() }
            let running = Self.getRunningApplicationsSnapshot(now: now)
            for app in running {
                if lowerTokens.contains(where: { token in
                    app.lowerName.contains(token) || app.lowerBundleId.contains(token)
                }) {
                    found = true
                    if launchPath == nil, let path = app.appBundlePath {
                        launchPath = path
                    }
                    break
                }
            }
        }

        return (found, launchPath)
    }

    private static func cachedApplicationPath(forBundleIdentifier bundleId: String, now: Date) -> String? {
        let key = bundleId.lowercased()
        if let entry = cacheLock.withLock({ cachedBundlePaths[key] }),
           now.timeIntervalSince(entry.checkedUtc) < processCacheTTL {
            return entry.path
        }
        let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)?.path
        cacheLock.withLock {
            cachedBundlePaths[key] = (resolved, now)
        }
        return resolved
    }

    private static func getRunningApplicationsSnapshot(now: Date) -> [RunningAppEntry] {
        if let cached = cacheLock.withLock({ () -> [RunningAppEntry]? in
            guard let list = cachedRunningApps,
                  now.timeIntervalSince(cachedRunningAppsUtc) < processCacheTTL else {
                return nil
            }
            return list
        }) {
            return cached
        }

        let snapshot: [RunningAppEntry] = NSWorkspace.shared.runningApplications.map { app in
            let appPath: String? = if let url = app.bundleURL, url.pathExtension == "app" {
                url.path
            } else {
                nil
            }
            return RunningAppEntry(
                lowerName: (app.localizedName ?? "").lowercased(),
                lowerBundleId: (app.bundleIdentifier ?? "").lowercased(),
                appBundlePath: appPath
            )
        }

        cacheLock.withLock {
            cachedRunningApps = snapshot
            cachedRunningAppsUtc = now
        }
        return snapshot
    }
}

/// Detects installed companion apps and macOS system alert sources associated with a specific
/// wireless device so users can silence duplicate battery notifications cleanly.
public final class CompanionAlertService: @unchecked Sendable {
    private let backend: CompanionNotificationBackend

    public init(backend: CompanionNotificationBackend? = nil) {
        self.backend = backend ?? MacCompanionNotificationBackend()
    }

    public func detectForDevice(_ device: DeviceInfo) -> [CompanionAppAlertSource] {
        if device.isPreview {
            return Self.buildPreviewSources(for: device)
        }

        var results: [CompanionAppAlertSource] = []
        let brand = device.brand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let label = device.connectionLabel.lowercased()

        let isLogitech = brand.contains("logitech")
            || device.connectionType == .logiBolt
            || device.connectionType == .logiUnifying
            || label.contains("lightspeed")
            || name.contains("mx master")
            || name.contains("logi ")

        let isRazer = brand.contains("razer")
            || device.connectionType == .razerHyperPolling
            || name.contains("deathadder")
            || name.contains("viper")
            || name.contains("basilisk")

        let isKeychron = brand.contains("keychron")
            || device.connectionType == .keychronUltraLink
            || name.contains("keychron")

        let isApple = brand.contains("apple")
            || name.contains("airpods")
            || name.contains("magic ")

        let isCorsair = brand.contains("corsair") || name.contains("corsair")
        let isSteelSeries = brand.contains("steelseries")
            || name.contains("steelseries")
            || name.contains("arctis")
            || name.contains("aerox")

        if isLogitech {
            tryAddVendorSource(
                into: &results,
                id: "companion:logi_options_plus",
                displayName: "Logi Options+",
                description: "Sends low-battery & charging notifications for Logi Bolt and Bluetooth mice/keyboards.",
                inAppGuidance: "Disable in System Settings → Notifications → Logi Options+, and toggle off Notifications inside Logi Options+ → Settings.",
                bundleIdentifiers: ["com.logi.optionsplus", "com.logi.optionsplus.agent"],
                applicationPaths: [
                    "/Applications/logioptionsplus.app",
                    "/Applications/Logi Options+.app",
                    "/Library/Application Support/Logitech.localized/LogiOptionsPlus/logioptionsplus_agent.app"
                ],
                processTokens: ["logioptionsplus"]
            )

            tryAddVendorSource(
                into: &results,
                id: "companion:logi_ghub",
                displayName: "Logitech G HUB",
                description: "Sends battery level and charging popups for Logitech Lightspeed gaming gear.",
                inAppGuidance: "Disable in System Settings → Notifications → G HUB, and check G HUB → Settings → Notifications.",
                bundleIdentifiers: ["com.logi.ghub", "com.logitech.ghub"],
                applicationPaths: ["/Applications/lghub.app"],
                processTokens: ["lghub"]
            )
        }

        if isRazer {
            tryAddVendorSource(
                into: &results,
                id: "companion:razer_synapse",
                displayName: "Razer Synapse",
                description: "Shows low-battery, charging, and dongle notifications for Razer wireless peripherals.",
                inAppGuidance: "Open System Settings → Notifications → Razer Synapse or disable overlay alerts in Synapse Settings.",
                bundleIdentifiers: ["com.razer.synapse", "com.razer.RazerAppEngine", "com.razerzone.rzdeviceengine"],
                applicationPaths: ["/Applications/Razer Synapse.app", "/Applications/Razer Central.app"],
                processTokens: ["razer", "synapse"]
            )
        }

        if isKeychron {
            tryAddVendorSource(
                into: &results,
                id: "companion:keychron_launcher",
                displayName: "Keychron Launcher",
                description: "Keychron companion web/desktop app that can post browser or system notifications.",
                inAppGuidance: "Turn off notifications for Keychron Launcher in System Settings → Notifications.",
                bundleIdentifiers: ["com.keychron.launcher"],
                applicationPaths: [
                    "/Applications/Keychron Launcher.app",
                    "~/Applications/Keychron Launcher.app",
                    "~/Applications/Chrome Apps.localized/Keychron Launcher.app"
                ],
                processTokens: ["keychron"]
            )
        }

        if isApple && device.category == .headphones {
            tryAddVendorSource(
                into: &results,
                id: "companion:airbuddy",
                displayName: "AirBuddy",
                description: "Third-party AirPods companion app that displays battery popups and menu bar alerts.",
                inAppGuidance: "Disable duplicate low-battery notifications inside AirBuddy → Settings → Alerts.",
                bundleIdentifiers: ["codes.rambo.AirBuddy", "codes.rambo.AirBuddyHelper"],
                applicationPaths: ["/Applications/AirBuddy.app", "~/Applications/AirBuddy.app"],
                processTokens: ["airbuddy"]
            )

            tryAddVendorSource(
                into: &results,
                id: "companion:magicpods",
                displayName: "MagicPods",
                description: "Third-party AirPods companion app that displays battery popups and status alerts.",
                inAppGuidance: "Turn off MagicPods popup alerts inside MagicPods preferences.",
                bundleIdentifiers: ["com.magicpods.app"],
                applicationPaths: ["/Applications/MagicPods.app", "~/Applications/MagicPods.app"],
                processTokens: ["magicpods"]
            )
        }

        if isCorsair {
            tryAddVendorSource(
                into: &results,
                id: "companion:corsair_icue",
                displayName: "Corsair iCUE",
                description: "Sends low-battery and charging status notifications for Corsair Slipstream wireless gear.",
                inAppGuidance: "Inside iCUE, open Settings → Notifications to disable battery alerts.",
                bundleIdentifiers: ["com.corsair.cue.5", "com.corsair.cue.4"],
                applicationPaths: ["/Applications/Corsair/iCUE.app", "/Applications/iCUE.app"],
                processTokens: ["icue"]
            )
        }

        if isSteelSeries {
            tryAddVendorSource(
                into: &results,
                id: "companion:steelseries_gg",
                displayName: "SteelSeries GG",
                description: "Displays low-battery notifications for SteelSeries headsets and mice.",
                inAppGuidance: "Inside SteelSeries GG, open Settings → Engine to turn off custom battery alerts.",
                bundleIdentifiers: ["com.steelseries.SteelSeries-GG", "com.steelseries.gg"],
                applicationPaths: ["/Applications/SteelSeries GG/SteelSeries GG.app", "/Applications/SteelSeries GG.app"],
                processTokens: ["steelseries"]
            )
        }

        if device.connectionType == .bluetooth {
            let sourceId = "companion:macos_bluetooth"
            let bundleIds = ["com.apple.BluetoothUIServer"]
            results.append(CompanionAppAlertSource(
                id: sourceId,
                displayName: "macOS Bluetooth Notifications",
                categoryLabel: "macOS System",
                description: "Built-in macOS Bluetooth connection and low-battery notification banners.",
                inAppGuidance: "macOS keeps Bluetooth pairing and audio active if you disable banners under System Settings → Notifications.",
                bundleIdentifiers: bundleIds,
                supportsDirectSystemMute: backend.supportsDirectSystemMute,
                isMuted: backend.isSourceMuted(sourceId: sourceId, bundleIdentifiers: bundleIds)
            ))
        }

        return results
    }

    @discardableResult
    public func setSourceMuted(_ source: inout CompanionAppAlertSource, muted: Bool) -> Bool {
        if source.isPreviewSimulated {
            source.isMuted = muted
            source.statusMessage = muted
                ? "Preview: alerts marked silenced (no macOS settings modified in Preview Mode)"
                : "Preview: companion alerts active"
            return true
        }

        switch backend.setSourceMuted(sourceId: source.id, bundleIdentifiers: source.bundleIdentifiers, muted: muted) {
        case .success:
            source.isMuted = muted
            if source.supportsDirectSystemMute {
                source.statusMessage = muted
                    ? "Notifications silenced — only Show All Batteries will alert"
                    : "Notifications re-enabled"
            } else {
                source.statusMessage = muted
                    ? "Marked silenced — confirm toggle in System Settings → Notifications if banners persist"
                    : "Re-enabled duplicate alert reminder"
            }
            return true
        case .failure(let err):
            source.statusMessage = "Could not update notification state: \(err.message)"
            return false
        }
    }

    public static func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openBluetoothPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func launchCompanionApp(_ source: CompanionAppAlertSource) {
        guard let path = source.launchApplicationPath, !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func tryAddVendorSource(
        into results: inout [CompanionAppAlertSource],
        id: String,
        displayName: String,
        description: String,
        inAppGuidance: String,
        bundleIdentifiers: [String],
        applicationPaths: [String],
        processTokens: [String]
    ) {
        let probe = backend.isInstalled(
            applicationPaths: applicationPaths,
            bundleIdentifiers: bundleIdentifiers,
            processNameTokens: processTokens
        )
        guard probe.installed else { return }

        results.append(CompanionAppAlertSource(
            id: id,
            displayName: displayName,
            categoryLabel: "Companion App",
            description: description,
            inAppGuidance: inAppGuidance,
            bundleIdentifiers: bundleIdentifiers,
            launchApplicationPath: probe.launchAppPath,
            supportsDirectSystemMute: backend.supportsDirectSystemMute,
            isMuted: backend.isSourceMuted(sourceId: id, bundleIdentifiers: bundleIdentifiers)
        ))
    }

    private static func buildPreviewSources(for device: DeviceInfo) -> [CompanionAppAlertSource] {
        var list: [CompanionAppAlertSource] = []
        let brand = device.brand.lowercased()

        if brand.contains("logitech") {
            list.append(CompanionAppAlertSource(
                id: "preview:logi_options_plus",
                displayName: "Logi Options+",
                categoryLabel: "Companion App",
                description: "Sends low-battery & charging notifications for Logi Bolt and Bluetooth mice/keyboards.",
                inAppGuidance: "Disable in System Settings → Notifications → Logi Options+, and toggle off Notifications inside Logi Options+ → Settings.",
                bundleIdentifiers: ["com.logi.optionsplus"],
                isPreviewSimulated: true,
                isMuted: false
            ))
        } else if brand.contains("razer") {
            list.append(CompanionAppAlertSource(
                id: "preview:razer_synapse",
                displayName: "Razer Synapse",
                categoryLabel: "Companion App",
                description: "Shows low-battery, charging, and dongle notifications for Razer wireless peripherals.",
                inAppGuidance: "Open System Settings → Notifications → Razer Synapse or disable overlay alerts in Synapse Settings.",
                bundleIdentifiers: ["com.razer.synapse"],
                isPreviewSimulated: true,
                isMuted: false
            ))
        } else if brand.contains("keychron") {
            list.append(CompanionAppAlertSource(
                id: "preview:keychron_launcher",
                displayName: "Keychron Launcher",
                categoryLabel: "Companion App",
                description: "Keychron companion web/desktop app that can post browser or system notifications.",
                inAppGuidance: "Turn off notifications for Keychron Launcher in System Settings → Notifications.",
                bundleIdentifiers: ["com.keychron.launcher"],
                isPreviewSimulated: true,
                isMuted: true
            ))
        }

        if device.connectionType == .bluetooth {
            list.append(CompanionAppAlertSource(
                id: "preview:macos_bluetooth",
                displayName: "macOS Bluetooth Notifications",
                categoryLabel: "macOS System",
                description: "Built-in macOS Bluetooth connection and low-battery notification banners.",
                inAppGuidance: "macOS keeps Bluetooth pairing and audio active if you disable banners under System Settings → Notifications.",
                bundleIdentifiers: ["com.apple.BluetoothUIServer"],
                isPreviewSimulated: true,
                isMuted: false
            ))
        }

        return list
    }
}
