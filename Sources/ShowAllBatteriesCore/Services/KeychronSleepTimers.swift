import Foundation

/// Reads and updates Keychron wireless idle (backlight-off) and deep-sleep timers over
/// Keychron Raw HID (`0xFF60` / `0x0061`) using commands `0xA7 0x0B` (read) and `0xA7 0x0C` (write).
public enum KeychronSleepTimers {
    public static let defaultIdleSeconds: UInt16 = 600
    public static let defaultSleepSeconds: UInt16 = 7200

    public struct Reading: Sendable, Equatable {
        public let idleSeconds: UInt16
        public let sleepSeconds: UInt16
        public let rawPrefixHex: String
    }

    public enum TimerError: Error, LocalizedError, Sendable {
        case invalidIdle(Int)
        case invalidSleep(Int)
        case sleepLessThanIdle(idle: Int, sleep: Int)
        case deviceNotFound
        case openFailed
        case readTimedOut
        case writeTimedOut
        case firmwareRejected(UInt8)
        case verifyTimedOut

        public var errorDescription: String? {
            switch self {
            case .invalidIdle:
                return "Idle seconds must be between 5 and 65535 (firmware minimum is 5 seconds)."
            case .invalidSleep:
                return "Sleep seconds must be between 60 and 65535 (firmware minimum is 60 seconds)."
            case .sleepLessThanIdle(let i, let s):
                return "Sleep seconds (\(s)) should be greater than or equal to idle seconds (\(i))."
            case .deviceNotFound:
                return "Keychron Raw HID (0xFF60/0x0061) device not found. Make sure the keyboard or Ultra-Link 8K receiver is connected and awake."
            case .openFailed:
                return "Failed to open Keychron Raw HID interface. Close Keychron Launcher if open and grant Input Monitoring permission if prompted."
            case .readTimedOut:
                return "No response to sleep timer read (0xA7 0x0B). Tap a key on the keyboard to wake it and retry."
            case .writeTimedOut:
                return "No response to sleep timer write (0xA7 0x0C)."
            case .firmwareRejected(let code):
                return "Firmware rejected sleep timer values (result=\(code))."
            case .verifyTimedOut:
                return "Write succeeded, but verification read timed out."
            }
        }
    }

    public static func validate(idleSeconds: Int, sleepSeconds: Int) throws -> (UInt16, UInt16) {
        guard (5...65535).contains(idleSeconds) else { throw TimerError.invalidIdle(idleSeconds) }
        guard (60...65535).contains(sleepSeconds) else { throw TimerError.invalidSleep(sleepSeconds) }
        guard sleepSeconds >= idleSeconds else { throw TimerError.sleepLessThanIdle(idle: idleSeconds, sleep: sleepSeconds) }
        return (UInt16(idleSeconds), UInt16(sleepSeconds))
    }

    public static func buildWritePacket(idleSeconds: UInt16, sleepSeconds: UInt16) -> [UInt8] {
        var pkt = [UInt8](repeating: 0, count: 33)
        pkt[0] = 0x00
        pkt[1] = 0xA7
        pkt[2] = 0x0C
        pkt[3] = UInt8(idleSeconds & 0xFF)
        pkt[4] = UInt8(idleSeconds >> 8)
        pkt[5] = UInt8(sleepSeconds & 0xFF)
        pkt[6] = UInt8(sleepSeconds >> 8)
        return pkt
    }

    public static func parseReadResponse(_ resp: [UInt8]) -> Reading? {
        guard resp.count >= 8, resp[1] == 0xA7, resp[2] == 0x0B else { return nil }
        let idle = UInt16(resp[4]) | (UInt16(resp[5]) << 8)
        let sleep = UInt16(resp[6]) | (UInt16(resp[7]) << 8)
        let hex = resp.prefix(10).map { String(format: "%02X", $0) }.joined(separator: "-")
        return Reading(idleSeconds: idle, sleepSeconds: sleep, rawPrefixHex: hex)
    }

    public static func execute(
        readOnly: Bool,
        idleSeconds: UInt16,
        sleepSeconds: UInt16,
        transport: HidTransport = IOKitHidTransport.shared
    ) throws -> (before: Reading, after: Reading?) {
        let devices = transport.enumerateDevices(vendorId: KeychronHidProvider.keychronVid)
        guard let desc = devices.first(where: { $0.supportsUsage(page: 0xFF60, usage: 0x0061) }) else {
            throw TimerError.deviceNotFound
        }
        guard let session = transport.openReadWrite(desc) else {
            throw TimerError.openFailed
        }
        defer { session.close() }

        guard let beforeResp = sendAndMatch(session: session, payload: [0x00, 0xA7, 0x0B], expectCmd: 0xA7, expectSub: 0x0B),
              let before = parseReadResponse(beforeResp) else {
            throw TimerError.readTimedOut
        }

        if readOnly {
            return (before, nil)
        }

        let setCmd = buildWritePacket(idleSeconds: idleSeconds, sleepSeconds: sleepSeconds)
        guard let setResp = sendAndMatch(session: session, payload: setCmd, expectCmd: 0xA7, expectSub: 0x0C),
              setResp.count >= 4 else {
            throw TimerError.writeTimedOut
        }
        if setResp[3] != 0 {
            throw TimerError.firmwareRejected(setResp[3])
        }

        Thread.sleep(forTimeInterval: 0.15)

        guard let afterResp = sendAndMatch(session: session, payload: [0x00, 0xA7, 0x0B], expectCmd: 0xA7, expectSub: 0x0B),
              let after = parseReadResponse(afterResp) else {
            throw TimerError.verifyTimedOut
        }
        return (before, after)
    }

    private static func sendAndMatch(
        session: HidDeviceSession,
        payload: [UInt8],
        expectCmd: UInt8,
        expectSub: UInt8,
        timeoutMs: Int = 500
    ) -> [UInt8]? {
        session.drainInput(maxPackets: 16)
        var pkt = [UInt8](repeating: 0, count: 33)
        for i in 0..<min(payload.count, 33) { pkt[i] = payload[i] }
        guard session.writeOutputReport(pkt) else { return nil }

        for _ in 0..<5 {
            guard let r = session.readInputReport(timeoutMs: timeoutMs) else { return nil }
            if r.count >= 3 && r[1] == expectCmd && r[2] == expectSub {
                return r
            }
        }
        return nil
    }
}
