import Foundation

public protocol DeviceProvider: Sendable {
    func pollDevices() async -> [DeviceInfo]
    func pollDevices(forceRefresh: Bool) async -> [DeviceInfo]
    func setScanningPaused(_ paused: Bool)
    func stop()
}

public extension DeviceProvider {
    func pollDevices(forceRefresh: Bool) async -> [DeviceInfo] {
        await pollDevices()
    }

    func setScanningPaused(_ paused: Bool) {}

    func stop() {}
}
