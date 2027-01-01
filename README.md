# Wattcher

[![Offline checks](https://github.com/EmerenSolutions/Wattcher/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/EmerenSolutions/Wattcher/actions/workflows/test.yml) [![Latest release](https://img.shields.io/github/v/release/EmerenSolutions/Wattcher?label=release)](https://github.com/EmerenSolutions/Wattcher/releases)

Wattcher shows how much power reaches your MacBook, how much it uses and whether the battery is charging. See all three in one Notification Center widget.

**Free forever** · [Open source (MIT)](LICENSE) · [About 1.2 MB installed](Docs/Performance.md#wattcher-100)

**[Download Wattcher 1.0.0 (ZIP)](https://github.com/EmerenSolutions/Wattcher/releases/download/v1.0.0/Wattcher-1.0.0-arm64.zip)** · [Release notes](https://github.com/EmerenSolutions/Wattcher/releases/tag/v1.0.0) · [SHA-256 checksum](https://github.com/EmerenSolutions/Wattcher/releases/download/v1.0.0/Wattcher-1.0.0-arm64.zip.sha256)

For Apple silicon MacBooks with macOS 14 or later. Signed with Developer ID and notarized by Apple.

<img src="Docs/Preview.png" width="548" alt="Small and medium Wattcher widgets in light and dark mode showing charging, draining on battery and draining while plugged in">

*In the top-right example, the charger supplies 30 W and the Mac uses 42 W. The battery makes up the difference, so the widget shows DRAINING even with the plug connected.*

## Install Wattcher

1. [Download the ZIP](https://github.com/EmerenSolutions/Wattcher/releases/download/v1.0.0/Wattcher-1.0.0-arm64.zip) and double-click it to extract Wattcher.
2. If you already have Wattcher running, quit it in Activity Monitor. Keep only one installed copy.
3. Drag **Wattcher** into **Applications** and open it once.

Wattcher opens in the background. You won’t see a window, Dock icon or menu bar item. It registers to start at login if needed. If macOS requests approval, enable Wattcher under **System Settings > General > Login Items**.

### Add the widget

1. Click the date in the menu bar to open Notification Center.
2. Choose **Edit Widgets** and search for **Wattcher**.
3. Pick **Small** for stacked rows or **Medium** for side-by-side readings. Drag the widget into place and click **Done**.

## Reading the widget

**Input** shows the power reaching your Mac. A 65 W charger can show 12 W here if that's all the Mac draws. **Usage** shows how much power your Mac consumes. Both round to whole watts.

Status comes from the battery's own unrounded power reading. A plug beside **DRAINING** means the battery is helping power your Mac even with a charger connected.

| Status | Battery power |
| --- | --- |
| CHARGING | Above +0.5 W |
| IDLE | Between -0.5 W and +0.5 W, inclusive |
| DRAINING | Below -0.5 W |
| UNAVAILABLE | Missing, invalid or expired reading |

## Refresh and hardware support

| Environment | Coverage |
| --- | --- |
| M5 Pro MacBook Pro, macOS 27.3 | Live battery readings, helper and widget observed together |
| Other Apple silicon MacBooks with macOS 14 or later | Supported target. Battery telemetry and update frequency can vary |
| Intel Macs and desktop Macs | Unsupported |

The background app listens for power changes and normally checks for missed updates every five seconds. It pauses sampling while your Mac sleeps and checks for widgets about every 30 seconds while awake.

Wattcher reads `SystemPowerIn`, `SystemLoad` and `BatteryPower` from `AppleSmartBattery` through IOKit. Availability and timing vary by model and macOS version. Some Macs report only once a minute. Wattcher averages up to ten seconds of consecutive samples and ignores duplicates.

WidgetKit controls when changes appear. Opening Notification Center doesn't force a refresh. Wattcher schedules the reading's age to appear after one minute and **UNAVAILABLE** after five minutes. macOS can delay either update.

Run this command to check login registration, the last reading and the widget count reported by WidgetKit.

```sh
/Applications/Wattcher.app/Contents/MacOS/Wattcher --status
```

For a source installation, use `~/Applications` instead of `/Applications`. Wattcher 1.0.0 supports `--status --json` for [structured diagnostics](Docs/Performance.md#diagnostics).

After you remove the last widget, Wattcher clears its reading and stops sampling when WidgetKit reports zero. On macOS 27.3 we saw removed widgets stay registered until Notification Center restarted. [How to check](Docs/Performance.md#widget-removal).

## Privacy and removal

The sandboxed app and widget share one local file containing the latest snapshot. Wattcher keeps no reading history, uses no network services and collects no analytics. It cannot change charging behavior.

To uninstall, remove the widget, remove Wattcher from Login Items, quit Wattcher in Activity Monitor and move Wattcher from its Applications folder to the Trash.

## Install from source

The build scripts use Apple’s command-line tools and require no third-party packages. To build from source, you'll need the following.

- An Apple silicon MacBook running macOS 14 or later
- A recent Xcode with Swift 6.2 or later
- An Apple Development certificate with its private key in your keychain

```sh
git clone https://github.com/EmerenSolutions/Wattcher.git
cd Wattcher
./install.sh
```

The installer builds, signs and launches `~/Applications/Wattcher.app`. To update a Git checkout, run `git pull --ff-only` and then `./install.sh`. To build without installing, run `./build.sh`. It prints the path to the signed app.

The build reuses the installed app's signing identity when available or selects the only Apple Development identity. To choose one explicitly, replace the placeholder with its SHA-1 fingerprint from the first command.

```sh
security find-identity -v -p codesigning
SIGN_IDENTITY="YOUR_CERTIFICATE_SHA1" ./install.sh
```

## Development

See [Contributing](CONTRIBUTING.md) for setup and pull requests, [Performance](Docs/Performance.md) for measurements and [AGENTS.md](AGENTS.md) for engineering guidance.

Run `./test.sh` for fixture and integration tests, Swift type checks and rendering checks. These tests run without a signing certificate or an installed copy of Wattcher.

- `./test.sh --live --timers` also checks the hardware sensor and exercises the fallback timer.
- `./preview.sh` regenerates the preview from fixed readings.

[Issues](https://github.com/EmerenSolutions/Wattcher/issues) and pull requests are welcome. For hardware reports, include your Mac model, macOS version and what you expected to see. Please omit serial numbers and raw hardware dumps.

## License

[MIT](LICENSE) © 2026 Johan Emerén
