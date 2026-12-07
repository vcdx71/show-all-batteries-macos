import Foundation
import IOKit
import IOKit.ps

/// Optional provider for the host MacBook's internal battery (with live capacity health % and cycle count
/// from `AppleSmartBattery`). Off by default (`AppSettings.includeMacBattery == false`) to preserve
/// upstream's wireless-peripherals-only default while letting MacBook users opt in from Settings.
public final class MacBatteryProvider: DeviceProvider, @unchecked Sendable {
    private let isEnabled: @Sendable () -> Bool

    public init(isEnabled: @escaping @Sendable () -> Bool) {
        self.isEnabled = isEnabled
    }

    public func pollDevices() async -> [DeviceInfo] {
        guard isEnabled() else { return [] }
        return Self.readInternalBattery().map { [$0] } ?? []
    }

    public static func readInternalBattery() -> DeviceInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey as String] as? String,
                  type == kIOPSInternalBatteryType as String,
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else {
                continue
            }

            let pct = min(max(Int((Double(current) * 100.0 / Double(maxCap)).rounded()), 0), 100)
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let isCharged = (desc[kIOPSIsChargedKey as String] as? Bool) ?? false
            let powerSource = (desc[kIOPSPowerSourceStateKey as String] as? String) ?? ""
            let onAC = powerSource == (kIOPSACPowerValue as String)
            let smart = readSmartBatteryHealth()

            let hostName = Host.current().localizedName ?? "MacBook"
            let state: DeviceConnectionState = (isCharging || (onAC && isCharged)) ? .charging : .connected
            let detail: String? = if onAC && isCharged {
                "Fully Charged (AC Power)"
            } else if onAC && !isCharging {
                "Connected to Power Adapter (Not Charging)"
            } else {
                nil
            }

            return DeviceInfo(
                id: "mac:internal_battery",
                name: hostName,
                brand: "Apple",
                category: .laptop,
                state: state,
                batteryPercent: pct,
                isCharging: isCharging || (onAC && isCharged),
                connectionType: .builtIn,
                connectionLabel: onAC ? "Built-in • AC Power" : "Built-in Battery",
                iconKey: "generic_laptop",
                colorName: nil,
                hardwareModelCode: smart.modelCode,
                statusDetail: detail,
                lastUpdated: Date(),
                relativeMaxCapacityPercent: smart.healthPercent,
                chargeCycleCount: smart.cycleCount,
                designedCycleCount: smart.designCycleCount,
                sortPriority: 5
            )
        }
        return nil
    }

    private static func readSmartBatteryHealth() -> (healthPercent: Int?, cycleCount: Int?, designCycleCount: Int?, modelCode: String?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return (nil, nil, nil, nil) }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return (nil, nil, nil, nil)
        }

        let batteryData = props["BatteryData"] as? [String: Any]
        let cycleCount = (props["CycleCount"] as? NSNumber)?.intValue
            ?? (batteryData?["CycleCount"] as? NSNumber)?.intValue
        let designCycles = (props["DesignCycleCount9C"] as? NSNumber)?.intValue
        let designCap = (props["DesignCapacity"] as? NSNumber)?.doubleValue
            ?? (batteryData?["DesignCapacity"] as? NSNumber)?.doubleValue
        let rawMax = (props["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (batteryData?["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (props["NominalChargeCapacity"] as? NSNumber)?.doubleValue
            ?? (batteryData?["NominalChargeCapacity"] as? NSNumber)?.doubleValue
            ?? (batteryData?["FullChargeCapacity"] as? NSNumber)?.doubleValue

        var healthPct: Int?
        if let dc = designCap, dc > 0, let rm = rawMax, rm > 0 {
            healthPct = min(max(Int(((rm / dc) * 100.0).rounded()), 0), 100)
        }

        let hwModel = sysctlModelIdentifier()
        return (healthPct, cycleCount, designCycles, hwModel)
    }

    private static func sysctlModelIdentifier() -> String? {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
