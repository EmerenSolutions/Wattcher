# Wattcher

[![Offline checks](https://github.com/EmerenSolutions/Wattcher/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/EmerenSolutions/Wattcher/actions/workflows/test.yml) [![Latest release](https://img.shields.io/github/v/release/EmerenSolutions/Wattcher?label=release)](https://github.com/EmerenSolutions/Wattcher/releases)

Wattcher is a Notification Center widget that shows how much power your MacBook draws from the charger, how much it uses and whether the battery is charging.

**Free forever** · [Open source (MIT)](LICENSE) · [About 1.2 MB installed](Docs/Performance.md#wattcher-100)

**[Download Wattcher 1.0.0 (ZIP)](https://github.com/EmerenSolutions/Wattcher/releases/download/v1.0.0/Wattcher-1.0.0-arm64.zip)** · [Release notes](https://github.com/EmerenSolutions/Wattcher/releases/tag/v1.0.0) · [SHA-256 checksum](https://github.com/EmerenSolutions/Wattcher/releases/download/v1.0.0/Wattcher-1.0.0-arm64.zip.sha256)

For Apple silicon MacBooks running macOS 14 or later. Battery readings tested on macOS 27.3. Signed with Developer ID and notarized by Apple.

<img src="Docs/Preview.png" width="548" alt="Small and medium Wattcher widgets in light and dark mode showing charging, draining on battery and draining while plugged in">

*The top-right widget shows DRAINING while plugged in. The Mac uses 42 W and the charger supplies 30 W. The battery covers the remaining 12 W.*

## Install Wattcher

1. [Download the ZIP](https://github.com/EmerenSolutions/Wattcher/releases/download/v1.0.0/Wattcher-1.0.0-arm64.zip) and unzip it. If you’re updating, quit Wattcher in Activity Monitor first.
2. Drag **Wattcher** into **Applications**, replacing any previous copy, and open it once. It runs in the background without a window, Dock icon or menu bar item.
3. Click the date in the menu bar, choose **Edit Widgets** and search for **Wattcher**.
4. Drag the **Small** (stacked) or **Medium** (side-by-side) widget into Notification Center and click **Done**.

Wattcher registers to start at login. If prompted, allow it under **System Settings > General > Login Items**.

## Reading the widget

**Input** is the power reaching your Mac. A 65 W charger might supply just 12 W. **Usage** is the power your Mac consumes.

Both round to whole watts. Status comes from the battery’s unrounded reading.

- **CHARGING** - More than 0.5 W flows into the battery.
- **IDLE** - Battery power is within 0.5 W of zero.
- **DRAINING** - The battery supplies more than 0.5 W. A plug icon means the charger is connected.
- **UNAVAILABLE** - Wattcher has no valid recent reading.

macOS controls when the widget refreshes. Opening Notification Center won’t force an update.

## Privacy

Wattcher keeps only the latest reading on your Mac. It uses no network services, collects no analytics and cannot change how your Mac charges.

## Documentation and contributing

- [Refresh timing and diagnostics](Docs/Performance.md#refresh-timing) · [Uninstall Wattcher](Docs/Performance.md#uninstall-wattcher)
- [Install from source](CONTRIBUTING.md#install-from-source) · [Contribute](CONTRIBUTING.md) · [Report a problem](https://github.com/EmerenSolutions/Wattcher/issues/new/choose)

## License

[MIT](LICENSE) © 2026 Johan Emerén
