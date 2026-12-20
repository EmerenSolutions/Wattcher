# Measuring Wattcher

Wattcher has a background helper and a WidgetKit extension. Include both processes when a widget is placed. WidgetKit can suspend or terminate the extension, so a helper-only sample cannot establish the cost of the widget.

## Released build

Wattcher 0.2.4 (17) on an M5 Pro MacBook Pro running macOS 27.3, on battery with one widget, 2026-12-20. The installed app matched the extracted release ZIP byte for byte. It contained 1,155,815 bytes of regular files including the extension.

| Metric | Median of three 130-second runs |
| --- | ---: |
| CPU, percent of one core | 0.1327% |
| CPU seconds per minute | 0.080 |
| Peak sampled physical footprint | 18.72 MiB |
| Interrupt wakeups per run | 34 |
| Disk bytes written per run | 8,192 |

Both processes were present for all three runs. Widget placement was checked before and after each run. These figures describe a short session on one Mac. They exclude shared macOS services and cannot predict battery life.

## Diagnostics

Run the installed helper with `--status --json` for a single probe. Source builds emit JSON with `schemaVersion` 1, `login`, `placedWidgets`, `reading` and `errors`. A reading contains its hardware timestamp in Unix seconds (`date`), `status`, `inputW`, `usageW`, `plugged` and, when known, `sampleCount`. Unavailable fields are omitted. A failed check exits 1 and preserves any successful fields. Zero widgets and a cleared snapshot are expected together.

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
- Measure widget removal separately. Use `--widget-optional` for that workload and check the widget count and observed roles. An extension can stay resident after removal.
- Keep raw reports private. The JSON includes local paths, timestamps and process IDs. Share aggregate values, Mac model, macOS version, app version and build only.
