import AppKit
import ShowAllBatteriesCore
import SwiftUI

/// Snapshot model for a single chip inside the glanceable inline battery strip.
struct InlineStripChipItem: Identifiable, Equatable {
    enum SemanticTone: Equatable {
        case normal
        case charging
        case low
        case critical
    }

    let id: String
    let category: DeviceCategory
    let percent: Int
    let isCharging: Bool
    let tone: SemanticTone
    let tooltip: String

    var percentText: String {
        isCharging ? "\(percent)%⚡" : "\(percent)%"
    }
}

/// Pure, zero-animation SwiftUI pill view for the glanceable inline battery percentage strip.
/// Used both inside the live floating `NSPanel` and in `--capture` visual verification screenshots.
struct InlineBatteryStripContentView: View {
    static let maxDisplayedDevices = 6
    static let stripHeight: CGFloat = 26

    let items: [InlineStripChipItem]
    let totalActiveCount: Int
    let isLightMenuBar: Bool
    let isHovered: Bool

    private var pillBackground: Color {
        if isLightMenuBar {
            return isHovered
                ? Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.96)
                : Color(.sRGB, red: 0xFC / 255.0, green: 0xFD / 255.0, blue: 0xFE / 255.0, opacity: 0.92)
        } else {
            return isHovered
                ? Color(.sRGB, red: 0x26 / 255.0, green: 0x2A / 255.0, blue: 0x35 / 255.0, opacity: 0.95)
                : Color(.sRGB, red: 0x1D / 255.0, green: 0x20 / 255.0, blue: 0x28 / 255.0, opacity: 0.91)
        }
    }

    private var pillBorder: Color {
        isLightMenuBar
            ? Color.black.opacity(0.165)
            : Color.white.opacity(0.18)
    }

    private var defaultInk: Color {
        isLightMenuBar ? Color(hex: 0x181A1F) : Color(hex: 0xF3F6FC)
    }

    private var mutedInk: Color {
        isLightMenuBar ? Color(hex: 0x576071) : Color(hex: 0xA0AABF)
    }

    private var chargingInk: Color {
        isLightMenuBar ? Color(hex: 0x0B8762) : Color(hex: 0x5EEAD4)
    }

    private var lowInk: Color {
        isLightMenuBar ? Color(hex: 0xC26A00) : Color(hex: 0xF5A623)
    }

    private var criticalInk: Color {
        isLightMenuBar ? Color(hex: 0xC42B1C) : Color(hex: 0xF87171)
    }

    private func color(for tone: InlineStripChipItem.SemanticTone) -> Color {
        switch tone {
        case .charging: chargingInk
        case .critical: criticalInk
        case .low: lowInk
        case .normal: defaultInk
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            if items.isEmpty {
                HStack(spacing: 4) {
                    StripCategoryGlyphView(category: .generic, ink: mutedInk)
                    Text("--")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(mutedInk)
                }
            } else {
                ForEach(items) { item in
                    let ink = color(for: item.tone)
                    HStack(spacing: 4) {
                        StripCategoryGlyphView(category: item.category, ink: ink)
                        HStack(spacing: 1.5) {
                            Text("\(item.percent)%")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(ink)
                                .fixedSize()
                            if item.isCharging {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(ink)
                            }
                        }
                    }
                    .help(item.tooltip)
                }

                if totalActiveCount > Self.maxDisplayedDevices {
                    Text("+\(totalActiveCount - Self.maxDisplayedDevices)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(mutedInk)
                        .fixedSize()
                        .help("\(totalActiveCount) active wireless devices connected")
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.stripHeight)
        .background(pillBackground)
        .clipShape(Capsule(style: .circular))
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(pillBorder, lineWidth: 1)
        )
        .fixedSize()
    }

    static func buildItems(
        from devices: [DeviceInfo],
        lowThreshold: Int,
        criticalThreshold: Int,
        excludeMacBattery: Bool
    ) -> (items: [InlineStripChipItem], totalActiveCount: Int) {
        var active: [DeviceInfo] = []
        active.reserveCapacity(devices.count)
        for d in devices where d.isConnectedOrCharging && d.hasBatteryReading && d.batteryPercent != nil {
            if excludeMacBattery && d.connectionType == .builtIn { continue }
            active.append(d)
        }

        let displayed = active.prefix(maxDisplayedDevices).map { d -> InlineStripChipItem in
            let pct = min(max(d.batteryPercent ?? 0, 0), 100)
            let tone: InlineStripChipItem.SemanticTone
            if d.isChargingState {
                tone = .charging
            } else if d.isCriticalBattery(criticalThreshold: criticalThreshold) {
                tone = .critical
            } else if d.isLowBattery(lowThreshold: lowThreshold) {
                tone = .low
            } else {
                tone = .normal
            }

            var tip = "\(d.displayName) — \(pct)%"
            if d.isChargingState {
                tip += " (Charging)"
            }
            if let eta = d.effectiveEtaText, !eta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tip += "\n\(eta)"
            } else if let sub = d.subBatteryCompactSummary, !sub.isEmpty {
                tip += "\n\(sub)"
            }

            return InlineStripChipItem(
                id: DeviceKeyNormalizer.canonicalDeviceKey(for: d),
                category: d.category,
                percent: pct,
                isCharging: d.isChargingState,
                tone: tone,
                tooltip: tip
            )
        }

        return (displayed, active.count)
    }
}

/// Crisp 12.5pt-tall single-stroke vector category silhouettes matching upstream coordinates.
private struct StripCategoryGlyphView: View {
    let category: DeviceCategory
    let ink: Color

    private var boxSize: CGSize {
        switch category {
        case .mouse: CGSize(width: 8.5, height: 12.5)
        default: CGSize(width: 12.5, height: 12.5)
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let strokeStyle = StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
            switch category {
            case .mouse:
                let sx = size.width / 10.0
                let sy = size.height / 16.0
                ctx.scaleBy(x: sx, y: sy)
                let body = Path(roundedRect: CGRect(x: 1.6, y: 2.6, width: 6.8, height: 10.8), cornerRadius: 3.4)
                var wheel = Path()
                wheel.move(to: CGPoint(x: 5.0, y: 4.8))
                wheel.addLine(to: CGPoint(x: 5.0, y: 7.0))
                ctx.stroke(body, with: .color(ink), style: strokeStyle)
                ctx.stroke(wheel, with: .color(ink), style: strokeStyle)

            case .keyboard:
                let sx = size.width / 16.0
                let sy = size.height / 16.0
                ctx.scaleBy(x: sx, y: sy)
                let frame = Path(roundedRect: CGRect(x: 1.4, y: 3.8, width: 13.2, height: 8.4), cornerRadius: 1.4)
                var keys = Path()
                keys.move(to: CGPoint(x: 3.8, y: 6.6)); keys.addLine(to: CGPoint(x: 5.2, y: 6.6))
                keys.move(to: CGPoint(x: 7.3, y: 6.6)); keys.addLine(to: CGPoint(x: 8.7, y: 6.6))
                keys.move(to: CGPoint(x: 10.8, y: 6.6)); keys.addLine(to: CGPoint(x: 12.2, y: 6.6))
                keys.move(to: CGPoint(x: 4.6, y: 9.6)); keys.addLine(to: CGPoint(x: 11.4, y: 9.6))
                ctx.stroke(frame, with: .color(ink), style: strokeStyle)
                ctx.stroke(keys, with: .color(ink), style: strokeStyle)

            case .headphones:
                let sx = size.width / 16.0
                let sy = size.height / 16.0
                ctx.scaleBy(x: sx, y: sy)
                var band = Path()
                band.move(to: CGPoint(x: 2.6, y: 9.4))
                band.addLine(to: CGPoint(x: 2.6, y: 8.0))
                band.addArc(center: CGPoint(x: 8.0, y: 8.0), radius: 5.4, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                band.addLine(to: CGPoint(x: 13.4, y: 9.4))
                let leftCup = Path(roundedRect: CGRect(x: 1.8, y: 9.0, width: 2.6, height: 4.4), cornerRadius: 0.9)
                let rightCup = Path(roundedRect: CGRect(x: 11.6, y: 9.0, width: 2.6, height: 4.4), cornerRadius: 0.9)
                ctx.stroke(band, with: .color(ink), style: strokeStyle)
                ctx.stroke(leftCup, with: .color(ink), style: strokeStyle)
                ctx.stroke(rightCup, with: .color(ink), style: strokeStyle)

            case .gamepad:
                let sx = size.width / 16.0
                let sy = size.height / 16.0
                ctx.scaleBy(x: sx, y: sy)
                var pad = Path()
                pad.move(to: CGPoint(x: 3.4, y: 4.2))
                pad.addLine(to: CGPoint(x: 12.6, y: 4.2))
                pad.addQuadCurve(to: CGPoint(x: 14.6, y: 7.0), control: CGPoint(x: 14.8, y: 4.4))
                pad.addLine(to: CGPoint(x: 13.8, y: 11.2))
                pad.addQuadCurve(to: CGPoint(x: 11.0, y: 11.8), control: CGPoint(x: 12.8, y: 12.8))
                pad.addLine(to: CGPoint(x: 9.8, y: 10.2))
                pad.addLine(to: CGPoint(x: 6.2, y: 10.2))
                pad.addLine(to: CGPoint(x: 5.0, y: 11.8))
                pad.addQuadCurve(to: CGPoint(x: 2.2, y: 11.2), control: CGPoint(x: 3.2, y: 12.8))
                pad.addLine(to: CGPoint(x: 1.4, y: 7.0))
                pad.addQuadCurve(to: CGPoint(x: 3.4, y: 4.2), control: CGPoint(x: 1.2, y: 4.4))
                pad.closeSubpath()
                var dpad = Path()
                dpad.move(to: CGPoint(x: 4.6, y: 7.2)); dpad.addLine(to: CGPoint(x: 6.6, y: 7.2))
                dpad.move(to: CGPoint(x: 5.6, y: 6.2)); dpad.addLine(to: CGPoint(x: 5.6, y: 8.2))
                ctx.stroke(pad, with: .color(ink), style: strokeStyle)
                ctx.stroke(dpad, with: .color(ink), style: strokeStyle)

            case .laptop:
                let sx = size.width / 16.0
                let sy = size.height / 16.0
                ctx.scaleBy(x: sx, y: sy)
                let screen = Path(roundedRect: CGRect(x: 2.8, y: 3.4, width: 10.4, height: 7.2), cornerRadius: 1.2)
                var base = Path()
                base.move(to: CGPoint(x: 1.4, y: 12.4))
                base.addLine(to: CGPoint(x: 14.6, y: 12.4))
                ctx.stroke(screen, with: .color(ink), style: strokeStyle)
                ctx.stroke(base, with: .color(ink), style: strokeStyle)

            case .generic:
                let sx = size.width / 16.0
                let sy = size.height / 16.0
                ctx.scaleBy(x: sx, y: sy)
                let shell = Path(roundedRect: CGRect(x: 1.4, y: 3.8, width: 11.0, height: 8.4), cornerRadius: 1.4)
                let nub = Path(roundedRect: CGRect(x: 13.6, y: 6.2, width: 1.1, height: 3.6), cornerRadius: 0.4)
                ctx.stroke(shell, with: .color(ink), style: strokeStyle)
                ctx.fill(nub, with: .color(ink))
            }
        }
        .frame(width: boxSize.width, height: boxSize.height)
    }
}

/// Interactive AppKit container view enabling zero-latency hover, left-click, right-click menu,
/// and horizontal drag-to-reposition without activating the app or stealing focus.
private final class StripInteractionView: NSView {
    private let dragThreshold: CGFloat = 4.0
    private var trackingAreaRef: NSTrackingArea?
    private var isDragging = false
    private var dragMoved = false
    private var dragStartMouseX: CGFloat = 0
    private var dragStartPanelX: CGFloat = 0

    var onHoverChanged: ((Bool) -> Void)?
    var onLeftClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onDragToX: ((CGFloat) -> Void)?
    var onDragCommitted: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.pointingHand.set()
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onRightClick?(event)
            return
        }
        guard let win = window else { return }
        isDragging = true
        dragMoved = false
        dragStartMouseX = NSEvent.mouseLocation.x
        dragStartPanelX = win.frame.minX
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let dx = NSEvent.mouseLocation.x - dragStartMouseX
        if !dragMoved && abs(dx) >= dragThreshold {
            dragMoved = true
            NSCursor.closedHand.set()
        }
        if dragMoved {
            onDragToX?(dragStartPanelX + dx)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        NSCursor.pointingHand.set()
        if dragMoved {
            dragMoved = false
            onDragCommitted?()
        } else {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }
}

/// Manages the native macOS glanceable floating inline battery percentage strip (`NSPanel`).
/// Docks cleanly below the macOS menu bar, stays non-focus-stealing, supports horizontal drag
/// repositioning with persisted right-edge offset, fullscreen auto-hide, and click-to-flyout/dashboard.
@MainActor
final class InlineBatteryStripController: NSObject {
    private static let horizontalEdgeMargin: CGFloat = 10
    private static let topBelowMenuBarGap: CGFloat = 4

    private let onStripClicked: (NSView) -> Void
    private let onOpenDashboard: () -> Void
    private let onRefresh: () -> Void
    private let onResetPosition: () -> Void
    private let onOpenSettings: () -> Void
    private let onHideStrip: () -> Void
    private let onRightOffsetCommitted: (Double) -> Void

    private var panel: NSPanel?
    private var interactionView: StripInteractionView?
    private var hostingView: NSHostingView<InlineBatteryStripContentView>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    private var isEnabled = false
    private var autoHideInFullscreen = true
    private var persistedRightOffset: CGFloat?
    private var isLightMenuBar = false
    private var isHovered = false
    private var isHiddenByFullscreen = false
    private var fullscreenEvalQueued = false
    private var lastItems: [InlineStripChipItem] = []
    private var lastTotalActiveCount = 0
    private var lastRenderSignature = ""

    var anchorView: NSView? { interactionView }

    init(
        onStripClicked: @escaping (NSView) -> Void,
        onOpenDashboard: @escaping () -> Void,
        onRefresh: @escaping () -> Void,
        onResetPosition: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onHideStrip: @escaping () -> Void,
        onRightOffsetCommitted: @escaping (Double) -> Void
    ) {
        self.onStripClicked = onStripClicked
        self.onOpenDashboard = onOpenDashboard
        self.onRefresh = onRefresh
        self.onResetPosition = onResetPosition
        self.onOpenSettings = onOpenSettings
        self.onHideStrip = onHideStrip
        self.onRightOffsetCommitted = onRightOffsetCommitted
        super.init()
    }

    func update(
        settings: AppSettings,
        devices: [DeviceInfo],
        isLightMenuBar: Bool,
        forceRebuild: Bool = false
    ) {
        self.isEnabled = settings.inlineBatteryStripEnabled
        self.autoHideInFullscreen = settings.inlineStripAutoHideInFullscreen
        self.persistedRightOffset = settings.inlineStripRightOffsetDip.map { CGFloat($0) }
        self.isLightMenuBar = isLightMenuBar

        guard isEnabled else {
            hideAndTeardown()
            return
        }

        ensurePanelCreated()

        let built = InlineBatteryStripContentView.buildItems(
            from: devices,
            lowThreshold: settings.gentleThresholdPercent,
            criticalThreshold: settings.criticalThresholdPercent,
            excludeMacBattery: settings.excludeMacBatteryFromTrayIcon
        )

        let sig = computeSignature(items: built.items, total: built.totalActiveCount, light: isLightMenuBar, hovered: isHovered)
        if forceRebuild || sig != lastRenderSignature {
            lastRenderSignature = sig
            lastItems = built.items
            lastTotalActiveCount = built.totalActiveCount
            refreshHostingView()
        }

        evaluateFullscreenAndPosition()
    }

    func refreshFullscreenState() {
        guard isEnabled, (autoHideInFullscreen || isHiddenByFullscreen) else { return }
        evaluateFullscreenAndPosition()
    }

    private func scheduleFullscreenEvaluation() {
        guard isEnabled, (autoHideInFullscreen || isHiddenByFullscreen), !fullscreenEvalQueued else { return }
        fullscreenEvalQueued = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.fullscreenEvalQueued = false
            guard self.isEnabled else { return }
            self.evaluateFullscreenAndPosition()
        }
    }

    func close() {
        hideAndTeardown()
    }

    private func ensurePanelCreated() {
        guard panel == nil else { return }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: InlineBatteryStripContentView.stripHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = false

        let container = StripInteractionView(frame: NSRect(x: 0, y: 0, width: 120, height: InlineBatteryStripContentView.stripHeight))
        container.autoresizingMask = [.width, .height]

        let initialView = InlineBatteryStripContentView(
            items: [],
            totalActiveCount: 0,
            isLightMenuBar: isLightMenuBar,
            isHovered: false
        )
        let host = NSHostingView(rootView: initialView)
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)

        container.onHoverChanged = { [weak self] hovering in
            guard let self, self.isHovered != hovering else { return }
            self.isHovered = hovering
            self.lastRenderSignature = self.computeSignature(
                items: self.lastItems,
                total: self.lastTotalActiveCount,
                light: self.isLightMenuBar,
                hovered: hovering
            )
            self.refreshHostingView()
        }
        container.onLeftClick = { [weak self] in
            guard let self, let view = self.interactionView else { return }
            self.onStripClicked(view)
        }
        container.onRightClick = { [weak self] event in
            self?.showContextMenu(event: event)
        }
        container.onDragToX = { [weak self] proposedX in
            self?.applyDraggedX(proposedX)
        }
        container.onDragCommitted = { [weak self] in
            self?.commitCurrentRightOffset()
        }

        p.contentView = container
        self.panel = p
        self.interactionView = container
        self.hostingView = host

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleFullscreenEvaluation() }
        })
        workspaceObservers.append(wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleFullscreenEvaluation() }
        })
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluateFullscreenAndPosition() }
        }
    }

    private func hideAndTeardown() {
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        interactionView = nil
        hostingView = nil
        lastRenderSignature = ""
        isHovered = false
        isHiddenByFullscreen = false
        fullscreenEvalQueued = false
    }

    private func refreshHostingView() {
        guard let host = hostingView, let panel else { return }
        host.rootView = InlineBatteryStripContentView(
            items: lastItems,
            totalActiveCount: lastTotalActiveCount,
            isLightMenuBar: isLightMenuBar,
            isHovered: isHovered
        )
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let width = max(56, ceil(fitting.width))
        let height = InlineBatteryStripContentView.stripHeight
        if abs(panel.frame.width - width) > 0.5 || abs(panel.frame.height - height) > 0.5 {
            repositionPanel(width: width, height: height)
        }
    }

    private func evaluateFullscreenAndPosition() {
        guard let panel else { return }
        let shouldHide = autoHideInFullscreen
            && (UserNotificationStateService.isFrontmostAppFullscreen() || UserNotificationStateService.isScreenLockedOrOffConsole())
        isHiddenByFullscreen = shouldHide
        if shouldHide {
            if panel.isVisible {
                panel.orderOut(nil)
            }
            return
        }
        repositionPanel(width: panel.frame.width, height: InlineBatteryStripContentView.stripHeight)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func activeScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func repositionPanel(width: CGFloat, height: CGFloat) {
        guard let panel, let screen = activeScreen() else { return }
        let vf = screen.visibleFrame
        let minX = vf.minX + Self.horizontalEdgeMargin
        let maxX = max(minX, vf.maxX - width - Self.horizontalEdgeMargin)
        let defaultRightAnchor = maxX
        let targetX: CGFloat
        if let rightOffset = persistedRightOffset {
            targetX = min(max(defaultRightAnchor - rightOffset, minX), maxX)
        } else {
            targetX = defaultRightAnchor
        }
        let targetY = vf.maxY - height - Self.topBelowMenuBarGap
        let targetFrame = NSRect(x: targetX.rounded(), y: targetY.rounded(), width: width, height: height)
        if abs(panel.frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(panel.frame.origin.y - targetFrame.origin.y) > 0.5
            || abs(panel.frame.width - targetFrame.width) > 0.5
            || abs(panel.frame.height - targetFrame.height) > 0.5 {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func applyDraggedX(_ proposedX: CGFloat) {
        guard let panel, let screen = activeScreen() else { return }
        let vf = screen.visibleFrame
        let minX = vf.minX + Self.horizontalEdgeMargin
        let maxX = max(minX, vf.maxX - panel.frame.width - Self.horizontalEdgeMargin)
        let clampedX = min(max(proposedX, minX), maxX)
        var f = panel.frame
        f.origin.x = clampedX.rounded()
        f.origin.y = (vf.maxY - f.height - Self.topBelowMenuBarGap).rounded()
        panel.setFrame(f, display: true)
    }

    private func commitCurrentRightOffset() {
        guard let panel, let screen = activeScreen() else { return }
        let vf = screen.visibleFrame
        let defaultRightAnchor = vf.maxX - panel.frame.width - Self.horizontalEdgeMargin
        let offset = max(0, (defaultRightAnchor - panel.frame.minX).rounded())
        persistedRightOffset = offset
        onRightOffsetCommitted(Double(offset))
    }

    private func showContextMenu(event: NSEvent) {
        guard let view = interactionView else { return }
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open Dashboard", action: #selector(menuOpenDashboard), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "Reset Strip Position", action: #selector(menuResetPosition), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let hideItem = NSMenuItem(title: "Hide Inline Strip", action: #selector(menuHideStrip), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func menuOpenDashboard() { onOpenDashboard() }
    @objc private func menuRefresh() { onRefresh() }
    @objc private func menuResetPosition() {
        persistedRightOffset = nil
        onResetPosition()
    }
    @objc private func menuOpenSettings() { onOpenSettings() }
    @objc private func menuHideStrip() { onHideStrip() }

    private func computeSignature(
        items: [InlineStripChipItem],
        total: Int,
        light: Bool,
        hovered: Bool
    ) -> String {
        var parts = [light ? "L" : "D", hovered ? "H" : "N", "\(total)"]
        for item in items {
            parts.append("\(item.id):\(item.category.rawValue):\(item.percent):\(item.isCharging ? "C" : "D"):\(item.tone)")
        }
        return parts.joined(separator: "|")
    }
}
