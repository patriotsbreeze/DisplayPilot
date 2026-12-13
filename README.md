<p align="center"><img src="docs/logo.png" width="128" alt="DisplayPilot icon: a monitor with a rising sun"></p>

<h1 align="center">DisplayPilot</h1>

**Free, open-source display control for macOS.** Brightness for every screen, XDR/HDR extra brightness,
DDC/CI monitor control, HiDPI scaling on any monitor, virtual screens, picture-in-picture, profiles and a CLI.
It's a native Swift menu bar app.

DisplayPilot covers the core feature set of paid display utilities and adds a few things of its own (see
[What's different](#whats-different)).

> Requires **macOS 14 Sonoma or later**. DDC/CI hardware control needs **Apple Silicon**. Everything else
> also works on Intel Macs.

---

## Features

### Brightness
| | |
|---|---|
| **One slider for the whole range** | The software-dim zone (purple), then hardware brightness, then XDR boost (orange), all on one slider |
| **Native brightness** | Built-in displays, Studio Display and Pro Display XDR through DisplayServices |
| **DDC/CI hardware brightness** | Real backlight control for external monitors over I²C (Apple Silicon) |
| **Software dimming** | Gamma-table or overlay dimming for displays without hardware control (TVs, AirPlay, DisplayLink, virtual screens) |
| **Dim below minimum** | Keeps dimming in software after the backlight reaches 0 |
| **XDR / HDR extra brightness** | Pushes MacBook Pro XDR and HDR panels past the 500-nit SDR limit, up to 1000+ nits (adjustable cap) |
| **Brightness sync** | External displays follow the built-in display, including the ambient light sensor, with a per-display offset |
| **Keyboard keys** | Brightness keys work on every display (the one under the pointer, all, or externals only). Hold ⇧⌥ for fine steps |
| **On-screen display** | A small HUD on the display you're changing |

### Monitor control (DDC/CI)
Contrast · Volume · Mute · Input source switching (HDMI / DisplayPort / USB-C) · Power off · Raw VCP read/write
in Settings and in the CLI. Volume keys can drive the monitor speakers when audio goes over HDMI/DisplayPort.

### Resolution & layout
| | |
|---|---|
| **Every resolution** | Lists all modes including HiDPI and low-res duplicates, grouped by size, with a refresh rate picker |
| **HiDPI scaling on any monitor** | Get Retina-sharp text on 1080p/1440p monitors. DisplayPilot renders to a hidden 2× virtual canvas (up to 2× native, at the refresh rate the panel already runs) and mirrors it to the panel at native resolution, so the image is downsampled exactly once. Default "looks like" size is ¾ of native width, e.g. 1920×1080 on a 1440p panel. Like a macOS resolution change, you get 15 s to click **Keep**, otherwise it reverts on its own, so a monitor that can't show the mode never leaves you with a black screen |
| **Rotation** | 0° / 90° / 180° / 270° |
| **Main display** | Move the menu bar and Dock with one click |
| **Mirroring** | Mirror any display to any other, or stop mirroring |
| **Disconnect / reconnect** | Logically turn a display off without unplugging it. It comes back automatically when you quit |
| **Resolution protection** | Restores the resolution you picked when a display reconnects |

### Virtual screens
Make extra displays that exist only in software: 16:9, 16:10, 21:9, 32:9, 4:3, 3:2, portrait, square or a
custom aspect ratio, with HiDPI modes and 30–144 Hz, up to 8K. They're useful for screen sharing at any size,
headless Macs, or extra desktop space viewed through PiP.

### Picture in Picture
Stream any display, physical or virtual, into a resizable, always-on-top window (ScreenCaptureKit).

### Color
Per-display R/G/B gain, gamma, software contrast, invert, and one-click Warm / Cool presets.

### Profiles
Save a snapshot of every display (brightness, contrast, volume, color, resolution) as **Work**, **Movie night**,
etc. You can apply a profile from the menu bar in one click.

### CLI: `dpctl`
```bash
dpctl list
dpctl brightness 2 70          # display #2 to 70 %
dpctl contrast dell 60
dpctl input 2 hdmi1
dpctl mode 2 2560x1440 hidpi 144
dpctl rotate 2 90
dpctl main 2
dpctl mirror 2 1               # display 2 shows display 1
dpctl ddc 2 0x10               # raw VCP read
dpctl virtual 3840x2160 hidpi "Sidecar-ish"
```
You can refer to a display by its index in `dpctl list`, its display ID, `main`, `builtin`, or part of its name.

### Global shortcuts (no permissions needed)
| Shortcut | Action |
|---|---|
| ⌃⌥⌘ ↑ / ↓ | Brightness of the display under the pointer |
| ⌃⌥⇧⌘ ↑ / ↓ | Brightness of all displays |
| ⌃⌥⌘ → | Jump to max (XDR if available) |
| ⌃⌥⌘ ← | Jump to 50 % |
| ⌃⌥⌘ 0 | Reset color and boosts on every display |

---

## What's different

- **One slider, three zones.** Software dimming, hardware brightness and XDR boost are one continuous slider
  with colored zones, so you don't need separate toggles for "combined dimming" or "XDR upscaling". Keyboard
  steps pause at 0 % and 100 % so you don't slide into a zone by accident.
- **Works with a full menu bar.** Notched MacBooks hide status icons behind the notch. Open DisplayPilot again
  from Spotlight or Finder and the same controls appear in a floating window.
- **Profiles** for whole setups, not just per-display presets.
- **Readable cards.** Each display gets a compact card. Advanced options stay folded behind a chevron.
- **Free and auditable.** It's MIT licensed, and every private API is isolated in one small Objective-C file.

---

## Install

### Download
Grab **DisplayPilot-x.y.z.dmg** from [Releases](https://github.com/patriotsbreeze/DisplayPilot/releases/latest),
open it and drag DisplayPilot into Applications. Release builds are signed with a Developer ID and notarized by
Apple, so they open without security warnings. Requires macOS 14 or later.

The `dpctl` command-line tool ships inside the app:
```bash
ln -s /Applications/DisplayPilot.app/Contents/MacOS/dpctl /usr/local/bin/dpctl
```

### Starts with your Mac, remembers everything
Settings are saved as you change them: brightness, color, HiDPI scaling, protected resolutions, profiles and
virtual screens survive quitting and restarting. Effects that DisplayPilot draws itself (software dimming, XDR
boost, HiDPI scaling, virtual screens) only exist while it is running, so the first time you open it from
Applications it adds itself to your login items and comes back after every restart. Turn that off under
Settings → General → Launch at login. Hardware changes made over DDC (monitor backlight, contrast, input,
volume) are stored by the monitor itself.

### Build from source
```bash
git clone https://github.com/patriotsbreeze/DisplayPilot.git
cd DisplayPilot
make install            # builds the app, copies it to /Applications, puts dpctl in ~/.local/bin
```
Or open `Package.swift` in Xcode and run the `DisplayPilot` scheme.

Requirements: Xcode 15+ (Swift 5.10+) on macOS 14+.

### Permissions
| Feature | Permission |
|---|---|
| Brightness / volume **keys** | Accessibility (Settings → Keyboard → Grant…) |
| Picture in Picture | Screen & System Audio Recording |
| Everything else | none |

The default build is ad-hoc signed. macOS ties privacy permissions to the signature, so after a rebuild you may
need to toggle DisplayPilot off and on again in System Settings → Privacy & Security. To sign with your own
identity: `SIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh`.

### Releasing (maintainers)
`scripts/release.sh` builds a Developer ID-signed, notarized and stapled DMG; `--publish` also creates the
GitHub Release. One-time setup:
1. Create a **Developer ID Application** certificate: Xcode → Settings → Accounts → (team) → Manage
   Certificates → + → Developer ID Application.
2. Store notarization credentials in the keychain (prompts for an
   [app-specific password](https://account.apple.com)):
   ```bash
   xcrun notarytool store-credentials DisplayPilot-notary --apple-id <apple id> --team-id <team id>
   ```
Then bump `CFBundleShortVersionString` in `Resources/Info.plist` and run `make release`.
`make dmg` builds an unsigned DMG for local testing. `make icon` regenerates the app icon from
`scripts/make-icon.swift`.

**Why not the Mac App Store?** App Store apps must be sandboxed and may only use public APIs. DDC/CI, native
brightness, virtual screens, HiDPI scaling and display disconnect all rely on private macOS APIs and direct
hardware access, which is why tools like this are distributed directly.

---

## How it works

| Feature | Mechanism |
|---|---|
| External brightness / contrast / volume / input | DDC/CI over `IOAVService` I²C (`DCPAVServiceProxy`) |
| Apple display brightness | `DisplayServices.framework` |
| Software dimming & color | `CGSetDisplayTransferByTable` composed over the ColorSync gamma table, with a watchdog that re-applies it after wake / Night Shift; or a translucent overlay window |
| XDR boost | Full-screen `CAMetalLayer` with EDR content (`extendedLinearDisplayP3`, value > 1.0) and a multiply compositing filter |
| Virtual screens & HiDPI | `CGVirtualDisplay` plus `CGConfigureDisplayMirrorOfDisplay` |
| Disconnect | `CGSConfigureDisplayEnabled` (SkyLight) |
| Rotation | `MonitorPanel.framework` |
| PiP | ScreenCaptureKit, with frames drawn as `IOSurface` layer contents |

All private symbols are resolved at runtime (`dlsym` / `NSClassFromString`). If a future macOS removes one,
only that feature turns off and the app keeps running.

### Project layout
```
Sources/
  CPrivateAPI/        Objective-C shim over private display APIs
  DisplayPilotCore/   Display logic (shared by the app and the CLI)
    DDC.swift               DDC/CI protocol + IORegistry service matching
    DisplayController.swift Per-display state: unified brightness, DDC, color, modes
    DisplayHub.swift        All displays, hot-plug, sync, HiDPI, profiles
    Gamma.swift             Gamma-table composition
    Overlays.swift          Overlay dimming + XDR/EDR boost
    VirtualDisplays.swift   Virtual screens + HiDPI backing screens
    DisplayModes.swift / DisplayConfigurator.swift / Settings.swift
  DisplayPilot/       SwiftUI menu bar app (views, OSD, keyboard, PiP)
  dpctl/              Command line tool
```

---

## Not (yet) implemented
- EDID override (needs writes to system folders)
- DDC on Intel Macs (software dimming still works)
- Syncing resolution changes across groups of displays
- Automatic updates

PRs welcome.

## Troubleshooting
- **Screen flickers or goes black with HiDPI scaling.** Quit other display managers first (BetterDisplay,
  SwitchResX, Lunar…): they change the same modes and mirroring, and the two apps undo each other. The menu shows
  a warning while one is running. If the monitor still can't show the mode, don't click anything; it reverts after
  15 s. Launching with `DP_DEBUG=1` logs every HiDPI step to stderr.
- **DDC doesn't respond.** Check that DDC/CI is turned on in the monitor's own menu. Some docks and hubs don't
  pass DDC through, and the HDMI port on some M1/M2 Macs doesn't either. Quit other DDC apps, since two
  apps talking on the I²C bus at once garble replies. Run `DP_DEBUG=1 dpctl ddc <display> 0x10` to see the raw
  traffic.
- **Can't see the menu bar icon.** Open DisplayPilot again from Spotlight to get the window version, or
  allow it in System Settings → Menu Bar.
- **A display stays disconnected.** Quit DisplayPilot (displays are reconnected on quit) or run
  `dpctl connect <id>`.

## License
MIT. See [LICENSE](LICENSE).
