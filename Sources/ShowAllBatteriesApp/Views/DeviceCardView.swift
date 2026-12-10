import ShowAllBatteriesCore
import SwiftUI

/// Exact 244×304 5-row studio device card matching upstream layout, colors, hover lift,
/// charging halo, top-down/3:4 artwork switch, status pill, and multi-component sub-battery strip.
struct DeviceCardView: View {
    let device: DeviceInfo
    let lowThreshold: Int
    let criticalThreshold: Int
    let animatePulse: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isPressed = false

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    private var stateDotColor: Color {
        if device.isInactive {
            return palette.isDark ? Color(hex: 0x525969) : Color(hex: 0x9AA4B5)
        }
        if device.isChargingState {
            return palette.isDark ? Color(hex: 0x34D399) : Color(hex: 0x0F9D71)
        }
        return palette.connectedDot
    }

    private var stateTextColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.chargingAccent }
        return palette.textSecondary
    }

    private var percentTextColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.chargingAccent }
        if device.isCriticalBattery(criticalThreshold: criticalThreshold) { return palette.criticalAccent }
        if device.isLowBattery(lowThreshold: lowThreshold) { return palette.warningAccent }
        return palette.textPrimary
    }

    private var cardBackground: Color {
        if device.isInactive { return palette.cardInactiveBg }
        return isHovered ? palette.cardHoverBg : palette.cardBg
    }

    private var cardBorderColor: Color {
        if device.isInactive { return palette.cardInactiveBorder }
        if device.isChargingState { return palette.cardChargingBorder }
        return isHovered ? palette.cardHoverBorder : palette.cardBorder
    }

    private var liftY: CGFloat {
        if reduceMotion { return 0 }
        if isPressed { return -2 }
        return isHovered ? -6 : 0
    }

    private var artworkLiftY: CGFloat {
        if reduceMotion { return 0 }
        if isPressed { return -2 }
        return isHovered ? -5 : 0
    }

    private var artworkScale: CGFloat {
        if reduceMotion { return 1.0 }
        if isPressed { return 1.01 }
        return isHovered ? 1.035 : 1.0
    }

    var body: some View {
        ZStack {
            // Decoupled shadow layer so charging halo pulse does not re-blur the card
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(cardBackground)
                .shadow(
                    color: palette.shadowColor.opacity(isHovered ? 0.95 : 0.65),
                    radius: isHovered ? 14 : 8,
                    x: 0,
                    y: isHovered ? 7 : 4
                )
                .offset(y: reduceMotion ? 0 : (isPressed ? -1 : (isHovered ? -2.5 : 0)))

            VStack(spacing: 0) {
                // Row 1: Artwork Stage
                ZStack {
                    if !device.isInactive {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [palette.cardSpotlight, .clear],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: 74
                                )
                            )
                            .frame(width: 148, height: 148)
                    }

                    if device.isChargingState && !device.isInactive {
                        ChargingHaloView(isActive: animatePulse && (device.batteryPercent ?? 0) < 100, diameter: 170)
                    }

                    ArtworkImageView(
                        iconKey: device.iconKey,
                        category: device.category,
                        isChargingView: device.isChargingState && !device.isInactive,
                        isInactive: device.isInactive,
                        fallbackSize: 54
                    )
                    .frame(maxWidth: 200, maxHeight: 154)
                    .offset(y: artworkLiftY)
                    .scaleEffect(artworkScale)

                    // Top-right hover chevron
                    VStack {
                        HStack {
                            Spacer()
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.controlFill.opacity(0.9))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(palette.controlBorder, lineWidth: 0.75)
                                    )
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .frame(width: 24, height: 24)
                            .opacity(isHovered ? 0.92 : 0)
                            .offset(x: isHovered ? 0 : 4)
                        }
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 2)
                .padding(.bottom, 8)

                // Row 2: Device Name
                Text(device.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(device.isInactive ? palette.textInactive : palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.top, 2)
                    .padding(.bottom, 3)

                // Row 3: State Subtitle
                HStack(spacing: 6) {
                    Circle()
                        .fill(stateDotColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(device.stateDisplayText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(stateTextColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .padding(.bottom, 10)
                .help(device.isChargingState ? (device.chargingEtaTooltip ?? "Charging") : (device.effectiveBatteryTooltip ?? device.stateDisplayText))

                // Row 4: Status Pill
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        BatteryMeterView(
                            percent: device.batteryPercent,
                            isCharging: device.isChargingState,
                            isInactive: device.isInactive,
                            lowThreshold: lowThreshold,
                            criticalThreshold: criticalThreshold
                        )
                        Text(device.batteryDisplayText)
                            .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(percentTextColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(device.effectiveBatteryTooltip ?? "\(device.displayName): \(device.batteryDisplayText)")

                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 1, height: 18)
                        .padding(.horizontal, 10)

                    ConnectionBadgeView(
                        connectionType: device.connectionType,
                        connectionLabel: device.connectionLabel,
                        isInactive: device.isInactive
                    )
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(device.isChargingState && !device.isInactive ? palette.statusPillChargingBg : palette.statusPillBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    device.isChargingState && !device.isInactive ? palette.statusPillChargingBorder : palette.statusPillBorder,
                                    lineWidth: 1
                                )
                        )
                )

                // Row 5: Optional Sub-Battery Strip (AirPods Pro 3 L · R · Case)
                if let sub = device.subBatteryCompactSummary {
                    Text(sub)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(device.isInactive ? palette.textInactive : palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(width: 244, height: 304)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(cardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(cardBorderColor, lineWidth: 1)
                    )
            )
            .offset(y: liftY)
        }
        .frame(width: 244, height: 304)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(.easeOut(duration: isPressed ? 0.085 : 0.21), value: isHovered)
        .animation(.easeOut(duration: 0.085), value: isPressed)
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { value in
                    isPressed = false
                    if abs(value.translation.width) < 12 && abs(value.translation.height) < 12 {
                        onSelect()
                    }
                }
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(device.displayName), \(device.stateDisplayText), \(device.batteryDisplayText)")
    }
}
