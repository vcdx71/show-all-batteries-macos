import Foundation

/// Resolved manufacturer hardware variant metadata (model SKU/part number, colorway, and icon variant token).
public struct HardwareVariantInfo: Sendable, Equatable {
    public let displayModelName: String?
    public let colorName: String?
    public let modelCode: String?
    public let iconVariantKey: String?

    public init(
        displayModelName: String?,
        colorName: String?,
        modelCode: String?,
        iconVariantKey: String?
    ) {
        self.displayModelName = displayModelName
        self.colorName = colorName
        self.modelCode = modelCode
        self.iconVariantKey = iconVariantKey
    }
}

/// Manufacturer hardware-ID & colorway registry for Apple, Logitech, Razer, and Keychron peripherals.
/// Maps exact USB/Bluetooth VID+PID, Apple Continuity BLE model+color bytes, and Logitech HID++ extendedModel IDs
/// to official manufacturer colorways, part numbers / model codes, and color-matched icon keys.
public enum HardwareIdentityCatalog {
    public static let appleVid: UInt16 = 0x004C
    public static let logitechVid: UInt16 = 0x046D
    public static let razerVid: UInt16 = 0x1532
    public static let keychronVid: UInt16 = 0x3434

    // MARK: - Apple

    /// Converts a Bluetooth PnP PID (e.g. 0x200A) to Apple Continuity BLE model ID (e.g. 0x0A20), or vice versa.
    public static func swapBytes(_ value: UInt16) -> UInt16 {
        ((value & 0xFF) << 8) | ((value >> 8) & 0xFF)
    }

    public static func isAirPodsMaxBleModel(_ bleModelId: UInt16) -> Bool {
        bleModelId == 0x0A20 || bleModelId == 0x1F20
    }

    public static func isAirPodsMaxPnpPid(_ pnpPid: UInt16) -> Bool {
        pnpPid == 0x200A || pnpPid == 0x201F
    }

    public static func isAppleAudioBleModel(_ modelId: UInt16) -> Bool {
        switch modelId {
        case 0x0A20, // AirPods Max (Lightning)
             0x1F20, // AirPods Max (USB-C)
             0x0220, // AirPods 1
             0x0F20, // AirPods 2
             0x1320, // AirPods 3
             0x1920, // AirPods 4
             0x1B20, // AirPods 4 ANC
             0x0E20, // AirPods Pro
             0x1420, // AirPods Pro 2 (Lightning)
             0x2420, // AirPods Pro 2 (USB-C)
             0x2720: // AirPods Pro 3
            return true
        default:
            return false
        }
    }

    /// Resolves Apple audio hardware metadata from Bluetooth PnP PID (e.g. 0x200A / 0x201F)
    /// and/or Apple Continuity BLE model ID (0x0A20 / 0x1F20) + Continuity DeviceColor byte (data[9]).
    public static func resolveAppleAudio(
        bleModelId: UInt16?,
        pnpPid: UInt16?,
        colorByte: UInt8?
    ) -> HardwareVariantInfo? {
        guard let normalizedBle = bleModelId ?? pnpPid.map(swapBytes) else {
            return nil
        }

        switch normalizedBle {
        case 0x0A20:
            return resolveAirPodsMaxLightning(colorByte: colorByte)
        case 0x1F20:
            return resolveAirPodsMaxUsbC(colorByte: colorByte)
        case 0x0220:
            return HardwareVariantInfo(displayModelName: "AirPods (1st gen)", colorName: "White", modelCode: "A1523", iconVariantKey: nil)
        case 0x0F20:
            return HardwareVariantInfo(displayModelName: "AirPods (2nd gen)", colorName: "White", modelCode: "A2032", iconVariantKey: nil)
        case 0x1320:
            return HardwareVariantInfo(displayModelName: "AirPods (3rd gen)", colorName: "White", modelCode: "A2565", iconVariantKey: nil)
        case 0x1920:
            return HardwareVariantInfo(displayModelName: "AirPods 4", colorName: "White", modelCode: "A3053", iconVariantKey: nil)
        case 0x1B20:
            return HardwareVariantInfo(displayModelName: "AirPods 4 (ANC)", colorName: "White", modelCode: "A3056", iconVariantKey: nil)
        case 0x0E20:
            return HardwareVariantInfo(displayModelName: "AirPods Pro", colorName: "White", modelCode: "A2084", iconVariantKey: "airpods_pro_3")
        case 0x1420:
            return HardwareVariantInfo(displayModelName: "AirPods Pro 2", colorName: "White", modelCode: "A2698", iconVariantKey: "airpods_pro_3")
        case 0x2420:
            return HardwareVariantInfo(displayModelName: "AirPods Pro 2 (USB-C)", colorName: "White", modelCode: "A3047", iconVariantKey: "airpods_pro_3")
        case 0x2720:
            return HardwareVariantInfo(displayModelName: "AirPods Pro 3", colorName: "White", modelCode: "PID 2027", iconVariantKey: "airpods_pro_3")
        default:
            return nil
        }
    }

    private static func resolveAirPodsMaxLightning(colorByte: UInt8?) -> HardwareVariantInfo {
        // Apple AirPods Max (Lightning, Model A2096):
        //   MGYH3AM = Space Gray (Proximity Pairing 0x07 data[9]: 0x09 / 0x01 / 0x05)
        //   MGYJ3AM = Silver     (Proximity Pairing 0x07 data[9]: 0x06 / 0x00, plus 0x10 confirmed on live MGYJ3AM firmware)
        //   MGYL3AM = Sky Blue   (Proximity Pairing 0x07 data[9]: 0x0B / 0x03 / 0x0A)
        //   MGYM3AM = Pink       (Proximity Pairing 0x07 data[9]: 0x04 / 0x02 / 0x08)
        //   MGYN3AM = Green      (Proximity Pairing 0x07 data[9]: 0x11)
        switch colorByte {
        case 0x09, 0x01, 0x05:
            return HardwareVariantInfo(displayModelName: "AirPods Max", colorName: "Space Gray", modelCode: "MGYH3AM (A2096)", iconVariantKey: "airpods_max:space_gray")
        case 0x06, 0x00, 0x10:
            return HardwareVariantInfo(displayModelName: "AirPods Max", colorName: "Silver", modelCode: "MGYJ3AM (A2096)", iconVariantKey: "airpods_max:silver")
        case 0x0B, 0x03, 0x0A:
            return HardwareVariantInfo(displayModelName: "AirPods Max", colorName: "Sky Blue", modelCode: "MGYL3AM (A2096)", iconVariantKey: "airpods_max:sky_blue")
        case 0x04, 0x02, 0x08:
            return HardwareVariantInfo(displayModelName: "AirPods Max", colorName: "Pink", modelCode: "MGYM3AM (A2096)", iconVariantKey: "airpods_max:pink")
        case 0x11:
            return HardwareVariantInfo(displayModelName: "AirPods Max", colorName: "Green", modelCode: "MGYN3AM (A2096)", iconVariantKey: "airpods_max:green")
        default:
            return HardwareVariantInfo(displayModelName: "AirPods Max", colorName: nil, modelCode: "A2096", iconVariantKey: "airpods_max:silver")
        }
    }

    private static func resolveAirPodsMaxUsbC(colorByte: UInt8?) -> HardwareVariantInfo {
        switch colorByte {
        case 0x12, 0x01, 0x09:
            return HardwareVariantInfo(displayModelName: "AirPods Max (USB-C)", colorName: "Midnight", modelCode: "MWW43AM (A3184)", iconVariantKey: "airpods_max:midnight")
        case 0x13, 0x00, 0x06, 0x07:
            return HardwareVariantInfo(displayModelName: "AirPods Max (USB-C)", colorName: "Starlight", modelCode: "MWW53AM (A3184)", iconVariantKey: "airpods_max:starlight")
        case 0x14, 0x03, 0x0B:
            return HardwareVariantInfo(displayModelName: "AirPods Max (USB-C)", colorName: "Blue", modelCode: "MWW63AM (A3184)", iconVariantKey: "airpods_max:blue")
        case 0x15, 0x0C:
            return HardwareVariantInfo(displayModelName: "AirPods Max (USB-C)", colorName: "Orange", modelCode: "MWW73AM (A3184)", iconVariantKey: "airpods_max:orange")
        case 0x16:
            return HardwareVariantInfo(displayModelName: "AirPods Max (USB-C)", colorName: "Purple", modelCode: "MWW83AM (A3184)", iconVariantKey: "airpods_max:purple")
        default:
            return HardwareVariantInfo(displayModelName: "AirPods Max (USB-C)", colorName: nil, modelCode: "A3184", iconVariantKey: "airpods_max:midnight")
        }
    }

    // MARK: - Logitech

    public static func resolveLogitech(
        pid: UInt16?,
        extModel: UInt8?,
        deviceName: String? = nil
    ) -> HardwareVariantInfo? {
        guard let pid else { return nil }

        switch pid {
        case 0xB042:
            return resolveMxMaster4(extModel: extModel)
        case 0xB034:
            switch extModel {
            case 0: return HardwareVariantInfo(displayModelName: "MX Master 3S", colorName: "Graphite", modelCode: "910-006556", iconVariantKey: nil)
            case 1: return HardwareVariantInfo(displayModelName: "MX Master 3S", colorName: "Pale Gray", modelCode: "910-006558", iconVariantKey: nil)
            case 2: return HardwareVariantInfo(displayModelName: "MX Master 3S", colorName: "Black", modelCode: "910-006557", iconVariantKey: nil)
            case 3: return HardwareVariantInfo(displayModelName: "MX Master 3S for Mac", colorName: "Space Gray", modelCode: "910-006570", iconVariantKey: nil)
            case 4: return HardwareVariantInfo(displayModelName: "MX Master 3S for Mac", colorName: "Pale Gray", modelCode: "910-006571", iconVariantKey: nil)
            default: return HardwareVariantInfo(displayModelName: "MX Master 3S", colorName: nil, modelCode: "PID B034", iconVariantKey: nil)
            }
        case 0xB023:
            switch extModel {
            case 0, 2: return HardwareVariantInfo(displayModelName: "MX Master 3", colorName: "Graphite", modelCode: "910-005620", iconVariantKey: nil)
            case 1: return HardwareVariantInfo(displayModelName: "MX Master 3", colorName: "Mid Gray", modelCode: "910-005692", iconVariantKey: nil)
            case 3: return HardwareVariantInfo(displayModelName: "MX Master 3 for Mac", colorName: "Space Gray", modelCode: "910-005693", iconVariantKey: nil)
            default: return HardwareVariantInfo(displayModelName: "MX Master 3", colorName: nil, modelCode: "PID B023", iconVariantKey: nil)
            }
        case 0xB028:
            return HardwareVariantInfo(displayModelName: "MX Master 3 for Mac", colorName: "Space Gray", modelCode: "910-005693", iconVariantKey: nil)
        case 0xB037:
            switch extModel {
            case 0: return HardwareVariantInfo(displayModelName: "MX Anywhere 3S", colorName: "Graphite", modelCode: "910-006925", iconVariantKey: nil)
            case 1: return HardwareVariantInfo(displayModelName: "MX Anywhere 3S", colorName: "Pale Gray", modelCode: "910-006926", iconVariantKey: nil)
            case 2: return HardwareVariantInfo(displayModelName: "MX Anywhere 3S", colorName: "Rose", modelCode: "910-006927", iconVariantKey: nil)
            default: return HardwareVariantInfo(displayModelName: "MX Anywhere 3S", colorName: nil, modelCode: "PID B037", iconVariantKey: nil)
            }
        default:
            let pidHex = String(format: "%04X", pid)
            let code = (extModel ?? 0) > 0 ? "PID \(pidHex) • Ext \(extModel!)" : "PID \(pidHex)"
            return HardwareVariantInfo(displayModelName: deviceName, colorName: nil, modelCode: code, iconVariantKey: nil)
        }
    }

    private static func resolveMxMaster4(extModel: UInt8?) -> HardwareVariantInfo {
        switch extModel {
        case 0: return HardwareVariantInfo(displayModelName: "MX Master 4", colorName: "Graphite", modelCode: "910-007558", iconVariantKey: nil)
        case 1: return HardwareVariantInfo(displayModelName: "MX Master 4", colorName: "Pale Gray", modelCode: "910-007559", iconVariantKey: nil)
        case 2: return HardwareVariantInfo(displayModelName: "MX Master 4", colorName: "Black", modelCode: "910-007560", iconVariantKey: nil)
        case 3: return HardwareVariantInfo(displayModelName: "MX Master 4 for Mac", colorName: "White Silver", modelCode: "PID B042 • Ext 3", iconVariantKey: nil)
        case 4: return HardwareVariantInfo(displayModelName: "MX Master 4 for Mac", colorName: "Space Black", modelCode: "PID B042 • Ext 4", iconVariantKey: nil)
        case 5: return HardwareVariantInfo(displayModelName: "MX Master 4 for Business", colorName: "Graphite", modelCode: "PID B042 • Ext 5", iconVariantKey: nil)
        case 6: return HardwareVariantInfo(displayModelName: "MX Master 4", colorName: "Developer Edition", modelCode: "Special Edition", iconVariantKey: nil)
        case 7: return HardwareVariantInfo(displayModelName: "MX Master 4", colorName: "Creator Edition", modelCode: "MX2400SER", iconVariantKey: nil)
        default: return HardwareVariantInfo(displayModelName: "MX Master 4", colorName: nil, modelCode: "PID B042", iconVariantKey: nil)
        }
    }

    // MARK: - Razer

    public static func resolveRazer(pid: UInt16, fallbackName: String? = nil) -> HardwareVariantInfo {
        let pidHex = String(format: "%04X", pid)
        switch pid {
        case 0x00BF, 0x00BE:
            return HardwareVariantInfo(displayModelName: "Razer DeathAdder V4 Pro", colorName: "Black", modelCode: "PID \(pidHex)", iconVariantKey: "deathadder_v4_pro")
        case 0x00B7, 0x00B6:
            return HardwareVariantInfo(displayModelName: "Razer DeathAdder V3 Pro", colorName: nil, modelCode: "PID \(pidHex)", iconVariantKey: "deathadder_v4_pro")
        case 0x00C1, 0x00C0:
            return HardwareVariantInfo(displayModelName: "Razer Viper V3 Pro", colorName: nil, modelCode: "PID \(pidHex)", iconVariantKey: nil)
        case 0x00A6, 0x00A5:
            return HardwareVariantInfo(displayModelName: "Razer Viper V2 Pro", colorName: nil, modelCode: "PID \(pidHex)", iconVariantKey: nil)
        case 0x00AB, 0x00AA:
            return HardwareVariantInfo(displayModelName: "Razer Basilisk V3 Pro", colorName: nil, modelCode: "PID \(pidHex)", iconVariantKey: nil)
        default:
            return HardwareVariantInfo(displayModelName: fallbackName, colorName: nil, modelCode: "PID \(pidHex)", iconVariantKey: nil)
        }
    }

    // MARK: - Keychron

    public static func resolveKeychron(pid: UInt16, fallbackName: String? = nil) -> HardwareVariantInfo {
        let pidHex = String(format: "%04X", pid)
        switch pid {
        case 0x12B0:
            return HardwareVariantInfo(displayModelName: "Keychron Q11 Ultra 8K", colorName: "Carbon Black", modelCode: "PID 12B0", iconVariantKey: "keychron_q11_ultra")
        // K Max Series (verified against Keychron/qmk_firmware wireless_playground)
        case 0x0A10:
            return HardwareVariantInfo(displayModelName: "Keychron K1 Max", colorName: "ANSI RGB", modelCode: "PID 0A10", iconVariantKey: "keychron_k_series")
        case 0x0A11:
            return HardwareVariantInfo(displayModelName: "Keychron K1 Max", colorName: "ISO RGB", modelCode: "PID 0A11", iconVariantKey: "keychron_k_series")
        case 0x0A12:
            return HardwareVariantInfo(displayModelName: "Keychron K1 Max", colorName: "JIS RGB", modelCode: "PID 0A12", iconVariantKey: "keychron_k_series")
        case 0x0A13:
            return HardwareVariantInfo(displayModelName: "Keychron K1 Max", colorName: "ANSI White", modelCode: "PID 0A13", iconVariantKey: "keychron_k_series")
        case 0x0A20:
            return HardwareVariantInfo(displayModelName: "Keychron K2 Max", colorName: "ANSI RGB", modelCode: "PID 0A20", iconVariantKey: "keychron_k_series")
        case 0x0A30:
            return HardwareVariantInfo(displayModelName: "Keychron K3 Max", colorName: "ANSI RGB", modelCode: "PID 0A30", iconVariantKey: "keychron_k_series")
        case 0x0A50:
            return HardwareVariantInfo(displayModelName: "Keychron K5 Max", colorName: "ANSI RGB", modelCode: "PID 0A50", iconVariantKey: "keychron_k_series")
        case 0x0A80:
            return HardwareVariantInfo(displayModelName: "Keychron K8 Max", colorName: "ANSI RGB", modelCode: "PID 0A80", iconVariantKey: "keychron_k_series")
        case 0x0AA0:
            return HardwareVariantInfo(displayModelName: "Keychron K10 Max", colorName: "ANSI RGB", modelCode: "PID 0AA0", iconVariantKey: "keychron_k_series")
        // Q Max Series
        case 0x0810:
            return HardwareVariantInfo(displayModelName: "Keychron Q1 Max", colorName: "ANSI Knob", modelCode: "PID 0810", iconVariantKey: "keychron_k_series")
        case 0x0820:
            return HardwareVariantInfo(displayModelName: "Keychron Q2 Max", colorName: "ANSI Knob", modelCode: "PID 0820", iconVariantKey: "keychron_k_series")
        case 0x0830:
            return HardwareVariantInfo(displayModelName: "Keychron Q3 Max", colorName: "ANSI Knob", modelCode: "PID 0830", iconVariantKey: "keychron_k_series")
        case 0x0850:
            return HardwareVariantInfo(displayModelName: "Keychron Q5 Max", colorName: "ANSI Knob", modelCode: "PID 0850", iconVariantKey: "keychron_k_series")
        case 0x0860:
            return HardwareVariantInfo(displayModelName: "Keychron Q6 Max", colorName: "ANSI Knob", modelCode: "PID 0860", iconVariantKey: "keychron_k_series")
        // V Max Series
        case 0x0913:
            return HardwareVariantInfo(displayModelName: "Keychron V1 Max", colorName: "ANSI Knob", modelCode: "PID 0913", iconVariantKey: "keychron_k_series")
        case 0x0933:
            return HardwareVariantInfo(displayModelName: "Keychron V3 Max", colorName: "ANSI Knob", modelCode: "PID 0933", iconVariantKey: "keychron_k_series")
        case 0x0950:
            return HardwareVariantInfo(displayModelName: "Keychron V5 Max", colorName: "ANSI Knob", modelCode: "PID 0950", iconVariantKey: "keychron_k_series")
        case 0x0960:
            return HardwareVariantInfo(displayModelName: "Keychron V6 Max", colorName: "ANSI Knob", modelCode: "PID 0960", iconVariantKey: "keychron_k_series")
        // Wireless Mice
        case 0xD048:
            return HardwareVariantInfo(displayModelName: "Keychron M5", colorName: nil, modelCode: "PID D048", iconVariantKey: nil)
        case 0xD049:
            return HardwareVariantInfo(displayModelName: "Keychron M6 8K", colorName: nil, modelCode: "PID D049", iconVariantKey: nil)
        default:
            return HardwareVariantInfo(displayModelName: fallbackName, colorName: nil, modelCode: "PID \(pidHex)", iconVariantKey: nil)
        }
    }
}
