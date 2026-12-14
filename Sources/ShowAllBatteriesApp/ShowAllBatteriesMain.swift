import AppKit
import Foundation
import ShowAllBatteriesCore
import SwiftUI

private struct LaunchOptions {
    var startMinimized = false
    var runDiagnostics = false
    var runAlertSelfTests = false
    var themeOverride: ThemeMode?
    var instanceKey: String?
    var exitAfterMs: Int?
    var captureDir: String?
    var showHelp = false

    static func parse(_ args: [String]) -> LaunchOptions {
        var opts = LaunchOptions()
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg.lowercased() {
            case "--startup", "--minimized":
                opts.startMinimized = true
            case "--diag":
                opts.runDiagnostics = true
            case "--test-alerts":
                opts.runAlertSelfTests = true
            case "--theme":
                if i + 1 < args.count {
                    i += 1
                    opts.themeOverride = ThemeMode.parse(args[i])
                }
            case "--instance-key":
                if i + 1 < args.count {
                    i += 1
                    opts.instanceKey = args[i]
                }
            case "--exit-after-ms":
                if i + 1 < args.count, let ms = Int(args[i + 1]), ms > 0 {
                    i += 1
                    opts.exitAfterMs = ms
                }
            case "--capture":
                if i + 1 < args.count {
                    i += 1
                    opts.captureDir = args[i]
                }
            case "--help", "-h":
                opts.showHelp = true
            default:
                break
            }
            i += 1
        }
        return opts
    }
}

@main
enum ShowAllBatteriesMain {
    @MainActor
    static func main() {
        let options = LaunchOptions.parse(Array(CommandLine.arguments.dropFirst()))

        if options.showHelp {
            print("""
            Show All Batteries for macOS (v2.0.0)

            Options:
              --startup, --minimized      Launch silently into the menu bar
              --diag                      Run hardware & Apple BLE beacon diagnostics (writes diag_output.txt)
              --test-alerts               Run built-in alert, BLE, identity & grading self-tests (writes alert_test_output.txt)
              --theme <System|Light|Dark> Override visual theme mode
              --instance-key <suffix>     Use a separate single-instance lock scope
              --exit-after-ms <ms>        Automatically exit after the given duration (testing)
              --capture <dir>             Render visual verification PNG screenshots to <dir> and exit
            """)
            exit(0)
        }

        if options.runAlertSelfTests {
            let result = AlertSelfTestRunner.run()
            print(result.report)
            if let url = result.writtenURL {
                print("Wrote: \(url.path)")
            }
            exit(result.allPassed ? 0 : 1)
        }

        if options.runDiagnostics {
            final class DiagFlag: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func markDone() { lock.withLock { done = true } }
                var isDone: Bool { lock.withLock { done } }
            }
            let flag = DiagFlag()
            Task.detached {
                let res = await DiagnosticsRunner.run()
                print(res.report)
                if let url = res.writtenURL {
                    print("Wrote: \(url.path)")
                }
                flag.markDone()
            }
            while !flag.isDone {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
            exit(0)
        }

        let app = NSApplication.shared

        if let captureDir = options.captureDir {
            app.setActivationPolicy(.accessory)
            let code = ScreenshotCaptureRunner.run(outputDirectory: captureDir, themeMode: options.themeOverride ?? .dark)
            exit(code)
        }

        let instanceLock = SingleInstanceLock(instanceKey: options.instanceKey)
        if !instanceLock.tryAcquire() {
            instanceLock.notifyExistingInstance()
            exit(0)
        }

        let delegate = AppDelegate(options: options, instanceLock: instanceLock)
        app.delegate = delegate
        app.run()
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let options: LaunchOptions
    private let instanceLock: SingleInstanceLock
    private let store: AppStore
    private let trayRenderer = TrayIconRenderer()
    private lazy var noticeManager = LowBatteryNoticeManager { [weak self] device in
        self?.inspectDevice(device)
    }
    private lazy var inlineStripController = InlineBatteryStripController(
        onStripClicked: { [weak self] anchorView in
            self?.handleInlineStripClicked(anchorView: anchorView)
        },
        onOpenDashboard: { [weak self] in
            self?.store.navigateBackToDashboard()
            self?.showMainWindow()
        },
        onRefresh: { [weak self] in
            self?.store.refreshNow(forceProfiler: true)
        },
        onResetPosition: { [weak self] in
            self?.store.updateSettings(statusMessage: "Inline strip position reset") {
                $0.inlineStripRightOffsetDip = nil
            }
        },
        onOpenSettings: { [weak self] in
            self?.menuOpenSettings()
        },
        onHideStrip: { [weak self] in
            self?.store.updateSettings(statusMessage: "Inline strip hidden") {
                $0.inlineBatteryStripEnabled = false
            }
        },
        onRightOffsetCommitted: { [weak self] offset in
            self?.store.updateSettings(statusMessage: "Inline strip position saved") {
                $0.inlineStripRightOffsetDip = offset
            }
        }
    )

    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var statusBarAppearanceObservation: NSKeyValueObservation?
    private var appearanceDebounceWorkItem: DispatchWorkItem?
    private var lastTrayState: TrayIconState?
    private var lastTrayTooltip: String?
    private var lastMenuBarIsLight: Bool?
    private var systemThemeObserver: NSObjectProtocol?
    private var screenLockObservers: [NSObjectProtocol] = []
    private var workspacePowerObservers: [NSObjectProtocol] = []
    private var isScreenSleeping = false
    private var isScreenLocked = false
    private var popover: NSPopover?
    private var isQuitting = false
    private var lastPopoverCloseTime: Date = .distantPast

    init(options: LaunchOptions, instanceLock: SingleInstanceLock) {
        self.options = options
        self.instanceLock = instanceLock
        self.store = AppStore(themeOverride: options.themeOverride)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        applyThemeAppearance(store.settings.resolvedThemeMode)

        store.onThemeChanged = { [weak self] mode in
            self?.applyThemeAppearance(mode)
        }
        store.onTrayNeedsUpdate = { [weak self] in
            self?.updateStatusItem()
        }
        store.onInlineStripNeedsUpdate = { [weak self] in
            self?.updateInlineStrip()
        }
        store.onAlertsGenerated = { [weak self] alerts in
            guard let self else { return }
            self.noticeManager.show(alerts: alerts, playCriticalSound: self.store.settings.playCriticalAlertSound)
        }
        store.onPollFinished = { [weak self] devices in
            guard let self else { return }
            self.noticeManager.dismissStaleNotices(
                currentDevices: devices,
                gentleThreshold: self.store.settings.gentleThresholdPercent
            )
            self.inlineStripController.refreshFullscreenState()
        }

        setupStatusItem()
        noticeManager.registerAndRequestAuthorization()
        updateInlineStrip()
        setupPowerAndLockObservers()

        instanceLock.observeActivationRequests { [weak self] in
            Task { @MainActor in
                self?.showMainWindow()
            }
        }

        if options.startMinimized {
            NSApp.setActivationPolicy(.accessory)
            store.updateActivityState(windowVisible: false, windowMinimized: false, appActive: false)
            store.startMonitoring(startInForeground: false)
        } else {
            NSApp.setActivationPolicy(.regular)
            showMainWindow()
            store.startMonitoring(startInForeground: true)
        }

        if let exitMs = options.exitAfterMs {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(exitMs)) { [weak self] in
                self?.forceQuit()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        appearanceDebounceWorkItem?.cancel()
        appearanceDebounceWorkItem = nil
        statusBarAppearanceObservation?.invalidate()
        statusBarAppearanceObservation = nil
        if let obs = systemThemeObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            systemThemeObserver = nil
        }
        for obs in screenLockObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        screenLockObservers.removeAll()
        for obs in workspacePowerObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspacePowerObservers.removeAll()
        inlineStripController.close()
        noticeManager.closeAll()
        store.stopMonitoring()
        instanceLock.release()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store.updateActivityState(appActive: true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        store.updateActivityState(appActive: false)
    }

    private func setupPowerAndLockObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        workspacePowerObservers.append(wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isScreenSleeping = true
                self.store.updateActivityState(paused: true)
            }
        })
        workspacePowerObservers.append(wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isScreenSleeping = false
                self.store.updateActivityState(paused: self.isScreenSleeping || self.isScreenLocked)
            }
        })
        workspacePowerObservers.append(wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isScreenSleeping = false
                self.store.updateActivityState(paused: self.isScreenLocked)
            }
        })

        let distCenter = DistributedNotificationCenter.default()
        screenLockObservers.append(distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isScreenLocked = true
                self.store.updateActivityState(paused: true)
            }
        })
        screenLockObservers.append(distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isScreenLocked = false
                self.store.updateActivityState(paused: self.isScreenSleeping || self.isScreenLocked)
            }
        })
    }

    // MARK: - Appearance

    private func applyThemeAppearance(_ mode: ThemeMode) {
        let appearance: NSAppearance? = switch mode {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        // Apply per-window so NSStatusBarButton.effectiveAppearance continues tracking the real
        // macOS menu bar surface (light vs dark wallpaper/theme) independently of the app theme.
        NSApp.appearance = nil
        mainWindow?.appearance = appearance
        popover?.appearance = appearance
        noticeManager.applyAppearance(appearance)
        updateStatusItem()
    }

    private func isMenuBarLight() -> Bool {
        if let button = statusItem?.button {
            return button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua
        }
        let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle")
        return style?.caseInsensitiveCompare("Dark") != .orderedSame
    }

    // MARK: - Main Dashboard Window

    private func ensureMainWindow() -> NSWindow {
        if let existing = mainWindow { return existing }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1220, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Show All Batteries"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 680, height: 480)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.delegate = self

        let rootView = MainWindowView(store: store, reserveTrafficLightsSpace: true)
        window.contentViewController = NSHostingController(rootView: rootView)
        window.center()

        // Position standard traffic light buttons vertically centered in the 44pt titlebar
        repositionTrafficLights(window)

        self.mainWindow = window
        return window
    }

    private func repositionTrafficLights(_ window: NSWindow) {
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, t) in types.enumerated() {
            guard let btn = window.standardWindowButton(t), let superview = btn.superview else { continue }
            // Keep default macOS vertical alignment inside NSTitlebarView, nudged slightly into the 44pt bar
            let targetCenterY = superview.bounds.height - 22.0
            let originY = max(2.0, min(superview.bounds.height - btn.frame.height - 2.0, targetCenterY - btn.frame.height / 2.0))
            btn.setFrameOrigin(NSPoint(x: 14 + CGFloat(i) * 20, y: originY))
        }
    }

    @objc private func showMainWindow() {
        closePopover()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        let win = ensureMainWindow()
        applyThemeAppearance(store.settings.resolvedThemeMode)
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        store.updateActivityState(
            windowVisible: true,
            windowMinimized: false,
            windowOccluded: false,
            appActive: true,
            refreshIfForeground: true
        )
    }

    private func inspectDevice(_ device: DeviceInfo) {
        closePopover()
        store.openDeviceDetail(device, disablePreviewIfLive: true)
        showMainWindow()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isQuitting { return true }
        // Hide cleanly to menu bar instead of terminating
        sender.orderOut(nil)
        store.updateActivityState(windowVisible: false, windowMinimized: false, windowOccluded: false)
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    func windowDidMiniaturize(_ notification: Notification) {
        store.updateActivityState(windowVisible: true, windowMinimized: true)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        let occluded = (notification.object as? NSWindow).map { !$0.occlusionState.contains(.visible) } ?? false
        store.updateActivityState(windowVisible: true, windowMinimized: false, windowOccluded: occluded, refreshIfForeground: !occluded)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === mainWindow else { return }
        let occluded = !win.occlusionState.contains(.visible)
        store.updateActivityState(windowOccluded: occluded)
    }

    func windowDidResize(_ notification: Notification) {
        if let win = notification.object as? NSWindow {
            repositionTrafficLights(win)
        }
    }

    // MARK: - Menu Bar Status Item & Popover Flyout

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusBarAppearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    self?.scheduleStatusItemAppearanceRefresh()
                }
            }
        }
        systemThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleStatusItemAppearanceRefresh()
            }
        }
        self.statusItem = item
        updateStatusItem()
    }

    /// Debounces `effectiveAppearance` KVO notifications so transient appearance swaps during
    /// AppKit's multi-display `NSStatusItem` replicant snapshot redraws never trigger a CPU spin loop.
    private func scheduleStatusItemAppearanceRefresh() {
        appearanceDebounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isQuitting else { return }
                let currentIsLight = self.isMenuBarLight()
                if currentIsLight != self.lastMenuBarIsLight {
                    self.updateStatusItem()
                }
            }
        }
        appearanceDebounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: item)
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let isLight = isMenuBarLight()
        let lightChanged = lastMenuBarIsLight != isLight
        lastMenuBarIsLight = isLight
        let state = store.currentTrayIconState(isLightMenuBar: isLight)
        let newImage = trayRenderer.icon(for: state)
        if state != lastTrayState || button.image !== newImage {
            // Resetting image before reassigning forces AppKit to refresh multi-display
            // status-item replicants immediately when switching icon styles.
            button.image = nil
            button.image = newImage
            button.needsDisplay = true
            lastTrayState = state
        }
        let newTooltip = store.currentTrayTooltip()
        if newTooltip != lastTrayTooltip {
            button.toolTip = newTooltip
            lastTrayTooltip = newTooltip
        }
        if lightChanged {
            updateInlineStrip(forceRebuild: true)
        }
    }

    private func updateInlineStrip(forceRebuild: Bool = false) {
        inlineStripController.update(
            settings: store.settings,
            devices: store.liveDevices,
            isLightMenuBar: isMenuBarLight(),
            forceRebuild: forceRebuild
        )
    }

    private func handleInlineStripClicked(anchorView: NSView) {
        if store.settings.inlineStripClickAction.caseInsensitiveCompare(AppSettings.stripClickOpenDashboard) == .orderedSame {
            showMainWindow()
        } else {
            togglePopover(relativeTo: anchorView)
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || (event.modifierFlags.contains(.control) && event.type == .leftMouseUp) {
            closePopover()
            showStatusContextMenu(from: sender)
        } else if event.clickCount >= 2 {
            closePopover()
            showMainWindow()
        } else {
            togglePopover()
        }
    }

    private func togglePopover(relativeTo anchorView: NSView? = nil) {
        if let pop = popover, pop.isShown {
            closePopover()
            return
        }
        if Date().timeIntervalSince(lastPopoverCloseTime) < 0.22 {
            return
        }
        guard let targetView = anchorView ?? statusItem?.button else { return }

        let pop = popover ?? makePopover()
        applyThemeAppearance(store.settings.resolvedThemeMode)
        pop.show(relativeTo: targetView.bounds, of: targetView, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
        store.updateActivityState(popoverOpen: true, refreshIfForeground: true)
    }

    private func makePopover() -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let view = TrayFlyoutView(
            store: store,
            onSelectDevice: { [weak self] dev in
                self?.inspectDevice(dev)
            },
            onOpenDashboard: { [weak self] in
                self?.store.navigateBackToDashboard()
                self?.showMainWindow()
            },
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.store.route = .settings
                self?.showMainWindow()
            }
        )
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        pop.contentViewController = host
        self.popover = pop
        return pop
    }

    private func closePopover() {
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        lastPopoverCloseTime = Date()
        store.updateActivityState(popoverOpen: false)
    }

    private func showStatusContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let showItem = NSMenuItem(title: "Show Devices", action: #selector(showMainWindow), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let lowToggle = NSMenuItem(title: "Low Battery Notices", action: #selector(toggleLowBatteryNotices), keyEquivalent: "")
        lowToggle.target = self
        lowToggle.state = store.settings.lowBatteryNoticesEnabled ? .on : .off
        menu.addItem(lowToggle)

        let fullToggle = NSMenuItem(title: "Full Charge Notices", action: #selector(toggleFullChargeNotices), keyEquivalent: "")
        fullToggle.target = self
        fullToggle.state = store.settings.fullChargeNoticesEnabled ? .on : .off
        menu.addItem(fullToggle)

        let stripToggle = NSMenuItem(title: "Inline Battery Strip", action: #selector(toggleInlineBatteryStrip), keyEquivalent: "")
        stripToggle.target = self
        stripToggle.state = store.settings.inlineBatteryStripEnabled ? .on : .off
        menu.addItem(stripToggle)

        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Show All Batteries", action: #selector(forceQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    // MARK: - Main macOS Menu & Shortcuts

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Show All Batteries")
        appMenu.addItem(withTitle: "About Show All Batteries", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: "Settings...", action: #selector(menuOpenSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Show All Batteries", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Show All Batteries", action: #selector(forceQuit), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // View Menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let refresh = NSMenuItem(title: "Refresh Devices", action: #selector(menuRefresh), keyEquivalent: "r")
        refresh.target = self
        viewMenu.addItem(refresh)

        let back = NSMenuItem(title: "Back to All Devices", action: #selector(menuBack), keyEquivalent: "[")
        back.target = self
        viewMenu.addItem(back)

        let preview = NSMenuItem(title: "Toggle Preview States", action: #selector(menuTogglePreview), keyEquivalent: "p")
        preview.target = self
        viewMenu.addItem(preview)

        let sidebar = NSMenuItem(title: "Toggle Sidebar", action: #selector(menuToggleSidebar), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .shift]
        sidebar.target = self
        viewMenu.addItem(sidebar)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window Menu
        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Close to Menu Bar", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = winMenu
    }

    @objc private func menuRefresh() {
        store.refreshNow(forceProfiler: true)
    }

    @objc private func menuBack() {
        store.navigateBackToDashboard()
    }

    @objc private func menuTogglePreview() {
        store.togglePreviewMode()
    }

    @objc private func menuToggleSidebar() {
        store.isSidebarCollapsed.toggle()
    }

    @objc private func menuOpenSettings() {
        closePopover()
        store.route = .settings
        showMainWindow()
    }

    @objc private func toggleLowBatteryNotices() {
        store.updateSettings(statusMessage: "Low battery alerts updated") {
            $0.lowBatteryNoticesEnabled.toggle()
        }
    }

    @objc private func toggleFullChargeNotices() {
        store.updateSettings(statusMessage: "Full charge alerts updated") {
            $0.fullChargeNoticesEnabled.toggle()
        }
    }

    @objc private func toggleInlineBatteryStrip() {
        store.updateSettings(statusMessage: "Inline battery strip updated") {
            $0.inlineBatteryStripEnabled.toggle()
        }
    }

    @objc private func forceQuit() {
        isQuitting = true
        inlineStripController.close()
        noticeManager.closeAll()
        store.stopMonitoring()
        NSApp.terminate(nil)
    }
}
