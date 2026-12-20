"""Validate the CLI contract and the actual three-line v0.2.4 format offline."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import unittest
from unittest.mock import patch

from installed_app import battery_snapshot, parse_status, probe_status


LEGACY = "Login enabled\nSource age 5s, DRAINING, input 4 W, usage 5 W\nPlaced Wattcher widgets: 1\n"


def record(**fields):
    result = dict(schemaVersion=1, login="enabled", placedWidgets=1, errors=[],
                  reading=dict(date=100, status="DRAINING", inputW=4, usageW=5, plugged=True, sampleCount=1))
    result.update(fields)
    return result


class StatusTests(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("STATUS_FIXTURES"), "Run ./test.sh for the Swift encoder fixtures")
    def test_swift_wire_format(self):
        lines = Path(os.environ["STATUS_FIXTURES"]).read_text().splitlines()
        full, failed, timeout, unavailable = [parse_status(line, int(i != 0)) for i, line in enumerate(lines)]
        self.assertEqual(full.errors, ())
        self.assertEqual(full.reading["date"], 1_800_000_000)
        self.assertEqual(full.placed_widgets, 1)
        self.assertEqual(failed.reading, full.reading)
        self.assertEqual(failed.errors, ("widgetQueryFailed",))
        self.assertEqual(timeout.errors, ("widgetQueryTimedOut",))
        self.assertEqual(unavailable.errors, ("loginUnavailable", "widgetQueryFailed", "storeUnavailable"))

    def test_partial_widget_error_keeps_reading_even_on_nonzero_exit(self):
        for problem in ("widgetQueryFailed", "widgetQueryTimedOut"):
            value = record(errors=[problem])
            del value["placedWidgets"]
            with patch("installed_app.subprocess.run", return_value=subprocess.CompletedProcess(
                    [], 1, stdout=json.dumps(value))) as run:
                result = probe_status("helper")
            self.assertEqual(run.call_args.args[0], ["helper", "--status", "--json"])
            self.assertEqual(result.errors, (problem,))
            self.assertEqual(result.reading["date"], 100)
            self.assertIsNone(result.placed_widgets)

    def test_missing_reading_and_valid_absence_are_distinct(self):
        value = record(errors=["readingUnavailable"])
        del value["reading"]
        partial = parse_status(json.dumps(value), 1)
        self.assertEqual(partial.placed_widgets, 1)
        self.assertIsNone(partial.reading)
        self.assertEqual(partial.errors, ("readingUnavailable",))
        value.update(placedWidgets=0, errors=[])
        absent = parse_status(json.dumps(value), 0)
        self.assertEqual(absent.placed_widgets, 0)
        self.assertFalse(absent.errors)
        self.assertEqual(parse_status(json.dumps(record()), 1).errors, ("statusFailed",))

    def test_fail_closed_on_malformed_unsupported_or_contradictory_json(self):
        bad = ["", "[]", "null", "{", "{\n" + LEGACY, json.dumps(record()) + LEGACY,
               '{"schemaVersion":1,' + json.dumps(record())[1:]]
        for key in record():
            value = record()
            del value[key]
            bad.append(json.dumps(value))
        for value in (record(schemaVersion=True), record(schemaVersion=2), record(errors=""),
                      record(placedWidgets=False), record(placedWidgets=-1), record(placedWidgets=None),
                      record(errors=["widgetQueryFailed"]), record(errors=[{}]),
                      record(login="unknown"), record(reading=None)):
            bad.append(json.dumps(value))
        for field, invalid in (("sampleCount", True), ("sampleCount", 11), ("inputW", -1),
                               ("usageW", 2.5), ("status", "OFF"), ("plugged", 1), ("date", 0)):
            value = record()
            value["reading"][field] = invalid
            bad.append(json.dumps(value))
        for output in bad:
            with self.subTest(output=output):
                self.assertEqual(parse_status(output, 0).errors, ("malformedStatus",))

    def test_status_timeout_and_unavailable_helper(self):
        with patch("installed_app.subprocess.run",
                   side_effect=[subprocess.TimeoutExpired("probe", 10), FileNotFoundError()]):
            self.assertEqual(probe_status("helper").errors, ("statusTimeout",))
            self.assertEqual(probe_status("helper").errors, ("statusUnavailable",))

    def test_published_legacy_format_and_widgetkit_errors(self):
        result = parse_status(LEGACY, 0)
        self.assertEqual((result.version, result.placed_widgets, result.errors), (0, 1, ()))
        self.assertNotIn("sampleCount", result.reading)
        prefix = LEGACY.split("Placed")[0]
        self.assertTrue(parse_status(prefix, 0).errors)
        self.assertTrue(parse_status(LEGACY + "Placed Wattcher widgets: 1\n", 0).errors)
        for suffix, code, error in (("Widget query failed: private details", 0, "widgetQueryFailed"),
                                    ("Widget query timed out", 1, "widgetQueryTimedOut")):
            partial = parse_status(prefix + suffix, code)
            self.assertEqual(partial.errors, (error,))
            self.assertEqual(partial.reading["age"], 5)
            self.assertIsNone(partial.placed_widgets)
            self.assertNotIn("private details", repr(partial))

    def test_unobservable_registry_is_never_an_empty_measurement(self):
        raw = dict(UpdateTime=100, ExternalConnected=False)
        bad = [b"", b"bad", b"<?xml version='1.0'?><plist>", subprocess.TimeoutExpired("ioreg", 5)]
        bad.extend(plistlib.dumps(rows) for rows in (
            [], {}, [raw, raw], [{}], [dict(raw, UpdateTime=True)], [dict(raw, UpdateTime=-5)],
            [dict(raw, ExternalConnected=0)], [dict(UpdateTime=1)]))
        with patch("installed_app.subprocess.check_output", side_effect=bad + [plistlib.dumps([raw])]):
            for _ in bad:
                self.assertIsNone(battery_snapshot())
            self.assertEqual(battery_snapshot(), raw)
