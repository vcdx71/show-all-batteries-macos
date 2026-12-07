import ShowAllBatteriesCore
import SwiftUI

/// Interactive 24H / 7D / 30D battery history plot with contiguous On-Battery (blue)
/// and Charging (emerald) gradient areas, dashed gridlines, hover crosshair, and tooltip.
struct BatteryHistoryChartView: View {
    let samples: [BatterySample]
    let range: BatteryHistoryRange
    var nowUtc: Date = Date()

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoverLocation: CGPoint?

    private let padLeft: CGFloat = 38
    private let padRight: CGFloat = 14
    private let padTop: CGFloat = 10
    private let padBottom: CGFloat = 26

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    private struct PlottedPoint {
        let x: CGFloat
        let y: CGFloat
        let sample: BatterySample
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.chartPlotBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.chartPlotBorder, lineWidth: 1)
                )

            if samples.count < 2 {
                VStack(spacing: 4) {
                    Text("Collecting battery history...")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Text("Keep the app running to chart battery drain and charge sessions across \(range.rawValue).")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
            } else {
                GeometryReader { geo in
                    let size = geo.size
                    let plotted = computePlottedPoints(size: size)
                    let hovered = nearestPoint(in: plotted, to: hoverLocation, size: size)

                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, canvasSize in
                            guard canvasSize.width >= 120, canvasSize.height >= 60 else { return }
                            let plotW = canvasSize.width - padLeft - padRight
                            let plotH = canvasSize.height - padTop - padBottom
                            guard plotW > 10, plotH > 10 else { return }

                            // 1. Horizontal Y gridlines & labels (0, 25, 50, 75, 100%)
                            for pct in [0, 25, 50, 75, 100] {
                                let y = padTop + plotH * (1.0 - CGFloat(pct) / 100.0)
                                var line = Path()
                                line.move(to: CGPoint(x: padLeft, y: y))
                                line.addLine(to: CGPoint(x: padLeft + plotW, y: y))
                                if pct == 0 {
                                    ctx.stroke(line, with: .color(palette.chartGridLine), lineWidth: 1.1)
                                } else {
                                    ctx.stroke(
                                        line,
                                        with: .color(palette.chartGridLine),
                                        style: StrokeStyle(lineWidth: 0.9, dash: [3, 4])
                                    )
                                }

                                let label = ctx.resolve(
                                    Text("\(pct)%")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(palette.chartAxisText)
                                )
                                ctx.draw(label, at: CGPoint(x: padLeft - 6, y: y), anchor: .trailing)
                            }

                            // 2. X-axis ticks (5 labels, rightmost "Now")
                            let endTime = nowUtc
                            let startTime = endTime.addingTimeInterval(-range.duration)
                            for i in 0...4 {
                                let frac = CGFloat(i) / 4.0
                                let x = padLeft + plotW * frac
                                let tickText: String
                                if i == 4 {
                                    tickText = "Now"
                                } else {
                                    let t = startTime.addingTimeInterval(range.duration * Double(frac))
                                    tickText = formatAxisDate(t, range: range)
                                }
                                let resolved = ctx.resolve(
                                    Text(tickText)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.chartAxisText)
                                )
                                let anchor: UnitPoint = (i == 0) ? .topLeading : (i == 4 ? .topTrailing : .top)
                                ctx.draw(resolved, at: CGPoint(x: x, y: padTop + plotH + 6), anchor: anchor)
                            }

                            // 3. Contiguous segment fills & strokes grouped by isCharging
                            let baselineY = padTop + plotH
                            let runs = groupRuns(plotted)
                            for run in runs where run.points.count >= 2 {
                                let strokeColor = run.isCharging ? palette.chartChargingStroke : palette.chartDischargeStroke
                                let topColor = run.isCharging ? palette.chartChargingFillTop : palette.chartDischargeFillTop
                                let bottomColor = run.isCharging ? palette.chartChargingFillBottom : palette.chartDischargeFillBottom

                                var area = Path()
                                area.move(to: CGPoint(x: run.points[0].x, y: baselineY))
                                for pt in run.points {
                                    area.addLine(to: CGPoint(x: pt.x, y: pt.y))
                                }
                                area.addLine(to: CGPoint(x: run.points[run.points.count - 1].x, y: baselineY))
                                area.closeSubpath()

                                ctx.fill(
                                    area,
                                    with: .linearGradient(
                                        Gradient(colors: [topColor, bottomColor]),
                                        startPoint: CGPoint(x: 0, y: padTop),
                                        endPoint: CGPoint(x: 0, y: baselineY)
                                    )
                                )

                                var line = Path()
                                line.move(to: CGPoint(x: run.points[0].x, y: run.points[0].y))
                                for pt in run.points.dropFirst() {
                                    line.addLine(to: CGPoint(x: pt.x, y: pt.y))
                                }
                                ctx.stroke(
                                    line,
                                    with: .color(strokeColor),
                                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                                )
                            }

                            // 4. Latest sample endpoint dot
                            if let last = plotted.last {
                                let color = last.sample.isCharging ? palette.chartChargingStroke : palette.chartDischargeStroke
                                let ringRect = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
                                let dotRect = CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)
                                ctx.fill(Path(ellipseIn: ringRect), with: .color(palette.chartPlotBg))
                                ctx.fill(Path(ellipseIn: dotRect), with: .color(color))
                            }

                            // 5. Hover crosshair + glowing marker
                            if let h = hovered {
                                var crosshair = Path()
                                crosshair.move(to: CGPoint(x: h.x, y: padTop))
                                crosshair.addLine(to: CGPoint(x: h.x, y: baselineY))
                                ctx.stroke(
                                    crosshair,
                                    with: .color(palette.chartCrosshair),
                                    style: StrokeStyle(lineWidth: 1.1, dash: [3, 3])
                                )

                                let glowColor = h.sample.isCharging
                                    ? Color(hex: 0x34D399, alpha: 0.28)
                                    : Color(hex: 0x60A5FA, alpha: 0.28)
                                let dotColor = h.sample.isCharging ? palette.chartChargingStroke : palette.chartDischargeStroke

                                ctx.fill(Path(ellipseIn: CGRect(x: h.x - 6, y: h.y - 6, width: 12, height: 12)), with: .color(glowColor))
                                let inner = Path(ellipseIn: CGRect(x: h.x - 3.5, y: h.y - 3.5, width: 7, height: 7))
                                ctx.fill(inner, with: .color(dotColor))
                                ctx.stroke(inner, with: .color(.white), lineWidth: 1.4)
                            }
                        }

                        if let h = hovered {
                            hoverTooltip(for: h.sample)
                                .fixedSize()
                                .position(tooltipPosition(for: h, containerSize: size))
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            hoverLocation = pt
                        case .ended:
                            hoverLocation = nil
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }
        }
        .frame(height: 208)
    }

    private func computePlottedPoints(size: CGSize) -> [PlottedPoint] {
        let plotW = max(1, size.width - padLeft - padRight)
        let plotH = max(1, size.height - padTop - padBottom)
        let endTime = nowUtc
        let startTime = endTime.addingTimeInterval(-range.duration)
        let span = max(1.0, range.duration)

        return samples.map { sample in
            let elapsed = sample.timestampUtc.timeIntervalSince(startTime)
            let clampedFrac = min(max(elapsed / span, 0.0), 1.0)
            let x = padLeft + plotW * CGFloat(clampedFrac)
            let pctFrac = CGFloat(min(max(sample.percent, 0), 100)) / 100.0
            let y = padTop + plotH * (1.0 - pctFrac)
            return PlottedPoint(x: x, y: y, sample: sample)
        }
    }

    private func groupRuns(_ points: [PlottedPoint]) -> [(isCharging: Bool, points: [PlottedPoint])] {
        guard !points.isEmpty else { return [] }
        var runs: [(isCharging: Bool, points: [PlottedPoint])] = []
        var currentCharging = points[0].sample.isCharging
        var currentPts: [PlottedPoint] = [points[0]]

        for pt in points.dropFirst() {
            if pt.sample.isCharging == currentCharging {
                currentPts.append(pt)
            } else {
                // Bridge transition cleanly so there is no gap between discharging and charging segments
                currentPts.append(pt)
                runs.append((currentCharging, currentPts))
                currentCharging = pt.sample.isCharging
                currentPts = [pt]
            }
        }
        if !currentPts.isEmpty {
            runs.append((currentCharging, currentPts))
        }
        return runs
    }

    private func nearestPoint(in points: [PlottedPoint], to loc: CGPoint?, size: CGSize) -> PlottedPoint? {
        guard let loc, !points.isEmpty else { return nil }
        guard loc.x >= padLeft - 8 && loc.x <= size.width - padRight + 8 else { return nil }
        return points.min(by: { abs($0.x - loc.x) < abs($1.x - loc.x) })
    }

    private func tooltipPosition(for point: PlottedPoint, containerSize: CGSize) -> CGPoint {
        let estW: CGFloat = 152
        let estH: CGFloat = 46
        var centerX = point.x + 14 + estW / 2
        if centerX + estW / 2 > containerSize.width - 6 {
            centerX = point.x - 14 - estW / 2
        }
        centerX = min(max(centerX, estW / 2 + 6), max(estW / 2 + 6, containerSize.width - estW / 2 - 6))
        let centerY = min(max(point.y, padTop + estH / 2), containerSize.height - padBottom - estH / 2)
        return CGPoint(x: centerX, y: centerY)
    }

    @ViewBuilder
    private func hoverTooltip(for sample: BatterySample) -> some View {
        let dotColor = sample.isCharging ? palette.chartChargingStroke : palette.chartDischargeStroke
        let stateText: String = if sample.isCharging {
            sample.percent == 100 ? " • Fully Charged" : " • Charging"
        } else {
            sample.percent == 100 ? " • Full" : " • On Battery"
        }

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                Text("\(sample.percent)%")
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.textPrimary)
                + Text(stateText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(sample.isCharging ? palette.chargingAccent : palette.textSecondary)
            }
            Text(formatTooltipDate(sample.timestampUtc))
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textTertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.tooltipBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.tooltipBorder, lineWidth: 1)
                )
                .shadow(color: palette.shadowColor, radius: 10, x: 0, y: 4)
        )
    }

    private func formatAxisDate(_ date: Date, range: BatteryHistoryRange) -> String {
        switch range {
        case .hours24: return Self.axis24hFormatter.string(from: date)
        case .days7: return Self.axis7dFormatter.string(from: date)
        case .days30: return Self.axis30dFormatter.string(from: date)
        }
    }

    private func formatTooltipDate(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "Today, \(Self.timeOnlyFormatter.string(from: date))"
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday, \(Self.timeOnlyFormatter.string(from: date))"
        }
        return Self.monthDayTimeFormatter.string(from: date)
    }

    private static let axis24hFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h a"; return f
    }()
    private static let axis7dFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE d"; return f
    }()
    private static let axis30dFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MMM d"; return f
    }()
    private static let timeOnlyFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f
    }()
    private static let monthDayTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MMM d, h:mm a"; return f
    }()
}
