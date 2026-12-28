<div align="center">
  <a href="https://tasto.dev"><img src="https://tasto.dev/apple-icon.png" alt="Tasto" width="88" height="88"></a>
  <h1>Tasto</h1>
  <p>Hold <kbd>⌥ Option</kbd> and press your Mac’s volume or media keys to control a nearby iPhone, iPad, or Android device without installing a companion app, losing focus, or hiding the on-screen keyboard.</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-26%2B-24292f" alt="macOS 26+">
    <img src="https://img.shields.io/badge/Apple-Silicon-24292f" alt="Apple Silicon">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-276749" alt="GPL-3.0"></a>
    <a href="Package.swift"><img src="https://img.shields.io/badge/Swift-6-e34c26" alt="Swift 6 toolchain"></a>
  </p>
  <p>&nbsp;<a href="#quick-start">Quick Start</a>&emsp;<a href="#shortcuts">Shortcuts</a>&emsp;<a href="#how-it-works">How It Works</a>&nbsp; &nbsp;<a href="#build--test">Build</a>&nbsp;&nbsp;&nbsp;&nbsp;<a href="https://tasto.dev/blog">Blog</a>&nbsp;</p>
</div>

<p align="center">
  <a href="https://tasto.dev">
    <img src="docs/images/tasto-preview.jpg" width="840" alt="Tasto on a Mac adjusting music volume on an iPhone">
  </a>
  <br>
  <a href="https://tasto.dev">Try the interactive demo on tasto.dev</a>
</p>

## Quick Start

The [official Apple-notarized app](https://tasto.dev/#pricing) is free for **5 days of actual use**. Only days when you successfully send a remote command count. A **$5.99 one-time purchase** unlocks up to three personal Macs. Activate once on each Mac, then use it offline. To move a seat, deactivate the old Mac in **Settings → General → License**.

The [GPL-3.0](LICENSE) source build has no trial limit and does not check the official update feed by default.

> **Already paired?** Forget the device on both ends first, then re-pair while Tasto is running.

1. Open Tasto, grant **Bluetooth** and **Accessibility** access, and keep **System Settings → Bluetooth** open.
2. On your phone or tablet, pair with your Mac in **Bluetooth** settings. On Android, enable **Input device**.
3. Click **Connect** in Tasto’s menu bar panel, then press <kbd>⌥ Option</kbd> + <kbd>Volume Down</kbd>.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/tasto-menubar-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/tasto-menubar-light.png">
    <img src="docs/images/tasto-menubar-light.png" width="320" alt="Tasto’s menu bar panel with an iPhone connected and an iPad paired">
  </picture>
</p>

## Shortcuts

| Action | Default shortcut | HID usage |
| :--- | :--- | :--- |
| Volume Up | ⌥ + Volume Up | `0xE9` |
| Volume Down | ⌥ + Volume Down | `0xEA` |
| Mute | ⌥ + Mute | `0xE2` |
| Play/Pause | ⌥ + Play/Pause | `0xCD` |
| Next & Prev | ⌥ + Next / Prev | `0xB5` / `0xB6` |

Choose a modifier (⌥ / ⌃ / ⌃⌥), use a volume knob, set single-key shortcuts, or control all devices with **Sync All**.

## How It Works

```text
Mac keyboard / volume knob
            v  NX_SYSDEFINED
    GlobalHotkeyMonitor
            v  MediaCommand
    ClassicHIDTransport
            v  Classic Bluetooth HID
  iPhone / iPad / Android
```

- [Pure Consumer Control](Sources/Tasto/Models.swift) (`0x0C`, CoD `0x00250C`) keeps the iOS keyboard visible.
- An active [`CGEventTap`](Sources/Tasto/GlobalHotkeyMonitor.swift) intercepts modified media keys and knob turns without changing Mac volume or focus.
- [Classic Bluetooth](Sources/Tasto/ClassicHIDTransport.swift) uses per-device L2CAP sessions, paced queues, and [out-of-process discovery](Sources/Tasto/PairedDeviceDiscovery.swift).
- Swift, SwiftUI, and `IOBluetooth` handle offline control. In the official app, [Sparkle](https://sparkle-project.org/) checks for signed updates automatically only for activated Macs and early supporters. You can check manually in **Settings → General**.
- Engineering write-up: [How I Bypassed Apple’s Universal Control on a Work Mac](https://tasto.dev/blog/how-i-bypassed-apples-universal-control-on-a-work-mac).

## Build & Test

You need Apple silicon (M1+), macOS 26.0+, and Xcode (Swift 6 toolchain), but no paid Apple developer account.

```bash
git clone https://github.com/siyo-ch/tasto.git
cd tasto
bash scripts/build-app.sh release
open build/Tasto.app
swift test
```

[Signing](scripts/build-app.sh) falls back from Developer ID to Apple Development to ad hoc (force with `TASTO_SIGN_IDENTITY=-`).
If shortcuts fail after re-signing, remove and re-add Tasto in **System Settings → Privacy & Security → Accessibility**.

## FAQ

<details><summary>Why isn’t Tasto on the Mac App Store?</summary>

An active `CGEventTap` and Classic Bluetooth HID service publication via SDP require an unsandboxed app.

</details>

<details><summary>How does Tasto differ from KeyPad or iPhone Mirroring?</summary>

Tasto controls media in the background without hiding the on-screen keyboard or locking your phone.

</details>

## License

[GPL-3.0](LICENSE)
