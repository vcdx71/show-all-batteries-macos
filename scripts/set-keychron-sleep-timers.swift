#!/usr/bin/env swift
import CoreFoundation
import Foundation
import IOKit
import IOKit.hid

// Standalone macOS port of Scripts/Set-KeychronSleepTimers.ps1
// Reads or configures Keychron wireless Auto Backlight-Off (idle) and Auto Deep-Sleep timers over Raw HID (0xFF60/0x0061).
// Usage:
//   swift scripts/set-keychron-sleep-timers.swift --read-only
//   swift scripts/set-keychron-sleep-timers.swift --idle 120 --sleep 1200
//   swift scripts/set-keychron-sleep-timers.swift --reset-defaults

var idleSeconds = 120
var sleepSeconds = 1200
var readOnly = false
var resetDefaults = false

let args = Array(CommandLine.arguments.dropFirst())
var idx = 0
while idx < args.count {
    switch args[idx] {
    case "--read-only", "-r":
        readOnly = true
    case "--reset-defaults":
        resetDefaults = true
    case "--idle", "-i":
        idx += 1
        guard idx < args.count, let v = Int(args[idx]) else {
            fputs("Error: --idle requires an integer value in seconds.\n", stderr)
            exit(2)
        }
        idleSeconds = v
    case "--sleep", "-s":
        idx += 1
        guard idx < args.count, let v = Int(args[idx]) else {
            fputs("Error: --sleep requires an integer value in seconds.\n", stderr)
            exit(2)
        }
        sleepSeconds = v
    case "--help", "-h":
        print("""
        Usage: set-keychron-sleep-timers.swift [options]
          --read-only, -r       Read current timers without writing
          --idle <sec>, -i      Auto backlight-off timeout (5..65535, default 120)
          --sleep <sec>, -s     Auto deep-sleep timeout (60..65535, default 1200)
          --reset-defaults      Reset to factory defaults (idle=600s, sleep=7200s)
        """)
        exit(0)
    default:
        fputs("Unknown argument: \(args[idx])\n", stderr)
        exit(2)
    }
    idx += 1
}

if resetDefaults {
    idleSeconds = 600
    sleepSeconds = 7200
}

if !readOnly {
    if idleSeconds < 5 || idleSeconds > 65535 {
        fputs("Error: idle must be between 5 and 65535 (firmware minimum is 5 seconds).\n", stderr)
        exit(1)
    }
    if sleepSeconds < 60 || sleepSeconds > 65535 {
        fputs("Error: sleep must be between 60 and 65535 (firmware minimum is 60 seconds).\n", stderr)
        exit(1)
    }
    if sleepSeconds < idleSeconds {
        fputs("Error: sleep (\(sleepSeconds)) should be >= idle (\(idleSeconds)).\n", stderr)
        exit(1)
    }
}

final class RawHidHelper {
    let device: IOHIDDevice
    let cond = NSCondition()
    var queue: [[UInt8]] = []
    var buf: UnsafeMutablePointer<UInt8>?
    var runLoop: CFRunLoop?
    let ready = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)

    init?(device: IOHIDDevice) {
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return nil }
        self.device = device
        let allocated = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        allocated.initialize(repeating: 0, count: 64)
        self.buf = allocated
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, allocated, 64, { ctx, _, _, _, _, report, len in
            guard let ctx, len > 0 else { return }
            let h = Unmanaged<RawHidHelper>.fromOpaque(ctx).takeUnretainedValue()
            let pkt = Array(UnsafeBufferPointer(start: report, count: Int(len)))
            h.cond.lock()
            h.queue.append(pkt)
            h.cond.signal()
            h.cond.unlock()
        }, ptr)
        Thread {
            let rl = CFRunLoopGetCurrent()!
            self.runLoop = rl
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            self.ready.signal()
            CFRunLoopRun()
            IOHIDDeviceUnscheduleFromRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            self.stopped.signal()
        }.start()
        _ = ready.wait(timeout: .now() + .milliseconds(500))
    }

    func sendAndMatch(_ payload: [UInt8], cmd: UInt8, sub: UInt8, timeoutMs: Int = 1200) -> [UInt8]? {
        cond.lock(); queue.removeAll(); cond.unlock()
        var pkt = [UInt8](repeating: 0, count: 32)
        for i in 0..<min(payload.count, 32) { pkt[i] = payload[i] }
        let ok = pkt.withUnsafeBufferPointer { bp in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, bp.baseAddress!, 32) == kIOReturnSuccess
        }
        guard ok else { return nil }

        for _ in 0..<5 {
            let deadline = Date(timeIntervalSinceNow: Double(timeoutMs) / 1000.0)
            cond.lock()
            while queue.isEmpty {
                if !cond.wait(until: deadline) { cond.unlock(); return nil }
            }
            let r = queue.removeFirst()
            cond.unlock()
            if r.count >= 2 && r[0] == cmd && r[1] == sub { return r }
        }
        return nil
    }

    func close() {
        if let rl = runLoop { CFRunLoopStop(rl); _ = stopped.wait(timeout: .now() + .milliseconds(400)); runLoop = nil }
        if let allocated = buf {
            IOHIDDeviceRegisterInputReportCallback(device, allocated, 0, nil, nil)
            allocated.deallocate()
            buf = nil
        }
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey as String: 0x3434] as CFDictionary)
IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
defer { IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

let devices = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? []
guard let target = devices.first(where: { dev in
    let up = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
    let u = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0
    return up == 0xFF60 && u == 0x0061
}) else {
    fputs("Error: Keychron Raw HID (0xFF60/0x0061) device not found. Make sure the keyboard or Ultra-Link 8K receiver is connected and awake.\n", stderr)
    exit(1)
}

guard let hid = RawHidHelper(device: target) else {
    fputs("Error: Failed to open Keychron Raw HID interface. Close Keychron Launcher if open and check Input Monitoring permission.\n", stderr)
    exit(1)
}
defer { hid.close() }

let before = hid.sendAndMatch([0xA7, 0x0B], cmd: 0xA7, sub: 0x0B)
    ?? hid.sendAndMatch([0xA7, 0x0B], cmd: 0xA7, sub: 0x0B)
guard let before, before.count >= 7 else {
    fputs("Error: No response to sleep timer read (0xA7 0x0B). Tap a key on the keyboard to wake it and retry.\n", stderr)
    exit(1)
}
let curIdle = UInt16(before[3]) | (UInt16(before[4]) << 8)
let curSleep = UInt16(before[5]) | (UInt16(before[6]) << 8)
print(String(format: "Before: Auto Backlight-Off (idle) = %ds (%.2f min) | Auto Deep-Sleep = %ds (%.2f min)", curIdle, Double(curIdle) / 60.0, curSleep, Double(curSleep) / 60.0))

if readOnly { exit(0) }

let setCmd: [UInt8] = [
    0xA7, 0x0C,
    UInt8(idleSeconds & 0xFF), UInt8(idleSeconds >> 8),
    UInt8(sleepSeconds & 0xFF), UInt8(sleepSeconds >> 8)
]
guard let setResp = hid.sendAndMatch(setCmd, cmd: 0xA7, sub: 0x0C), setResp.count >= 3 else {
    fputs("Error: No response to sleep timer write (0xA7 0x0C).\n", stderr)
    exit(1)
}
if setResp[2] != 0 {
    fputs("Error: Firmware rejected sleep timer values (result=\(setResp[2])).\n", stderr)
    exit(1)
}

Thread.sleep(forTimeInterval: 0.15)
guard let after = hid.sendAndMatch([0xA7, 0x0B], cmd: 0xA7, sub: 0x0B), after.count >= 7 else {
    fputs("Error: Write succeeded, but verification read timed out.\n", stderr)
    exit(1)
}
let newIdle = UInt16(after[3]) | (UInt16(after[4]) << 8)
let newSleep = UInt16(after[5]) | (UInt16(after[6]) << 8)
print(String(format: "After : Auto Backlight-Off (idle) = %ds (%.2f min) | Auto Deep-Sleep = %ds (%.2f min)", newIdle, Double(newIdle) / 60.0, newSleep, Double(newSleep) / 60.0))
print("Raw verified response: " + after.prefix(9).map { String(format: "%02X", $0) }.joined(separator: "-"))
