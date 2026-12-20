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

## Repeat the measurement

Open Wattcher normally and place one widget. Leave the Mac awake, on the same power source and with the same widget configuration. Run the following from the repository root.

```sh
for trial in 1 2 3; do
    python3 Tests/performance.py --app /Applications/Wattcher.app --seconds 130
done
```

For a source installation use `--app "$HOME/Applications/Wattcher.app"`. If there is only one copy in the two Applications folders, you can omit the path. The [sampler](../Tests/performance.py) checks placement outside the timed interval, then reports counters sampled every five seconds.

- Discard runs with `partial_process_coverage` set to true, a different widget count, unknown placement or a power source change. Compare the median for each metric under matching conditions.
- Measure widget removal separately. Use `--widget-optional` for that workload and check the widget count and observed roles. An extension can stay resident after removal.
- Keep raw reports private. The JSON includes local paths, timestamps and process IDs. Share aggregate values, Mac model, macOS version, app version and build only.
