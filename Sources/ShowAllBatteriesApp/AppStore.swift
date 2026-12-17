import AppKit
import Foundation
import Observation
import ShowAllBatteriesCore
import SwiftUI

enum ActiveRoute: Equatable {
    case dashboard
    case deviceDetail(canonicalKey: String, scrollToCompanionAlerts: Bool = false)
    case settings
}

struct CompanionBannerModel: Equatable {
    let device: DeviceInfo
    let canonicalKey: String
    let unmutedSources: [CompanionAppAlertSource]

    var title: String {
        let names = unmutedSources.map(\.displayName).joined(separator: " & ")
        return "\(device.displayName) detected — \(names) may show duplicate battery alerts"
    }

    var muteButtonLabel: String {
        if unmutedSources.count == 1, let first = unmutedSources.first {
            return first.supportsDirectSystemMute ? "Mute \(first.displayName)" : "Silence \(first.displayName)"
        }
        return "Silence All (\(unmutedSources.count))"
    }
}

@MainActor
@Observable
final class AppStore {
    var settings: AppSettings
    var liveDevices: [DeviceInfo] = []
    var previewDevices: [DeviceInfo] = PreviewDevices.makeAll()
    var isPreviewMode = false
    var isScanning = false
    var hasCompletedInitialPoll = false
    var isSidebarCollapsed = false
    var route: ActiveRoute = .dashboard
    var selectedHistoryRange: BatteryHistoryRange = .hours24
    var lastUpdated: Date?
    var saveStatusText: String = "Changes are saved automatically"
    var isWindowVisible = false
    var isWindowMinimized = false
    var isWindowOccluded = false
    var isAppActive = false
    var isPopoverOpen = false
    var isMonitoringPaused = false
    var detailCompanionSources: [CompanionAppAlertSource] = []
    private var lastLoadedCompanionDeviceKey: String?
    var activeCompanionBanner: CompanionBannerModel?
    var inputMonitoringStatus: HidAccessStatus = IOKitHidTransport.inputMonitoringAccessStatus()
    var bluetoothAuthStatus: String = BluetoothBatteryProvider.bluetoothAuthorizationDescription

    let settingsService: SettingsService
    let alertService: LowBatteryAlertService
    let companionBackend: MacCompanionNotificationBackend
    let companionService: CompanionAlertService
    let monitor: DeviceMonitorService
    private let hotplugMonitor: HidHotplugMonitor
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private let includeMacBatteryBox: AtomicBoolBox
    private let showSleepingDonglesBox: AtomicBoolBox
    private let showInactiveBluetoothBox: AtomicBoolBox

    var onAlertsGenerated: (([LowBatteryAlert]) -> Void)?
    var onPollFinished: (([DeviceInfo]) -> Void)?
    var onThemeChanged: ((ThemeMode) -> Void)?
    var onTrayNeedsUpdate: (() -> Void)?
    var onInlineStripNeedsUpdate: (() -> Void)?

    private final class AtomicBoolBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ initial: Bool) { self.value = initial }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
    }

    init(themeOverride: ThemeMode? = nil) {
        let svc = SettingsService()
        var loaded = svc.load()
        if let override = themeOverride {
            loaded.resolvedThemeMode = override
        }
        if StartupRegistrationService.isRunningFromAppBundle {
            loaded.startAtLogin = StartupRegistrationService.isEnabled()
        }

        self.settingsService = svc
        self.settings = loaded
        self.alertService = LowBatteryAlertService()
        self.alertService.applySettings(loaded)

        let flagBox = AtomicBoolBox(loaded.includeMacBattery)
        let sleepingDonglesBox = AtomicBoolBox(loaded.showSleepingDongleDevices)
        let inactiveBtBox = AtomicBoolBox(loaded.showInactiveBluetoothDevices)
        self.includeMacBatteryBox = flagBox
        self.showSleepingDonglesBox = sleepingDonglesBox
        self.showInactiveBluetoothBox = inactiveBtBox

        let backend = MacCompanionNotificationBackend(initialMutedIds: loaded.mutedCompanionSourceIds)
        self.companionBackend = backend
        self.companionService = CompanionAlertService(backend: backend)
        let deviceMonitor = DeviceMonitorService(
            showRecentlyInactiveDevices: loaded.showRecentlyInactiveDevices,
            includeMacBattery: { flagBox.get() },
            showSleepingDongleDevices: { sleepingDonglesBox.get() },
            showInactiveBluetoothDevices: { inactiveBtBox.get() }
        )
        deviceMonitor.applyCustomAliases(loaded.customDeviceAliases)
        self.monitor = deviceMonitor
        self.hotplugMonitor = HidHotplugMonitor { [weak deviceMonitor] in
            deviceMonitor?.notifyHardwareChanged()
        }

        self.monitor.onDevicesUpdated = { [weak self] devices, timestamp in
            Task { @MainActor in
                self?.handleDevicesUpdated(devices, timestamp: timestamp)
            }
        }

        self.sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitor.notifySystemSuspend()
            }
        }

        self.wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitor.notifySystemResume()
            }
        }
    }

    var displayedDevices: [DeviceInfo] {
        if isPreviewMode {
            return settings.showRecentlyInactiveDevices
                ? previewDevices
                : previewDevices.filter(\.isConnectedOrCharging)
        }
        return liveDevices
    }

    var displayedActiveDevices: [DeviceInfo] {
        displayedDevices.filter(\.isConnectedOrCharging)
    }

    var displayedInactiveDevices: [DeviceInfo] {
        displayedDevices.filter(\.isInactive)
    }

    var selectedDetailDevice: DeviceInfo? {
        guard case .deviceDetail(let key, _) = route else { return nil }
        return displayedDevices.first {
            DeviceKeyNormalizer.canonicalDeviceKey(for: $0).caseInsensitiveCompare(key) == .orderedSame
        }
    }

    var canNavigateBack: Bool {
        route != .dashboard
    }

    var shouldAnimateChargingPulse: Bool {
        isWindowVisible && !isWindowMinimized && !isWindowOccluded && isAppActive && !isMonitoringPaused
    }

    var preferredColorScheme: ColorScheme? {
        switch settings.resolvedThemeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var dashboardSubtitle: String {
        if isPreviewMode {
            let inactiveCount = displayedInactiveDevices.count
            return inactiveCount > 0
                ? "Preview Mode — demonstrating Connected, Charging (hover for ETA), and Recently Inactive states"
                : "Preview Mode — demonstrating Connected and Charging states (toggle Show Inactive to preview inactive cards)"
        }
        if !hasCompletedInitialPoll && liveDevices.isEmpty {
            return "Scanning wireless devices..."
        }
        let active = liveDevices.filter(\.isConnectedOrCharging)
        let inactive = liveDevices.filter(\.isInactive)
        if active.isEmpty && inactive.isEmpty {
            return "No wireless devices connected"
        }
        if active.isEmpty {
            let noun = inactive.count == 1 ? "device" : "devices"
            return settings.showRecentlyInactiveDevices
                ? "No active devices • \(inactive.count) recently inactive \(noun)"
                : "\(inactive.count) paired \(noun) asleep — wake to read live battery"
        }
        let charging = active.filter(\.isChargingState).count
        let noun = active.count == 1 ? "device" : "devices"
        var parts = ["\(active.count) \(noun) connected"]
        if charging > 0 { parts.append("\(charging) charging") }
        if !inactive.isEmpty {
            parts.append(settings.showRecentlyInactiveDevices ? "\(inactive.count) inactive" : "\(inactive.count) asleep")
        }
        return parts.joined(separator: " • ")
    }

    var lastUpdatedFooterText: String {
        guard let ts = lastUpdated else { return "Scanning..." }
        return "Updated \(Self.timeFormatter.string(from: ts))"
    }

    func startMonitoring(startInForeground: Bool) {
        isWindowVisible = startInForeground
        hotplugMonitor.start()
        monitor.start(startInForeground: startInForeground)
    }

    func stopMonitoring() {
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            sleepObserver = nil
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        hotplugMonitor.stop()
        monitor.stop()
        settingsService.flush()
    }

    func refreshNow(forceProfiler: Bool = true) {
        guard !isScanning else { return }
        isScanning = true
        refreshPermissionStatuses()
        Task {
            _ = await monitor.refreshNow(forceProfilerRefresh: forceProfiler)
            await MainActor.run {
                self.isScanning = false
            }
        }
    }

    func refreshPermissionStatuses() {
        inputMonitoringStatus = IOKitHidTransport.inputMonitoringAccessStatus()
        bluetoothAuthStatus = BluetoothBatteryProvider.bluetoothAuthorizationDescription
    }

    func setWindowVisibility(visible: Bool, minimized: Bool = false) {
        isWindowVisible = visible
        isWindowMinimized = minimized
        if !visible || minimized {
            isWindowOccluded = false
        }
        syncMonitorActivity(refreshIfForeground: visible && !minimized)
    }

    func updateActivityState(
        windowVisible: Bool? = nil,
        windowMinimized: Bool? = nil,
        windowOccluded: Bool? = nil,
        appActive: Bool? = nil,
        popoverOpen: Bool? = nil,
        paused: Bool? = nil,
        refreshIfForeground: Bool = false
    ) {
        if let windowVisible { isWindowVisible = windowVisible }
        if let windowMinimized { isWindowMinimized = windowMinimized }
        if let windowOccluded { isWindowOccluded = windowOccluded }
        if let appActive { isAppActive = appActive }
        if let popoverOpen { isPopoverOpen = popoverOpen }
        if let paused { isMonitoringPaused = paused }
        syncMonitorActivity(refreshIfForeground: refreshIfForeground)
    }

    private func syncMonitorActivity(refreshIfForeground: Bool) {
        monitor.setPaused(isMonitoringPaused, refreshOnResume: true)
        let windowInteractive = isWindowVisible && !isWindowMinimized && !isWindowOccluded && isAppActive
        let foreground = !isMonitoringPaused && (isPopoverOpen || windowInteractive)
        monitor.setForegroundActive(foreground, refreshImmediately: refreshIfForeground && foreground)
    }

    func togglePreviewMode() {
        isPreviewMode.toggle()
        if isPreviewMode {
            previewDevices = PreviewDevices.makeAll()
            activeCompanionBanner = nil
        } else {
            updateCompanionBanner()
        }
        if case .deviceDetail = route, selectedDetailDevice == nil {
            route = .dashboard
        } else if let dev = selectedDetailDevice {
            reloadDetailCompanionSources(for: dev)
        }
    }

    func openDeviceDetail(_ device: DeviceInfo, scrollToCompanionAlerts: Bool = false, disablePreviewIfLive: Bool = false) {
        if disablePreviewIfLive && !device.isPreview && isPreviewMode {
            isPreviewMode = false
        }
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)
        if case .deviceDetail(let currentKey, _) = route,
           currentKey.caseInsensitiveCompare(key) == .orderedSame,
           !scrollToCompanionAlerts {
            return
        }
        selectedHistoryRange = .hours24
        withAnimation(.easeOut(duration: 0.24)) {
            route = .deviceDetail(canonicalKey: key, scrollToCompanionAlerts: scrollToCompanionAlerts)
        }
        reloadDetailCompanionSources(for: device)
    }

    func openSettings() {
        refreshPermissionStatuses()
        if case .settings = route {
            navigateBackToDashboard()
            return
        }
        withAnimation(.easeOut(duration: 0.24)) {
            route = .settings
        }
    }

    func navigateBackToDashboard() {
        withAnimation(.easeOut(duration: 0.20)) {
            route = .dashboard
        }
        detailCompanionSources = []
        lastLoadedCompanionDeviceKey = nil
    }

    func reloadDetailCompanionSources(for device: DeviceInfo, ifUnloadedOnly: Bool = false) {
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device).lowercased()
        if ifUnloadedOnly, lastLoadedCompanionDeviceKey == key {
            return
        }
        lastLoadedCompanionDeviceKey = key
        detailCompanionSources = companionService.detectForDevice(device)
    }

    func setCompanionSourceMuted(sourceId: String, muted: Bool) {
        guard let idx = detailCompanionSources.firstIndex(where: { $0.id == sourceId }) else { return }
        var source = detailCompanionSources[idx]
        companionService.setSourceMuted(&source, muted: muted)
        detailCompanionSources[idx] = source

        if !source.isPreviewSimulated {
            persistMutedCompanionId(source.id, muted: muted)
            updateCompanionBanner()
        }
    }

    func muteAllDetailCompanionSources() {
        for i in detailCompanionSources.indices where !detailCompanionSources[i].isMuted {
            var s = detailCompanionSources[i]
            companionService.setSourceMuted(&s, muted: true)
            detailCompanionSources[i] = s
            if !s.isPreviewSimulated {
                persistMutedCompanionId(s.id, muted: true)
            }
        }
        if let dev = selectedDetailDevice, !dev.isPreview {
            markCompanionBannerDismissed(for: DeviceKeyNormalizer.canonicalDeviceKey(for: dev))
        }
        updateCompanionBanner()
    }

    func muteActiveCompanionBanner() {
        guard let banner = activeCompanionBanner else { return }
        for var src in banner.unmutedSources {
            companionService.setSourceMuted(&src, muted: true)
            persistMutedCompanionId(src.id, muted: true)
        }
        markCompanionBannerDismissed(for: banner.canonicalKey)
        updateCompanionBanner()
    }

    func dismissActiveCompanionBanner() {
        guard let banner = activeCompanionBanner else { return }
        markCompanionBannerDismissed(for: banner.canonicalKey)
        updateCompanionBanner()
    }

    private func persistMutedCompanionId(_ id: String, muted: Bool) {
        let lower = id.lowercased()
        var list = settings.mutedCompanionSourceIds.map { $0.lowercased() }
        if muted {
            if !list.contains(lower) { list.append(lower) }
        } else {
            list.removeAll { $0 == lower }
        }
        settings.mutedCompanionSourceIds = list.sorted()
        settingsService.saveAsync(settings)
    }

    private func markCompanionBannerDismissed(for canonicalKey: String) {
        let lower = canonicalKey.lowercased()
        if !settings.dismissedCompanionBannerDeviceKeys.contains(where: { $0.caseInsensitiveCompare(lower) == .orderedSame }) {
            settings.dismissedCompanionBannerDeviceKeys.append(lower)
            settingsService.saveAsync(settings)
        }
    }

    private func updateCompanionBanner() {
        guard !isPreviewMode else {
            activeCompanionBanner = nil
            return
        }
        let dismissed = Set(settings.dismissedCompanionBannerDeviceKeys.map { $0.lowercased() })
        for dev in liveDevices where dev.isConnectedOrCharging && dev.connectionType != .builtIn {
            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: dev).lowercased()
            if dismissed.contains(key) { continue }
            let unmuted = companionService.detectForDevice(dev).filter { !$0.isMuted }
            if !unmuted.isEmpty {
                activeCompanionBanner = CompanionBannerModel(device: dev, canonicalKey: key, unmutedSources: unmuted)
                return
            }
        }
        activeCompanionBanner = nil
    }

    // MARK: - Custom Device Aliases & Recently Inactive Toggle

    func setShowRecentlyInactiveDevices(_ show: Bool) {
        guard settings.showRecentlyInactiveDevices != show else { return }
        updateSettings(statusMessage: show ? "Showing recently inactive devices" : "Hiding recently inactive devices") { s in
            s.showRecentlyInactiveDevices = show
        }
        if !show, case .deviceDetail = route, selectedDetailDevice == nil {
            route = .dashboard
            detailCompanionSources = []
            lastLoadedCompanionDeviceKey = nil
        }
    }

    func saveDeviceAlias(_ rawAlias: String?, for device: DeviceInfo) {
        let normalized = AppSettings.normalizeAlias(rawAlias)
        let effective: String? = if let normalized, normalized != device.hardwareName.trimmingCharacters(in: .whitespacesAndNewlines) {
            normalized
        } else {
            nil
        }

        if device.isPreview {
            if let idx = previewDevices.firstIndex(where: { $0.id == device.id }) {
                previewDevices[idx].customAlias = effective
            }
            return
        }

        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: device)
        updateSettings(statusMessage: effective == nil ? "Device name reset" : "Device renamed") { s in
            s.setDeviceAlias(effective, for: key)
        }
    }

    // MARK: - Settings Mutations

    func updateSettings(statusMessage: String = "Saved", _ mutate: (inout AppSettings) -> Void) {
        let oldTheme = settings.resolvedThemeMode
        let oldIncludeMac = settings.includeMacBattery
        let oldSleepingDongles = settings.showSleepingDongleDevices
        let oldInactiveBt = settings.showInactiveBluetoothDevices
        let oldRecentlyInactive = settings.showRecentlyInactiveDevices
        let oldAliases = settings.customDeviceAliases
        mutate(&settings)
        settings.normalize()
        settingsService.saveAsync(settings)
        alertService.applySettings(settings)
        includeMacBatteryBox.set(settings.includeMacBattery)
        showSleepingDonglesBox.set(settings.showSleepingDongleDevices)
        showInactiveBluetoothBox.set(settings.showInactiveBluetoothDevices)
        companionBackend.syncMutedIds(settings.mutedCompanionSourceIds)
        saveStatusText = "\(statusMessage) • \(Self.timeFormatter.string(from: Date()))"

        if settings.customDeviceAliases != oldAliases {
            monitor.applyCustomAliases(settings.customDeviceAliases)
            updateCompanionBanner()
        }
        if settings.showRecentlyInactiveDevices != oldRecentlyInactive {
            monitor.setShowRecentlyInactiveDevices(settings.showRecentlyInactiveDevices)
        }
        if settings.resolvedThemeMode != oldTheme {
            onThemeChanged?(settings.resolvedThemeMode)
        }
        if settings.includeMacBattery != oldIncludeMac
            || settings.showSleepingDongleDevices != oldSleepingDongles
            || settings.showInactiveBluetoothDevices != oldInactiveBt {
            refreshNow(forceProfiler: false)
        }
        onTrayNeedsUpdate?()
        onInlineStripNeedsUpdate?()
    }

    func setStartAtLogin(_ enabled: Bool) {
        let res = StartupRegistrationService.setEnabled(enabled)
        settings.startAtLogin = res.ok ? enabled : StartupRegistrationService.isEnabled()
        settingsService.saveAsync(settings)
        saveStatusText = "\(res.message) • \(Self.timeFormatter.string(from: Date()))"
    }

    func resetSettingsToDefaults() {
        let keepLogin = settings.startAtLogin
        var defaults = AppSettings.createDefaults()
        defaults.startAtLogin = keepLogin
        updateSettings(statusMessage: "Reset to defaults") { s in
            s = defaults
        }
        updateCompanionBanner()
    }

    func getSamples(for device: DeviceInfo, range: BatteryHistoryRange) -> [BatterySample] {
        monitor.history.getSamples(for: device, range: range)
    }

    func getInsights(for device: DeviceInfo) -> BatteryInsights {
        monitor.history.getInsights(for: device)
    }

    func currentTrayIconState(isLightMenuBar: Bool = false) -> TrayIconState {
        TrayIconState.compute(
            devices: liveDevices,
            dynamicEnabled: settings.dynamicTrayIconEnabled,
            gentleThreshold: settings.gentleThresholdPercent,
            criticalThreshold: settings.criticalThresholdPercent,
            style: TrayIconStyleKind.parse(settings.trayIconStyle),
            isLightMenuBar: isLightMenuBar,
            excludeMacBattery: settings.excludeMacBatteryFromTrayIcon
        )
    }

    func currentTrayTooltip() -> String {
        TrayIconState.formatTooltip(devices: liveDevices)
    }

    private func handleDevicesUpdated(_ devices: [DeviceInfo], timestamp: Date) {
        liveDevices = devices
        hasCompletedInitialPoll = true
        lastUpdated = timestamp
        isScanning = false

        // Auto-return to dashboard if inspected live device disconnected
        if !isPreviewMode, case .deviceDetail = route, selectedDetailDevice == nil {
            route = .dashboard
            detailCompanionSources = []
            lastLoadedCompanionDeviceKey = nil
        }

        updateCompanionBanner()
        onTrayNeedsUpdate?()
        onInlineStripNeedsUpdate?()
        onPollFinished?(devices)

        let suppress = settings.suppressAlertsInFullscreen && UserNotificationStateService.shouldSuppressNotifications()
        let alerts = alertService.evaluate(devices: devices, utcNow: timestamp, suppressDueToFullscreenOrDnd: suppress)
        if !alerts.isEmpty {
            onAlertsGenerated?(alerts)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm:ss a"
        return f
    }()
}
