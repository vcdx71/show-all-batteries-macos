import ShowAllBatteriesCore
import SwiftUI

/// Theme-adaptive 3-card Battery Health section (Overall Health, Relative Max Capacity with 80% tick,
/// and Charge Cycle Count), with a graceful explanation banner when hardware telemetry isn't exposed.
struct BatteryHealthSectionView: View {
    let device: DeviceInfo
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    private var healthColor: Color {
        switch device.batteryHealth {
        case .good: return palette.successAccent
        case .fair: return palette.warningAccent
        case .poor: return palette.criticalAccent
        case .unavailable: return palette.textTertiary
        }
    }

    private var healthSoftBg: Color {
        switch device.batteryHealth {
        case .good: return palette.successSoftBg
        case .fair: return palette.warningSoftBg
        case .poor: return palette.criticalSoftBg
        case .unavailable: return palette.statusPillBg
        }
    }

    private var healthSoftBorder: Color {
        switch device.batteryHealth {
        case .good: return palette.successSoftBorder
        case .fair: return palette.warningSoftBorder
        case .poor: return palette.criticalSoftBorder
        case .unavailable: return palette.statusPillBorder
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Battery Health")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("Long-term capacity retention and full charge cycle metrics")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Text(device.hasBatteryHealthData ? "Health Telemetry Active" : "Telemetry Unavailable")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(device.hasBatteryHealthData ? palette.chargingAccent : palette.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(device.hasBatteryHealthData ? palette.chargingSoftBg : palette.statusPillBg)
                            .overlay(
                                Capsule()
                                    .strokeBorder(device.hasBatteryHealthData ? palette.chargingSoftBorder : palette.statusPillBorder, lineWidth: 1)
                            )
                    )
            }
            .padding(.horizontal, 2)

            HStack(spacing: 12) {
                overallHealthCard
                maxCapacityCard
                cycleCountCard
            }

            if !device.hasBatteryHealthData {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                    Text("Most wireless peripherals only expose current charge percentage. Health metrics appear automatically when firmware reports Bluetooth SIG Battery Service v1.1 (0x2BEA / 0x2BEB) or Apple Smart Battery telemetry.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.statusPillBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.statusPillBorder, lineWidth: 1)
                        )
                )
            }
        }
    }

    private var overallHealthCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(healthColor)
                Text("OVERALL HEALTH")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .tracking(0.4)
            }

            Text(device.batteryHealth.summaryTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(healthColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(healthSoftBg)
                        .overlay(Capsule().strokeBorder(healthSoftBorder, lineWidth: 1))
                )

            // 3-segment tier bar: Poor / Fair / Good
            HStack(spacing: 4) {
                segmentBar(active: device.batteryHealth == .poor, color: palette.criticalAccent)
                segmentBar(active: device.batteryHealth == .fair, color: palette.warningAccent)
                segmentBar(active: device.batteryHealth == .good, color: palette.successAccent)
            }
            .padding(.top, 2)

            Text(device.batteryHealth.summaryDescription)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardChrome)
    }

    private var maxCapacityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "battery.100percent")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(device.hasRelativeMaxCapacity ? healthColor : palette.textTertiary)
                Text("RELATIVE MAX CAPACITY")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .tracking(0.4)
            }

            Text(device.relativeMaxCapacityDisplayText)
                .font(.system(size: device.hasRelativeMaxCapacity ? 26 : 19, weight: .semibold).monospacedDigit())
                .foregroundStyle(device.hasRelativeMaxCapacity ? palette.textPrimary : palette.textSecondary)

            VStack(spacing: 4) {
                GeometryReader { geo in
                    let w = geo.size.width
                    let fillW = device.relativeMaxCapacityPercent.map { max(4, w * CGFloat($0) / 100.0) } ?? 0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.statusPillBg)
                            .frame(height: 6)
                        if fillW > 0 {
                            Capsule()
                                .fill(healthColor)
                                .frame(width: fillW, height: 6)
                        }
                        // Vertical 80% healthy threshold tick
                        Rectangle()
                            .fill(palette.textTertiary.opacity(0.75))
                            .frame(width: 1.5, height: 10)
                            .offset(x: w * 0.80 - 0.75)
                    }
                }
                .frame(height: 10)

                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .topLeading) {
                        Text("0%")
                        Text("80%")
                            .position(x: w * 0.80, y: 6)
                        HStack {
                            Spacer()
                            Text("100%")
                        }
                    }
                }
                .frame(height: 12)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(palette.textTertiary)
            }

            Text(device.relativeMaxCapacitySubtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardChrome)
    }

    private var cycleCountCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(device.hasChargeCycleCount ? palette.runtimeBlue : palette.textTertiary)
                Text("CHARGE CYCLE COUNT")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .tracking(0.4)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(device.chargeCycleCountDisplayText)
                    .font(.system(size: device.hasChargeCycleCount ? 26 : 19, weight: .semibold).monospacedDigit())
                    .foregroundStyle(device.hasChargeCycleCount ? palette.textPrimary : palette.textSecondary)
                if device.hasChargeCycleCount {
                    Text("cycles")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                }
            }

            Text(device.hasChargeCycleCount ? "1 cycle = 100% cumulative discharge" : "Hardware cycle counter unavailable")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.textTertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.statusPillBg)
                )

            Text(device.chargeCycleSubtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardChrome)
    }

    private func segmentBar(active: Bool, color: Color) -> some View {
        Capsule()
            .fill(active ? color : palette.statusPillBg)
            .frame(height: 6)
    }

    private var cardChrome: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(palette.cardBg)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .shadow(color: palette.shadowColor.opacity(0.45), radius: 8, x: 0, y: 3)
    }
}
