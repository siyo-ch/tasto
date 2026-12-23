# AGENTS.md

Project guidelines, architecture invariants, and macOS/Bluetooth pitfalls for **Tasto** (Apple silicon · macOS 26+ Classic Bluetooth HID media/volume remote).

## Build & Run

```bash
pkill -x Tasto 2>/dev/null || true
bash scripts/build-app.sh        # debug (default)
open build/Tasto.app
```

- Release build: `bash scripts/build-app.sh release`
- Always terminate any previously running `Tasto` process before rebuilding and launching `build/Tasto.app` so LaunchServices does not reuse an older instance.
- `scripts/build-app.sh` compiles `Resources/Tasto.icon` via `xcrun actool` and prefers Developer ID Application, then Apple Development. Keep the same identity across builds to preserve TCC trust. Set `TASTO_SIGN_IDENTITY=-` only when forcing ad-hoc signing.

## Permissions & Code Signing

- **Accessibility (`CGEventTap`)**: `Sources/Tasto/GlobalHotkeyMonitor.swift` intercepts `NX_SYSDEFINED` media/volume keys via an active `CGEventTap` (and observes pass-through `flagsChanged` events) so modifier combinations (`⌥` / `⌃` / `⌃⌥` + volume/media keys or external rotary knobs) control remote devices without changing Mac volume or stealing focus. Because macOS suppresses hardware `NX_SYSDEFINED` auto-repeat while `Option` is held, keep the software hold-repeat timer active between `0x0A` (`keyDown`) and `0x0B` (`keyUp`) / modifier release.
- **KEYSME Lunar 01 on macOS 27.0.1**: `ioreg` shows Option in keyboard report 1 and volume usages in Consumer Control report 3. A WindowServer flags change was observed 0–50 ms after the first intercepted volume press, followed by Control Center handling subsequent steps. This timing alone cannot establish a physical release. Keep the short volume-only continuation in `MediaKeyEvent.swift` separate from hold-repeat. Only synthesize repeats with a live matching modifier and a held key. Leave ordinary F11/F12 untouched. Run `swift test` for the recorded timing regression.
- **HID pulse pacing (rotary knobs & hold-repeat)**: Never cancel a pending HID `RELEASE` to send `RELEASE` + `PRESS` back-to-back with 0 ms spacing — iOS/iPadOS coalesces <15 ms release gaps across Classic BT ACL intervals and drops subsequent steps. Keep the per-session serial queue in `Sources/Tasto/ClassicHIDTransport.swift` (`28 ms` press hold + `32 ms` release gap, flushing opposite-direction queued steps on reversal).
- **TCC persistence**: Changing the bundle path, signing certificate, or falling back to ad-hoc signing invalidates macOS Accessibility trust even if the toggle still looks enabled in System Settings. Re-grant by removing and re-adding `Tasto` in *System Settings → Privacy & Security → Accessibility*.
- **System Settings deep links**: Use `NSWorkspace.OpenConfiguration` with `activates = true` (and fallback URLs / error logging) when opening Bluetooth or Accessibility settings (`TastoApp.swift`, `GlobalHotkeyMonitor.swift`).

## Classic Bluetooth HID & macOS 27 `IOBluetooth` Invariants

- **Paired-device prerequisite**: `Sources/Tasto/ClassicHIDTransport.swift` only connects to devices already paired at the macOS Bluetooth level (`device.isPaired()`).
- **Keep paired-device enumeration out-of-process**: On macOS 27, enumerating dual-mode peers inside the main process can make `IOBluetoothDevice.isConnected()` report BLE state even after a Classic ACL link is established. Keep discovery isolated in the `--list-paired-devices` child process in `Sources/Tasto/PairedDeviceDiscovery.swift`; only pass `Codable` value types over stdout, and never run the raw executable outside its `.app` bundle. On macOS 27, avoid `IOBluetoothDevice.register(forConnectNotifications:)` in the main process because it enumerates BLE peripherals via `CBMsgIdRetrieveAddressForPeripheral` and can invalidate `isConnected()` results for dual-mode peers. Check the child-provided `pairedDevices` first and call `device.isPaired()` in-process only for unknown peers.
- **Classic device hygiene**: On macOS 27, `IOBluetoothCoreBluetoothCoordinator` automatically subscribes to BLE connection events. Background events can leave `_peripheral` set on a shared dual-mode `IOBluetoothDevice`. ACL open checks the Classic peer directly, but `isConnected()` and L2CAP open prefer the stale BLE state. Keep guarded +0 ObjC getters in `ClassicBluetoothBridge.swift`, unregister BLE events and clear stale peripherals asynchronously on `coordinatorQueue` before Classic opens, retries and closes. Never sync onto that queue or silently restart Tasto. Only the explicit Restart button may relaunch the app.
- **SDP & L2CAP ordering**:
  - Publish the HID SDP record (`IOBluetoothSDPServiceRecord`) *before* registering incoming L2CAP open notifications on PSM `0x0011` (Control) and `0x0013` (Interrupt) on the active main runloop.
  - Always open and confirm the Classic ACL connection (`openConnection`) *before* opening outgoing L2CAP channels; never call outgoing L2CAP when `device.isConnected()` is false (avoids synchronous baseband retry deadlocks on macOS 27).
  - Always re-attach `channel.setDelegate(self)` on the returned channel after `openL2CAPChannelAsync`, because macOS 27 may return a different channel instance.
- **Initial HID recovery** — On macOS 27, ghost incoming HID channels can cause `openL2CAPChannelAsync(PSM 17)` to fail with L2CAP error 454 while `IOBluetooth` logs `connectL2CAPCallback: (null)` and skips `l2capChannelOpenComplete`. Keep `HIDConnectionAttemptState`'s 2.5s watchdog for pre-connected/fast ACLs or PSM 19 and bounded reset/retry in `ClassicHIDTransport.swift`. Run synchronous `device.closeConnection()` only on `session.writeQueue`, never on `@MainActor`.
- **HID Profile Mode & Soft Keyboard (`Eject 0xB8`)**:
  - Default `pureConsumerRemote` (`CoD 0x00250C`, subclass `0x0C`) keeps the iOS/iPadOS on-screen virtual keyboard visible.
  - Switching to `pureConsumerKeyboardCoD` (`0x002540`) restarts SDP and disconnects active sessions. Because macOS caps `setClassOfDevice` duration (30–120s), keep the 60s refresh timer active. If a remote phone caches old SDP/CoD metadata after switching modes, forget and re-pair on the phone.
  - The inspector **Keyboard** (`ejectKeyboardToggle`) action sends Consumer Usage `0xB8` (Eject); it only affects a connected iOS/iPadOS device whose virtual keyboard is currently suppressed by a hardware keyboard profile.

## SwiftUI & macOS 26/27 Liquid Glass UI Pitfalls

- **`MenuBarExtra(.window)` resizing**: macOS `MenuBarExtraWindow` expands when dynamic content grows (e.g., opening the Settings inspector) but fails to shrink back when collapsed, vertically centering shorter `.fixedSize` content and exposing transparent gaps above and below. Keep `PopoverWindowSizer` (`Sources/Tasto/DesignSystem.swift`) wired to `GeometryReader` for `surface == .popover` so the window frame shrinks cleanly, releases latched `contentMinSize`/`minSize`, preserves the top-edge anchor (`maxY`) right below the menu bar, and calls `invalidateShadow()`.
- **Popup menus on Liquid Glass buttons**: Never use `.overlay { Menu { ... } label: { Color.clear } .menuStyle(.borderlessButton) .opacity(0.02) }`. On macOS 26/27, an empty `Color.clear` borderless menu collapses to ~`6×14pt` and low alpha causes AppKit `NSView.hitTest` to skip it completely. Always reuse `NativePopupMenuButton` (`Sources/Tasto/DesignSystem.swift`) — a real `.plain` SwiftUI `Button` with interactive `.tastoLiquidGlass(...)` presenting a native AppKit `NSMenu` via a flipped, non-hit-testing anchor view (used by `+` and the `⌥` modifier keycap).
- **Disabled state on Liquid Glass**: Outer `.opacity(...)` applied outside `.tastoLiquidGlass(...)` / `.glassEffect(...)` does not visually dim foreground text/icons on macOS 26/27. Always switch `foregroundStyle` inside the button label (e.g., `palette.textTertiary.opacity(0.65)`) alongside `interactive: isEnabled` and `.disabled(!isEnabled)`.
- **Hit-testing hygiene**: Keep `.allowsHitTesting(false)` on decorative `.overlay(shape.strokeBorder(...))` layers and background `NSViewRepresentable` helpers (`VisualEffectBackdrop`, `MainWindowConfigurator`, `PopoverWindowSizer`).
- **Action feedback**: Inspector utility buttons (`Keyboard`, `Refresh`, `Bluetooth`) should always provide immediate visual/haptic feedback and log user-initiated refreshes/settings launches to `LogStore`.

## Release & Distribution

- **Direct distribution only (no App Sandbox)**: Active `CGEventTap` volume interception and Classic Bluetooth HID SDP publication require an unsandboxed app, which is incompatible with Mac App Store sandboxing. Ship pure **`arm64` (Apple silicon · macOS 26+)** signed with **Developer ID Application** + **Hardened Runtime** + **Apple Notarization** in a `.dmg`.
- **Sparkle updates (`Sources/Tasto/UpdateChecker.swift`)**:
  - Start one standard updater in the application bundle. Keep XCTest and command-line helpers free of update checks. Sparkle owns scheduling and the controls in Settings → General.
  - Keep the HTTPS appcast URL and public EdDSA key in `Resources/Info.plist`. Sign the final update archive with the corresponding Keychain key. Never commit private keys or open download URLs from legacy JSON.
  - Both builds use `scripts/sparkle.sh` to embed Sparkle and sign helpers, the framework and then the app. Reserve `--deep` for signature verification.
- **Launch at Login (`Sources/Tasto/LaunchAtLoginController.swift`)**: Managed natively via `SMAppService.mainApp`; requires running the signed `.app` from `/Applications` for full system registration.
- **One-command notarized release (`scripts/release-dmg.sh`)**:
  - Local dry-run check (before Developer ID certificate): `bash scripts/release-dmg.sh --unsigned-local`
  - Signed & notarized release: `TASTO_DEVELOPER_ID="Developer ID Application: ..." TASTO_NOTARY_PROFILE="tasto-notary" bash scripts/release-dmg.sh`
  - Enforces `lipo -info` (`arm64`), `vtool` (`minos 26.0`), `otool -L` (Apple system libraries and bundled Sparkle), `codesign --verify --deep --strict`, `notarytool`, `stapler`, and `spctl --assess`.

## Tasto Repo v1.0 Release Checklist (App-Only)

- [x] Apple silicon (`arm64`) + `macOS 26.0+` target (`Package.swift`, `Resources/Info.plist`, `scripts/build-app.sh`)
- [x] Sparkle update checks in Settings → General and unit tests
- [x] Native Launch at Login (`LaunchAtLoginController.swift`, `SMAppService.mainApp`)
- [x] Release packaging & notarization script (`scripts/release-dmg.sh`) + `CFBundleShortVersionString = 1.0.0`
- [x] Open-source compliance (`LICENSE` GPL-3.0 + public `README.md` + git history secret/path scan)
- [ ] Run `Tasto` daily as primary utility for 1–2 days (sleep/wake reconnect, rotary knob, `Sync All`, HUD)
- [ ] Test target devices on real hardware: **iPhone** (locked + on-screen keyboard stays visible), **iPad** (multi-device + `Sync All`), and **1 real Android phone** (Classic HID `0x0C`)
- [ ] Once Apple Developer enrollment approves: install `Developer ID Application` cert (export & back up `.p12` + password offline so future updates keep the same TCC trust), store `notarytool` keychain profile, and run `bash scripts/release-dmg.sh` to produce notarized `Tasto-1.0.0-arm64.dmg`
- [ ] Clean-room Gatekeeper check: open notarized `.dmg` in a fresh macOS user account (with `com.apple.quarantine`, without Xcode), verify zero Gatekeeper warning + Launch at Login + permissions flow
- [ ] Quick 5-min Bluetooth pairing sanity test with 1–2 friends on macOS 26 (Tahoe) Apple silicon Mac
- [ ] Capture 2–3 light/dark high-res screenshots (menu bar popover + HUD) for `README.md` & press kit, then switch `siyo-ch/tasto` repo visibility to **Public** on launch day
