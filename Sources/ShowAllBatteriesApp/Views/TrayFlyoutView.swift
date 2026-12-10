import ShowAllBatteriesCore
import SwiftUI

/// Minimalist, icon-first 360pt menu bar popover flyout matching upstream's TrayFlyoutWindow.
struct TrayFlyoutView: View {
    @Bindable var store: AppStore
    let onSelectDevice: (DeviceInfo) -> Void
    let onOpenDashboard: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            let devices = store.displayedDevices
            if devices.isEmpty {
                VStack(spacing: 4) {
                    Text("No wireless devices connected")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("Connect a receiver or Bluetooth device to monitor its battery.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(devices) { dev in
                            FlyoutDeviceRow(
                                device: dev,
                                lowThreshold: store.settings.gentleThresholdPercent,
                                criticalThreshold: store.settings.criticalThresholdPercent,
                                palette: palette
                            ) {
                                onSelectDevice(dev)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 370)
            }

            // Bottom icon-only action bar
            HStack(spacing: 4) {
                flyoutIconButton(systemName: "rectangle.grid.2x2", tooltip: "Open Dashboard", action: onOpenDashboard)
                Spacer()
                flyoutIconButton(
                    systemName: "arrow.clockwise",
                    tooltip: store.isScanning ? "Scanning..." : "Refresh",
                    disabled: store.isScanning
                ) {
                    store.refreshNow(forceProfiler: true)
                }
                flyoutIconButton(systemName: "gearshape", tooltip: "Settings", action: onOpenSettings)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.flyoutFooterBg)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1)
            }
        }
        .frame(width: 360)
        .background(
            ZStack {
                VisualEffectView(material: .popover, blendingMode: .behindWindow, state: .active)
                palette.flyoutTint
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.flyoutBorder, lineWidth: 1)
        )
    }

    private func flyoutIconButton(
        systemName: String,
        tooltip: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(disabled ? palette.textInactive : palette.textSecondary)
                .frame(width: 34, height: 30)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(FlyoutToolbarButtonStyle(palette: palette))
        .disabled(disabled)
        .help(tooltip)
    }
}

private struct FlyoutDeviceRow: View {
    let device: DeviceInfo
    let lowThreshold: Int
    let criticalThreshold: Int
    let palette: ThemePalette
    let action: () -> Void

    @State private var isHovered = false

    private var stateDotColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.successAccent }
        return palette.connectedDot
    }

    private var percentColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.chargingAccent }
        if device.isCriticalBattery(criticalThreshold: criticalThreshold) { return palette.criticalAccent }
        if device.isLowBattery(lowThreshold: lowThreshold) { return palette.warningAccent }
        return palette.textPrimary
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ArtworkImageView(
                    iconKey: device.iconKey,
                    category: device.category,
                    isChargingView: device.isChargingState && !device.isInactive,
                    isInactive: device.isInactive,
                    fallbackSize: 22
                )
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(device.isInactive ? palette.textInactive : palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(stateDotColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(device.flyoutSubtitleText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(device.isChargingState && !device.isInactive ? palette.chargingAccent : palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    BatteryMeterView(
                        percent: device.batteryPercent,
                        isCharging: device.isChargingState,
                        isInactive: device.isInactive,
                        lowThreshold: lowThreshold,
                        criticalThreshold: criticalThreshold
                    )
                    Text(device.batteryDisplayText)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(percentColor)
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(device.isInactive ? palette.cardInactiveBg : (isHovered ? palette.cardHoverBg : palette.cardBg))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                device.isInactive
                                    ? palette.cardInactiveBorder
                                    : (device.isChargingState
                                        ? palette.cardChargingBorder
                                        : (isHovered ? palette.cardHoverBorder : palette.cardBorder)),
                                lineWidth: 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct FlyoutToolbarButtonStyle: ButtonStyle {
    let palette: ThemePalette
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? palette.controlPressed : (hovered ? palette.navItemHoverBg : .clear))
            )
            .onHover { hovered = $0 }
    }
}
