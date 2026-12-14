import Foundation

/// Runs `--diag` hardware, HID permission, Bluetooth, and passive Apple BLE beacon discovery,
/// writing `diag_output.txt` alongside the current working directory (or specified output URL).
public enum DiagnosticsRunner {
    public static func run(outputURL: URL? = nil, beaconWaitSeconds: TimeInterval = 2.5) async -> (report: String, writtenURL: URL?) {
        var lines: [String] = []
        let formatter = ISO8601DateFormatter()
        lines.append("=== Show All Batteries macOS Diagnostics ===")
        lines.append("Timestamp: \(formatter.string(from: Date()))")
        lines.append("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("App Bundle: \(StartupRegistrationService.isRunningFromAppBundle ? Bundle.main.bundlePath : "Unbundled CLI executable")")
        lines.append("Input Monitoring Access: \(IOKitHidTransport.inputMonitoringAccessStatus().rawValue)")
        lines.append("Bluetooth Usage Description: \(BluetoothBatteryProvider.hasBluetoothUsageDescription ? "Present" : "Missing (CoreBluetooth passive BLE scanner disabled in unbundled CLI)")")
        lines.append("Bluetooth Authorization: \(BluetoothBatteryProvider.bluetoothAuthorizationDescription)")
        lines.append("")

        lines.append("--- Vendor HID Interfaces (Logitech / Razer / Keychron) ---")
        for (label, vid) in [("Logitech", HardwareIdentityCatalog.logitechVid), ("Razer", HardwareIdentityCatalog.razerVid), ("Keychron", HardwareIdentityCatalog.keychronVid)] {
            let devs = IOKitHidTransport.shared.enumerateDevices(vendorId: vid)
            lines.append("\(label) (0x\(String(format: "%04X", vid))): \(devs.count) HID node(s)")
            for d in devs {
                lines.append(String(
                    format: "  • PID=0x%04X Loc=0x%08X UP=0x%04X U=0x%04X In=%d Out=%d Feat=%d Transport=%@ Product=\"%@\"",
                    d.productId, d.locationId, d.usagePage, d.usage,
                    d.inputReportByteLength, d.outputReportByteLength, d.featureReportByteLength,
                    d.transport, d.product
                ))
            }
        }
        lines.append("")

        let monitor = DeviceMonitorService(
            hideInactiveDevices: false,
            historyService: BatteryHistoryService(persistToDisk: false),
            includeMacBattery: { true }
        )
        defer { monitor.stop() }

        _ = await monitor.refreshNow(forceProfilerRefresh: true)
        if beaconWaitSeconds > 0 {
            try? await Task.sleep(for: .seconds(beaconWaitSeconds))
            _ = await monitor.refreshNow()
        }

        let discovered = monitor.lastDiscoveredDevices
        lines.append("--- Discovered Devices (\(discovered.count)) ---")
        if discovered.isEmpty {
            lines.append("  (none)")
        } else {
            for d in discovered {
                let variant = d.variantSummaryText.map { " [\($0)]" } ?? ""
                let sub = d.subBatteryCompactSummary.map { " (\($0))" } ?? ""
                let health = d.hasBatteryHealthData
                    ? " Health=\(d.batteryHealth.summaryTitle) Cap=\(d.relativeMaxCapacityDisplayText) Cycles=\(d.chargeCycleCountDisplayText)"
                    : ""
                lines.append("  • \(d.name)\(variant) | \(d.brand) | \(d.categoryDisplayText) | \(d.stateDisplayText) | \(d.batteryDisplayText)\(sub) | \(d.connectionLabel) | icon=\(d.iconKey)\(health)")
                if let detail = d.statusDetail {
                    lines.append("      detail: \(detail)")
                }
            }
        }
        lines.append("")

        let beacons = monitor.getAppleBeaconDiagnostics()
        lines.append("--- Observed Apple Continuity BLE Beacons (\(beacons.count)) ---")
        if beacons.isEmpty {
            lines.append("  (none observed during \(String(format: "%.1f", beaconWaitSeconds))s window)")
        } else {
            for b in beacons {
                lines.append("  • \(b)")
            }
        }
        lines.append("")

        let ioTelemetry = monitor.getHardwareIoTelemetrySnapshots()
        lines.append("--- Hardware I/O Telemetry (Principle 0 Audit) ---")
        if ioTelemetry.isEmpty {
            lines.append("  (none)")
        } else {
            for snap in ioTelemetry {
                lines.append("  • \(snap.formatDiagnosticLine())")
            }
        }

        let report = lines.joined(separator: "\n") + "\n"
        let target = outputURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("diag_output.txt")
        do {
            try report.write(to: target, atomically: true, encoding: .utf8)
            return (report, target)
        } catch {
            return (report, nil)
        }
    }
}

/// Runs `--test-alerts` built-in self-tests matching upstream's CLI verification mode.
public enum AlertSelfTestRunner {
    public struct ResultItem: Sendable {
        public let name: String
        public let passed: Bool
        public let detail: String
    }

    public static func run(outputURL: URL? = nil) -> (allPassed: Bool, report: String, writtenURL: URL?) {
        var results: [ResultItem] = []

        func check(_ name: String, _ block: () throws -> String) {
            do {
                let msg = try block()
                results.append(ResultItem(name: name, passed: true, detail: msg))
            } catch {
                results.append(ResultItem(name: name, passed: false, detail: error.localizedDescription))
            }
        }

        func expect(_ cond: Bool, _ msg: String) throws {
            if !cond { throw NSError(domain: "AlertSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]) }
        }

        let base = Date(timeIntervalSince1970: 1_760_000_000)

        check("1. Gentle & Critical Low Battery Throttling + Escalation") {
            let svc = LowBatteryAlertService()
            let dev20 = DeviceInfo(id: "t:mx4", name: "MX Master 4", state: .connected, batteryPercent: 20)
            let a1 = svc.evaluate(devices: [dev20], utcNow: base)
            try expect(a1.count == 1 && a1[0].severity == .gentle, "Expected initial gentle alert")

            let a2 = svc.evaluate(devices: [dev20], utcNow: base.addingTimeInterval(30 * 60))
            try expect(a2.isEmpty, "Expected gentle cooldown suppression at +30m")

            let a3 = svc.evaluate(devices: [dev20], utcNow: base.addingTimeInterval(61 * 60))
            try expect(a3.count == 1 && a3[0].severity == .gentle, "Expected repeat gentle alert at +61m")

            // Immediate escalation to critical
            let dev8 = DeviceInfo(id: "t:mx4", name: "MX Master 4", state: .connected, batteryPercent: 8)
            let a4 = svc.evaluate(devices: [dev8], utcNow: base.addingTimeInterval(62 * 60))
            try expect(a4.count == 1 && a4[0].severity == .critical, "Expected immediate escalation to critical")

            let a5 = svc.evaluate(devices: [dev8], utcNow: base.addingTimeInterval(70 * 60))
            try expect(a5.isEmpty, "Expected critical cooldown at +8m")

            let a6 = svc.evaluate(devices: [dev8], utcNow: base.addingTimeInterval(78 * 60))
            try expect(a6.count == 1 && a6[0].severity == .critical, "Expected repeat critical alert at +16m")
            return "PASS (gentle 60m, critical 15m, immediate escalation)"
        }

        check("2. Charging Resets Low-Battery Cooldown") {
            let svc = LowBatteryAlertService()
            let low = DeviceInfo(id: "t:dav4", name: "Razer DeathAdder V4 Pro", state: .connected, batteryPercent: 18)
            let chg = DeviceInfo(id: "t:dav4", name: "Razer DeathAdder V4 Pro", state: .charging, batteryPercent: 19, isCharging: true)
            _ = svc.evaluate(devices: [low], utcNow: base)
            _ = svc.evaluate(devices: [chg], utcNow: base.addingTimeInterval(60))
            let afterUnplug = svc.evaluate(devices: [low], utcNow: base.addingTimeInterval(120))
            try expect(afterUnplug.count == 1 && afterUnplug[0].severity == .gentle, "Expected low alert after unplug reset")
            return "PASS"
        }

        check("3. Fullscreen / DND Suppression Defers Without Losing Notice") {
            let svc = LowBatteryAlertService()
            let low = DeviceInfo(id: "t:mouse", name: "Test Mouse", state: .connected, batteryPercent: 15)
            let suppressed = svc.evaluate(devices: [low], utcNow: base, suppressDueToFullscreenOrDnd: true)
            try expect(suppressed.isEmpty, "Expected alert suppressed during DND")
            let delivered = svc.evaluate(devices: [low], utcNow: base.addingTimeInterval(30), suppressDueToFullscreenOrDnd: false)
            try expect(delivered.count == 1 && delivered[0].severity == .gentle, "Expected deferred alert once DND cleared")
            return "PASS"
        }

        check("4. Full-Charge Session Dedup & Custom 80% / 30% / 15% Thresholds") {
            let svc = LowBatteryAlertService()
            var settings = AppSettings.createDefaults()
            settings.gentleThresholdPercent = 30
            settings.criticalThresholdPercent = 15
            settings.fullChargeTargetPercent = 80
            svc.applySettings(settings)

            // Startup already at 100% charging -> no spam
            let alreadyFull = DeviceInfo(id: "t:full", name: "Already Full", state: .charging, batteryPercent: 100, isCharging: true)
            try expect(svc.evaluate(devices: [alreadyFull], utcNow: base).isEmpty, "Startup spam detected")

            // Charging from 70 -> 80 fires once
            let c70 = DeviceInfo(id: "t:c", name: "Charge Mouse", state: .charging, batteryPercent: 70, isCharging: true)
            let c80 = DeviceInfo(id: "t:c", name: "Charge Mouse", state: .charging, batteryPercent: 80, isCharging: true)
            try expect(svc.evaluate(devices: [c70], utcNow: base).isEmpty, "Should not fire at 70%")
            let hit = svc.evaluate(devices: [c80], utcNow: base.addingTimeInterval(60))
            try expect(hit.count == 1 && hit[0].severity == .fullCharge && hit[0].thresholdPercent == 80, "Expected 80% full-charge notice")
            try expect(svc.evaluate(devices: [c80], utcNow: base.addingTimeInterval(120)).isEmpty, "Duplicate full-charge notice in same session")
            return "PASS"
        }

        check("5. AirPods Max BLE Bit-5 Regression & AirPods Pro 3 L/R/Case Decoding") {
            // AirPods Max Lightning (0x0A20), byte 5 bit 5 = 1 (0x20), byte 6 = 0x08 (low nibble = 8 -> 80%), color 0x09 (Space Gray)
            var apm = [UInt8](repeating: 0, count: 27)
            apm[0] = 0x07; apm[1] = 0x19; apm[3] = 0x0A; apm[4] = 0x20
            apm[5] = 0x20; apm[6] = 0x08; apm[7] = 0x1F; apm[9] = 0x09
            let parsedMax = BluetoothBatteryProvider.parseAppleAudioPayloadFull(data: apm, modelId: 0x0A20)
            try expect(parsedMax.batteryPercent == 80 && parsedMax.isCharging && parsedMax.colorCode == 0x09, "AirPods Max bit-5 regression")

            // AirPods Pro 3 (0x2720), flipped (bit 5 = 0), lo=9 (L=90%), hi=8 (R=80%), case=7 (70%⚡)
            var app3 = [UInt8](repeating: 0, count: 27)
            app3[0] = 0x07; app3[1] = 0x19; app3[3] = 0x27; app3[4] = 0x20
            app3[5] = 0x00; app3[6] = 0x89; app3[7] = 0x47; app3[9] = 0x00
            let parsedPro = BluetoothBatteryProvider.parseAppleAudioPayloadFull(data: app3, modelId: 0x2720)
            try expect(parsedPro.leftBatteryPercent == 90 && parsedPro.rightBatteryPercent == 80 && parsedPro.caseBatteryPercent == 70 && parsedPro.isCaseCharging && parsedPro.batteryPercent == 80, "AirPods Pro 3 flipped decode mismatch")
            return "PASS"
        }

        check("6. HardwareIdentityCatalog Colorway, SKU & Continuity TLV Framing") {
            let apm = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: nil, colorByte: 0x09)
            try expect(apm?.colorName == "Space Gray" && apm?.modelCode == "MGYH3AM (A2096)", "AirPods Max Space Gray mismatch")
            let apmSilver06 = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: 0x200A, colorByte: 0x06)
            let apmSilver10 = HardwareIdentityCatalog.resolveAppleAudio(bleModelId: 0x0A20, pnpPid: 0x200A, colorByte: 0x10)
            try expect(
                apmSilver06?.colorName == "Silver" && apmSilver06?.modelCode == "MGYJ3AM (A2096)"
                    && apmSilver10?.colorName == "Silver" && apmSilver10?.modelCode == "MGYJ3AM (A2096)"
                    && apmSilver10?.iconVariantKey == "airpods_max:silver",
                "AirPods Max Lightning 0x06 and 0x10 should both map to Silver (MGYJ3AM)"
            )
            let nearbyOnly: [UInt8] = [0x10, 0x05, 0x01, 0x18, 0x00, 0x00, 0x00]
            var concat = nearbyOnly + [UInt8](repeating: 0, count: 27)
            concat[7] = 0x07; concat[8] = 0x19; concat[9] = 0x01; concat[10] = 0x0A; concat[11] = 0x20; concat[16] = 0x06
            try expect(BluetoothBatteryProvider.extractContinuityProximityPairingFrame(nearbyOnly) == nil, "Nearby Info alone must be ignored")
            let extracted = BluetoothBatteryProvider.extractContinuityProximityPairingFrame(concat)
            try expect(extracted?.count == 27 && extracted?[0] == 0x07 && extracted?[9] == 0x06, "Failed to extract concatenated 0x07 0x19 frame")
            let mx4 = HardwareIdentityCatalog.resolveLogitech(pid: 0xB042, extModel: 2)
            try expect(mx4?.colorName == "Black" && mx4?.modelCode == "910-007560", "MX Master 4 Black mismatch")
            return "PASS"
        }

        check("7. AirPods Max Space Gray Grading & 3-Pose AirPods Pro 3 Artwork") {
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sab-selftest-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            let cache = DeviceArtworkCache(cacheDirectory: tmpDir)
            let url = cache.ensureAirPodsMaxColorPNG(colorway: "space_gray", isCharging: false)
            try expect(url != nil && FileManager.default.fileExists(atPath: url!.path), "Failed to render space_gray PNG")
            let std = DeviceIconResolver.shared.imageURL(for: "airpods_pro_3", pose: .standard)
            let chg = DeviceIconResolver.shared.imageURL(for: "airpods_pro_3", pose: .charging)
            let det = DeviceIconResolver.shared.imageURL(for: "airpods_pro_3", pose: .detail)
            try expect(
                std?.lastPathComponent == "airpods_pro_3.png"
                    && chg?.lastPathComponent == "airpods_pro_3_charging.png"
                    && det?.lastPathComponent == "airpods_pro_3_detail.png",
                "AirPods Pro 3 3-pose resolution failed"
            )
            return "PASS (\(url!.lastPathComponent), 3-pose OK)"
        }

        check("8. Menu Bar Tray Icon Style State & Normalization") {
            let sample = [DeviceInfo(id: "t:tray", name: "MX Master 4", state: .connected, batteryPercent: 75)]
            for raw in [
                AppSettings.trayStyleRetroCells,
                AppSettings.trayStyleFluentSpectrum,
                AppSettings.trayStyleMonochromeCells,
                AppSettings.trayStyleClassicRainbow
            ] {
                let st = AppSettings(dynamicTrayIconEnabled: true, trayIconStyle: raw).normalized()
                let parsed = TrayIconStyleKind.parse(st.trayIconStyle)
                let dark = TrayIconState.compute(devices: sample, dynamicEnabled: true, style: parsed, isLightMenuBar: false)
                let light = TrayIconState.compute(devices: sample, dynamicEnabled: true, style: parsed, isLightMenuBar: true)
                try expect(dark.style == parsed && !dark.isLightMenuBar && light.isLightMenuBar && dark != light, "Tray state mismatch for \(raw)")
            }
            return "PASS (RetroCells, FluentSpectrum, MonochromeCells, ClassicRainbow)"
        }

        check("9. Passive Apple BLE State-Transition Hook & 2s Cooldown") {
            let bt = BluetoothBatteryProvider(enableBleScanner: false)
            defer { bt.stop() }
            let discharging = BluetoothBatteryProvider.ParsedAppleAudioPayload(batteryPercent: 80, isCharging: false, colorCode: 0x06)
            let charging = BluetoothBatteryProvider.ParsedAppleAudioPayload(batteryPercent: 80, isCharging: true, colorCode: 0x06)
            let firstSeen = bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: discharging, rssi: -45, rawHex: "00", nowUtc: base)
            let dupSteady = bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: discharging, rssi: -46, rawHex: "00", nowUtc: base.addingTimeInterval(5))
            let pluggedIn = bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: charging, rssi: -45, rawHex: "01", nowUtc: base.addingTimeInterval(10))
            let stormCooldown = bt.recordAppleBeaconFrame(modelId: 0x0A20, parsed: discharging, rssi: -45, rawHex: "00", nowUtc: base.addingTimeInterval(11))
            try expect(firstSeen && !dupSteady && pluggedIn && !stormCooldown, "Passive Apple BLE hook transition/cooldown mismatch")
            return "PASS (first-seen & charging transitions fire; steady-state duplicates & <2s bursts suppressed)"
        }

        check("10. Principle 0 DeviceTelemetryPolicy Backoff, Negative Cache & Wake Reset") {
            let policy = DeviceTelemetryPolicy(providerName: "SelfTestProvider")
            policy.recordOutcome(lifecycleKey: "dev:1", targetKey: "dev:1:power", nowUtc: base, outcome: .asleepOrUnreachable)
            try expect(!policy.canPollActive(targetKey: "dev:1:power", nowUtc: base.addingTimeInterval(30)), "Expected 60s sleep backoff")
            policy.resetBackoffs(nowUtc: base.addingTimeInterval(15))
            try expect(policy.canPollActive(targetKey: "dev:1:power", nowUtc: base.addingTimeInterval(15)), "Expected wake reset after 10s anti-spam floor")
            policy.markCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4")
            try expect(policy.isCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4"), "Expected negative capability cache hit")
            policy.evictMissingLifecycles(activeLifecycleKeys: [])
            try expect(!policy.isCapabilityUnsupported(lifecycleKey: "dev:1", capability: "rawhid_0xa4"), "Expected negative cache eviction on unplug")
            return "PASS (bounded backoff, wake reset, attach-scoped negative cache)"
        }

        let allPassed = results.allSatisfy(\.passed)
        var lines = ["=== Show All Batteries Alert & Identity Self-Tests ==="]
        for r in results {
            lines.append("[\(r.passed ? "PASS" : "FAIL")] \(r.name): \(r.detail)")
        }
        lines.append("Overall: \(allPassed ? "ALL PASSED" : "FAILED") (\(results.filter(\.passed).count)/\(results.count))")
        let report = lines.joined(separator: "\n") + "\n"

        let target = outputURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("alert_test_output.txt")
        do {
            try report.write(to: target, atomically: true, encoding: .utf8)
            return (allPassed, report, target)
        } catch {
            return (allPassed, report, nil)
        }
    }
}
