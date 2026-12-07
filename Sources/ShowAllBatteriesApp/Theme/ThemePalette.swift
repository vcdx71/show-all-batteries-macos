import AppKit
import SwiftUI

/// Exact upstream Fluent Dark & Light color tokens adapted seamlessly to macOS vibrancy surfaces.
struct ThemePalette {
    let isDark: Bool

    let backdropTint: Color
    let backdropSolid: Color
    let surfaceLayer: Color
    let surfaceLayerBorder: Color
    let footerBg: Color

    let accent: Color
    let accentText: Color
    let accentSoftBg: Color
    let accentSoftBorder: Color

    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    let textInactive: Color

    let divider: Color
    let navItemSelectedBg: Color
    let navItemHoverBg: Color

    let cardBg: Color
    let cardHoverBg: Color
    let cardInactiveBg: Color
    let cardBorder: Color
    let cardHoverBorder: Color
    let cardChargingBorder: Color
    let cardInactiveBorder: Color
    let cardSpotlight: Color

    let statusPillBg: Color
    let statusPillBorder: Color
    let statusPillChargingBg: Color
    let statusPillChargingBorder: Color

    let controlFill: Color
    let controlHover: Color
    let controlPressed: Color
    let controlBorder: Color

    let chargingAccent: Color
    let chargingSoftBg: Color
    let chargingSoftBorder: Color
    let chargingHaloInner: Color
    let chargingHaloMid: Color

    let successAccent: Color
    let successSoftBg: Color
    let successSoftBorder: Color
    let connectedDot: Color

    let warningAccent: Color
    let warningSoftBg: Color
    let warningSoftBorder: Color

    let criticalAccent: Color
    let criticalSoftBg: Color
    let criticalSoftBorder: Color

    let runtimeBlue: Color

    let chartPlotBg: Color
    let chartPlotBorder: Color
    let chartGridLine: Color
    let chartAxisText: Color
    let chartCrosshair: Color
    let chartDischargeStroke: Color
    let chartDischargeFillTop: Color
    let chartDischargeFillBottom: Color
    let chartChargingStroke: Color
    let chartChargingFillTop: Color
    let chartChargingFillBottom: Color
    let tooltipBg: Color
    let tooltipBorder: Color

    let flyoutTint: Color
    let flyoutFooterBg: Color
    let flyoutBorder: Color

    let noticeTint: Color
    let noticeBorder: Color

    let batteryShellBg: Color
    let batteryShellStroke: Color
    let batteryNeutralFill: Color
    let batteryGoodFill: Color
    let batteryLowFill: Color
    let batteryCriticalFill: Color
    let batteryChargingFill: Color
    let batteryInactiveStroke: Color

    let shadowColor: Color

    static func resolve(_ colorScheme: ColorScheme) -> ThemePalette {
        colorScheme == .dark ? .dark : .light
    }

    static let dark = ThemePalette(
        isDark: true,
        backdropTint: Color(hex: 0x1D2026, alpha: 0.76),
        backdropSolid: Color(hex: 0x1C1E24),
        surfaceLayer: Color(hex: 0x24272F),
        surfaceLayerBorder: Color.white.opacity(0.095),
        footerBg: Color(hex: 0x1E2128),
        accent: Color(hex: 0x60CDFF),
        accentText: Color(hex: 0x60CDFF),
        accentSoftBg: Color(hex: 0x60CDFF, alpha: 0.14),
        accentSoftBorder: Color(hex: 0x60CDFF, alpha: 0.32),
        textPrimary: Color(hex: 0xF3F6FC),
        textSecondary: Color(hex: 0xA0AABF),
        textTertiary: Color(hex: 0x788296),
        textInactive: Color(hex: 0x7C8597),
        divider: Color.white.opacity(0.095),
        navItemSelectedBg: Color.white.opacity(0.08),
        navItemHoverBg: Color.white.opacity(0.05),
        cardBg: Color(hex: 0x2B2F37),
        cardHoverBg: Color(hex: 0x323741),
        cardInactiveBg: Color(hex: 0x22252B),
        cardBorder: Color.white.opacity(0.085),
        cardHoverBorder: Color.white.opacity(0.18),
        cardChargingBorder: Color(hex: 0x2E7A62),
        cardInactiveBorder: Color.white.opacity(0.055),
        cardSpotlight: Color.white.opacity(0.055),
        statusPillBg: Color(hex: 0x20232A),
        statusPillBorder: Color.white.opacity(0.08),
        statusPillChargingBg: Color(hex: 0x152E26),
        statusPillChargingBorder: Color(hex: 0x2B6F59),
        controlFill: Color(hex: 0x2F333C),
        controlHover: Color(hex: 0x383D48),
        controlPressed: Color(hex: 0x262A32),
        controlBorder: Color.white.opacity(0.10),
        chargingAccent: Color(hex: 0x5EEAD4),
        chargingSoftBg: Color(hex: 0x153129),
        chargingSoftBorder: Color(hex: 0x2D7A62),
        chargingHaloInner: Color(hex: 0x34D399, alpha: 0.28),
        chargingHaloMid: Color(hex: 0x34D399, alpha: 0.13),
        successAccent: Color(hex: 0x34D399),
        successSoftBg: Color(hex: 0x142F27),
        successSoftBorder: Color(hex: 0x24634E),
        connectedDot: Color(hex: 0x22C55E),
        warningAccent: Color(hex: 0xF5A623),
        warningSoftBg: Color(hex: 0x302413),
        warningSoftBorder: Color(hex: 0x6B4B19),
        criticalAccent: Color(hex: 0xF87171),
        criticalSoftBg: Color(hex: 0x33191D),
        criticalSoftBorder: Color(hex: 0x6E2830),
        runtimeBlue: Color(hex: 0x60CDFF),
        chartPlotBg: Color(hex: 0x1E2128),
        chartPlotBorder: Color.white.opacity(0.08),
        chartGridLine: Color(hex: 0x2F3542),
        chartAxisText: Color(hex: 0x8490A4),
        chartCrosshair: Color(hex: 0x5A667E, alpha: 0.75),
        chartDischargeStroke: Color(hex: 0x60CDFF),
        chartDischargeFillTop: Color(hex: 0x60CDFF, alpha: 0.25),
        chartDischargeFillBottom: Color(hex: 0x60CDFF, alpha: 0.02),
        chartChargingStroke: Color(hex: 0x34D399),
        chartChargingFillTop: Color(hex: 0x34D399, alpha: 0.28),
        chartChargingFillBottom: Color(hex: 0x34D399, alpha: 0.024),
        tooltipBg: Color(hex: 0x252A34),
        tooltipBorder: Color.white.opacity(0.16),
        flyoutTint: Color(hex: 0x20232B, alpha: 0.93),
        flyoutFooterBg: Color(hex: 0x181A20, alpha: 0.55),
        flyoutBorder: Color.white.opacity(0.12),
        noticeTint: Color(hex: 0x22262E, alpha: 0.90),
        noticeBorder: Color.white.opacity(0.14),
        batteryShellBg: Color(hex: 0x161920),
        batteryShellStroke: Color(hex: 0xA8B3C6),
        batteryNeutralFill: Color(hex: 0xE8EEF8),
        batteryGoodFill: Color(hex: 0x2ECC71),
        batteryLowFill: Color(hex: 0xF5A623),
        batteryCriticalFill: Color(hex: 0xEF4444),
        batteryChargingFill: Color(hex: 0x34D399),
        batteryInactiveStroke: Color(hex: 0x525A6B),
        shadowColor: Color.black.opacity(0.36)
    )

    static let light = ThemePalette(
        isDark: false,
        backdropTint: Color(hex: 0xEDF2F8, alpha: 0.83),
        backdropSolid: Color(hex: 0xEFF3F8),
        surfaceLayer: Color(hex: 0xF8FAFD),
        surfaceLayerBorder: Color.black.opacity(0.09),
        footerBg: Color(hex: 0xF1F4F9),
        accent: Color(hex: 0x0067C0),
        accentText: Color(hex: 0x005FB8),
        accentSoftBg: Color(hex: 0x0067C0, alpha: 0.08),
        accentSoftBorder: Color(hex: 0x0067C0, alpha: 0.27),
        textPrimary: Color(hex: 0x191D24),
        textSecondary: Color(hex: 0x576071),
        textTertiary: Color(hex: 0x737C8E),
        textInactive: Color(hex: 0x8690A2),
        divider: Color.black.opacity(0.08),
        navItemSelectedBg: Color.black.opacity(0.06),
        navItemHoverBg: Color.black.opacity(0.035),
        cardBg: Color(hex: 0xFFFFFF),
        cardHoverBg: Color(hex: 0xF7F9FC),
        cardInactiveBg: Color(hex: 0xF3F5F9),
        cardBorder: Color.black.opacity(0.085),
        cardHoverBorder: Color.black.opacity(0.16),
        cardChargingBorder: Color(hex: 0x16946D),
        cardInactiveBorder: Color.black.opacity(0.06),
        cardSpotlight: Color(hex: 0x0067C0, alpha: 0.035),
        statusPillBg: Color(hex: 0xF3F6FA),
        statusPillBorder: Color.black.opacity(0.07),
        statusPillChargingBg: Color(hex: 0xE7F8F1),
        statusPillChargingBorder: Color(hex: 0x88D7BA),
        controlFill: Color(hex: 0xFFFFFF),
        controlHover: Color(hex: 0xF5F7FB),
        controlPressed: Color(hex: 0xEAEFF6),
        controlBorder: Color.black.opacity(0.11),
        chargingAccent: Color(hex: 0x0B8762),
        chargingSoftBg: Color(hex: 0xE6F7F1),
        chargingSoftBorder: Color(hex: 0x8AD6BC),
        chargingHaloInner: Color(hex: 0x10B981, alpha: 0.26),
        chargingHaloMid: Color(hex: 0x10B981, alpha: 0.12),
        successAccent: Color(hex: 0x0F7B58),
        successSoftBg: Color(hex: 0xE7F7F0),
        successSoftBorder: Color(hex: 0x8ED6BC),
        connectedDot: Color(hex: 0x16A34A),
        warningAccent: Color(hex: 0xC26A00),
        warningSoftBg: Color(hex: 0xFFF5E5),
        warningSoftBorder: Color(hex: 0xF0C478),
        criticalAccent: Color(hex: 0xC42B1C),
        criticalSoftBg: Color(hex: 0xFDECEE),
        criticalSoftBorder: Color(hex: 0xF2A9AF),
        runtimeBlue: Color(hex: 0x0067C0),
        chartPlotBg: Color(hex: 0xF6F8FC),
        chartPlotBorder: Color.black.opacity(0.08),
        chartGridLine: Color(hex: 0xDCE2EC),
        chartAxisText: Color(hex: 0x646E80),
        chartCrosshair: Color(hex: 0x8B96A8, alpha: 0.75),
        chartDischargeStroke: Color(hex: 0x0067C0),
        chartDischargeFillTop: Color(hex: 0x0067C0, alpha: 0.19),
        chartDischargeFillBottom: Color(hex: 0x0067C0, alpha: 0.016),
        chartChargingStroke: Color(hex: 0x0F8F67),
        chartChargingFillTop: Color(hex: 0x0F8F67, alpha: 0.20),
        chartChargingFillBottom: Color(hex: 0x0F8F67, alpha: 0.02),
        tooltipBg: Color(hex: 0xFFFFFF),
        tooltipBorder: Color.black.opacity(0.14),
        flyoutTint: Color(hex: 0xF7FAFE, alpha: 0.95),
        flyoutFooterBg: Color(hex: 0xEEF2F8, alpha: 0.75),
        flyoutBorder: Color.black.opacity(0.11),
        noticeTint: Color(hex: 0xF8FAFD, alpha: 0.94),
        noticeBorder: Color.black.opacity(0.12),
        batteryShellBg: Color(hex: 0xEAEEF5),
        batteryShellStroke: Color(hex: 0x576071),
        batteryNeutralFill: Color(hex: 0x2B3342),
        batteryGoodFill: Color(hex: 0x109867),
        batteryLowFill: Color(hex: 0xD97706),
        batteryCriticalFill: Color(hex: 0xC42B1C),
        batteryChargingFill: Color(hex: 0x0D8F67),
        batteryInactiveStroke: Color(hex: 0x98A2B3),
        shadowColor: Color.black.opacity(0.10)
    )
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}
