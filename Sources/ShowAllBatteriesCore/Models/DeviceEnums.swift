import Foundation

public enum DeviceConnectionState: String, Codable, Sendable, Hashable {
    case connected
    case charging
    case inactive
}

public enum ConnectionType: String, Codable, Sendable, Hashable {
    case logiBolt
    case logiUnifying
    case razerHyperPolling
    case keychronUltraLink
    case bluetooth
    case usbWired
    case wirelessReceiver
    case builtIn
}

public enum DeviceCategory: String, Codable, Sendable, Hashable {
    case mouse
    case keyboard
    case headphones
    case gamepad
    case laptop
    case generic

    public var displayText: String {
        switch self {
        case .mouse: return "Mouse"
        case .keyboard: return "Keyboard"
        case .headphones: return "Headphones"
        case .gamepad: return "Gamepad"
        case .laptop: return "Mac"
        case .generic: return "Wireless Device"
        }
    }
}

public enum BatteryHealthLevel: String, Codable, Sendable, Hashable {
    case unavailable
    case good
    case fair
    case poor

    public var summaryTitle: String {
        switch self {
        case .good: return "Good"
        case .fair: return "Fair"
        case .poor: return "Poor"
        case .unavailable: return "Not available"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .good:
            return "Battery is healthy and operating near full capacity (≥\u{00A0}80%)."
        case .fair:
            return "Battery shows moderate wear with reduced maximum capacity (60–79%)."
        case .poor:
            return "Battery capacity is significantly degraded (<\u{00A0}60%)."
        case .unavailable:
            return "Overall battery health is not reported by this device."
        }
    }
}

public enum ThemeMode: String, Codable, Sendable, CaseIterable, Hashable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    public static func parse(_ raw: String?) -> ThemeMode {
        guard let raw else { return .system }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "light": return .light
        case "dark": return .dark
        default: return .system
        }
    }
}
