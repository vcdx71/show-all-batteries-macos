import ShowAllBatteriesCore
import SwiftUI

struct DeviceDetailView: View {
    @Bindable var store: AppStore
    let device: DeviceInfo
    let scrollToCompanionAlerts: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isEditingAlias = false
    @State private var aliasDraft = ""
    @FocusState private var aliasFieldFocused: Bool
    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    private var samples: [BatterySample] {
        store.getSamples(for: device, range: store.selectedHistoryRange)
    }

    private var insights: BatteryInsights {
        store.getInsights(for: device)
    }

    private var unmutedCompanionCount: Int {
        store.detailCompanionSources.filter { !$0.isMuted }.count
    }

    private var progressFillColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.chargingAccent }
        if device.isCriticalBattery(criticalThreshold: store.settings.criticalThresholdPercent) { return palette.criticalAccent }
        if device.isLowBattery(lowThreshold: store.settings.gentleThresholdPercent) { return palette.warningAccent }
        return palette.successAccent
    }

    private var stateDotColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.successAccent }
        return palette.connectedDot
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    breadcrumbHeader
                    heroCard
                    historySection
                        .padding(.top, 24)
                    BatteryHealthSectionView(device: device)
                        .padding(.top, 24)
                    if device.connectionType != .builtIn {
                        companionAlertsSection
                            .id("companion-alerts")
                            .padding(.top, 24)
                    }
                }
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 28)
                .padding(.top, 20)
                .padding(.bottom, 28)
            }
            .onAppear {
                isEditingAlias = false
                store.reloadDetailCompanionSources(for: device, ifUnloadedOnly: true)
                if scrollToCompanionAlerts {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("companion-alerts", anchor: .bottom)
                        }
                    }
                }
            }
            .onChange(of: device.id) { _, _ in
                isEditingAlias = false
            }
        }
    }

    private var breadcrumbHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Button {
                    store.navigateBackToDashboard()
                } label: {
                    Text("All Devices")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }

                Text("›")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(palette.textTertiary)

                Text(device.displayName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text("\(device.brand) • \(device.connectionLabel)")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.textSecondary)
        }
        .padding(.bottom, 18)
    }

    private var heroCard: some View {
        HStack(spacing: 26) {
            // Left: Always 3/4 view studio artwork with halo, spotlight & pedestal shadow
            ZStack {
                if !device.isInactive {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [palette.cardSpotlight, .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: 96
                            )
                        )
                        .frame(width: 192, height: 192)
                }

                if device.isChargingState && !device.isInactive {
                    ChargingHaloView(isActive: store.shouldAnimateChargingPulse && (device.batteryPercent ?? 0) < 100, diameter: 202)
                }

                Ellipse()
                    .fill(
                        RadialGradient(
                            stops: [
                                .init(color: Color.black.opacity(palette.isDark ? 0.28 : 0.12), location: 0.0),
                                .init(color: Color.black.opacity(palette.isDark ? 0.10 : 0.04), location: 0.55),
                                .init(color: .clear, location: 1.0)
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: 87
                        )
                    )
                    .frame(width: 174, height: 28)
                    .offset(y: 78)

                ArtworkImageView(
                    iconKey: device.iconKey,
                    category: device.category,
                    pose: (device.isChargingState && !device.isInactive) ? .charging : .detail,
                    isInactive: device.isInactive,
                    fallbackSize: 78
                )
                .frame(maxWidth: 230, maxHeight: 188)
            }
            .frame(width: 252, height: 206)

            // Right: Identity, pills & battery panel
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 0) {
                    Text("\(device.brand)  •  \(device.categoryDisplayText)")
                    if let variant = device.variantSummaryText {
                        Text("  •  \(variant)")
                    }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

                // Editable Display Name + Hardware Name Subtitle
                VStack(alignment: .leading, spacing: 3) {
                    if isEditingAlias {
                        HStack(spacing: 8) {
                            TextField(device.hardwareName, text: $aliasDraft)
                                .textFieldStyle(.plain)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(palette.controlFill)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(palette.accentSoftBorder, lineWidth: 1.2)
                                        )
                                )
                                .focused($aliasFieldFocused)
                                .onChange(of: aliasDraft) { _, newValue in
                                    if newValue.count > AppSettings.maxDeviceAliasLength {
                                        aliasDraft = String(newValue.prefix(AppSettings.maxDeviceAliasLength))
                                    }
                                }
                                .onSubmit { commitAliasEdit() }
                                .onExitCommand { cancelAliasEdit() }

                            Button("Save") { commitAliasEdit() }
                                .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: true))

                            Button("Cancel") { cancelAliasEdit() }
                                .buttonStyle(FluentActionButtonStyle(palette: palette))
                        }
                    } else {
                        HStack(alignment: .center, spacing: 8) {
                            Text(device.displayName)
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Button {
                                startAliasEdit()
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.textSecondary)
                                    .frame(width: 26, height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(palette.controlFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .strokeBorder(palette.controlBorder, lineWidth: 1)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("Rename device (sets a custom display alias without changing hardware identity)")

                            if device.hasCustomAlias {
                                Button("Reset") {
                                    store.saveDeviceAlias(nil, for: device)
                                }
                                .buttonStyle(FluentActionButtonStyle(palette: palette))
                                .help("Restore hardware name (\(device.hardwareName))")
                            }
                        }
                    }

                    if device.hasCustomAlias {
                        Text("Hardware name: \(device.hardwareName)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textTertiary)
                    }
                }

                HStack(spacing: 8) {
                    // State pill
                    HStack(spacing: 6) {
                        Circle()
                            .fill(stateDotColor)
                            .frame(width: 7, height: 7)
                        Text(device.stateDisplayText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(device.isChargingState ? palette.chargingAccent : (device.isInactive ? palette.textInactive : palette.textPrimary))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(device.isChargingState && !device.isInactive ? palette.chargingSoftBg : palette.statusPillBg)
                            .overlay(
                                Capsule()
                                    .strokeBorder(device.isChargingState && !device.isInactive ? palette.chargingSoftBorder : palette.statusPillBorder, lineWidth: 1)
                            )
                    )

                    // Connection method pill
                    HStack(spacing: 5) {
                        ConnectionBadgeView(
                            connectionType: device.connectionType,
                            connectionLabel: device.connectionLabel,
                            isInactive: device.isInactive
                        )
                        Text(device.connectionLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(palette.statusPillBg)
                            .overlay(Capsule().strokeBorder(palette.statusPillBorder, lineWidth: 1))
                    )
                }

                // Current Battery Level Sub-Panel
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        HStack(spacing: 10) {
                            BatteryMeterView(
                                percent: device.batteryPercent,
                                isCharging: device.isChargingState,
                                isInactive: device.isInactive,
                                lowThreshold: store.settings.gentleThresholdPercent,
                                criticalThreshold: store.settings.criticalThresholdPercent
                            )
                            Text(device.batteryDisplayText)
                                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                                .foregroundStyle(device.isChargingState ? palette.chargingAccent : (device.isInactive ? palette.textInactive : palette.textPrimary))
                        }

                        Spacer()

                        Text(device.effectiveEtaText ?? device.chargeLevelCaptionText)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(device.isChargingState ? palette.chargingAccent : palette.textSecondary)
                            .lineLimit(1)
                    }

                    // 7px progress bar
                    GeometryReader { geo in
                        let pct = device.batteryPercent ?? 0
                        let fillW: CGFloat = pct > 0 ? max(4, geo.size.width * CGFloat(min(pct, 100)) / 100.0) : 0
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(palette.cardBg)
                                .frame(height: 7)
                            if fillW > 0 {
                                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                    .fill(progressFillColor)
                                    .frame(width: fillW, height: 7)
                            }
                        }
                    }
                    .frame(height: 7)

                    // 3-column LEFT / RIGHT / CASE breakdown for AirPods Pro 3 etc.
                    if device.hasSubBatteries {
                        HStack(spacing: 8) {
                            subBatteryTile(label: "LEFT", percent: device.leftBatteryPercent, isCharging: device.isLeftCharging)
                            subBatteryTile(label: "RIGHT", percent: device.rightBatteryPercent, isCharging: device.isRightCharging)
                            subBatteryTile(label: "CASE", percent: device.caseBatteryPercent, isCharging: device.isCaseCharging)
                        }
                        .padding(.top, 2)
                    }

                    if let detail = device.statusDetail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(device.isChargingState && !device.isInactive ? palette.statusPillChargingBg : palette.statusPillBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(device.isChargingState && !device.isInactive ? palette.statusPillChargingBorder : palette.statusPillBorder, lineWidth: 1)
                        )
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(device.isChargingState && !device.isInactive ? palette.cardChargingBorder : palette.cardBorder, lineWidth: 1)
                )
                .shadow(color: palette.shadowColor.opacity(0.6), radius: 14, x: 0, y: 6)
        )
    }

    private func subBatteryTile(label: String, percent: Int?, isCharging: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.textTertiary)
                .tracking(0.5)
            HStack(spacing: 7) {
                BatteryMeterView(
                    percent: percent,
                    isCharging: isCharging,
                    isInactive: device.isInactive || percent == nil,
                    lowThreshold: store.settings.gentleThresholdPercent,
                    criticalThreshold: store.settings.criticalThresholdPercent
                )
                Text(percent.map { "\($0)%" } ?? "--")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isCharging ? palette.chargingAccent : (percent == nil ? palette.textInactive : palette.textPrimary))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Battery History & Runtime")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("Rolling 30-day battery trend, drain rate, and charging sessions")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach(BatteryHistoryRange.allCases, id: \.self) { range in
                        let selected = store.selectedHistoryRange == range
                        Button {
                            store.selectedHistoryRange = range
                        } label: {
                            Text(range.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(selected ? palette.accentText : palette.textSecondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(selected ? palette.accentSoftBg : palette.controlFill)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(selected ? palette.accentSoftBorder : palette.controlBorder, lineWidth: 1)
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 12) {
                // Legend Row
                HStack {
                    HStack(spacing: 14) {
                        HStack(spacing: 6) {
                            Circle().fill(palette.chartDischargeStroke).frame(width: 7, height: 7)
                            Text("On Battery")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                        HStack(spacing: 6) {
                            Circle().fill(palette.chartChargingStroke).frame(width: 7, height: 7)
                            Text("Charging")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer()
                    Text(legendSummary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textTertiary)
                }

                BatteryHistoryChartView(samples: samples, range: store.selectedHistoryRange)

                // 3 Runtime & Usage Insight Tiles
                HStack(spacing: 12) {
                    insightTile(
                        header: runtimeTileHeader,
                        rightBadge: nil,
                        value: runtimeTileValue,
                        valueColor: runtimeTileColor,
                        subtitle: runtimeTileSubtitle
                    )
                    insightTile(
                        header: "AVERAGE DRAIN RATE",
                        rightBadge: nil,
                        value: insights.drainRateDisplayText,
                        valueColor: insights.drainPercentPerHour != nil ? palette.textPrimary : palette.textSecondary,
                        subtitle: insights.drainRateSubtitle
                    )
                    insightTile(
                        header: "LAST CHARGED",
                        rightBadge: insights.chargeCadenceDisplayText,
                        value: insights.lastChargedDisplayText,
                        valueColor: device.isChargingState ? palette.chargingAccent : (insights.lastChargedUtc != nil ? palette.textPrimary : palette.textSecondary),
                        subtitle: insights.lastChargedSubtitle
                    )
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                    )
                    .shadow(color: palette.shadowColor.opacity(0.45), radius: 8, x: 0, y: 3)
            )
        }
    }

    private var legendSummary: String {
        if samples.count < 2 { return "Waiting for additional readings" }
        if device.isPreview {
            return "Preview curve (\(samples.count) points) • Hover to inspect"
        }
        return "\(samples.count) readings • Hover to inspect"
    }

    private var runtimeTileHeader: String {
        if device.isInactive { return "LAST SEEN" }
        return device.isChargingState ? "TIME TO FULL CHARGE" : "ESTIMATED RUNTIME"
    }

    private var runtimeTileValue: String {
        if device.isInactive {
            if let text = device.lastSeenText, !text.isEmpty {
                let stripped = text.hasPrefix("Last seen ") ? String(text.dropFirst("Last seen ".count)) : text
                return stripped.prefix(1).uppercased() + stripped.dropFirst()
            }
            return "Inactive"
        }
        if device.isChargingState {
            if device.batteryPercent == 100 { return "Fully charged" }
            if let tip = device.chargingEtaTooltip {
                return tip.replacingOccurrences(of: " until fully charged", with: "")
            }
            return "Estimating..."
        }
        if let eta = device.dischargeEtaText ?? insights.dischargeEtaText {
            return eta
        }
        return "Collecting data"
    }

    private var runtimeTileColor: Color {
        if device.isInactive { return palette.textSecondary }
        if device.isChargingState { return palette.chargingAccent }
        if (device.dischargeEtaText ?? insights.dischargeEtaText) != nil { return palette.runtimeBlue }
        return palette.textSecondary
    }

    private var runtimeTileSubtitle: String {
        if device.isInactive {
            if let seen = device.lastSeenUtc {
                return "Observed \(Self.lastSeenDateFormatter.string(from: seen)) • last known charge"
            }
            return "Wake or reconnect device to read live battery"
        }
        if device.isChargingState {
            return device.batteryPercent == 100
                ? "Battery reached 100% — ready to unplug"
                : "Li-ion CC/CV curve blended with live charge rate"
        }
        if (device.dischargeEtaText ?? insights.dischargeEtaText) != nil {
            return "Projected from observed 14-day discharge rate"
        }
        return "Needs 15+ min and ≥2% discharge to project runtime"
    }

    private func startAliasEdit() {
        aliasDraft = device.displayName
        isEditingAlias = true
        DispatchQueue.main.async {
            aliasFieldFocused = true
        }
    }

    private func commitAliasEdit() {
        store.saveDeviceAlias(aliasDraft, for: device)
        isEditingAlias = false
        aliasFieldFocused = false
    }

    private func cancelAliasEdit() {
        isEditingAlias = false
        aliasFieldFocused = false
    }

    private static let lastSeenDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f
    }()

    private func insightTile(
        header: String,
        rightBadge: String?,
        value: String,
        valueColor: Color,
        subtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(header)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .tracking(0.4)
                Spacer(minLength: 4)
                if let rightBadge {
                    Text(rightBadge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.chargingAccent)
                        .lineLimit(1)
                }
            }
            Text(value)
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.statusPillBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.statusPillBorder, lineWidth: 1)
                )
        )
    }

    private var companionAlertsSection: some View {
        let sources = store.detailCompanionSources
        let unmuted = unmutedCompanionCount
        let badgeText: String = if sources.isEmpty {
            "No Duplicate Apps Detected"
        } else if unmuted == 0 {
            "Alerts Consolidated"
        } else if unmuted == 1 {
            "1 App May Duplicate Alerts"
        } else {
            "\(unmuted) Apps May Duplicate Alerts"
        }
        let isClean = unmuted == 0

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Other App Alerts")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("Companion apps & system notifications that may duplicate battery alerts")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Text(badgeText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isClean ? palette.successAccent : palette.warningAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(isClean ? palette.successSoftBg : palette.warningSoftBg)
                            .overlay(Capsule().strokeBorder(isClean ? palette.successSoftBorder : palette.warningSoftBorder, lineWidth: 1))
                    )

                if unmuted >= 2 {
                    Button("Silence All") {
                        store.muteAllDetailCompanionSources()
                    }
                    .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: true))
                }
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 10) {
                if sources.isEmpty {
                    Text("No conflicting companion apps detected on this Mac for \(device.displayName).")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(sources) { src in
                        companionRow(src)
                    }
                }

                Divider().overlay(palette.divider).padding(.top, 2)

                HStack {
                    Text("macOS manages per-app notification banners in System Settings → Notifications.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textTertiary)
                    Spacer()
                    Button("macOS Notifications") {
                        CompanionAlertService.openSystemNotificationSettings()
                    }
                    .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: false))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                    )
                    .shadow(color: palette.shadowColor.opacity(0.45), radius: 8, x: 0, y: 3)
            )
        }
    }

    private func companionRow(_ src: CompanionAppAlertSource) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(src.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)

                    Text(src.categoryLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(palette.controlFill))

                    Text(src.statusBadgeText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(src.isMuted ? palette.successAccent : palette.warningAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(src.isMuted ? palette.successSoftBg : palette.warningSoftBg)
                                .overlay(Capsule().strokeBorder(src.isMuted ? palette.successSoftBorder : palette.warningSoftBorder, lineWidth: 0.75))
                        )
                }

                Text(src.description)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)

                Text(src.inAppGuidance)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textTertiary)

                if let msg = src.statusMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(src.isMuted ? palette.successAccent : palette.textSecondary)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if src.canLaunchApp {
                    Button("Open App") {
                        CompanionAlertService.launchCompanionApp(src)
                    }
                    .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: false))
                }
                Button(src.actionButtonText) {
                    store.setCompanionSourceMuted(sourceId: src.id, muted: !src.isMuted)
                }
                .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: !src.isMuted, minWidth: 106))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.statusPillBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.statusPillBorder, lineWidth: 1)
                )
        )
    }
}

struct FluentActionButtonStyle: ButtonStyle {
    let palette: ThemePalette
    var isAccent: Bool = false
    var minWidth: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isAccent ? palette.accentText : palette.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: minWidth)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? palette.controlPressed
                            : (isAccent ? palette.accentSoftBg : palette.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isAccent ? palette.accentSoftBorder : palette.controlBorder, lineWidth: 1)
                    )
            )
    }
}
