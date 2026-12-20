"""Offline fixtures for live-check.py. Never probe the registry or an installed app."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import plistlib
import subprocess
import unittest
from unittest.mock import patch

spec = spec_from_file_location("live_check", Path(__file__).with_name("live-check.py"))
live = module_from_spec(spec)
spec.loader.exec_module(live)


def raw(stamp=100, net=2 ** 64 - 501):
    return {"UpdateTime": stamp, "PowerTelemetryData": {
        "BatteryPower": net, "SystemPowerIn": 4499, "SystemLoad": 4500}}


def report(stamp=100, status="DRAINING", count=1):
    samples = f", samples {count}" if count is not None else ""
    return (f"Login enabled\nSource age {105-stamp}s, {status}, input 4 W, usage 5 W{samples}\n"
            "Placed Wattcher widgets: 1\n")


class LiveCheckTests(unittest.TestCase):
    def test_signed_flow_rounding_and_idle_thresholds(self):
        for net, status in [(2 ** 64 - 501, "DRAINING"), (-500, "IDLE"),
                            (500, "IDLE"), (501, "CHARGING")]:
            result = live.compare(raw(net=net), report(status=status), 105, 105)
            self.assertTrue(result[0])

    def test_single_sample_disagreements_fail(self):
        for wrong in [report(status="IDLE"), report().replace("4 W", "3 W"),
                      report().replace("5 W", "4 W")]:
            with self.assertRaises(ValueError):
                live.compare(raw(), wrong, 105, 105)

    def test_smoothed_readings_are_skipped_even_when_values_match(self):
        for sample in [report(count=10), report(count=2, status="IDLE").replace("4 W", "8 W")]:
            self.assertFalse(live.compare(raw(), sample, 105, 105)[0])

    def test_legacy_readings_disclose_uncertainty(self):
        matched, reason = live.compare(raw(), report(count=None), 105, 105)
        self.assertTrue(matched)
        self.assertIn("unknown", reason)
        different = report(count=None, status="CHARGING")
        self.assertFalse(live.compare(raw(), different, 105, 105)[0])

    def test_unpaired_readings_retry(self):
        self.assertIsNone(live.compare(raw(), report(99), 105, 105))
        self.assertIsNone(live.compare(raw(), report(), 104, 105))
        self.assertIsNone(live.compare(raw(), "No shared reading", 105, 105))

    def test_widgetkit_timeout_is_inconclusive(self):
        with patch.object(live, "time") as clock, patch.object(subprocess, "check_output") as run, \
                patch("builtins.print"):
            clock.monotonic.side_effect = [0, 0, 12, 155]
            clock.time.return_value = 105
            run.side_effect = [
                plistlib.dumps([raw()]), subprocess.TimeoutExpired("status", 10),
                plistlib.dumps([raw()]), subprocess.CalledProcessError(1, "status")]
            self.assertEqual(live.check("helper"), 2)
            self.assertEqual(run.call_count, 4)

    def test_three_distinct_comparable_snapshots_required(self):
        for last_count, expected in [(2, 2), (1, 0)]:
            with patch.object(live, "time") as clock, patch.object(live, "subprocess") as commands, \
                    patch("builtins.print"):
                clock.monotonic.side_effect = [0, 0, 2, 4, 6, 155]
                clock.time.return_value = 105
                commands.check_output.side_effect = [
                    plistlib.dumps([raw(93)]), report(93), plistlib.dumps([raw(93)]),
                    plistlib.dumps([raw(96)]), report(96),
                    plistlib.dumps([raw(100)]), report(100, count=last_count)]
                self.assertEqual(live.check("helper"), expected)
