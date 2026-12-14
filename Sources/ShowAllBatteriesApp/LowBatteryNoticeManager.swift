import AppKit
import ShowAllBatteriesCore
import SwiftUI
import UserNotifications

/// SwiftUI body for floating non-focus-stealing battery alert notices (Gentle, Critical, FullCharge).
struct LowBatteryNoticeView: View {
    let alert: LowBatteryAlert
    let onInspect: () -> Void
    let onDismiss: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseDim = false
    @State private var dismissHovered = false

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    private var accentColor: Color {
        switch alert.severity {
        case .gentle: return palette.warningAccent
        case .critical: return palette.criticalAccent
        case .fullCharge: return palette.chargingAccent
        }
    }

    private var messageText: String {
        switch alert.severity {
        case .gentle:
            return "Low battery — charge soon"
        case .critical:
            return "Critically low — plug in now"
        case .fullCharge:
            let target = alert.thresholdPercent ?? 100
            return target >= 100
                ? "Fully charged — ready to unplug"
                : "Reached \(target)% — ready to unplug"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left 3pt semantic accent bar (pulses on Critical)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(accentColor)
                .frame(width: 3)
                .opacity(alert.severity == .critical && pulseDim ? 0.42 : 1.0)
                .padding(.leading, 9)
                .padding(.vertical, 12)

            HStack(spacing: 12) {
                ArtworkImageView(
                    iconKey: alert.device.iconKey,
                    category: alert.device.category,
                    isChargingView: alert.severity == .fullCharge,
                    fallbackSize: 22
                )
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(alert.device.displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text("\(alert.batteryPercent)%")
                            .font(.system(size: 14, weight: .bold).monospacedDigit())
                            .foregroundStyle(accentColor)
                    }
                    Text(messageText)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(dismissHovered ? palette.navItemHoverBg : .clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { dismissHovered = $0 }
                .help("Dismiss")
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .padding(.vertical, 13)
        }
        .frame(width: 348, height: 68)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow, state: .active)
                palette.noticeTint
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.noticeBorder, lineWidth: 1)
        )
        .shadow(color: palette.shadowColor.opacity(0.9), radius: 14, x: 0, y: 6)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture { onInspect() }
        .onHover { onHoverChanged($0) }
        .onAppear {
            if alert.severity == .critical && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulseDim = true
                }
            }
        }
    }
}

/// Manages native macOS Notification Center (`UNUserNotificationCenter`) battery alerts
/// (Gentle, Critical, and Full Charge).
/// Registers the app in System Settings → Notifications on launch, deduplicates/escalates
/// in-place by canonical device key, supports click-to-inspect, respects Focus / Do Not Disturb,
/// and automatically clears delivered notifications once a device starts charging or recovers.
@MainActor
final class LowBatteryNoticeManager: NSObject {
    private static let categoryGentle = "SHOW_ALL_BATTERIES_GENTLE"
    private static let categoryCritical = "SHOW_ALL_BATTERIES_CRITICAL"
    private static let categoryFullCharge = "SHOW_ALL_BATTERIES_FULL_CHARGE"
    private static let threadIdentifier = "com.vcdx71.ShowAllBatteries.batteryAlerts"
    private nonisolated static let userInfoCanonicalKey = "canonicalKey"

    private let onInspectDevice: (DeviceInfo) -> Void
    private var deliveredAlertsByKey: [String: LowBatteryAlert] = [:]
    private var isRegistered = false

    init(onInspectDevice: @escaping (DeviceInfo) -> Void) {
        self.onInspectDevice = onInspectDevice
        super.init()
    }

    /// Registers `UNUserNotificationCenter` delegate, categories, and requests notification
    /// authorization so Show All Batteries appears in System Settings → Notifications.
    /// Safe no-op when running as an unbundled CLI executable.
    func registerAndRequestAuthorization() {
        guard StartupRegistrationService.isRunningFromAppBundle, !isRegistered else { return }
        isRegistered = true

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let categories: Set<UNNotificationCategory> = [
            UNNotificationCategory(identifier: Self.categoryGentle, actions: [], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.categoryCritical, actions: [], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.categoryFullCharge, actions: [], intentIdentifiers: [], options: [])
        ]
        center.setNotificationCategories(categories)

        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func applyAppearance(_: NSAppearance?) {
        // Native macOS Notification Center adapts automatically to system appearance.
    }

    func show(alerts: [LowBatteryAlert], playCriticalSound: Bool) {
        guard StartupRegistrationService.isRunningFromAppBundle, !alerts.isEmpty else { return }
        registerAndRequestAuthorization()
        for alert in alerts {
            showSingle(alert, playCriticalSound: playCriticalSound)
        }
    }

    private func showSingle(_ alert: LowBatteryAlert, playCriticalSound: Bool) {
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: alert.device).lowercased()
        let identifier = Self.notificationIdentifier(for: key)
        deliveredAlertsByKey[key] = alert

        let content = UNMutableNotificationContent()
        content.title = "\(alert.device.displayName) — \(alert.batteryPercent)%"
        content.body = Self.messageText(for: alert)
        content.threadIdentifier = Self.threadIdentifier
        content.userInfo = [Self.userInfoCanonicalKey: key]

        switch alert.severity {
        case .gentle:
            content.categoryIdentifier = Self.categoryGentle
            content.interruptionLevel = .active
            content.sound = nil
        case .critical:
            content.categoryIdentifier = Self.categoryCritical
            content.interruptionLevel = .timeSensitive
            content.sound = playCriticalSound ? .default : nil
        case .fullCharge:
            content.categoryIdentifier = Self.categoryFullCharge
            content.interruptionLevel = .active
            content.sound = nil
        }

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// Auto-dismisses delivered notifications once a device starts charging, recovers, disconnects, or unplugs.
    func dismissStaleNotices(currentDevices: [DeviceInfo], gentleThreshold: Int) {
        guard StartupRegistrationService.isRunningFromAppBundle, !deliveredAlertsByKey.isEmpty else { return }

        let byKey = Dictionary(
            currentDevices.map { (DeviceKeyNormalizer.canonicalDeviceKey(for: $0).lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var staleKeys: [String] = []
        for (key, alert) in deliveredAlertsByKey {
            guard let dev = byKey[key], dev.isConnectedOrCharging else {
                staleKeys.append(key)
                continue
            }

            switch alert.severity {
            case .gentle, .critical:
                if dev.isChargingState || dev.batteryPercent == nil || (dev.batteryPercent ?? 0) >= gentleThreshold {
                    staleKeys.append(key)
                }
            case .fullCharge:
                if !dev.isChargingState {
                    staleKeys.append(key)
                }
            }
        }

        guard !staleKeys.isEmpty else { return }
        let ids = staleKeys.map { Self.notificationIdentifier(for: $0) }
        for key in staleKeys {
            deliveredAlertsByKey.removeValue(forKey: key)
        }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func closeAll() {
        let ids = deliveredAlertsByKey.keys.map { Self.notificationIdentifier(for: $0) }
        deliveredAlertsByKey.removeAll()
        guard StartupRegistrationService.isRunningFromAppBundle, !ids.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    private static func notificationIdentifier(for canonicalKey: String) -> String {
        "battery.\(canonicalKey)"
    }

    private static func messageText(for alert: LowBatteryAlert) -> String {
        switch alert.severity {
        case .gentle:
            return "Low battery — charge soon"
        case .critical:
            return "Critically low — plug in now"
        case .fullCharge:
            let target = alert.thresholdPercent ?? 100
            return target >= 100
                ? "Fully charged — ready to unplug"
                : "Reached \(target)% — ready to unplug"
        }
    }
}

extension LowBatteryNoticeManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        var options: UNNotificationPresentationOptions = [.banner, .list]
        if notification.request.content.sound != nil {
            options.insert(.sound)
        }
        completionHandler(options)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let key = response.notification.request.content.userInfo[Self.userInfoCanonicalKey] as? String
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let key {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let alert = self.deliveredAlertsByKey.removeValue(forKey: key) {
                    self.onInspectDevice(alert.device)
                }
            }
        }
        completionHandler()
    }
}
