"""Compare the installed helper and registry without touching widget state."""
import datetime
import pathlib
import plistlib
import re
import subprocess
import time

app = pathlib.Path.home() / "Applications/Wattcher.app/Contents/MacOS/Wattcher"
seen = set()
start = time.monotonic()
while time.monotonic() - start < 155:
    raw = plistlib.loads(subprocess.check_output(
        ["ioreg", "-arc", "AppleSmartBattery", "-d", "1"]))[0]
    stamp = raw["UpdateTime"]
    if stamp in seen or time.time() - stamp < 3:
        time.sleep(2)
        continue
    metrics = raw["PowerTelemetryData"]
    net = metrics["BatteryPower"]
    if net >= 2 ** 63:
        net -= 2 ** 64
    status = "CHARGING" if net > 500 else "DRAINING" if net < -500 else "IDLE"
    values = tuple((metrics[key] + 500) // 1000 for key in ["SystemPowerIn", "SystemLoad"])
    before = int(time.time())
    report = subprocess.check_output([app, "--status"], text=True)
    after = int(time.time())
    parsed = re.search(r"Source age (\d+)s, (\w+), input (\d+) W, usage (\d+) W", report)
    if not parsed:
        raise RuntimeError(report)
    age, direction, incoming, usage = parsed.groups()
    # The helper truncates age to seconds. A two-second tolerance can pair
    # different hardware samples while the next snapshot is waiting to be saved.
    # Retry if the command crossed a second boundary or the timestamps differ.
    if before != after or after - int(age) != stamp:
        time.sleep(2)
        continue
    if status != direction or values != (int(incoming), int(usage)):
        raise RuntimeError(f"Different readings: {status} {values} vs {report}")
    print(datetime.datetime.fromtimestamp(stamp), "matches", report.splitlines()[1], flush=True)
    seen.add(stamp)
    if len(seen) == 3:
        break
    time.sleep(2)
if len(seen) < 3:
    raise RuntimeError("Insufficient independent snapshots")
