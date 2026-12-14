import AppKit
import ShowAllBatteriesCore
import SwiftUI

struct SettingsView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                VStack(alignment: .leading, spacing: 3) {
                    Text("Settings")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("Appearance, inline strip, startup, menu bar icon, battery alerts, and macOS hardware permissions")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.bottom, 6)

                // 1. Appearance & Display
                settingsCard(title: "Appearance & Display", subtitle: "Theme mode and recently inactive device visibility") {
                    VStack(spacing: 14) {
                        settingRow(
                            title: "App Theme",
                            subtitle: "Automatically follows macOS Light and Dark mode when set to System"
                        ) {
                            HStack(spacing: 6) {
                                ForEach(ThemeMode.allCases, id: \.self) { mode in
                                    pillChoice(
                                        label: mode.rawValue,
                                        selected: store.settings.resolvedThemeMode == mode
                                    ) {
                                        store.updateSettings(statusMessage: "Theme updated") { s in
                                            s.resolvedThemeMode = mode
                                        }
                                    }
                                }
                            }
                        }

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Show Recently Inactive Devices",
                            subtitle: "Surface disconnected or sleeping devices seen within the last 7 days with their last-known battery (alerts and menu bar icon stay active-only)"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.showRecentlyInactiveDevices },
                                set: { v in store.setShowRecentlyInactiveDevices(v) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }
                }

                // 2. Startup & Menu Bar
                settingsCard(title: "Startup & Menu Bar", subtitle: "Login item registration, dynamic battery indicator, and sources") {
                    VStack(spacing: 14) {
                        settingRow(
                            title: "Start at Login",
                            subtitle: StartupRegistrationService.isRunningFromAppBundle
                                ? "Register Show All Batteries in macOS Login Items (SMAppService)"
                                : "Install ShowAllBatteries.app in /Applications to enable Launch at Login"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.startAtLogin },
                                set: { store.setStartAtLogin($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!StartupRegistrationService.isRunningFromAppBundle)
                        }

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Dynamic Menu Bar Icon",
                            subtitle: "Show a live 5%-stepped battery bar and low/critical badge on the menu bar icon"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.dynamicTrayIconEnabled },
                                set: { v in
                                    store.updateSettings(statusMessage: "Menu bar icon updated") { s in
                                        s.dynamicTrayIconEnabled = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        Divider().overlay(palette.divider)

                        // Menu Bar Icon Style Picker (matches upstream v1.5.0: 4 selectable styles)
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Menu Bar Icon Style")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                Text("Choose your menu bar battery style — thin single-stroke styles automatically adapt to light and dark macOS menu bars")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            HStack(spacing: 10) {
                                ForEach(TrayIconStyleKind.allCases, id: \.self) { style in
                                    TrayIconStyleCard(
                                        style: style,
                                        selected: TrayIconStyleKind.parse(store.settings.trayIconStyle) == style,
                                        palette: palette
                                    ) {
                                        store.updateSettings(statusMessage: "Menu bar icon style updated") { s in
                                            s.trayIconStyle = style.rawValue
                                        }
                                    }
                                }
                            }
                        }

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Include Mac Internal Battery",
                            subtitle: "Also monitor this Mac's built-in battery, capacity health %, and cycle count"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.includeMacBattery },
                                set: { v in
                                    store.updateSettings(statusMessage: "Battery sources updated") { s in
                                        s.includeMacBattery = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        settingRow(
                            title: "Exclude Mac Battery from Menu Bar Icon",
                            subtitle: "Keep your Mac visible in the dashboard, but ignore its level and AC charging bolt in the menu bar icon"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.excludeMacBatteryFromTrayIcon },
                                set: { v in
                                    store.updateSettings(statusMessage: "Menu bar icon updated") { s in
                                        s.excludeMacBatteryFromTrayIcon = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                        .padding(.leading, 14)
                        .opacity(store.settings.includeMacBattery ? 1.0 : 0.48)
                        .disabled(!store.settings.includeMacBattery)

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Show Sleeping USB Receiver Devices",
                            subtitle: "Keep paired Logi Bolt, Unifying, Razer, and Keychron Link devices visible while asleep"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.showSleepingDongleDevices },
                                set: { v in
                                    store.updateSettings(statusMessage: "Receiver visibility updated") { s in
                                        s.showSleepingDongleDevices = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Show Disconnected Bluetooth Devices",
                            subtitle: "Display paired Bluetooth devices (such as AirPods or standby mice) even when disconnected"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.showInactiveBluetoothDevices },
                                set: { v in
                                    store.updateSettings(statusMessage: "Bluetooth visibility updated") { s in
                                        s.showInactiveBluetoothDevices = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }
                }

                // 2b. Glanceable Inline Battery Strip (upstream v1.5.0)
                settingsCard(
                    title: "Inline Battery Strip",
                    subtitle: "Razor-thin floating battery percentage pill docked below the macOS menu bar"
                ) {
                    VStack(spacing: 14) {
                        settingRow(
                            title: "Show Inline Battery Strip",
                            subtitle: "Display live active device silhouettes and percentages in a non-focus-stealing pill"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.inlineBatteryStripEnabled },
                                set: { v in
                                    store.updateSettings(statusMessage: v ? "Inline battery strip enabled" : "Inline battery strip hidden") { s in
                                        s.inlineBatteryStripEnabled = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        VStack(spacing: 14) {
                            Divider().overlay(palette.divider)

                            settingRow(
                                title: "Strip Position",
                                subtitle: "Drag the pill horizontally along the top edge to reposition; saved per offset from right edge"
                            ) {
                                Button("Reset Position") {
                                    store.updateSettings(statusMessage: "Inline strip position reset") { s in
                                        s.inlineStripRightOffsetDip = nil
                                    }
                                }
                                .buttonStyle(FluentActionButtonStyle(palette: palette))
                                .disabled(store.settings.inlineStripRightOffsetDip == nil)
                                .opacity(store.settings.inlineStripRightOffsetDip == nil ? 0.55 : 1.0)
                            }

                            Divider().overlay(palette.divider)

                            settingRow(
                                title: "Left-Click Action",
                                subtitle: "Choose what happens when you click the inline strip"
                            ) {
                                HStack(spacing: 6) {
                                    let isOpenDash = store.settings.inlineStripClickAction
                                        .caseInsensitiveCompare(AppSettings.stripClickOpenDashboard) == .orderedSame
                                    pillChoice(label: "Toggle Flyout", selected: !isOpenDash) {
                                        store.updateSettings(statusMessage: "Strip click action updated") { s in
                                            s.inlineStripClickAction = AppSettings.stripClickToggleFlyout
                                        }
                                    }
                                    pillChoice(label: "Open Dashboard", selected: isOpenDash) {
                                        store.updateSettings(statusMessage: "Strip click action updated") { s in
                                            s.inlineStripClickAction = AppSettings.stripClickOpenDashboard
                                        }
                                    }
                                }
                            }

                            Divider().overlay(palette.divider)

                            settingRow(
                                title: "Auto-Hide in Fullscreen",
                                subtitle: "Automatically hide the floating strip while watching fullscreen video or playing games"
                            ) {
                                Toggle("", isOn: Binding(
                                    get: { store.settings.inlineStripAutoHideInFullscreen },
                                    set: { v in
                                        store.updateSettings(statusMessage: "Strip fullscreen behavior updated") { s in
                                            s.inlineStripAutoHideInFullscreen = v
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                        }
                        .opacity(store.settings.inlineBatteryStripEnabled ? 1.0 : 0.48)
                        .disabled(!store.settings.inlineBatteryStripEnabled)
                    }
                }

                // 3. Low Battery Alerts
                settingsCard(title: "Low Battery Alerts", subtitle: "Non-focus-stealing notices with independent thresholds and cooldowns") {
                    VStack(spacing: 16) {
                        settingRow(
                            title: "Enable Low Battery Notices",
                            subtitle: "Auto-dismisses immediately when the device plugs in or recovers"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.lowBatteryNoticesEnabled },
                                set: { v in
                                    store.updateSettings(statusMessage: "Low battery alerts updated") { s in
                                        s.lowBatteryNoticesEnabled = v
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        VStack(spacing: 14) {
                            Divider().overlay(palette.divider)

                            // Gentle threshold slider (15-50%)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Gentle Warning Threshold")
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                        Text("First heads-up while discharging")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                    Text("Below \(store.settings.gentleThresholdPercent)%")
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(palette.warningAccent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule()
                                                .fill(palette.warningSoftBg)
                                                .overlay(Capsule().strokeBorder(palette.warningSoftBorder, lineWidth: 1))
                                        )
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(max(15, store.settings.gentleThresholdPercent)) },
                                        set: { newVal in
                                            let gentle = Int(newVal.rounded())
                                            store.updateSettings(statusMessage: "Gentle threshold updated") { s in
                                                s.gentleThresholdPercent = gentle
                                                if s.criticalThresholdPercent >= gentle {
                                                    s.criticalThresholdPercent = max(5, gentle - 5)
                                                }
                                            }
                                        }
                                    ),
                                    in: 15...50,
                                    step: 1
                                )
                                .tint(palette.warningAccent)
                            }

                            settingRow(title: "Gentle Repeat Interval", subtitle: "Minimum wait before reminding again") {
                                HStack(spacing: 6) {
                                    forIntervalPill(label: "30 min", minutes: 30, current: store.settings.gentleCooldownMinutes) { m in
                                        store.updateSettings(statusMessage: "Gentle interval updated") { $0.gentleCooldownMinutes = m }
                                    }
                                    forIntervalPill(label: "1 hour", minutes: 60, current: store.settings.gentleCooldownMinutes) { m in
                                        store.updateSettings(statusMessage: "Gentle interval updated") { $0.gentleCooldownMinutes = m }
                                    }
                                    forIntervalPill(label: "2 hours", minutes: 120, current: store.settings.gentleCooldownMinutes) { m in
                                        store.updateSettings(statusMessage: "Gentle interval updated") { $0.gentleCooldownMinutes = m }
                                    }
                                }
                            }

                            Divider().overlay(palette.divider)

                            // Critical threshold slider (5-30%)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Critical Warning Threshold")
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                        Text("Escalates immediately when crossed")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                    Text("Below \(store.settings.criticalThresholdPercent)%")
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(palette.criticalAccent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule()
                                                .fill(palette.criticalSoftBg)
                                                .overlay(Capsule().strokeBorder(palette.criticalSoftBorder, lineWidth: 1))
                                        )
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(store.settings.criticalThresholdPercent) },
                                        set: { newVal in
                                            let crit = Int(newVal.rounded())
                                            store.updateSettings(statusMessage: "Critical threshold updated") { s in
                                                s.criticalThresholdPercent = crit
                                                if crit >= s.gentleThresholdPercent {
                                                    s.gentleThresholdPercent = min(50, crit + 5)
                                                }
                                            }
                                        }
                                    ),
                                    in: 5...30,
                                    step: 1
                                )
                                .tint(palette.criticalAccent)
                            }

                            settingRow(title: "Critical Repeat Interval", subtitle: "Minimum wait between critical reminders") {
                                HStack(spacing: 6) {
                                    forIntervalPill(label: "5 min", minutes: 5, current: store.settings.criticalCooldownMinutes) { m in
                                        store.updateSettings(statusMessage: "Critical interval updated") { $0.criticalCooldownMinutes = m }
                                    }
                                    forIntervalPill(label: "15 min", minutes: 15, current: store.settings.criticalCooldownMinutes) { m in
                                        store.updateSettings(statusMessage: "Critical interval updated") { $0.criticalCooldownMinutes = m }
                                    }
                                    forIntervalPill(label: "30 min", minutes: 30, current: store.settings.criticalCooldownMinutes) { m in
                                        store.updateSettings(statusMessage: "Critical interval updated") { $0.criticalCooldownMinutes = m }
                                    }
                                }
                            }

                            Divider().overlay(palette.divider)

                            settingRow(
                                title: "Play Alert Sound on Critical Battery",
                                subtitle: "Play the macOS alert sound when a critical notification arrives"
                            ) {
                                Toggle("", isOn: Binding(
                                    get: { store.settings.playCriticalAlertSound },
                                    set: { v in
                                        store.updateSettings(statusMessage: "Alert sound updated") { $0.playCriticalAlertSound = v }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }

                            Divider().overlay(palette.divider)

                            settingRow(
                                title: "macOS Notification Center",
                                subtitle: "Delivered via native macOS Notifications (banners, sounds & Focus rules)"
                            ) {
                                Button("Open System Settings") {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .opacity(store.settings.lowBatteryNoticesEnabled ? 1.0 : 0.48)
                        .disabled(!store.settings.lowBatteryNoticesEnabled)
                    }
                }

                // 4. Charging & Focus Protection
                settingsCard(title: "Charging & Focus Protection", subtitle: "Full-charge reminders and fullscreen / Focus suppression") {
                    VStack(spacing: 14) {
                        settingRow(
                            title: "Notify When Charge Target Reached",
                            subtitle: "Fires once per charging session (no startup spam if already plugged in)"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.fullChargeNoticesEnabled },
                                set: { v in
                                    store.updateSettings(statusMessage: "Charge target notices updated") { $0.fullChargeNoticesEnabled = v }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        settingRow(title: "Charge Target Level", subtitle: "Alert when charging hits this percentage") {
                            let targets = [80, 85, 90, 95, 100]
                            let activeTarget = targets.contains(store.settings.fullChargeTargetPercent) ? store.settings.fullChargeTargetPercent : 100
                            HStack(spacing: 6) {
                                ForEach(targets, id: \.self) { t in
                                    pillChoice(label: "\(t)%", selected: activeTarget == t) {
                                        store.updateSettings(statusMessage: "Charge target set to \(t)%") { $0.fullChargeTargetPercent = t }
                                    }
                                }
                            }
                        }
                        .opacity(store.settings.fullChargeNoticesEnabled ? 1.0 : 0.48)
                        .disabled(!store.settings.fullChargeNoticesEnabled)

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Suppress Notices in Fullscreen & Focus",
                            subtitle: "Defer popups during fullscreen apps/games, lock screen, and Do Not Disturb"
                        ) {
                            Toggle("", isOn: Binding(
                                get: { store.settings.suppressAlertsInFullscreen },
                                set: { v in
                                    store.updateSettings(statusMessage: "Focus protection updated") { $0.suppressAlertsInFullscreen = v }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }
                }

                // 5. macOS Hardware Permissions
                settingsCard(title: "macOS Hardware Permissions", subtitle: "Required for raw USB vendor HID reports and passive AirPods BLE beacons") {
                    VStack(spacing: 14) {
                        settingRow(
                            title: "Input Monitoring (USB Receivers)",
                            subtitle: "Needed by IOKit HID for Logitech Bolt/Unifying, Razer dongles, and Keychron Raw HID"
                        ) {
                            HStack(spacing: 8) {
                                permissionBadge(store.inputMonitoringStatus.rawValue, granted: store.inputMonitoringStatus == .granted)
                                Button("Open Settings") {
                                    CompanionAlertService.openInputMonitoringSettings()
                                }
                                .buttonStyle(FluentActionButtonStyle(palette: palette))
                            }
                        }

                        Divider().overlay(palette.divider)

                        settingRow(
                            title: "Bluetooth (AirPods BLE Beacons)",
                            subtitle: "Enables passive Apple Continuity decoding for AirPods colorways and charging flags"
                        ) {
                            HStack(spacing: 8) {
                                permissionBadge(store.bluetoothAuthStatus, granted: store.bluetoothAuthStatus == "Granted")
                                Button("Open Settings") {
                                    CompanionAlertService.openBluetoothPrivacySettings()
                                }
                                .buttonStyle(FluentActionButtonStyle(palette: palette))
                            }
                        }
                    }
                }

                // Footer row
                HStack {
                    Text(store.saveStatusText)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textTertiary)
                    Spacer()
                    Button("Reset to Defaults") {
                        store.resetSettingsToDefaults()
                    }
                    .buttonStyle(FluentActionButtonStyle(palette: palette))
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 28)
        }
        .onAppear {
            store.refreshPermissionStatuses()
        }
    }

    private func settingsCard<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
            }
            content()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 12)
            control()
        }
    }

    private func pillChoice(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(selected ? palette.accentText : palette.textSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? palette.accentSoftBg : palette.controlFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(selected ? palette.accentSoftBorder : palette.controlBorder, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func forIntervalPill(label: String, minutes: Int, current: Int, action: @escaping (Int) -> Void) -> some View {
        pillChoice(label: label, selected: current == minutes) {
            action(minutes)
        }
    }

    private func permissionBadge(_ text: String, granted: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(granted ? palette.successAccent : palette.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(granted ? palette.successSoftBg : palette.statusPillBg)
                    .overlay(Capsule().strokeBorder(granted ? palette.successSoftBorder : palette.statusPillBorder, lineWidth: 1))
            )
    }
}

private struct TrayIconStyleCard: View {
    let style: TrayIconStyleKind
    let selected: Bool
    let palette: ThemePalette
    let onSelect: () -> Void
    @State private var isHovered = false

    private static let appIconImage: NSImage? = {
        guard let url = AppResources.appIconURL() else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(hex: 0x1C1E26))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                    previewGlyph
                }
                .frame(width: 54, height: 36)
                .padding(.bottom, 8)

                Text(style.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                Text(style.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .padding(.top, 1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? palette.accentSoftBg : (isHovered ? palette.controlHover : palette.controlFill))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                selected ? palette.accentSoftBorder : (isHovered ? palette.cardHoverBorder : palette.controlBorder),
                                lineWidth: 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var previewGlyph: some View {
        switch style {
        case .retroCells:
            Canvas { ctx, size in
                let sx = size.width / 32.0
                let sy = size.height / 32.0
                ctx.scaleBy(x: sx, y: sy)
                let shell = Path(roundedRect: CGRect(x: 1.5, y: 9.2, width: 25.4, height: 13.6), cornerRadius: 3.2)
                let nub = Path(roundedRect: CGRect(x: 28.1, y: 13.2, width: 2.0, height: 5.6), cornerRadius: 1.0)
                let colors: [Color] = [Color(hex: 0x34A853), Color(hex: 0x4285F4), Color(hex: 0xFBBC05), Color(hex: 0xEA4335)]
                let xs: [CGFloat] = [3.8, 9.5, 15.2, 20.9]
                for i in 0..<4 {
                    ctx.fill(Path(roundedRect: CGRect(x: xs[i], y: 11.4, width: 3.6, height: 9.2), cornerRadius: 0.9), with: .color(colors[i]))
                }
                ctx.stroke(shell, with: .color(.white), lineWidth: 1.5)
                ctx.fill(nub, with: .color(.white))
            }
            .frame(width: 30, height: 30)

        case .fluentSpectrum:
            Canvas { ctx, size in
                let sx = size.width / 32.0
                let sy = size.height / 32.0
                ctx.scaleBy(x: sx, y: sy)
                let shell = Path(roundedRect: CGRect(x: 1.8, y: 8.0, width: 24.4, height: 16.0), cornerRadius: 4.2)
                let nub = Path(roundedRect: CGRect(x: 27.5, y: 12.6, width: 2.2, height: 6.8), cornerRadius: 1.1)
                ctx.fill(shell, with: .color(Color.white.opacity(0.10)))
                let fill = Path(roundedRect: CGRect(x: 3.9, y: 10.1, width: 15.8, height: 11.8), cornerRadius: 2.2)
                ctx.fill(
                    fill,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color(hex: 0x34A853), location: 0.0),
                            .init(color: Color(hex: 0x4285F4), location: 0.38),
                            .init(color: Color(hex: 0xFBBC05), location: 0.72),
                            .init(color: Color(hex: 0xEA4335), location: 1.0)
                        ]),
                        startPoint: CGPoint(x: 3.9, y: 16.0),
                        endPoint: CGPoint(x: 24.1, y: 16.0)
                    )
                )
                ctx.stroke(shell, with: .color(.white), lineWidth: 1.55)
                ctx.fill(nub, with: .color(.white))
            }
            .frame(width: 30, height: 30)

        case .monochromeCells:
            Canvas { ctx, size in
                let sx = size.width / 32.0
                let sy = size.height / 32.0
                ctx.scaleBy(x: sx, y: sy)
                let shell = Path(roundedRect: CGRect(x: 1.5, y: 9.2, width: 25.4, height: 13.6), cornerRadius: 3.2)
                let nub = Path(roundedRect: CGRect(x: 28.1, y: 13.2, width: 2.0, height: 5.6), cornerRadius: 1.0)
                let xs: [CGFloat] = [3.8, 9.5, 15.2, 20.9]
                for i in 0..<4 {
                    let fill: Color = i < 3 ? .white : Color.white.opacity(34.0 / 255.0)
                    ctx.fill(Path(roundedRect: CGRect(x: xs[i], y: 11.4, width: 3.6, height: 9.2), cornerRadius: 0.9), with: .color(fill))
                }
                ctx.stroke(shell, with: .color(.white), lineWidth: 1.55)
                ctx.fill(nub, with: .color(.white))
            }
            .frame(width: 30, height: 30)

        case .classicRainbow:
            if let img = Self.appIconImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: "battery.100percent")
                    .foregroundStyle(.white)
            }
        }
    }
}
