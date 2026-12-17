# Tasto for Mac

Control audio volume and media playback on nearby devices (iPhone, iPad, Android, and more) directly from your Mac keyboard — **without switching windows, hijacking typing focus, or installing a companion app**.

- **Website & Notarized Download**: [https://tasto.dev](https://tasto.dev)
- **Requirements**: Apple silicon Mac (M1 or later) running **macOS 26 or later**
- **License**: GNU General Public License v3.0 ([LICENSE](./LICENSE))

## Download vs. Build from Source

Tasto is **100% open source (GPL-3.0)** — if you have Xcode / Swift installed, you can clone and build it yourself for free using the steps below.

If you'd rather skip installing Xcode and dealing with macOS Gatekeeper warnings, you can grab the signed, Apple-notarized `.dmg` with free lifetime updates for **$5.99 (one-time)** at **[https://tasto.dev](https://tasto.dev)** — it helps cover the $99/yr Apple Developer Program fee.

## Highlights

- **Keeps Your iPhone On-Screen Keyboard Visible**: Advertises strictly as a Classic Bluetooth HID Consumer Control remote (`Usage Page 0x0C`: Volume Up/Down, Mute, Play/Pause, Next/Previous) rather than a full typing keyboard, so iOS and iPadOS keep their on-screen keyboard usable while connected.
- **Global Keyboard Shortcuts Without Losing Focus**: Hold `⌥ Option` (or `⌃ Control` / `⌃⌥`) + physical volume/media keys or an external rotary volume knob to adjust your phone or tablet while normal volume keys keep controlling your Mac.
- **No Companion App Required**: Works over standard Classic Bluetooth HID, including when your iPhone, iPad, or Android screen is locked.
- **Concurrent Multi-Device Control**: Maintain simultaneous Bluetooth HID sessions, switch active devices in 0 ms, or enable **Sync All** to control every connected device together.
- **Native macOS Liquid Glass**: Built in pure Swift & SwiftUI for macOS 26+ with an Apple Icon Composer icon (`Resources/Tasto.icon`), menu bar popover, standalone control deck, floating HUD, Launch at Login, and zero third-party dependencies.

## Privacy & Updates

- **Local-First, Zero Telemetry**: All Bluetooth HID commands and shortcut detection stay strictly on your Mac. No analytics SDKs, no crash tracking, no user accounts, no activation server, and no keystroke logging.
- **Built-in Update Notifications**: Tasto optionally checks `https://tasto.dev/version.json` (no cookies or identifiers sent) and notifies you when a new version is available so buyers can re-download the latest notarized `.dmg` free from the Creem Customer Portal.

## Build & Run from Source

Requires an Apple silicon Mac (M1 or later), macOS 26+, and Xcode / Swift 6 toolchain:

```bash
git clone https://github.com/siyo-ch/tasto.git
cd tasto
bash scripts/build-app.sh release
open build/Tasto.app
```

> `scripts/build-app.sh` signs with your local `Apple Development` identity when available so macOS preserves Accessibility and Bluetooth permissions across rebuilds. Set `TASTO_SIGN_IDENTITY=-` to force ad-hoc signing.

### Run Unit Tests

```bash
swift test
```

## License

Tasto is licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](./LICENSE) for the full license text.
