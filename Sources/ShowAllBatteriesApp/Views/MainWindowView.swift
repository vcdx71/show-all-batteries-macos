import AppKit
import ShowAllBatteriesCore
import SwiftUI

struct MainWindowView: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    var reserveTrafficLightsSpace: Bool = true

    private var palette: ThemePalette { ThemePalette.resolve(colorScheme) }

    var body: some View {
        ZStack {
            VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
                .ignoresSafeArea()
            palette.backdropTint
                .ignoresSafeArea()

            VStack(spacing: 0) {
                titleBar
                HStack(spacing: 0) {
                    sidebarRail
                    contentCanvas
                }
            }
        }
        .frame(minWidth: 680, minHeight: 480)
        .onKeyPress(.escape) {
            if store.canNavigateBack {
                store.navigateBackToDashboard()
                return .handled
            }
            return .ignored
        }
    }

    // MARK: - Integrated macOS Extended Title Bar (44pt)

    private var titleBar: some View {
        HStack(spacing: 4) {
            if reserveTrafficLightsSpace {
                Spacer().frame(width: 72)
            }

            titleBarIconButton(
                systemName: "arrow.left",
                tooltip: "Back to All Devices (Esc)",
                disabled: !store.canNavigateBack
            ) {
                store.navigateBackToDashboard()
            }

            titleBarIconButton(
                systemName: "sidebar.left",
                tooltip: "Toggle navigation pane"
            ) {
                withAnimation(.easeOut(duration: 0.18)) {
                    store.isSidebarCollapsed.toggle()
                }
            }

            HStack(spacing: 8) {
                if let url = AppResources.appIconURL(),
                   let img = DeviceArtworkCache.shared.loadImage(from: url, maxPixelSize: 48) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "battery.100percent.bolt")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }

                Text("Show All Batteries")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }
            .padding(.leading, 6)

            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    private func titleBarIconButton(
        systemName: String,
        tooltip: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(disabled ? palette.textInactive.opacity(0.45) : palette.textSecondary)
                .frame(width: 34, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(tooltip)
    }

    // MARK: - Left Navigation Rail (224pt expanded / 56pt collapsed)

    private var sidebarRail: some View {
        let collapsed = store.isSidebarCollapsed
        return VStack(alignment: .leading, spacing: 0) {
            navButton(
                title: "All Devices",
                systemName: "square.grid.2x2",
                isSelected: store.route == .dashboard,
                collapsed: collapsed,
                tooltip: "All Devices"
            ) {
                store.navigateBackToDashboard()
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 1)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)

            if !collapsed {
                Text("DEVICES")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .tracking(0.6)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.displayedDevices) { dev in
                            let key = DeviceKeyNormalizer.canonicalDeviceKey(for: dev)
                            let selected: Bool = {
                                if case .deviceDetail(let activeKey, _) = store.route {
                                    return activeKey.caseInsensitiveCompare(key) == .orderedSame
                                }
                                return false
                            }()

                            NavDeviceItemRow(
                                device: dev,
                                isSelected: selected,
                                lowThreshold: store.settings.gentleThresholdPercent,
                                criticalThreshold: store.settings.criticalThresholdPercent,
                                palette: palette
                            ) {
                                store.openDeviceDetail(dev)
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 1)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)

            navButton(
                title: "Settings",
                systemName: "gearshape",
                isSelected: store.route == .settings,
                collapsed: collapsed,
                tooltip: "Settings (Appearance, Startup, Menu Bar & Alerts)"
            ) {
                store.openSettings()
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .frame(width: collapsed ? 56 : 224)
    }

    private func navButton(
        title: String,
        systemName: String,
        isSelected: Bool,
        collapsed: Bool,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(isSelected ? palette.accent : .clear)
                    .frame(width: 3, height: 16)

                Image(systemName: systemName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? palette.accentText : palette.textSecondary)
                    .frame(width: 18, height: 18)

                if !collapsed {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, collapsed ? 4 : 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? palette.navItemSelectedBg : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    // MARK: - Elevated Content Canvas

    private var contentCanvas: some View {
        VStack(spacing: 0) {
            ZStack {
                switch store.route {
                case .dashboard:
                    dashboardView
                        .transition(.opacity.combined(with: .offset(y: -10)))
                case .deviceDetail(_, let scrollToCompanion):
                    if let dev = store.selectedDetailDevice {
                        DeviceDetailView(
                            store: store,
                            device: dev,
                            scrollToCompanionAlerts: scrollToCompanion
                        )
                        .transition(.opacity.combined(with: .offset(y: 28)))
                    } else {
                        dashboardView
                    }
                case .settings:
                    SettingsView(store: store)
                        .transition(.opacity.combined(with: .offset(y: 28)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            // Footer Status Bar
            HStack {
                Text("Auto-monitoring USB receivers & Bluetooth • Closes to menu bar")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textTertiary)
                Spacer()
                Text(store.lastUpdatedFooterText)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 9)
            .background(palette.footerBg)
            .overlay(alignment: .top) {
                Rectangle().fill(palette.divider).frame(height: 1)
            }
        }
        .background(palette.surfaceLayer)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 8,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 8,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
            .strokeBorder(palette.surfaceLayerBorder, lineWidth: 1)
            .padding(.trailing, -1)
            .padding(.bottom, -1)
        )
    }

    // MARK: - Dashboard View

    private var dashboardView: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("All Devices")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(store.dashboardSubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }

                Spacer()

                Button {
                    store.setShowRecentlyInactiveDevices(!store.settings.showRecentlyInactiveDevices)
                } label: {
                    Text("Show Inactive")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: store.settings.showRecentlyInactiveDevices))
                .help("Show recently disconnected or sleeping devices (seen in the last 7 days) with last-known battery")

                Button {
                    store.togglePreviewMode()
                } label: {
                    Text("Preview States")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: store.isPreviewMode))

                Button {
                    store.refreshNow(forceProfiler: true)
                } label: {
                    Text(store.isScanning ? "Scanning..." : "Refresh")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: false, minWidth: 82))
                .disabled(store.isScanning)
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 6)

            // Duplicate Companion-App Alert InfoBar
            if let banner = store.activeCompanionBanner, !store.isPreviewMode {
                companionBannerView(banner)
                    .padding(.horizontal, 28)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
            }

            // Card Grid or Empty State
            let activeDevices = store.displayedActiveDevices
            let inactiveDevices = store.displayedInactiveDevices
            if activeDevices.isEmpty && inactiveDevices.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "wave.3.right.circle")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(palette.textTertiary.opacity(0.7))
                        .padding(.bottom, 6)
                    Text("No wireless devices detected")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Text("Connect a wireless USB receiver or pair a Bluetooth device to monitor its battery.")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        if !activeDevices.isEmpty {
                            CenteredWrappingLayout(itemSpacing: 18, lineSpacing: 18) {
                                ForEach(activeDevices) { dev in
                                    DeviceCardView(
                                        device: dev,
                                        lowThreshold: store.settings.gentleThresholdPercent,
                                        criticalThreshold: store.settings.criticalThresholdPercent,
                                        animatePulse: store.shouldAnimateChargingPulse
                                    ) {
                                        store.openDeviceDetail(dev)
                                    }
                                }
                            }
                        }

                        if !inactiveDevices.isEmpty {
                            VStack(spacing: 12) {
                                HStack(spacing: 10) {
                                    Text(store.settings.showRecentlyInactiveDevices ? "RECENTLY INACTIVE" : "INACTIVE / ASLEEP")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(palette.textTertiary)
                                        .tracking(0.5)

                                    Text("\(inactiveDevices.count)")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(palette.textSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(palette.controlFill)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                        .strokeBorder(palette.controlBorder, lineWidth: 1)
                                                )
                                        )

                                    Rectangle()
                                        .fill(palette.divider)
                                        .frame(height: 1)
                                }
                                .padding(.horizontal, 8)

                                CenteredWrappingLayout(itemSpacing: 18, lineSpacing: 18) {
                                    ForEach(inactiveDevices) { dev in
                                        DeviceCardView(
                                            device: dev,
                                            lowThreshold: store.settings.gentleThresholdPercent,
                                            criticalThreshold: store.settings.criticalThresholdPercent,
                                            animatePulse: false
                                        ) {
                                            store.openDeviceDetail(dev)
                                        }
                                    }
                                }
                            }
                            .padding(.top, activeDevices.isEmpty ? 0 : 22)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func companionBannerView(_ banner: CompanionBannerModel) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(palette.warningAccent)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("Disable notifications from other apps so only Show All Batteries notifies you for low battery and charging.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button(banner.muteButtonLabel) {
                    store.muteActiveCompanionBanner()
                }
                .buttonStyle(FluentActionButtonStyle(palette: palette, isAccent: true))

                Button("Device View") {
                    store.openDeviceDetail(banner.device, scrollToCompanionAlerts: true)
                }
                .buttonStyle(FluentActionButtonStyle(palette: palette))

                Button {
                    store.dismissActiveCompanionBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.warningSoftBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.warningSoftBorder, lineWidth: 1)
                )
        )
    }
}

private struct NavDeviceItemRow: View {
    let device: DeviceInfo
    let isSelected: Bool
    let lowThreshold: Int
    let criticalThreshold: Int
    let palette: ThemePalette
    let action: () -> Void

    @State private var isHovered = false

    private var dotColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.successAccent }
        return palette.connectedDot
    }

    private var pctColor: Color {
        if device.isInactive { return palette.textInactive }
        if device.isChargingState { return palette.chargingAccent }
        if device.isCriticalBattery(criticalThreshold: criticalThreshold) { return palette.criticalAccent }
        if device.isLowBattery(lowThreshold: lowThreshold) { return palette.warningAccent }
        return palette.textSecondary
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(isSelected ? palette.accent : .clear)
                    .frame(width: 3, height: 14)

                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)

                Text(device.displayName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(device.isInactive ? palette.textInactive : palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(device.batteryDisplayText)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(pctColor)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? palette.navItemSelectedBg : (isHovered ? palette.navItemHoverBg : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// Horizontal centered wrap layout matching WPF's centered `WrapPanel` for device cards.
struct CenteredWrappingLayout: Layout {
    var itemSpacing: CGFloat = 18
    var lineSpacing: CGFloat = 18

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 900
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { acc, row in
            acc + row.height
        } + max(0, CGFloat(rows.count - 1)) * lineSpacing
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: max(maxWidth, widest), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX + max(0, (bounds.width - row.width) / 2.0)
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + itemSpacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        let effectiveMax = max(244, maxWidth)

        for (index, subview) in subviews.enumerated() {
            let sz = subview.sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? sz.width : (current.width + itemSpacing + sz.width)
            if !current.items.isEmpty && needed > effectiveMax {
                rows.append(current)
                current = Row(items: [RowItem(index: index, size: sz)], width: sz.width, height: sz.height)
            } else {
                current.items.append(RowItem(index: index, size: sz))
                current.width = needed
                current.height = max(current.height, sz.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}
