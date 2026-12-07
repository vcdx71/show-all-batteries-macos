import Foundation

/// Represents a companion app or macOS notification source (e.g., Logi Options+, Razer Synapse,
/// AirBuddy, macOS Bluetooth) that may emit duplicate battery/charging alerts alongside Show All Batteries.
public struct CompanionAppAlertSource: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let categoryLabel: String
    public let description: String
    public let inAppGuidance: String
    public let bundleIdentifiers: [String]
    public let launchApplicationPath: String?
    public let isPreviewSimulated: Bool
    public let supportsDirectSystemMute: Bool
    public var isMuted: Bool
    public var statusMessage: String?

    public init(
        id: String,
        displayName: String,
        categoryLabel: String = "Companion App",
        description: String,
        inAppGuidance: String,
        bundleIdentifiers: [String] = [],
        launchApplicationPath: String? = nil,
        isPreviewSimulated: Bool = false,
        supportsDirectSystemMute: Bool = false,
        isMuted: Bool = false,
        statusMessage: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.categoryLabel = categoryLabel
        self.description = description
        self.inAppGuidance = inAppGuidance
        self.bundleIdentifiers = bundleIdentifiers
        self.launchApplicationPath = launchApplicationPath
        self.isPreviewSimulated = isPreviewSimulated
        self.supportsDirectSystemMute = supportsDirectSystemMute
        self.isMuted = isMuted
        self.statusMessage = statusMessage
    }

    public var canLaunchApp: Bool {
        guard let path = launchApplicationPath else { return false }
        return !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var statusBadgeText: String {
        isMuted ? "Marked Silenced" : "May Show Duplicate Alerts"
    }

    public var actionButtonText: String {
        isMuted ? "Re-enable" : (supportsDirectSystemMute ? "Mute Alerts" : "Mark Silenced")
    }
}
