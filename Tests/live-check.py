"""Compare three independent helper readings with raw AppleSmartBattery snapshots."""
import argparse
import datetime
import plistlib
import re
import subprocess
import sys
import time

from installed_app import HELPER, resolve_app


def compare(raw, report, before, after):
    """Return (matches, reason), or None to retry an unpaired observation."""
    parsed = re.search(
        r"^Source age (\d+)s, (\w+), input (\d+) W, usage (\d+) W(?:, samples (\d+))?$",
        report, re.MULTILINE)
    if not parsed:
        if "No shared reading" in report:
            return None
        raise ValueError("Unrecognized Wattcher --status output")
    age, direction, incoming, usage, count = parsed.groups()
    # The helper truncates age to seconds. If the command crossed a second
    # boundary we can't tell which hardware sample the age referred to.
    if before != after or after - int(age) != raw["UpdateTime"]:
        return None

    # PowerWindow averages all three fields, including the signed battery
    # flow. Registry polling can miss samples the helper saw in between.
    if count is not None:
        if not 1 <= int(count) <= 10:
            raise ValueError("Invalid sample count")
        if int(count) > 1:
            return False, f"skipped (smoothed over {count} samples)"

    metrics = raw["PowerTelemetryData"]
    net = metrics["BatteryPower"]
    if net >= 2 ** 63:
        net -= 2 ** 64
    status = "CHARGING" if net > 500 else "DRAINING" if net < -500 else "IDLE"
    values = tuple((metrics[key] + 500) // 1000 for key in ["SystemPowerIn", "SystemLoad"])
    if status != direction or values != (int(incoming), int(usage)):
        if count is None:
            return False, "inconclusive (legacy snapshot may be smoothed)"
        raise ValueError("Single-sample status or wattages differ from the registry")
    if count is None:
        return True, "values match (legacy snapshot, smoothing unknown)"
    return True, "single-sample status and wattages match"


def check(helper):
    seen = set()
    matches = 0
    start = time.monotonic()
    while time.monotonic() - start < 155:
        raw = plistlib.loads(subprocess.check_output(
            ["/usr/sbin/ioreg", "-arc", "AppleSmartBattery", "-d", "1"]))[0]
        stamp = raw["UpdateTime"]
        if stamp not in seen and time.time() - stamp >= 3:
            before = int(time.time())
            # WidgetKit may time out while the helper is checking placement.
            # Retry without counting this timestamp as a match or a discrepancy.
            try:
                report = subprocess.check_output([helper, "--status"], text=True, timeout=10)
            except subprocess.SubprocessError:
                time.sleep(2)
                continue
            result = compare(raw, report, before, int(time.time()))
            if result is not None:
                matched, reason = result
                print(datetime.datetime.fromtimestamp(stamp), reason, flush=True)
                seen.add(stamp)
                if matched:
                    matches += 1
                    if matches == 3:
                        return 0
        time.sleep(2)

    print(f"Inconclusive: {matches}/3 independent matches. "
          "Need three comparable readings with exact timestamps.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", help="Path to the installed Wattcher.app")
    args = parser.parse_args()
    try:
        sys.exit(check(resolve_app(args.app) / HELPER))
    except ValueError as error:
        sys.exit(str(error))
