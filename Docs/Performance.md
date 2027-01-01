# Measuring Wattcher

Wattcher has a background helper and a WidgetKit extension. Include both processes when a widget is placed. WidgetKit can suspend or terminate the extension, so a helper-only sample cannot establish the cost of the widget.

## Wattcher 1.0.0

The [stable release](https://github.com/EmerenSolutions/Wattcher/releases/tag/v1.0.0) (build 21) contains 1,194,903 bytes of regular files including the widget. The host and widget executable code sections matched those of test build 20 byte for byte. The measurements below were taken on the named builds, before distribution signing of 1.0.0.

## Beta baseline

Wattcher 0.2.4 (17) on an M5 Pro MacBook Pro running macOS 27.3, on battery with one widget, 2026-12-20. The installed app matched the extracted release ZIP byte for byte. It contained 1,155,815 bytes of regular files including the extension.

| Metric | Median of three 130-second runs |
| --- | ---: |
| CPU, percent of one core | 0.1327% |
| CPU seconds per minute | 0.080 |
| Peak sampled physical footprint | 18.72 MiB |
| Interrupt wakeups per run | 34 |
| Disk bytes written per run | 8,192 |

Both processes were present for all three runs. Widget placement was checked before and after each run. These figures describe a short session on one Mac. They exclude shared macOS services and cannot predict battery life.

## Comparison on external power

On 2026-12-20 the same Mac ran the 0.2.4 beta and [source build 20](https://github.com/EmerenSolutions/Wattcher/commit/d5fddfaacb774838ca22b6971354dfafa072ccaa) on external power with one widget. Each row gives the median of three 130-second runs. Both processes were present in every sample. Placement was confirmed at both ends of each run.

| Build | CPU (% of one core) | Peak sampled footprint | Interrupt wakeups | Disk bytes written |
| --- | ---: | ---: | ---: | ---: |
| 0.2.4 (17), before | 0.1667% | 20.80 MiB | 34 | 16,384 |
| Source build 20 | 0.1709% | 18.33 MiB | 33 | 12,288 |
| 0.2.4 (17), after | 0.1336% | 18.13 MiB | 33 | 8,192 |

The source app contained 1,197,111 bytes of regular files, including its extension. Three distinct single-sample readings matched the battery registry for timestamp, power source, direction, input and usage. The release copy matched the public ZIP. The source copy used a development signature.

The number of widget refreshes affects CPU cost. The three groups recorded 9, 8 and 6 requests respectively. Each had a matching service log event within one second. Dividing the combined CPU time of both processes by the number of requests gives 71, 79 and 87 ms per request respectively. That ratio includes background work and does not measure rendering latency. These short runs do not establish a battery-life improvement or a guaranteed refresh interval.

## Refresh timing

Wattcher reads `SystemPowerIn`, `SystemLoad` and `BatteryPower` from `AppleSmartBattery` through IOKit. Availability and timing vary by model and macOS version. Some Macs report only once a minute.

The helper listens for power changes and normally checks for missed updates every five seconds. It averages up to ten seconds of consecutive readings, counting each hardware timestamp once. The battery’s unrounded average determines the charging status. The sandboxed helper and widget share a single local file containing the latest snapshot.

WidgetKit controls when a new reading appears. Wattcher schedules the reading’s age to appear after one minute and **UNAVAILABLE** after five minutes. macOS can delay either update.

Sampling pauses during sleep. While awake, the helper checks for widgets about every 30 seconds. When WidgetKit reports zero, Wattcher clears the reading and stops sampling. If sampling continues after you remove the last widget, see [Widget removal](#widget-removal).

## Diagnostics

Wattcher registers to start at login if needed. To check login registration, the latest reading and the widget count reported by WidgetKit, run the installed app’s status command.

```sh
/Applications/Wattcher.app/Contents/MacOS/Wattcher --status
```

For a [source installation](../CONTRIBUTING.md#install-from-source), use `~/Applications` instead of `/Applications`.

Run the installed helper with `--status --json` for a single probe. Wattcher 1.0.0 emits JSON with `schemaVersion` 1, `login`, `placedWidgets`, `reading` and `errors`. A reading contains its hardware timestamp in Unix seconds (`date`), `status`, `inputW`, `usageW`, `plugged` and, when known, `sampleCount`. Unavailable fields are omitted. A failed check exits 1 and preserves any successful fields. Zero widgets and a cleared snapshot are expected together.

`python3 Tests/live-check.py` compares the installed reading with the battery registry at the same timestamp. Exit 0 requires three independent single-sample matches. Exit 1 indicates an error or a confirmed discrepancy. Exit 2 means the result is inconclusive, including matching 0.2.4 readings whose sample count is unknown. Averages cannot establish an exact match.

`Tests/live-check.py` and `Tests/performance.py` accept `--app` and understand the 0.2.4 text output. They run the selected app's status command. Use a trusted installation. Neither tool can measure when the pixels actually change on screen.

## Repeat the measurement

Open Wattcher normally and place one widget. Leave the Mac awake, on the same power source and with the same widget configuration. Run the following from the repository root.

```sh
for trial in 1 2 3; do
    python3 Tests/performance.py --app /Applications/Wattcher.app --seconds 130
done
```

For a source installation use `--app "$HOME/Applications/Wattcher.app"`. If there is only one copy in the two Applications folders, you can omit the path. The [sampler](../Tests/performance.py) checks placement outside the timed interval, then reports counters sampled every five seconds.

- Check `issues` before using the numbers. Exit 0 means the configured checks passed. Exit 1 indicates an observed reload failure. Exit 2 means the evidence is incomplete or conditions changed. Compare medians only for runs with continuous process coverage, the same power source and confirmed placement. `--skip-placement` skips the status probes and cannot establish equal placement.
- A paired reload matches a measured helper request with a system log event within one second. This estimates service response time. Missing or ambiguous logs can make the check inconclusive.
- Use `--widget-optional` for either active or idle measurements. It can pass with a placed widget. Use the stricter check below for removal.
- Keep raw reports private. The JSON includes local paths, timestamps and process IDs. Share aggregate values, Mac model, macOS version, app version and build only.

## Widget removal

[WidgetCenter](https://developer.apple.com/documentation/widgetkit/widgetcenter) reports configured widgets. The diagnostic field `placedWidgets` counts matching configurations. It cannot verify which widgets are visible.

1. With the candidate running and showing fresh readings, remove the last Wattcher widget from Notification Center and the desktop. Leave the Mac awake. Wait about 35 seconds for the helper's next placement check.
2. Run the following from the repository root with Wattcher 1.0.0 or later.

   ```sh
   python3 Tests/performance.py --expect-idle --seconds 130
   ```

3. Confirm exit 0. Both probes must report zero and a cleared snapshot. The audit requires a battery update and continuous helper coverage. Helper writes or observed helper reload requests invalidate the run. The extension can remain resident. An idle interval alone cannot prove every sensor callback stopped.
4. Add one widget back. Verify the count returns to one and the widget displays a new hardware reading without relaunching Wattcher.

On macOS 27.3, Notification Center logged removal while WidgetKit kept reporting the widget. Wattcher continued sampling. If `widgetStillReported` persists with no widgets left, record the failed automatic check first. Quitting the current user's **NotificationCenter** process in Activity Monitor briefly interrupts widgets and banners. On the test Mac it relaunched, the count dropped to zero and Wattcher cleared the reading on its next check. Record a repeat after that restart as recovery, separately from automatic removal.

## Uninstall Wattcher

Remove the widget from Notification Center and the desktop. Remove Wattcher under **System Settings > General > Login Items**, quit it in Activity Monitor and move the app from its Applications folder to the Trash.
