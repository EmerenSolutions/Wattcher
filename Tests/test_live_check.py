"""Offline fixtures for live-check.py. Never probe the registry or an installed app."""
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from installed_app import parse_status, Status
from test_status import LEGACY, record

spec = spec_from_file_location("live_check", Path(__file__).with_name("live-check.py"))
live = module_from_spec(spec)
spec.loader.exec_module(live)


def raw(stamp=100, net=2 ** 64 - 501):
    return {"UpdateTime": stamp, "ExternalConnected": True, "PowerTelemetryData": {
        "BatteryPower": net, "SystemPowerIn": 4499, "SystemLoad": 4500}}


def report(stamp=100, **fields):
    value = record()
    value["reading"].update(date=stamp, **fields)
    return parse_status(json.dumps(value), 0)


class LiveCheckTests(unittest.TestCase):
    def test_signed_flow_rounding_and_idle_thresholds(self):
        for net, status in [(2 ** 64 - 501, "DRAINING"), (-500, "IDLE"),
                            (500, "IDLE"), (501, "CHARGING")]:
            result = live.compare(raw(net=net), report(status=status), 104, 105)
            self.assertEqual(result, "verified")

    def test_single_sample_disagreements_fail(self):
        for wrong in [report(status="IDLE"), report(inputW=3), report(usageW=4)]:
            with self.assertRaises(ValueError):
                live.compare(raw(), wrong, 105, 105)

    def test_smoothed_readings_are_skipped_even_when_values_match(self):
        for sample in [report(sampleCount=10), report(sampleCount=2, status="IDLE", inputW=8)]:
            self.assertEqual(live.compare(raw(), sample, 105, 105), "smoothed")

    def test_legacy_requires_same_second_and_discloses_uncertainty(self):
        result = parse_status(LEGACY, 0)
        self.assertEqual(live.compare(raw(), result, 105, 105), "unverifiedMatch")
        self.assertEqual(live.compare(raw(), result, 104, 105), "unpaired")
        self.assertEqual(live.compare(raw(net=501), result, 105, 105), "unknownSmoothing")

    def test_unknown_stale_and_unpaired_are_never_matches(self):
        self.assertEqual(live.compare(raw(), report(99), 105, 105), "unpaired")
        self.assertEqual(live.compare(raw(), report(plugged=False, inputW=0), 105, 105), "unpaired")
        for now in (99, 400):
            self.assertEqual(live.compare(raw(), report(), now, now), "stale")
        for status in (Status(), parse_status(LEGACY, 1), parse_status(json.dumps(record(placedWidgets=0)), 0)):
            self.assertEqual(live.compare(raw(), status, 105, 105), "statusUnavailable")

    def test_reject_invalid_telemetry(self):
        for key, value in [("BatteryPower", True), ("BatteryPower", -2 ** 64),
                           ("SystemLoad", 0), ("SystemPowerIn", -1), ("SystemLoad", None)]:
            invalid = raw()
            invalid["PowerTelemetryData"][key] = value
            self.assertEqual(live.compare(invalid, report(), 105, 105), "invalidTelemetry")
        self.assertIsNone(live.measurements({}))
        self.assertIsNone(live.measurements(dict(raw(), ExternalConnected=False)))

    def run_check(self, stamps, outcomes):
        with patch.object(live, "time") as clock, patch.object(live, "probe_status", side_effect=outcomes), \
                patch.object(live, "battery_snapshot", side_effect=[raw(s) if s else None for s in stamps]), \
                patch("builtins.print"):
            clock.monotonic.side_effect = [0] + list(range(len(stamps))) + [155]
            clock.time.return_value = 105
            return live.check("helper")

    def test_three_distinct_comparable_snapshots_required(self):
        for count, expected in [(2, 2), (1, 0)]:
            self.assertEqual(self.run_check([93, 93, 96, 100],
                             [report(93), report(96), report(100, sampleCount=count)]), expected)

    def test_timeout_unavailable_and_legacy_matches_are_inconclusive(self):
        self.assertEqual(self.run_check([None, 93, 96, 100],
                         [Status(errors=("statusTimeout",)), report(96), report(100)]), 2)
        legacy = [parse_status(LEGACY.replace("5s", f"{105-s}s"), 0) for s in (93, 96, 100)]
        self.assertEqual(self.run_check([93, 96, 100], legacy), 2)
