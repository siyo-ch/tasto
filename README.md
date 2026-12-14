# volkey (working codename)

Control audio volume & media playback on nearby devices (starting with iPhone / iPad) directly from your Mac keyboard — **without switching windows, hijacking typing focus, or installing a companion iOS app**.

## Core Scenario

When music is playing on an iPhone or iPad next to your Mac while your hands stay on the Mac keyboard, pressing a modifier + volume keys (or selecting the target output device) smoothly controls the remote device's system volume and playback (Volume Up / Down / Mute / Play / Pause / Next / Prev) with a native macOS HUD.

## Phase 0: Technical Feasibility PoC (Validate Before Building UI)

Goal: Verify on local hardware (**macOS 27.0.1 / Xcode 27.2** + nearby **iPhone**) within 1–2 days whether the core transport is rock-solid, low-latency, and non-disruptive.

### Key Hypotheses to Verify

1. **Transport A — Classic Bluetooth HID Consumer Control (`IOBluetooth` + SDP + L2CAP PSM `0x11`/`0x13`)**
   - Can a macOS Swift app register a Bluetooth HID SDP record exposing **Consumer Control** (Usage Page `0x0C`: Volume Up `0xE9`, Volume Down `0xEA`, Mute `0xE2`, Play/Pause `0xCD`, Next `0xB5`, Prev `0xB6`) and reliably pair/connect with iPhone on macOS 27?
   - **Critical UX check — iOS Virtual Keyboard**: If the HID Report Descriptor omits Keyboard Usage Page (`0x07`) and exposes **only Consumer Control (`0x0C`)**, does iOS keep the on-screen virtual keyboard visible when typing on iPhone?
   - **Non-intrusive Mac experience**: Can macOS intercept only a modifier + media/volume key (e.g., `Option + Volume Up/Down`, via `CGEventTap` / `NX_SYSDEFINED`) while keeping normal Mac typing and regular Mac volume keys completely untouched?
   - **Lock-screen & sleep stability**: Does volume control work while iPhone is locked and playing music, and how fast/reliable is auto-reconnect after idle?

2. **Transport B — BLE Apple Media Service (AMS, `89D3502B-0F36-433A-8EF4-C502AD55F8DC`)**
   - Can macOS `CoreBluetooth` pair/interact with iPhone's native AMS service to both send volume/media commands and read real-time Now Playing metadata + volume level?

3. **Distribution & Entitlements Check**
   - Direct distribution (Developer ID + Notarization, unsandboxed) vs Mac App Store sandbox requirements (`com.apple.security.device.bluetooth`, Accessibility / Input Monitoring permissions).

### Go / No-Go Criteria

- **Go**: Reliable pairing, `< 150ms` response latency, works while iPhone is locked, does not break normal Mac typing, and does not break iPhone on-screen keyboard (or has a clean toggle).
- **No-Go / Pivot**: Frequent drops, OS blocks HID SDP / L2CAP on macOS 27, or unacceptable UX friction.
