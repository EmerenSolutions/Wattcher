"""Verify three distinct single-sample helper readings against AppleSmartBattery."""
import argparse
from collections import Counter
import sys
import time

from installed_app import HELPER, battery_snapshot, probe_status, resolve_app, valid_integer


def measurements(raw):
    """Match PowerSensor's signed battery flow and valid operating range."""
    metrics = raw.get("PowerTelemetryData")
    if not isinstance(metrics, dict):
        return None
    net = metrics.get("BatteryPower")
    incoming, usage = metrics.get("SystemPowerIn"), metrics.get("SystemLoad")
    if not valid_integer(net, -(2 ** 63), 2 ** 64 - 1):
        return None
    if net >= 2 ** 63:
        net -= 2 ** 64
    if (not valid_integer(incoming, 0, 1_000_000) or not valid_integer(usage, 1, 1_000_000)
            or abs(net) > 1_000_000 or (not raw["ExternalConnected"] and (incoming or net > 0))):
        return None
    direction = "CHARGING" if net > 500 else "DRAINING" if net < -500 else "IDLE"
    return direction, (incoming + 500) // 1000, (usage + 500) // 1000


def compare(raw, status, before, after):
    """Return a classification. A verified discrepancy is the only hard mismatch."""
    if status.errors or status.reading is None or not status.placed_widgets:
        return "statusUnavailable"
    reading = status.reading
    stamp = raw["UpdateTime"]
    if not 0 <= after - stamp < 300:
        return "stale"
    if status.version == 0:
        # Legacy age is truncated. Reject probes that crossed a second boundary.
        if before != after or after - reading["age"] != stamp:
            return "unpaired"
    elif reading["date"] != stamp:
        return "unpaired"
    if "plugged" in reading and reading["plugged"] != raw["ExternalConnected"]:
        # ExternalConnected can change before UpdateTime advances.
        return "unpaired"

    values = measurements(raw)
    if values is None:
        return "invalidTelemetry"
    count = reading.get("sampleCount")
    if count is not None and count > 1:
        return "smoothed"
    equal = values == (reading["status"], reading["inputW"], reading["usageW"])
    if count is None:
        return "unverifiedMatch" if equal else "unknownSmoothing"
    if not equal:
        raise ValueError("Single-sample status or wattages differ from the registry")
    return "verified"


def check(helper):
    seen = set()
    outcomes = Counter()
    start = time.monotonic()
    while time.monotonic() - start < 155:
        raw = battery_snapshot()
        before = int(time.time())
        if raw is None:
            outcomes["registryUnavailable"] += 1
        elif not 0 <= before - raw["UpdateTime"] < 300:
            outcomes["stale"] += 1
        elif raw["UpdateTime"] not in seen and before - raw["UpdateTime"] >= 3:
            status = probe_status(helper)
            outcome = compare(raw, status, before, int(time.time()))
            if status.errors:
                outcomes.update(status.errors)
            else:
                outcomes[outcome] += 1
            if outcome in ("verified", "unverifiedMatch", "unknownSmoothing", "smoothed"):
                seen.add(raw["UpdateTime"])
            if outcomes["verified"] == 3:
                print("Verified three independent single-sample readings.")
                return 0
            if outcomes["unverifiedMatch"] == 3:
                print("Inconclusive. Three values match, but this version reports no sample count.",
                      file=sys.stderr)
                return 2
        time.sleep(2)

    print(f"Inconclusive. {outcomes['verified']}/3 verified readings. {dict(outcomes)}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", help="Path to the installed Wattcher.app")
    args = parser.parse_args()
    try:
        sys.exit(check(resolve_app(args.app) / HELPER))
    except ValueError as error:
        sys.exit(str(error))
