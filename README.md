<div align="center">
  <a href="https://tasto.dev">
    <img src="https://tasto.dev/apple-icon.png" alt="Tasto" width="104" height="104" />
  </a>
  <h1>Tasto for Mac</h1>
  <p>
    A native Classic Bluetooth HID Consumer Control remote for macOS 26+.
    <br />
    Control nearby iPhone, iPad, and Android volume &amp; media directly from your Mac keyboard — with zero companion app and zero typing focus loss.
  </p>
  <p>
    <a href="https://tasto.dev">Website</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="#controls--shortcuts">Shortcuts</a> ·
    <a href="#build--test">Build &amp; Test</a> ·
    <a href="https://discord.gg/CfDkVnH3V2">Discord</a>
  </p>
</div>

---

## Overview

Most macOS-to-phone Bluetooth utilities advertise as a full HID keyboard (`Usage Page 0x07`), which causes iOS and iPadOS to hide the on-screen keyboard and forces you to switch window focus before sending keys.

**Tasto** takes a narrower, protocol-native approach:

- **Pure Consumer Control (`Usage Page 0x0C`)**: Publishes a minimal 1-byte HID Input Report descriptor (`Volume Up 0xE9`, `Volume Down 0xEA`, `Mute 0xE2`, `Play/Pause 0xCD`, `Next 0xB5`, `Previous 0xB6`, `Stop 0xB7`, `Eject 0xB8`) under Class of Device `0x00250C` (Remote Control), leaving the iOS/iPadOS virtual keyboard intact.
- **Active `CGEventTap` Media Interception**: Intercepts modified `NX_SYSDEFINED` volume/media key events (`⌥`, `⌃`, or `⌃⌥`) from MacBook keys, Apple Magic Keyboards, and external rotary volume knobs without altering Mac volume or stealing focus.
- **Concurrent Multi-Device L2CAP Sessions**: Maintains independent Classic BT HID Control (`PSM 0x0011`) and Interrupt (`PSM 0x0013`) sessions with paced pulse queues (`28 ms` press / `32 ms` release gap), 0 ms target switching, and **Sync All** broadcast mode.
- **Zero Third-Party Dependencies**: Pure Swift 6 + SwiftUI + `IOBluetooth` + `CoreGraphics` + `SMAppService` targeting Apple silicon (`arm64`) and macOS 26+ Liquid Glass.

---

## Architecture

```text
  Mac Keyboard / Rotary Knob
              │
              ▼  NX_SYSDEFINED (⌥ / ⌃ / ⌃⌥ held)
   ┌─────────────────────────┐
   │   GlobalHotkeyMonitor   │  Active CGEventTap · hold-repeat & knob pacing
   └────────────┬────────────┘
                │  MediaCommand (Vol ±, Mute, Play/Pause, Next/Prev)
                ▼
   ┌─────────────────────────┐
   │   ClassicHIDTransport   │  SDP publish · HCI power & sleep/wake recovery
   │  (Out-of-process scan)  │  Serial per-session pulse queue (28ms / 32ms)
   └────────────┬────────────┘
                │  Classic Bluetooth HID · L2CAP PSM 0x0011 / 0x0013
                │  Report ID 1 · Usage Page 0x0C (Consumer Control, 8 bits)
                ▼
    iPhone · iPad · Android   (No companion app · Works locked · Virtual KB stays visible)
```

### Engineering Highlights

| Component | Implementation Detail |
| :--- | :--- |
| **HID Descriptor** | `Pure Consumer Remote` (`CoD 0x00250C`) by default; optional `CoD 0x002540` compatibility profile + `Eject (0xB8)` soft-keyboard toggle. |
| **Lifecycle Recovery** | Pure state machine (`HIDServiceLifecycleState`) handles Bluetooth HCI power cycles, macOS sleep/wake SDP teardown & delayed republish, publish retries, and targeted peer hydration. |
| **Isolated Discovery** | Enumerates paired Bluetooth devices out-of-process (`--list-paired-devices`) to avoid dual-mode BLE/Classic `IOBluetooth` state contamination on modern macOS. |
| **Privacy & Updates** | Strictly offline Bluetooth operation. Zero telemetry. Optional update check fetches `https://tasto.dev/version.json` via an ephemeral `URLSession` and only opens the hardcoded Creem portal URL. |

---

## Controls & Shortcuts

| Control | HID Usage (`0x0C`) | Default Shortcut | Notes |
| :--- | :---: | :--- | :--- |
| Volume Up | `0xE9` | <kbd>⌥</kbd> + Volume Up / Knob CW | Supports hold-to-repeat & fast rotary spins |
| Volume Down | `0xEA` | <kbd>⌥</kbd> + Volume Down / Knob CCW | Opposite-direction spin flushes stale queue |
| Mute | `0xE2` | <kbd>⌥</kbd> + Mute | Works with screen locked |
| Play / Pause | `0xCD` | <kbd>⌥</kbd> + Play/Pause | Targets active media app on remote device |
| Next / Previous Track | `0xB5` / `0xB6` | <kbd>⌥</kbd> + Next / Prev | Supports single target or **Sync All** |
| Keyboard Toggle | `0xB8` | Inspector button | Optional Eject toggle when using `0x002540` profile |

Modifier is configurable in Tasto between <kbd>⌥ Option</kbd>, <kbd>⌃ Control</kbd>, and <kbd>⌃⌥ Control + Option</kbd>.

---

## Build & Test

**Prerequisites:** Apple silicon Mac (M1+), **macOS 26.0+**, Xcode / Swift 6 toolchain.

```bash
git clone https://github.com/siyo-ch/tasto.git
cd tasto

# Build signed app bundle (Release)
bash scripts/build-app.sh release
open build/Tasto.app

# Run unit tests (media key timing, HID lifecycle state machine, update checker)
swift test
```

> [!IMPORTANT]
> **Permissions & Code Signing:** `scripts/build-app.sh` signs with your local `Apple Development` identity (unsandboxed, required for `CGEventTap` and Classic BT SDP publication) so macOS TCC retains Accessibility & Bluetooth trust across rebuilds. Set `TASTO_SIGN_IDENTITY=-` to force ad-hoc signing. If Accessibility stops intercepting after relocating or re-signing the app, remove `Tasto` from **System Settings → Privacy & Security → Accessibility** (`−`), re-add it, and relaunch.

---

## Prebuilt Notarized Binary

Tasto is **100% open source under GPL-3.0**. If you don't want to install Xcode or maintain local signing certificates, an Apple-notarized `.dmg` with free lifetime updates is available for **$5.99 (one-time)** at **[tasto.dev](https://tasto.dev)** — covering all your personal Macs and helping pay for the $99/yr Apple Developer Program membership.

---

## FAQ

<details>
<summary><strong>Why won't an already-paired phone connect?</strong></summary>
<br />
Mobile OSes cache SDP records from the initial pairing. Forget your Mac on the phone (and forget the phone on macOS), keep Tasto running so the HID SDP record is live, and re-pair via <strong>System Settings → Bluetooth</strong>. On Android (Xiaomi/vivo/etc.), verify <em>Input device</em> is enabled in the Mac's Bluetooth entry.
</details>

<details>
<summary><strong>Why is Tasto not on the Mac App Store?</strong></summary>
<br />
Global volume-key interception via an active <code>CGEventTap</code> and Classic Bluetooth HID SDP publication cannot run inside the Mac App Store App Sandbox. Tasto is distributed directly as a hardened, Apple-notarized binary.
</details>

<details>
<summary><strong>How does Tasto differ from KeyPad, Typeeto, or iPhone Mirroring?</strong></summary>
<br />
KeyPad/Typeeto emulate full keyboards (hiding iOS's soft keyboard and requiring focus switching). iPhone Mirroring locks the physical phone and needs an active window. Tasto is strictly a background HID media remote controlled via global shortcuts.
</details>

---

## License

GNU General Public License v3.0 — see [LICENSE](./LICENSE).
