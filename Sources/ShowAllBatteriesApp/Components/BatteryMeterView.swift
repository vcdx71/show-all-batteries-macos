import ShowAllBatteriesCore
import SwiftUI

/// Crisp 32×18 vector battery meter with dynamic color thresholds and charging bolt overlay.
struct BatteryMeterView: View {
    let percent: Int?
    let isCharging: Bool
    let isInactive: Bool
    var lowThreshold: Int = AppSettings.defaultGentleThresholdPercent
    var criticalThreshold: Int = AppSettings.defaultCriticalThresholdPercent
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    private var shellStrokeColor: Color {
        if isInactive { return palette.batteryInactiveStroke }
        if isCharging { return palette.batteryChargingFill }
        return palette.batteryShellStroke
    }

    private var fillColor: Color {
        if isInactive { return palette.batteryInactiveStroke }
        if isCharging { return palette.batteryChargingFill }
        guard let pct = percent else { return palette.batteryInactiveStroke }
        if pct < criticalThreshold { return palette.batteryCriticalFill }
        if pct < lowThreshold { return palette.batteryLowFill }
        if pct >= 50 { return palette.batteryGoodFill }
        return palette.batteryNeutralFill
    }

    private var fillWidth: CGFloat {
        let maxInner: CGFloat = 21.0
        if isInactive {
            guard let pct = percent, pct > 0 else { return 0 }
            return max(2.0, maxInner * CGFloat(min(pct, 100)) / 100.0)
        }
        guard let pct = percent else {
            return isCharging ? maxInner * 0.5 : 0
        }
        if pct <= 0 { return 0 }
        return max(2.0, maxInner * CGFloat(min(pct, 100)) / 100.0)
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0.7) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.batteryShellBg)
                        .frame(width: 28, height: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(shellStrokeColor, lineWidth: 1.5)
                        )

                    if fillWidth > 0 {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(fillColor)
                            .frame(width: fillWidth, height: 7.5)
                            .padding(.leading, 3.5)
                    }
                }

                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 1.5,
                    topTrailingRadius: 1.5,
                    style: .continuous
                )
                .fill(shellStrokeColor)
                .frame(width: 2.5, height: 6)
            }

            if isCharging && !isInactive {
                Canvas { ctx, size in
                    let bolt = Path { p in
                        let cx = size.width * 0.45
                        let cy = size.height * 0.5
                        p.move(to: CGPoint(x: cx + 1.4, y: cy - 6.6))
                        p.addLine(to: CGPoint(x: cx - 3.6, y: cy + 0.6))
                        p.addLine(to: CGPoint(x: cx - 0.2, y: cy + 0.6))
                        p.addLine(to: CGPoint(x: cx - 1.4, y: cy + 6.6))
                        p.addLine(to: CGPoint(x: cx + 3.6, y: cy - 0.6))
                        p.addLine(to: CGPoint(x: cx + 0.2, y: cy - 0.6))
                        p.closeSubpath()
                    }
                    ctx.stroke(
                        bolt,
                        with: .color(Color(hex: 0x101318, alpha: 0.92)),
                        style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round)
                    )
                    ctx.fill(bolt, with: .color(.white))
                }
                .frame(width: 32, height: 18)
                .allowsHitTesting(false)
            }
        }
        .frame(width: 32, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let pctStr = percent.map { "\($0) percent" } ?? "unknown battery"
        if isInactive { return "\(pctStr), inactive" }
        if isCharging { return "\(pctStr), charging" }
        return pctStr
    }
}
