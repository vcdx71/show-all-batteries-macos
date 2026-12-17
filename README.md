# Show All Batteries for macOS

A native Swift 6 / SwiftUI / AppKit macOS 15+ port of **[blarblarblar/show-all-batteries](https://github.com/blarblarblar/show-all-batteries)** (`v2.0.2`), created by **Blair ([@blarblarblar](https://github.com/blarblarblar))**.

> **Huge credit to Blair ([@blarblarblar](https://github.com/blarblarblar))!**
> Everything that makes this app great — the original design language, hardware protocol research (Logitech HID++, Razer 90-byte HID, Keychron Ultra-Link 8K & Raw HID, Apple Continuity BLE TLV decoding), colorway/SKU identity catalogs, 3-pose device artwork, CC/CV charging estimator, 30-day battery history & sleep-gap discharge insights, custom device aliases, 7-day recently inactive device history, low/full alert engine, companion app guidance, selectable tray icon styles (including Monochrome Cells), and the glanceable inline battery strip — comes directly from Blair's original Windows 11 project at **[github.com/blarblarblar/show-all-batteries](https://github.com/blarblarblar/show-all-batteries)**. This repository is strictly a macOS port published with Blair's permission so Mac users can enjoy the same experience natively. Please star and support the original repository!

Monitors live battery levels, charging status, CC/CV time-to-full estimates, rolling 30-day battery history & discharge insights, and battery health across wireless peripherals from a sleek dashboard window and dynamic menu bar flyout — engineered with idle-aware RF throttling so connected mice and keyboards sleep normally without extra battery drain.

## Credits & Upstream Attribution

- **Original Author & Creator:** **Blair ([@blarblarblar](https://github.com/blarblarblar))** — author of [blarblarblar/show-all-batteries](https://github.com/blarblarblar/show-all-batteries) (synced through `v2.0.2` @ `0975df2`).
- **Original Assets & Artwork:** All device artwork PNGs (`Sources/ShowAllBatteriesCore/Resources/Devices/`) and the app icon (`app_icon.png`) originate from `blarblarblar/show-all-batteries` and belong to the upstream project (included here with permission).
- **Upstream License Note:** Upstream currently does not ship a `LICENSE` file; please check [blarblarblar/show-all-batteries](https://github.com/blarblarblar/show-all-batteries) or reach out to `@blarblarblar` before redistributing derived work or artwork.

## Features

- **Unified Multi-Protocol macOS Hardware Monitoring**
  - **Logitech HID++ 2.0 (`IOKit.hid`)**: Logi Bolt (`0xC548`), Unifying (`0xC52B`/`0xC532`), Lightspeed receivers, and direct USB connections — reads receiver-local `0xB5` pairing & live Bolt link-presence tables (`0x50+slot` bit 6, zero RF traffic, skipping `0x60+slot` name re-reads for already-resolved serials and deduplicating same-serial multi-slot pairings), recovers waking mice immediately with PID catalog name fallback, keeps active Bolt devices `Connected` under bounded `15s → 30s → 60s` contention backoff alongside Logi Options+ / `openlogi-agent` / BetterMouse, handles both single- and split-collection `IOHIDDevice` descriptors with full queue drain and confirmation re-reads, Feature `0x0003` PID & `extendedModelId` colorways, unified (`0x1004`) and legacy (`0x1000`) battery status, rotating `SwId` (`0x09`–`0x0F`) crosstalk protection, strict `0x1004 get_status` validation (rejecting `get_capabilities` `0x0F` frames), and single-poll drop confirmation.
  - **Razer 90-Byte HID Protocol (`IOKit.hid`)**: HyperPolling Wireless Dongles & USB-C wired modes (DeathAdder V4/V3 Pro, Viper V3/V2 Pro, Basilisk V3 Pro, standalone HyperPolling dongle), normalizing macOS's 90-byte unnumbered feature reports, verifying transaction/class/command/XOR CRC, filtering wireless `0x00` sleep sentinels, and confirming sudden `>15%` drops.
  - **Keychron Ultra-Link 8K, Keychron Link (`0xD030`) & Raw HID (`IOKit.hid`)**: Reads `0xFFC1` (`0xB5/0x03 → 0xB6/0x03`) and Keychron Link `0xFF60/0x0061` (`0xB2` `FR_GET_STATE` / `0xB3` `FR_GET_FW_VERSION`) receiver-local paired slots & live online/asleep state with zero RF overhead, wireless mouse battery (`0xB3/0x06 → 0xB4/0x06`), and optional `0xA4` (`KC_GET_BATTERY`) keyboard battery with 3-sample median ADC jitter smoothing (reusing a single HID session and caching unsupported devices to stay clear of Keychron Launcher). Includes `scripts/set-keychron-sleep-timers.swift` (port of Blair's `Set-KeychronSleepTimers.ps1`).
  - **Bluetooth, IORegistry & Apple Continuity BLE**: Zero-latency `IORegistry` `BatteryPercent` (Apple Magic peripherals, BLE HID mice/keyboards, controllers), `IOBluetoothDevice.pairedDevices()`, throttled `system_profiler SPBluetoothDataType -json` (120 s background interval with immediate async refresh on paired connection-set changes, including exact 1%-step AirPods Left / Right / Case levels), and passive `CoreBluetooth` Apple Continuity TLV BLE decoding (`0x004C` / `0x07 0x19`) with zero-allocation ambient packet filtering and lazy diagnostic hex formatting for AirPods Pro 3 (`L / R / Case`, 3-pose photorealistic artwork), AirPods Max Lightning & USB-C (all 9 anodized colorway grades rendered via CoreGraphics/ImageIO, including `0x10` Silver mapping), plus Bluetooth SIG BAS v1.1 health parsers (`0x2BEA` / `0x2BEB`).
  - **Optional Mac Internal Battery**: Toggleable in Settings (`AppleSmartBattery` live capacity health % and cycle count; off by default to match upstream), plus an **Exclude Mac Battery from Menu Bar Icon** toggle so docked MacBooks stay visible in the dashboard without locking the menu bar icon to a permanent charging bolt.
- **Battery-Friendly RF Polling & Idle Sleep Protection**
  - Over-the-air dongle battery queries are throttled per device (**5 min** for wireless mice and **15 min** for Keychron `0xA4` keyboards while discharging, **1 min** while charging, immediate on initial connect, deep-sleep wake, USB hotplug, or manual **Refresh / `⌘R`**).
  - Per-category host input idle checks (`CGEventSource` mouse vs. keyboard idle time, with `IOHIDSystem` `HIDIdleTime` fallback) skip all RF queries while you are idle (`≥ 90 s` mouse, `≥ 60 s` keyboard) — so peripherals still enter deep sleep overnight even when display/system sleep assertions keep your Mac awake.
  - Receiver pairing tables (including empty slots) are cached for 10 min (`30 s` when a receiver has 0 discovered devices), parallel `IOHIDManager` enumerations are coalesced across a 2 s window with per-attach `IORegistryEntryID` descriptor caching, and `IOHIDDevice` handles are opened lazily so throttled/idle ticks spawn zero threads and emit zero packets.
  - Automatically drops to background cadence when unfocused or occluded, pauses polling and BLE scanning while the display is asleep or locked, and only pulses the charging halo when the window is focused and a device is actively charging below 100%.
- **Menu Bar Flyout, Selectable Retina Status Icon Styles & Glanceable Inline Battery Strip**
  - Four selectable high-DPI menu bar icon styles in Settings (**Retro Cells**, **Fluent Spectrum**, **Monochrome Cells**, and **Classic Rainbow**) with automatic light/dark macOS menu bar adaptation, live 5%-bucketed battery level, charging bolt, and Low/Critical badge dot, value-cached with debounced appearance tracking (zero multi-display replicant redraw spin).
  - Optional **Inline Battery Strip**: a razor-thin, zero-animation, non-focus-stealing floating pill docked below the macOS menu bar displaying up to 6 active device silhouettes + live tabular percentages (`+N` overflow), horizontal drag-to-reposition with persisted right-edge offset, fullscreen auto-hide, configurable left-click action (**Toggle Flyout** or **Open Dashboard**), and quick right-click context menu.
  - Left-click on the menu bar icon opens the minimalist icon-first popover flyout; double-click opens the Dashboard; right-click opens a quick menu. Closing the Dashboard hides cleanly to the menu bar.
- **Custom Device Aliases & 7-Day Recently Inactive Devices**
  - Rename any device inline on its Detail page (up to 48 characters, with 1-click Reset and subtle hardware-name subtitle) — custom aliases propagate across Dashboard cards, sidebar, menu bar flyout, menu bar tooltip, inline battery strip, and battery notices while keeping hardware matching, icons, and history keyed to the real device name.
  - Toggle **Show Inactive** in the Dashboard header (synced with Settings) to surface recently disconnected or sleeping devices seen within the last 7 days in a visually separated muted section with last-known charge and relative `"Last seen …"` timestamps — while alerts, menu bar icon state, and the inline strip stay strictly active-only.
- **30-Day History, Sleep-Gap Discharge Insights & Adaptive Battery Health**
  - Debounced rolling 30-day history saved to `~/Library/Application Support/ShowAllBatteries/battery_history.json`, recording `SystemSleepGap` markers across Mac sleep/wake cycles so overnight sleep gaps cleanly split active discharging segments in `O(N + G)` without distorting drain rates or ETAs, plus `RecentDeviceSnapshot` persistence for the 7-day inactive view.
  - Interactive `24H` / `7D` / `30D` Canvas trend chart with segmented On-Battery / Charging gradient fills and hover crosshair tooltip.
  - Adaptive Light/Dark 3-card Battery Health section (`Good` ≥ 80%, `Fair` 60–79%, `Poor` < 60%, max capacity with 80% tick, cycle count).
- **Floating Non-Focus-Stealing Notices (Fullscreen & Focus Aware)**
  - Top-right `NSPanel` notice stack for Gentle (`< 25%`, 60 min), Critical (`< 10%`, 15 min, immediate escalation, optional alert sound), and Full Charge target (`70–100%`, once per session, no startup spam).
  - Hover pauses auto-dismiss; clicking inspects the device; auto-dismisses when plugged in, recovered, or disconnected; deferred during fullscreen apps/games, lock screen, and Focus/Do Not Disturb.
- **Companion App Duplicate Alert Guidance**
  - Detects installed/running macOS companion apps (**Logi Options+**, **Logitech G HUB**, **Razer Synapse**, **Keychron Launcher**, **AirBuddy**, **MagicPods**, **Corsair iCUE**, **SteelSeries GG**, and **macOS Bluetooth Notifications**) with a dismissible new-device InfoBar, local silence tracking, app launcher, and 1-click shortcut to **System Settings → Notifications**.
- **Native macOS Integration**
  - Launch at Login via `SMAppService.mainApp` (when installed as `.app`), `IOHIDManager` USB/BT hotplug notifications, `NSWorkspace.willSleepNotification` / `didWakeNotification` sleep-gap recording and single coalesced 2 s post-wake rescan (absorbing duplicate wake and USB/BT re-enumeration storms), and POSIX `flock` + `DistributedNotificationCenter` single-instance enforcement.

## Keychron 2.4 GHz Keyboard Battery Support (`0xA4`)

Stock Keychron **QMK** and **ZMK** wireless firmware does **not** currently expose keyboard battery percentage over 2.4 GHz receivers (`Keychron Link` `3434:D030` or `Ultra-Link 8K` `3434:D028`) — the receiver reports paired model IDs and live Connected/Asleep state, so stock keyboards appear cleanly without a `%` reading until switched to Bluetooth or updated with battery-reporting firmware.

**No custom keyboard firmware binaries or patches are distributed in this repo.** To support getting official 2.4 GHz battery telemetry shipped directly by Keychron, follow or upvote Blair's open feature request:

- **Blair's feature request:** [Keychron/qmk_firmware#546 — *Expose Ultra 8K keyboard battery over 2.4 GHz Ultra-Link 8K (+ Q11 Ultra ZMK shield)*](https://github.com/Keychron/qmk_firmware/issues/546)
- **Related community QMK Raw HID battery threads/PRs:**
  - [Keychron/qmk_firmware#471 — *Host-readable battery over raw HID (+ wireless push for the 2.4GHz dongle)*](https://github.com/Keychron/qmk_firmware/issues/471)
  - [Keychron/qmk_firmware#504 — *Add wireless battery reporting to Keychron raw HID*](https://github.com/Keychron/qmk_firmware/pull/504)
  - [Keychron/qmk_firmware#477 — *Add K10 HE battery report over raw HID*](https://github.com/Keychron/qmk_firmware/pull/477)

### What firmware needs in order to report battery to Show All Batteries

Show All Batteries already probes Raw HID opcode **`0xA4` (`KC_GET_BATTERY`)** on Usage Page `0xFF60` / Usage `0x0061` (and automatically caches unsupported boards so it stops probing stock firmware). For a Keychron QMK board over 2.4 GHz to report live battery `%` and charging state, its firmware needs:

1. **A `KC_GET_BATTERY` (`0xA4`) Raw HID command handler** (`keychron_raw_hid.c` / `.h`) replying with `[0xA4, percent (0–100), millivolts_lo, millivolts_hi, charging_state (0=discharging, 1=charging, 2=full), transport, pid_lo, pid_hi]`.
2. **Wireless Raw HID dispatch enabled** in `wireless.c` (`EVT_RAW_HID` → `raw_hid_receive` / `kc_raw_hid_rx`) — some Keychron QMK snapshots ship with a guard typo (`WILRESS_RAW_ENABLE`) that keeps wireless Raw HID disabled over 2.4 GHz.
3. **Sleep-timer preservation** — skipping `lpm_timer_reset()` when handling `0xA4` avoids resetting the low-power idle timer inside QMK, and keeping host polling throttled/idle-gated (built into this app) prevents the radio interrupt pin from waking the MCU out of `PM_STOP`.

*(If you prefer stock firmware right now, switching your Keychron keyboard to **Bluetooth** mode provides native battery `%` out of the box via macOS Bluetooth/IORegistry.)*

## Build & Install

```bash
# Run unit & protocol test suite
swift test

# Build dist/ShowAllBatteries.app (release, ad-hoc codesigned by default)
./scripts/bundle.sh

# Build and install directly to /Applications/ShowAllBatteries.app
INSTALL_TO_APPLICATIONS=1 ./scripts/bundle.sh

# Sign with a persistent Apple Development cert so macOS Input Monitoring & Bluetooth
# permissions survive rebuilds (or save DEFAULT_SIGN_CN="..." in gitignored .signing.local)
SIGN_CN="Apple Development: Your Name (TEAMID)" INSTALL_TO_APPLICATIONS=1 ./scripts/bundle.sh

# Build universal (arm64 + x86_64) zip + DMG release package
UNIVERSAL=1 PACKAGE_RELEASE=1 ./scripts/bundle.sh
```

## Permissions on macOS

- **Input Monitoring** (*System Settings → Privacy & Security → Input Monitoring*): Required by `IOKit.hid` to open vendor raw HID interfaces for Logitech USB receivers, Razer dongles, and Keychron Raw HID. Standard `IORegistry` Bluetooth HID battery readings work without it.
- **Bluetooth** (*System Settings → Privacy & Security → Bluetooth*): Enables passive `CoreBluetooth` Apple Continuity BLE scanning inside `ShowAllBatteries.app` (configured with `NSBluetoothAlwaysUsageDescription`).

> **Tip:** Ad-hoc codesigning (`-`) generates a new CDHash on every rebuild, which requires toggling Input Monitoring off/on in System Settings after updates. Signing with a local Apple Development certificate (`SIGN_CN` or `SIGN_IDENTITY`, or a gitignored `.signing.local` file containing `DEFAULT_SIGN_CN="..."`) keeps macOS TCC grants intact across rebuilds.

## Command-Line Options

| Flag | Description |
| --- | --- |
| `--startup` / `--minimized` | Launch silently into the menu bar |
| `--diag` | Run hardware, permission, Bluetooth & Apple BLE beacon discovery (`diag_output.txt`) |
| `--test-alerts` | Run built-in alert, BLE, hardware identity & color-grading self-tests (`alert_test_output.txt`) |
| `--theme <System\|Light\|Dark>` | Override persisted theme mode |
| `--instance-key <suffix>` | Isolate single-instance lock key |
| `--exit-after-ms <ms>` | Auto-exit after N milliseconds |
| `--capture <dir>` | Render 2x Retina PNG screenshots of UI views into `<dir>` and exit |

## Keychron Sleep Timer Utility

```bash
swift scripts/set-keychron-sleep-timers.swift --read-only
swift scripts/set-keychron-sleep-timers.swift --idle 120 --sleep 1200
swift scripts/set-keychron-sleep-timers.swift --reset-defaults
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `Esc` / `⌘[` | Back to All Devices |
| `⌘R` | Refresh devices now (bypasses RF throttle) |
| `⌘P` | Toggle Preview States |
| `⌘⇧S` | Toggle sidebar navigation pane |
| `⌘,` | Open Settings |
| `⌘W` | Close window to menu bar |
| `⌘Q` | Quit Show All Batteries |

## Data Storage

Persisted files live in `~/Library/Application Support/ShowAllBatteries/`:
- `settings.json`
- `battery_history.json`
- `device_identities.json`
- `icon_cache/` (cached anodized AirPods Max colorway PNGs)
