# Tasto

Control audio volume and media playback on nearby devices (iPhone, iPad, Android, and more) directly from your Mac keyboard — **without switching windows, hijacking typing focus, or installing a companion app**.

## Highlights

- **Zero Companion App**: Emulates a standard Classic Bluetooth HID Consumer Control remote (`Usage Page 0x0C`: Volume Up/Down, Mute, Play/Pause, Next/Previous) so your iPhone/iPad/Android pairs natively and keeps its on-screen virtual keyboard visible.
- **Global Keyboard Shortcuts**: Hold `⌥ Option` (or `⌃ Control` / `⌃⌥`) + physical volume/media keys or rotary knobs to adjust remote devices while normal volume keys keep controlling your Mac.
- **Multi-Device Ready**: Maintain concurrent Bluetooth HID links, switch target devices in 0 ms, or broadcast volume/media commands to all connected devices simultaneously.
- **Native macOS Liquid Glass**: Menu bar popover, standalone control deck, floating translucent HUD, and an Apple Icon Composer icon (`Resources/Tasto.icon`).

## Build & Run Locally

```bash
bash scripts/build-app.sh
open build/Tasto.app
```

> Uses your local `Apple Development` signing identity when available so macOS remembers Accessibility and Bluetooth permissions across rebuilds. Set `TASTO_SIGN_IDENTITY=-` to force ad-hoc signing.
