import AppKit
import ShowAllBatteriesCore
import SwiftUI

/// Renders device artwork from `DeviceIconResolver` / `DeviceArtworkCache` (including color-graded
/// AirPods Max variants and cool-slate inactive grayscale), falling back cleanly to crisp SF Symbols.
struct ArtworkImageView: View {
    let iconKey: String
    let category: DeviceCategory
    let pose: DeviceArtworkPose
    var isInactive: Bool = false
    var fallbackSize: CGFloat = 52
    @Environment(\.colorScheme) private var colorScheme

    init(
        iconKey: String,
        category: DeviceCategory,
        pose: DeviceArtworkPose,
        isInactive: Bool = false,
        fallbackSize: CGFloat = 52
    ) {
        self.iconKey = iconKey
        self.category = category
        self.pose = pose
        self.isInactive = isInactive
        self.fallbackSize = fallbackSize
    }

    init(
        iconKey: String,
        category: DeviceCategory,
        isChargingView: Bool,
        isInactive: Bool = false,
        fallbackSize: CGFloat = 52
    ) {
        self.iconKey = iconKey
        self.category = category
        self.pose = isChargingView ? .charging : .standard
        self.isInactive = isInactive
        self.fallbackSize = fallbackSize
    }

    private var resolvedImage: NSImage? {
        guard let url = DeviceIconResolver.shared.imageURL(for: iconKey, pose: pose) else {
            return nil
        }
        return DeviceArtworkCache.shared.loadImage(from: url, inactiveGrayscale: isInactive)
    }

    var body: some View {
        if let nsImage = resolvedImage {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .opacity(isInactive ? 0.46 : 1.0)
        } else if iconKey == "keychron_k_series" {
            KeychronLowProfileTKLArtView(isInactive: isInactive, isCharging: pose == .charging)
        } else {
            Image(systemName: DeviceIconResolver.sfSymbolFallback(for: category))
                .font(.system(size: fallbackSize, weight: .light))
                .foregroundStyle(
                    isInactive
                        ? ThemePalette.resolve(colorScheme).textInactive.opacity(0.6)
                        : ThemePalette.resolve(colorScheme).textSecondary.opacity(0.85)
                )
        }
    }
}

/// Crisp studio vector illustration for Keychron low-profile / Max TKL wireless keyboards (e.g. K1 Max).
private struct KeychronLowProfileTKLArtView: View {
    let isInactive: Bool
    let isCharging: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let kbW = min(w * 0.94, h * 2.45)
            let kbH = kbW * 0.39
            let ox = (w - kbW) / 2
            let oy = (h - kbH) / 2

            Canvas { ctx, _ in
                let frameRect = CGRect(x: ox, y: oy, width: kbW, height: kbH)
                let corner = max(2.5, kbH * 0.085)

                // Soft shadow beneath aluminum chassis
                let shadowRect = frameRect.offsetBy(dx: 0, dy: kbH * 0.06)
                ctx.fill(
                    Path(roundedRect: shadowRect, cornerRadius: corner),
                    with: .color(Color.black.opacity(isInactive ? 0.14 : (colorScheme == .dark ? 0.40 : 0.18)))
                )

                // Dark anodized aluminum chassis
                let bodyTop = isInactive ? Color(hex: 0x3D434F) : Color(hex: 0x2F343D)
                let bodyBottom = isInactive ? Color(hex: 0x2F343E) : Color(hex: 0x1A1D23)
                let bodyPath = Path(roundedRect: frameRect, cornerRadius: corner)
                ctx.fill(
                    bodyPath,
                    with: .linearGradient(
                        Gradient(colors: [bodyTop, bodyBottom]),
                        startPoint: CGPoint(x: ox, y: oy),
                        endPoint: CGPoint(x: ox, y: oy + kbH)
                    )
                )
                ctx.stroke(bodyPath, with: .color(Color.white.opacity(isInactive ? 0.08 : 0.16)), lineWidth: max(0.6, kbW * 0.005))

                // Subtle 6-row low-profile TKL keycap matrix
                let padX = kbW * 0.036
                let padY = kbH * 0.085
                let innerW = kbW - padX * 2
                let innerH = kbH - padY * 2
                let rows = 6
                let gap = max(0.8, kbW * 0.007)
                let rowH = (innerH - gap * CGFloat(rows - 1)) / CGFloat(rows)

                let alphaKey = isInactive ? Color(hex: 0x4E5564) : Color(hex: 0x454B56)
                let modKey = isInactive ? Color(hex: 0x3D4350) : Color(hex: 0x2A2E36)
                let escAccent = isInactive ? Color(hex: 0x5B6270) : Color(hex: 0xE2572C)
                let enterAccent = isInactive ? Color(hex: 0x565E6D) : (isCharging ? Color(hex: 0x2DD4BF) : Color(hex: 0xE2572C))
                let keyR = max(0.8, rowH * 0.18)

                // Main block (78% width) + nav/arrow cluster (19% width)
                let mainW = innerW * 0.78
                let navX = ox + padX + mainW + innerW * 0.03
                let navW = innerW * 0.19

                let rowUnits: [[(Double, Int)]] = [
                    // 0=alpha, 1=mod, 2=esc, 3=enter
                    [(1,2),(0.5,-1),(1,0),(1,0),(1,0),(1,0),(0.4,-1),(1,1),(1,1),(1,1),(1,1),(0.4,-1),(1,0),(1,0),(1,0),(1,0)],
                    [(1,1),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(2,1)],
                    [(1.5,1),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1.5,1)],
                    [(1.75,1),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(2.25,3)],
                    [(2.25,1),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(1,0),(2.75,1)],
                    [(1.25,1),(1.25,1),(1.25,1),(6.25,0),(1.25,1),(1.25,1),(1.25,1),(1.25,1)]
                ]

                for r in 0..<rows {
                    let y = oy + padY + CGFloat(r) * (rowH + gap)
                    let spec = rowUnits[r]
                    let totalUnits = spec.reduce(0.0) { $0 + $1.0 }
                    let visibleKeys = spec.filter { $0.1 >= 0 }.count
                    let usableW = mainW - gap * CGFloat(max(0, visibleKeys - 1))
                    var x = ox + padX
                    for (u, kind) in spec {
                        let kw = usableW * CGFloat(u / totalUnits)
                        if kind >= 0 {
                            let color = kind == 2 ? escAccent : (kind == 3 ? enterAccent : (kind == 1 ? modKey : alphaKey))
                            let rect = CGRect(x: x, y: y, width: max(1, kw), height: max(1, rowH))
                            ctx.fill(Path(roundedRect: rect, cornerRadius: keyR), with: .color(color))
                            x += kw + gap
                        } else {
                            x += kw
                        }
                    }

                    // TKL navigation & arrow cluster
                    let navCols = 3
                    let nkW = (navW - gap * CGFloat(navCols - 1)) / CGFloat(navCols)
                    for c in 0..<navCols {
                        if r == 3 { continue }
                        if r == 4 && c != 1 { continue }
                        let nx = navX + CGFloat(c) * (nkW + gap)
                        let nColor = (r == 0 && c == 2) ? (isInactive ? Color(hex: 0x525967) : Color(hex: 0x3A414E)) : modKey
                        ctx.fill(
                            Path(roundedRect: CGRect(x: nx, y: y, width: max(1, nkW), height: max(1, rowH)), cornerRadius: keyR),
                            with: .color(nColor)
                        )
                    }
                }
            }
            .opacity(isInactive ? 0.56 : 1.0)
        }
    }
}

/// GPU-friendly pulsing radial emerald charging halo (pauses when window is hidden/minimized or Reduce Motion is on).
struct ChargingHaloView: View {
    let isActive: Bool
    let diameter: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseHigh = false

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    var body: some View {
        Circle()
            .fill(
                RadialGradient(
                    stops: [
                        .init(color: palette.chargingHaloInner, location: 0.0),
                        .init(color: palette.chargingHaloMid, location: 0.48),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: diameter * 0.5
                )
            )
            .frame(width: diameter, height: diameter)
            .opacity(isActive ? (pulseHigh ? 1.0 : 0.62) : 0.85)
            .onAppear { updateAnimation() }
            .onChange(of: isActive) { _, _ in updateAnimation() }
            .onChange(of: reduceMotion) { _, _ in updateAnimation() }
            .allowsHitTesting(false)
    }

    private func updateAnimation() {
        if isActive && !reduceMotion {
            pulseHigh = false
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                pulseHigh = true
            }
        } else {
            withAnimation(.none) {
                pulseHigh = false
            }
        }
    }
}
