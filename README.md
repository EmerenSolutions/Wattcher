# Wattcher

Wattcher is a free, tiny open-source macOS widget that shows your MacBook’s power input, power usage and charging status in Notification Center. The widget and background app together take up **less than 2 MB** installed.

![Small and medium Wattcher widgets in dark and light appearances, including a Mac draining while plugged in](Docs/Preview.png)

*The preview uses fixed example readings.*

## Reading the widget

**Input** shows the power reaching your Mac. A 65 W charger can show 12 W here if that's all the Mac draws. **Usage** shows how much power your Mac consumes. Both round to whole watts.

Status comes from the battery's own unrounded power reading. A plug beside **DRAINING** means the battery is helping power your Mac even with a charger connected.

| Status | Battery power |
| --- | --- |
| CHARGING | Above +0.5 W |
| IDLE | Between -0.5 W and +0.5 W, inclusive |
| DRAINING | Below -0.5 W |
| UNAVAILABLE | Missing, invalid or expired reading |

## Install from source

Wattcher is available as source only. The build scripts use Apple’s command-line tools and require no third-party packages. To install it, you'll need the following.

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

### Add the widget

1. Click the date in the menu bar to open Notification Center.
2. Choose **Edit Widgets** and search for **Wattcher**.
3. Pick **Small** for stacked rows or **Medium** for side-by-side readings. Drag the widget into place and click **Done**.

Wattcher runs without a window, Dock icon or menu bar item. It registers to start at login on first launch. If macOS requests approval, enable Wattcher under **System Settings > General > Login Items**.

Run this command to check login registration, the last reading and the widget count.

```sh
~/Applications/Wattcher.app/Contents/MacOS/Wattcher --status
```

## Refresh and hardware support

The background app listens for power changes and normally checks for missed updates every five seconds. It pauses sampling during sleep and after detecting removal of the last widget.

Wattcher reads `SystemPowerIn`, `SystemLoad` and `BatteryPower` from `AppleSmartBattery` through IOKit. Availability and timing vary by model and macOS version. Some Macs report only once a minute. Wattcher averages up to ten seconds of consecutive samples and ignores duplicates.

WidgetKit controls when changes appear. Opening Notification Center doesn't force a refresh. Wattcher schedules the reading's age to appear after one minute and **UNAVAILABLE** after five minutes. macOS can delay either update.

## Privacy and removal

The sandboxed app and widget share one local file containing the latest snapshot. Wattcher keeps no reading history, uses no network services and collects no analytics. It cannot change charging behavior.

To uninstall, remove the widget, remove Wattcher from Login Items, quit Wattcher in Activity Monitor and move `~/Applications/Wattcher.app` to the Trash.

## Development

Run `./test.sh` for fixture and integration tests, Swift type checks and rendering checks. These tests run without a signing certificate or an installed copy of Wattcher.

- `./test.sh --live --timers` also checks the hardware sensor and exercises the fallback timer.
- `./preview.sh` regenerates the preview from fixed readings.

[Issues](https://github.com/EmerenSolutions/Wattcher/issues) and pull requests are welcome. For hardware reports, include your Mac model, macOS version and what you expected to see. Please omit serial numbers and raw hardware dumps.

## License

[MIT](LICENSE) © 2026 Johan Emerén
