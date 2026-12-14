import AppKit
import Foundation
import ShowAllBatteriesCore
import SwiftUI

/// Automated visual capture runner invoked via `--capture <outDir>`.
/// Renders high-DPI PNG screenshots of all primary screens, modes, flyout, and floating notices.
@MainActor
enum ScreenshotCaptureRunner {
    static func run(outputDirectory: String, themeMode: ThemeMode) -> Int32 {
        let outURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        AppPaths.ensureDirectoryExists(outURL)

        let store = AppStore(themeOverride: themeMode)
        store.hasCompletedInitialPoll = true
        store.lastUpdated = Date()

        let scheme: ColorScheme = (themeMode == .light) ? .light : .dark
        let windowSize = CGSize(width: 1220, height: 840)

        var savedCount = 0

        func save<V: View>(_ name: String, size: CGSize, colorScheme: ColorScheme = scheme, @ViewBuilder _ makeView: () -> V) {
            let root = makeView()
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, colorScheme)

            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()

            // Render at 2x Retina into an offscreen bitmap context
            let scale: CGFloat = 2.0
            let pxW = Int(size.width * scale)
            let pxH = Int(size.height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return }
            rep.size = size

            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                let target = outURL.appendingPathComponent("\(name).png")
                try? png.write(to: target)
                savedCount += 1
            }
        }

        // 1. Live sleeping USB dongles view (MX Master 4 on Bolt + Keychron K1 Max on Link)
        store.isPreviewMode = false
        store.liveDevices = [
            DeviceInfo(
                id: "logi:logiBolt:b042:66527c74",
                name: "MX Master 4",
                brand: "Logitech",
                category: .mouse,
                state: .inactive,
                connectionType: .logiBolt,
                connectionLabel: "Logi Bolt Receiver",
                iconKey: "mx_master_4",
                hardwareModelCode: "PID B042",
                statusDetail: "Paired to Logi Bolt Receiver — wake device to read live battery",
                sortPriority: 11
            ),
            DeviceInfo(
                id: "keychron:0a10:keychron_k1_max",
                name: "Keychron K1 Max",
                brand: "Keychron",
                category: .keyboard,
                state: .inactive,
                connectionType: .keychronUltraLink,
                connectionLabel: "Keychron Link Receiver",
                iconKey: "keychron_k_series",
                colorName: "ANSI RGB",
                hardwareModelCode: "PID 0A10",
                statusDetail: "Paired to Keychron Link (fw d.3.0) — tap a key to wake (stock QMK omits battery % over 2.4 GHz)",
                sortPriority: 30
            )
        ]
        store.route = .dashboard
        save("live_view", size: windowSize) {
            MainWindowView(store: store, reserveTrafficLightsSpace: false)
        }

        // 2. Preview states (Dark & Light, showing Recently Inactive section)
        store.isPreviewMode = true
        store.settings.showRecentlyInactiveDevices = true
        store.previewDevices = PreviewDevices.makeAll()
        store.route = .dashboard
        save("preview_states", size: CGSize(width: 1220, height: 920), colorScheme: .dark) {
            MainWindowView(store: store, reserveTrafficLightsSpace: false)
        }
        save("preview_states_light", size: CGSize(width: 1220, height: 920), colorScheme: .light) {
            MainWindowView(store: store, reserveTrafficLightsSpace: false)
        }

        // 3. Detail views across health tiers & AirPods Pro 3 L/R/Case
        let preview = store.previewDevices
        if let mx4 = preview.first(where: { $0.id == "preview:mx4" }) {
            store.openDeviceDetail(mx4)
            save("detail_good", size: CGSize(width: 1220, height: 1120), colorScheme: .dark) {
                MainWindowView(store: store, reserveTrafficLightsSpace: false)
            }
        }
        if let app3 = preview.first(where: { $0.id == "preview:app3" }) {
            store.openDeviceDetail(app3)
            save("detail_airpods_pro_3", size: CGSize(width: 1220, height: 1120), colorScheme: .dark) {
                MainWindowView(store: store, reserveTrafficLightsSpace: false)
            }
        }
        if let mx3 = preview.first(where: { $0.id == "preview:mx3" }) {
            store.openDeviceDetail(mx3)
            save("detail_fair", size: CGSize(width: 1220, height: 1020), colorScheme: .light) {
                MainWindowView(store: store, reserveTrafficLightsSpace: false)
            }
        }

        // 4. Settings view (with 4-card tray icon style picker & Inline Battery Strip card)
        store.settings.inlineBatteryStripEnabled = true
        store.route = .settings
        save("settings_view", size: CGSize(width: 1220, height: 1540), colorScheme: .dark) {
            MainWindowView(store: store, reserveTrafficLightsSpace: false)
        }

        // 4b. Rendered 64x64 @2x menu bar tray icon style samples
        let trayRenderer = TrayIconRenderer()
        let traySamples: [(String, TrayIconStyleKind, Int, TrayAlertTier, Bool, Bool)] = [
            ("tray_retro_dark", .retroCells, 75, .normal, false, false),
            ("tray_retro_light", .retroCells, 75, .normal, false, true),
            ("tray_retro_low", .retroCells, 15, .low, false, false),
            ("tray_spectrum_dark", .fluentSpectrum, 75, .normal, false, false),
            ("tray_spectrum_charging", .fluentSpectrum, 75, .normal, true, false),
            ("tray_spectrum_critical_light", .fluentSpectrum, 8, .critical, false, true),
            ("tray_monochrome_dark", .monochromeCells, 75, .normal, false, false),
            ("tray_monochrome_light", .monochromeCells, 75, .normal, false, true),
            ("tray_monochrome_charging_dark", .monochromeCells, 75, .normal, true, false),
            ("tray_monochrome_charging_light", .monochromeCells, 75, .normal, true, true),
            ("tray_retro_charging_dark", .retroCells, 75, .normal, true, false),
            ("tray_classic_dark", .classicRainbow, 75, .normal, false, false)
        ]
        for (name, style, pct, tier, chg, lightBar) in traySamples {
            let rep = trayRenderer.renderPreviewBitmapRep(
                style: style,
                fillPercent: pct,
                tier: tier,
                anyCharging: chg,
                isLightMenuBar: lightBar,
                pixelDim: 64
            )
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: outURL.appendingPathComponent("\(name).png"))
                savedCount += 1
            }
        }

        // 4c. Glanceable Inline Battery Strip renders (Dark & Light)
        let stripBuilt = InlineBatteryStripContentView.buildItems(
            from: preview,
            lowThreshold: store.settings.gentleThresholdPercent,
            criticalThreshold: store.settings.criticalThresholdPercent,
            excludeMacBattery: false
        )
        save("inline_strip_dark", size: CGSize(width: 440, height: 46), colorScheme: .dark) {
            ZStack {
                Color(hex: 0x14171F)
                InlineBatteryStripContentView(
                    items: stripBuilt.items,
                    totalActiveCount: stripBuilt.totalActiveCount,
                    isLightMenuBar: false,
                    isHovered: false
                )
            }
        }
        save("inline_strip_light", size: CGSize(width: 440, height: 46), colorScheme: .light) {
            ZStack {
                Color(hex: 0xE6ECF5)
                InlineBatteryStripContentView(
                    items: stripBuilt.items,
                    totalActiveCount: stripBuilt.totalActiveCount,
                    isLightMenuBar: true,
                    isHovered: false
                )
            }
        }

        // 5. Menu bar tray flyout
        store.route = .dashboard
        save("tray_flyout", size: CGSize(width: 360, height: 420), colorScheme: .dark) {
            TrayFlyoutView(store: store, onSelectDevice: { _ in }, onOpenDashboard: {}, onOpenSettings: {})
        }

        // 6. Floating battery notices
        if let mx4 = preview.first {
            let gentle = LowBatteryAlert(device: mx4, batteryPercent: 22, severity: .gentle, timestampUtc: Date(), thresholdPercent: 25)
            save("notice_gentle", size: CGSize(width: 348, height: 68), colorScheme: .dark) {
                LowBatteryNoticeView(alert: gentle, onInspect: {}, onDismiss: {}, onHoverChanged: { _ in })
            }
            let crit = LowBatteryAlert(device: mx4, batteryPercent: 8, severity: .critical, timestampUtc: Date(), thresholdPercent: 10)
            save("notice_critical", size: CGSize(width: 348, height: 68), colorScheme: .dark) {
                LowBatteryNoticeView(alert: crit, onInspect: {}, onDismiss: {}, onHoverChanged: { _ in })
            }
            let full = LowBatteryAlert(device: mx4, batteryPercent: 100, severity: .fullCharge, timestampUtc: Date(), thresholdPercent: 100)
            save("notice_full_charge", size: CGSize(width: 348, height: 68), colorScheme: .dark) {
                LowBatteryNoticeView(alert: full, onInspect: {}, onDismiss: {}, onHoverChanged: { _ in })
            }
        }

        print("Captured \(savedCount) screenshot(s) to \(outURL.path)")
        return savedCount > 0 ? 0 : 1
    }
}
