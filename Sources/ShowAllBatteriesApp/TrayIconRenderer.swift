import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ShowAllBatteriesCore

/// Renders cached high-DPI (2x Retina) menu bar icons following thin single-stroke Fluent principles
/// with automatic adaptation to light and dark macOS menu bars:
///   - `retroCells`: Thin-stroke open horizontal battery shell + 4 wide-gap 1980s Google rainbow vertical bars
///   - `fluentSpectrum`: Thin-stroke pill-rounded capsule + smooth 4-color Google rainbow live fill
///   - `monochromeCells`: Pure monochrome 4-bar cells adapting cleanly to light and dark macOS menu bars
///   - `classicRainbow`: Original full-color Google rainbow app icon with sleek live level bar underneath
@MainActor
final class TrayIconRenderer {
    private static let fluentStrokeWidth: CGFloat = 1.55

    private static let googleGreen = CGColor(srgbRed: 0x34 / 255.0, green: 0xA8 / 255.0, blue: 0x53 / 255.0, alpha: 1)
    private static let googleBlue = CGColor(srgbRed: 0x42 / 255.0, green: 0x85 / 255.0, blue: 0xF4 / 255.0, alpha: 1)
    private static let googleYellow = CGColor(srgbRed: 0xFB / 255.0, green: 0xBC / 255.0, blue: 0x05 / 255.0, alpha: 1)
    private static let googleRed = CGColor(srgbRed: 0xEA / 255.0, green: 0x43 / 255.0, blue: 0x35 / 255.0, alpha: 1)

    private static let lowAmber = CGColor(srgbRed: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1)
    private static let criticalRed = CGColor(srgbRed: 0xEF / 255.0, green: 0x44 / 255.0, blue: 0x44 / 255.0, alpha: 1)
    private static let classicGreen = CGColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1)

    private var lastState: TrayIconState?
    private var lastImage: NSImage?
    private let baseAppCGImage: CGImage?

    init() {
        if let url = AppResources.appIconURL(),
           let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            self.baseAppCGImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
        } else {
            self.baseAppCGImage = nil
        }
    }

    func icon(for state: TrayIconState) -> NSImage {
        if state == lastState, let cached = lastImage {
            return cached
        }
        let rendered = render(state: state)
        lastState = state
        lastImage = rendered
        return rendered
    }

    func render(state: TrayIconState) -> NSImage {
        let rep = renderBitmapRep(for: state, pixelDim: 64, pointSize: NSSize(width: 22, height: 22))
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
    }

    /// Renders a bitmap representation of any style/state for live menu bar use or pixel-exact visual capture.
    func renderPreviewBitmapRep(
        style: TrayIconStyleKind,
        fillPercent: Int,
        tier: TrayAlertTier,
        anyCharging: Bool,
        isLightMenuBar: Bool,
        pixelDim: Int = 64
    ) -> NSBitmapImageRep {
        let state = TrayIconState(
            isStaticDefault: false,
            fillBucket: min(max(fillPercent, 0), 100),
            tier: tier,
            anyCharging: anyCharging,
            style: style,
            isLightMenuBar: isLightMenuBar
        )
        return renderBitmapRep(for: state, pixelDim: pixelDim, pointSize: NSSize(width: 32, height: 32))
    }

    private func renderBitmapRep(for state: TrayIconState, pixelDim: Int, pointSize: NSSize) -> NSBitmapImageRep {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let cg = CGContext(
            data: nil,
            width: pixelDim,
            height: pixelDim,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            let fallback = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelDim,
                pixelsHigh: pixelDim,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            fallback.size = pointSize
            return fallback
        }

        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)
        cg.interpolationQuality = .high
        cg.clear(CGRect(x: 0, y: 0, width: pixelDim, height: pixelDim))

        // Flip into exact pixel-space top-left origin 32×32 logical canvas matching upstream coordinates
        cg.translateBy(x: 0, y: CGFloat(pixelDim))
        cg.scaleBy(x: CGFloat(pixelDim) / 32.0, y: -CGFloat(pixelDim) / 32.0)

        switch state.style {
        case .classicRainbow:
            if state.isStaticDefault {
                if let base = baseAppCGImage {
                    drawTopDownImage(base, in: CGRect(x: 1, y: 1, width: 30, height: 30), ctx: cg)
                } else {
                    drawFluentSpectrum(ctx: cg, fillPercent: 80, tier: .normal, anyCharging: false, isLightMenuBar: state.isLightMenuBar)
                }
            } else {
                drawClassicRainbow(ctx: cg, fillPercent: state.fillBucket, tier: state.tier, anyCharging: state.anyCharging, isLightMenuBar: state.isLightMenuBar)
            }

        case .fluentSpectrum:
            let fillPct = state.isStaticDefault ? 100 : state.fillBucket
            let tier: TrayAlertTier = state.isStaticDefault ? .normal : state.tier
            let charging = !state.isStaticDefault && state.anyCharging
            drawFluentSpectrum(ctx: cg, fillPercent: fillPct, tier: tier, anyCharging: charging, isLightMenuBar: state.isLightMenuBar)

        case .monochromeCells:
            let fillPct = state.isStaticDefault ? 100 : state.fillBucket
            let tier: TrayAlertTier = state.isStaticDefault ? .normal : state.tier
            let charging = !state.isStaticDefault && state.anyCharging
            drawMonochromeCells(ctx: cg, fillPercent: fillPct, tier: tier, anyCharging: charging, isLightMenuBar: state.isLightMenuBar)

        case .retroCells:
            let fillPct = state.isStaticDefault ? 100 : state.fillBucket
            let tier: TrayAlertTier = state.isStaticDefault ? .normal : state.tier
            let charging = !state.isStaticDefault && state.anyCharging
            drawRetroCells(ctx: cg, fillPercent: fillPct, tier: tier, anyCharging: charging, isLightMenuBar: state.isLightMenuBar)
        }

        let cgImage = cg.makeImage()!
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = pointSize
        return rep
    }

    /// Monochrome Cells: macOS-native single-color shell, terminal nub, and 4 vertical cells.
    /// Automatically adapts between Dark (white) and Light (charcoal) menu bars while staying
    /// pure monochrome at normal levels with a charging bolt or subtle Low/Critical dot.
    private func drawMonochromeCells(
        ctx: CGContext,
        fillPercent: Int,
        tier: TrayAlertTier,
        anyCharging: Bool,
        isLightMenuBar: Bool
    ) {
        let ink = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 1)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let cutout = isLightMenuBar
            ? CGColor(srgbRed: 0xEB / 255.0, green: 0xF0 / 255.0, blue: 0xF7 / 255.0, alpha: 1)
            : CGColor(srgbRed: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x26 / 255.0, alpha: 1)
        let emptyCell = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 30.0 / 255.0)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 34.0 / 255.0)
        // Dimmed interior fill when charging so the full-brightness lightning bolt reads effortlessly at 16 px
        let chargingFill = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 105.0 / 255.0)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 115.0 / 255.0)

        let shellRect = CGRect(x: 1.5, y: 9.2, width: 25.4, height: 13.6)
        let xs: [CGFloat] = [3.8, 9.5, 15.2, 20.9]
        let cellY: CGFloat = 11.4
        let cellW: CGFloat = 3.6
        let cellH: CGFloat = 9.2

        let clampedPct = min(max(fillPercent, 0), 100)
        if anyCharging {
            // Smooth dimmed continuous fill behind the charging bolt (avoids 4 vertical bars colliding with bolt)
            let innerX: CGFloat = 3.8
            let innerY: CGFloat = 11.4
            let innerMaxW: CGFloat = 20.7
            let innerH: CGFloat = 9.2
            let fillW = max(2.6, innerMaxW * CGFloat(min(max(clampedPct, 5), 100)) / 100.0)
            let fillCornerR = min(1.5, fillW / 2.0)

            let trackPath = CGPath(roundedRect: CGRect(x: innerX, y: innerY, width: innerMaxW, height: innerH), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            ctx.setFillColor(emptyCell)
            ctx.addPath(trackPath)
            ctx.fillPath()

            let fillPath = CGPath(roundedRect: CGRect(x: innerX, y: innerY, width: fillW, height: innerH), cornerWidth: fillCornerR, cornerHeight: fillCornerR, transform: nil)
            ctx.setFillColor(chargingFill)
            ctx.addPath(fillPath)
            ctx.fillPath()
        } else {
            for i in 0..<4 {
                let cellStart = Double(i) * 25.0
                let cellFrac = min(max((Double(clampedPct) - cellStart) / 25.0, 0.0), 1.0)
                let filled = cellFrac >= 0.35 || (i == 0 && clampedPct > 0)

                let cellPath = CGPath(
                    roundedRect: CGRect(x: xs[i], y: cellY, width: cellW, height: cellH),
                    cornerWidth: 0.9,
                    cornerHeight: 0.9,
                    transform: nil
                )
                ctx.setFillColor(filled ? ink : emptyCell)
                ctx.addPath(cellPath)
                ctx.fillPath()
            }
        }

        let shellPath = CGPath(roundedRect: shellRect, cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(Self.fluentStrokeWidth)
        ctx.addPath(shellPath)
        ctx.strokePath()

        let nubPath = CGPath(roundedRect: CGRect(x: 28.1, y: 13.2, width: 2.0, height: 5.6), cornerWidth: 1.0, cornerHeight: 1.0, transform: nil)
        ctx.setFillColor(ink)
        ctx.addPath(nubPath)
        ctx.fillPath()

        if anyCharging {
            drawChargingBolt(ctx: ctx, fill: ink, outline: cutout, centerY: 16.0)
        } else if tier == .low || tier == .critical {
            drawAlertDot(ctx: ctx, dotColor: tier == .critical ? Self.criticalRed : Self.lowAmber, haloColor: cutout, cx: 26.6, cy: 8.2)
        }
    }

    /// Retro Cells: sleek 13.6px transparent horizontal housing with thin single stroke
    /// and 4 wide-gap (2.1px) 1980s Google rainbow vertical bars.
    private func drawRetroCells(
        ctx: CGContext,
        fillPercent: Int,
        tier: TrayAlertTier,
        anyCharging: Bool,
        isLightMenuBar: Bool
    ) {
        let shell = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 1)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let cutout = isLightMenuBar
            ? CGColor(srgbRed: 0xEB / 255.0, green: 0xF0 / 255.0, blue: 0xF7 / 255.0, alpha: 1)
            : CGColor(srgbRed: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x26 / 255.0, alpha: 1)
        let emptyCell = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 28.0 / 255.0)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 30.0 / 255.0)

        let shellRect = CGRect(x: 1.5, y: 9.2, width: 25.4, height: 13.6)
        let palette: [CGColor] = [Self.googleGreen, Self.googleBlue, Self.googleYellow, Self.googleRed]
        let xs: [CGFloat] = [3.8, 9.5, 15.2, 20.9]
        let cellY: CGFloat = 11.4
        let cellW: CGFloat = 3.6
        let cellH: CGFloat = 9.2

        let clampedPct = CGFloat(min(max(fillPercent, 0), 100))
        for i in 0..<4 {
            let x = xs[i]
            let frac = min(max((clampedPct - CGFloat(i) * 25.0) / 25.0, 0), 1)

            let emptyPath = CGPath(roundedRect: CGRect(x: x, y: cellY, width: cellW, height: cellH), cornerWidth: 0.9, cornerHeight: 0.9, transform: nil)
            ctx.setFillColor(emptyCell)
            ctx.addPath(emptyPath)
            ctx.fillPath()

            if frac > 0 {
                let cellColor: CGColor = switch tier {
                case .critical: Self.criticalRed
                case .low: Self.lowAmber
                case .normal: palette[i]
                }
                let w = frac >= 0.7 ? cellW : max(2.0, cellW * frac)
                let fillPath = CGPath(roundedRect: CGRect(x: x, y: cellY, width: w, height: cellH), cornerWidth: 0.9, cornerHeight: 0.9, transform: nil)
                ctx.setFillColor(cellColor)
                ctx.addPath(fillPath)
                ctx.fillPath()
            }
        }

        // Thin monochrome shell + rounded right terminal nub
        let shellPath = CGPath(roundedRect: shellRect, cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)
        ctx.setStrokeColor(shell)
        ctx.setLineWidth(1.5)
        ctx.addPath(shellPath)
        ctx.strokePath()

        let nubPath = CGPath(roundedRect: CGRect(x: 28.1, y: 13.2, width: 2.0, height: 5.6), cornerWidth: 1.0, cornerHeight: 1.0, transform: nil)
        ctx.setFillColor(shell)
        ctx.addPath(nubPath)
        ctx.fillPath()

        if anyCharging {
            drawChargingBolt(ctx: ctx, fill: shell, outline: cutout, centerY: 16.0)
        } else if tier == .low || tier == .critical {
            drawAlertDot(ctx: ctx, dotColor: tier == .critical ? Self.criticalRed : Self.lowAmber, haloColor: cutout, cx: 26.6, cy: 8.2)
        }
    }

    /// Fluent Spectrum: horizontal pill-rounded battery capsule with thin single stroke
    /// and smooth 4-color Google rainbow live fill.
    private func drawFluentSpectrum(
        ctx: CGContext,
        fillPercent: Int,
        tier: TrayAlertTier,
        anyCharging: Bool,
        isLightMenuBar: Bool
    ) {
        let shell = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 1)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let cutout = isLightMenuBar
            ? CGColor(srgbRed: 0xEB / 255.0, green: 0xF0 / 255.0, blue: 0xF7 / 255.0, alpha: 1)
            : CGColor(srgbRed: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x26 / 255.0, alpha: 1)
        let trackBg = isLightMenuBar
            ? CGColor(srgbRed: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 24.0 / 255.0)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 28.0 / 255.0)

        let shellRect = CGRect(x: 1.8, y: 8.0, width: 24.4, height: 16.0)
        let shellPath = CGPath(roundedRect: shellRect, cornerWidth: 4.2, cornerHeight: 4.2, transform: nil)
        ctx.setFillColor(trackBg)
        ctx.addPath(shellPath)
        ctx.fillPath()

        let innerX: CGFloat = 3.9
        let innerY: CGFloat = 10.1
        let innerMaxW: CGFloat = 20.2
        let innerH: CGFloat = 11.8
        let fillW = max(2.6, innerMaxW * CGFloat(min(max(fillPercent, 5), 100)) / 100.0)
        let cornerR = min(2.2, fillW / 2.0)
        let fillClipPath = CGPath(roundedRect: CGRect(x: innerX, y: innerY, width: fillW, height: innerH), cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        if tier == .critical || tier == .low {
            ctx.setFillColor(tier == .critical ? Self.criticalRed : Self.lowAmber)
            ctx.addPath(fillClipPath)
            ctx.fillPath()
        } else if let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let gradient = CGGradient(
                      colorsSpace: colorSpace,
                      colors: [Self.googleGreen, Self.googleBlue, Self.googleYellow, Self.googleRed] as CFArray,
                      locations: [0.0, 0.38, 0.72, 1.0]
                  ) {
            ctx.saveGState()
            ctx.addPath(fillClipPath)
            ctx.clip()
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: innerX, y: innerY),
                end: CGPoint(x: innerX + innerMaxW, y: innerY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            ctx.restoreGState()
        }

        ctx.setStrokeColor(shell)
        ctx.setLineWidth(Self.fluentStrokeWidth)
        ctx.addPath(shellPath)
        ctx.strokePath()

        let nubPath = CGPath(roundedRect: CGRect(x: 27.5, y: 12.6, width: 2.2, height: 6.8), cornerWidth: 1.1, cornerHeight: 1.1, transform: nil)
        ctx.setFillColor(shell)
        ctx.addPath(nubPath)
        ctx.fillPath()

        if anyCharging {
            drawChargingBolt(ctx: ctx, fill: shell, outline: cutout, centerY: 16.0)
        } else if tier == .low || tier == .critical {
            drawAlertDot(ctx: ctx, dotColor: tier == .critical ? Self.criticalRed : Self.lowAmber, haloColor: cutout, cx: 26.4, cy: 7.4)
        }
    }

    /// Classic Rainbow: original Google rainbow app icon with sleek live progress bar underneath + Low/Critical dot.
    private func drawClassicRainbow(
        ctx: CGContext,
        fillPercent: Int,
        tier: TrayAlertTier,
        anyCharging: Bool,
        isLightMenuBar: Bool
    ) {
        let barColor: CGColor = switch tier {
        case .critical: Self.criticalRed
        case .low: Self.lowAmber
        case .normal: Self.classicGreen
        }

        guard let base = baseAppCGImage else {
            drawFluentSpectrum(ctx: ctx, fillPercent: fillPercent, tier: tier, anyCharging: anyCharging, isLightMenuBar: isLightMenuBar)
            return
        }

        drawTopDownImage(base, in: CGRect(x: 0.5, y: -2.5, width: 31, height: 31), ctx: ctx)

        let barRect = CGRect(x: 2.5, y: 25.5, width: 27.0, height: 4.5)
        let trackPath = CGPath(roundedRect: barRect, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 22 / 255.0, green: 26 / 255.0, blue: 34 / 255.0, alpha: 225.0 / 255.0))
        ctx.addPath(trackPath)
        ctx.fillPath()

        ctx.setStrokeColor(CGColor(srgbRed: 226 / 255.0, green: 232 / 255.0, blue: 240 / 255.0, alpha: 140.0 / 255.0))
        ctx.setLineWidth(0.7)
        ctx.addPath(trackPath)
        ctx.strokePath()

        let innerW: CGFloat = barRect.width - 2.0
        let fillW = max(3.2, innerW * CGFloat(min(max(fillPercent, 5), 100)) / 100.0)
        let fillPath = CGPath(roundedRect: CGRect(x: barRect.minX + 1.0, y: barRect.minY + 1.0, width: fillW, height: barRect.height - 2.0), cornerWidth: 1.25, cornerHeight: 1.25, transform: nil)
        ctx.setFillColor(barColor)
        ctx.addPath(fillPath)
        ctx.fillPath()

        if tier == .low || tier == .critical {
            drawAlertDot(
                ctx: ctx,
                dotColor: barColor,
                haloColor: CGColor(srgbRed: 18 / 255.0, green: 21 / 255.0, blue: 28 / 255.0, alpha: 240.0 / 255.0),
                cx: 25.8,
                cy: 6.2
            )
        }
    }

    /// Draws a bold, tall macOS/Fluent-style charging lightning bolt centered on the battery body.
    /// Uses a true transparent alpha cutout (`.clear` blend mode) so the bolt never collides with
    /// underlying battery bars or leaves a mismatched opaque halo on Dark, Light, or translucent menu bars.
    private func drawChargingBolt(ctx: CGContext, fill: CGColor, outline _: CGColor, centerY: CGFloat) {
        let dy = centerY - 16.0
        let bolt = CGMutablePath()
        bolt.move(to: CGPoint(x: 16.2, y: 4.6 + dy))    // crisp top peak extending cleanly above shell
        bolt.addLine(to: CGPoint(x: 9.2, y: 16.8 + dy))  // bold left shoulder
        bolt.addLine(to: CGPoint(x: 13.8, y: 16.8 + dy)) // clean center step
        bolt.addLine(to: CGPoint(x: 12.2, y: 27.4 + dy)) // crisp bottom tip extending cleanly below shell
        bolt.addLine(to: CGPoint(x: 19.2, y: 14.8 + dy)) // bold right shoulder
        bolt.addLine(to: CGPoint(x: 14.6, y: 14.8 + dy)) // clean center step
        bolt.closeSubpath()

        // Punch a crisp true-transparent moat through underlying bars & shell borders
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(3.3)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.addPath(bolt)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()

        // Paint razor-sharp solid bolt on top
        ctx.setFillColor(fill)
        ctx.addPath(bolt)
        ctx.fillPath()
    }

    private func drawAlertDot(ctx: CGContext, dotColor: CGColor, haloColor _: CGColor, cx: CGFloat, cy: CGFloat) {
        let outerR: CGFloat = 4.3
        let innerR: CGFloat = 2.9

        // Punch a true-transparent cutout ring so the dot floats cleanly over any menu bar color
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2))
        ctx.restoreGState()

        ctx.setFillColor(dotColor)
        ctx.fillEllipse(in: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))
    }

    private func drawTopDownImage(_ img: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }
}
