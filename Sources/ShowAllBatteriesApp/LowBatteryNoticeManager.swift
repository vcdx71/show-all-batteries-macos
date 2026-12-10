import AppKit
import ShowAllBatteriesCore
import SwiftUI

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

/// Manages a top-right stack of non-focus-stealing floating `NSPanel` notices on macOS.
/// Deduplicates by canonical device key, pauses auto-dismiss on hover, and auto-dismisses
/// stale notices as soon as a device starts charging, disconnects, or recovers.
@MainActor
final class LowBatteryNoticeManager {
    private final class ActiveNotice {
        let canonicalKey: String
        let alert: LowBatteryAlert
        let panel: NSPanel
        var remainingSeconds: Double
        var isHovered = false
        var isClosing = false

        init(canonicalKey: String, alert: LowBatteryAlert, panel: NSPanel, duration: Double) {
            self.canonicalKey = canonicalKey
            self.alert = alert
            self.panel = panel
            self.remainingSeconds = duration
        }
    }

    private let edgeMarginRight: CGFloat = 16
    private let edgeMarginTop: CGFloat = 14
    private let stackSpacing: CGFloat = 8
    private var notices: [ActiveNotice] = []
    private var tickTimer: Timer?
    private let onInspectDevice: (DeviceInfo) -> Void
    private var currentAppearance: NSAppearance?

    init(onInspectDevice: @escaping (DeviceInfo) -> Void) {
        self.onInspectDevice = onInspectDevice
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        currentAppearance = appearance
        for n in notices {
            n.panel.appearance = appearance
        }
    }

    func show(alerts: [LowBatteryAlert], playCriticalSound: Bool) {
        for alert in alerts {
            showSingle(alert, playCriticalSound: playCriticalSound)
        }
    }

    private func showSingle(_ alert: LowBatteryAlert, playCriticalSound: Bool) {
        let key = DeviceKeyNormalizer.canonicalDeviceKey(for: alert.device).lowercased()

        // Immediately replace existing notice for the same device (e.g. Gentle -> Critical escalation)
        if let idx = notices.firstIndex(where: { $0.canonicalKey == key }) {
            let old = notices.remove(at: idx)
            old.panel.orderOut(nil)
            old.panel.close()
        }

        let duration: Double = switch alert.severity {
        case .gentle: 9.0
        case .critical: 14.0
        case .fullCharge: 8.0
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 348, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // SwiftUI draws unified rounded shadow
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.appearance = currentAppearance

        let active = ActiveNotice(canonicalKey: key, alert: alert, panel: panel, duration: duration)

        let view = LowBatteryNoticeView(
            alert: alert,
            onInspect: { [weak self] in
                guard let self else { return }
                self.onInspectDevice(alert.device)
                self.dismissAnimated(key: key)
            },
            onDismiss: { [weak self] in
                self?.dismissAnimated(key: key)
            },
            onHoverChanged: { hovering in
                active.isHovered = hovering
            }
        )

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 348, height: 68)
        panel.contentView = host

        notices.append(active)
        repositionAll(animateExisting: true, newlyAdded: active)

        panel.alphaValue = 0
        panel.orderFrontRegardless()

        let finalFrame = panel.frame
        var startFrame = finalFrame
        startFrame.origin.y += 14
        panel.setFrame(startFrame, display: false)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
            panel.animator().setFrame(finalFrame, display: true)
        }

        if alert.severity == .critical && playCriticalSound {
            if let sound = NSSound(named: NSSound.Name("Sosumi")) ?? NSSound(named: NSSound.Name("Ping")) {
                sound.play()
            } else {
                NSSound.beep()
            }
        }

        ensureTimerRunning()
    }

    /// Auto-dismisses open notices once a device starts charging, recovers, disconnects, or unplugs.
    func dismissStaleNotices(currentDevices: [DeviceInfo], gentleThreshold: Int) {
        guard !notices.isEmpty else { return }
        let byKey = Dictionary(
            currentDevices.map { (DeviceKeyNormalizer.canonicalDeviceKey(for: $0).lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var toDismiss: [String] = []
        for notice in notices where !notice.isClosing {
            guard let dev = byKey[notice.canonicalKey], dev.isConnectedOrCharging else {
                toDismiss.append(notice.canonicalKey)
                continue
            }

            switch notice.alert.severity {
            case .gentle, .critical:
                if dev.isChargingState || dev.batteryPercent == nil || (dev.batteryPercent ?? 0) >= gentleThreshold {
                    toDismiss.append(notice.canonicalKey)
                }
            case .fullCharge:
                if !dev.isChargingState {
                    toDismiss.append(notice.canonicalKey)
                }
            }
        }

        for key in toDismiss {
            dismissAnimated(key: key)
        }
    }

    func closeAll() {
        tickTimer?.invalidate()
        tickTimer = nil
        for n in notices {
            n.panel.orderOut(nil)
            n.panel.close()
        }
        notices.removeAll()
    }

    private func dismissAnimated(key: String) {
        guard let idx = notices.firstIndex(where: { $0.canonicalKey == key }) else { return }
        let item = notices[idx]
        guard !item.isClosing else { return }
        item.isClosing = true
        notices.remove(at: idx)
        repositionAll(animateExisting: true, newlyAdded: nil)

        var exitFrame = item.panel.frame
        exitFrame.origin.y += 10

        let panel = item.panel
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
            panel.animator().setFrame(exitFrame, display: true)
        }, completionHandler: {
            Task { @MainActor in
                panel.orderOut(nil)
                panel.close()
            }
        })

        if notices.isEmpty {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    private func repositionAll(animateExisting: Bool, newlyAdded: ActiveNotice?) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        var cursorTopY = vf.maxY - edgeMarginTop

        for notice in notices {
            let size = notice.panel.frame.size
            let target = NSRect(
                x: vf.maxX - size.width - edgeMarginRight,
                y: cursorTopY - size.height,
                width: size.width,
                height: size.height
            )
            cursorTopY -= (size.height + stackSpacing)

            if notice === newlyAdded || !animateExisting {
                notice.panel.setFrame(target, display: true)
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    notice.panel.animator().setFrame(target, display: true)
                }
            }
        }
    }

    private func ensureTimerRunning() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onTick()
            }
        }
    }

    private func onTick() {
        var expired: [String] = []
        for notice in notices where !notice.isHovered && !notice.isClosing {
            notice.remainingSeconds -= 0.2
            if notice.remainingSeconds <= 0 {
                expired.append(notice.canonicalKey)
            }
        }
        for key in expired {
            dismissAnimated(key: key)
        }
    }
}
