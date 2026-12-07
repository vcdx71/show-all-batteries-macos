import ShowAllBatteriesCore
import SwiftUI

/// Vendor-accented 22×20 connection transport badge matching upstream colors and tooltips.
struct ConnectionBadgeView: View {
    let connectionType: ConnectionType
    let connectionLabel: String
    var isInactive: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    private var accentColor: Color {
        if isInactive {
            return isDark ? Color(hex: 0x5E6778) : Color(hex: 0x98A2B3)
        }
        switch connectionType {
        case .logiBolt:
            return isDark ? Color(hex: 0x38BDF8) : Color(hex: 0x0284C7)
        case .logiUnifying:
            return Color(hex: 0xEA580C)
        case .razerHyperPolling:
            return isDark ? Color(hex: 0x44D62C) : Color(hex: 0x22B51A)
        case .keychronUltraLink:
            return Color(hex: 0xE11D48)
        case .bluetooth:
            return isDark ? Color(hex: 0x60A5FA) : Color(hex: 0x0067C0)
        case .usbWired, .wirelessReceiver, .builtIn:
            return isDark ? Color(hex: 0xC2CCDC) : Color(hex: 0x465061)
        }
    }

    var body: some View {
        Group {
            switch connectionType {
            case .bluetooth:
                bluetoothGlyph
                    .frame(width: 14, height: 15)
            case .logiBolt:
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 12.5, weight: .semibold))
            case .logiUnifying:
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 12.5, weight: .semibold))
            case .razerHyperPolling:
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .bold))
            case .keychronUltraLink:
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .semibold))
            case .usbWired:
                Image(systemName: "cable.connector")
                    .font(.system(size: 12, weight: .semibold))
            case .builtIn:
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 12, weight: .semibold))
            case .wirelessReceiver:
                Image(systemName: "wifi")
                    .font(.system(size: 11.5, weight: .semibold))
            }
        }
        .foregroundStyle(accentColor)
        .opacity(isInactive ? 0.55 : 1.0)
        .frame(width: 22, height: 20)
        .help("Connected via \(connectionLabel)")
    }

    private var bluetoothGlyph: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let cx = w * 0.48
            var path = Path()
            path.move(to: CGPoint(x: cx - w * 0.28, y: h * 0.28))
            path.addLine(to: CGPoint(x: cx + w * 0.28, y: h * 0.72))
            path.addLine(to: CGPoint(x: cx, y: h * 0.94))
            path.addLine(to: CGPoint(x: cx, y: h * 0.06))
            path.addLine(to: CGPoint(x: cx + w * 0.28, y: h * 0.28))
            path.addLine(to: CGPoint(x: cx - w * 0.28, y: h * 0.72))
            ctx.stroke(
                path,
                with: .color(accentColor),
                style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round)
            )
        }
    }
}
