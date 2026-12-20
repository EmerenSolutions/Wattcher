"""Offline regression tests. No installed app, logs or hardware are accessed."""
from datetime import datetime
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import installed_app
from installed_app import HELPER, WIDGET, Status, resolve_app
from test_status import LEGACY
import performance


HELPER_ID = ("helper", 100, 1)
WIDGET_ID = ("widget", 101, 2)


def measure(*batches, optional=False):
    frames = [(i * 5, {key: performance.Usage(user=i, system=i, interrupt_wakes=2 * i,
                                              footprint=performance.MIB) for key in batch})
              for i, batch in enumerate(batches)]
    return performance.summarize(frames, seconds_per_tick=0.01, widget_optional=optional)


class CoverageTests(unittest.TestCase):
    def test_complete_run(self):
        both = [HELPER_ID, WIDGET_ID]
        result = measure(both, both, both)
        self.assertFalse(result["partial_process_coverage"])
        self.assertEqual(result["observed_roles"], ["helper", "widget"])
        self.assertEqual(result["sample_count"], 3)
        self.assertEqual(result["elapsed_s"], 10)
        self.assertEqual(result["cpu_pct_one_core"], 0.8)
        self.assertEqual(result["footprint_mib"]["peak_sampled"], 2)
        self.assertEqual(result["interrupt_wakes"], 8)

    def test_never_observed_widget_is_partial_by_default(self):
        result = measure([HELPER_ID], [HELPER_ID])
        self.assertTrue(result["partial_process_coverage"])
        self.assertEqual(result["expected_roles"], ["helper", "widget"])
        self.assertEqual(result["missing_roles"], ["widget"])
        self.assertEqual(result["role_coverage"]["widget"]["samples"], 0)
        helper_only = measure([HELPER_ID], [HELPER_ID], optional=True)
        self.assertFalse(helper_only["partial_process_coverage"])
        self.assertEqual(helper_only["expected_roles"], ["helper"])

    def test_helper_always_required(self):
        result = measure([WIDGET_ID], [WIDGET_ID], optional=True)
        self.assertTrue(result["partial_process_coverage"])
        self.assertEqual(result["missing_roles"], ["helper"])
        empty = measure([], [])
        self.assertTrue(empty["partial_process_coverage"])
        self.assertEqual(empty["missing_roles"], ["helper", "widget"])
        self.assertNotIn("cpu_s", empty)

    def test_optional_widget_still_requires_full_coverage_if_seen(self):
        both = [HELPER_ID, WIDGET_ID]
        result = measure(both, [HELPER_ID], both, optional=True)
        self.assertTrue(result["partial_process_coverage"])
        self.assertEqual(result["role_coverage"]["widget"]["samples"], 2)
        self.assertEqual(result["missing_roles"], [])

    def test_restarts_and_duplicate_processes(self):
        both = [HELPER_ID, WIDGET_ID]
        reused = ("widget", WIDGET_ID[1], 999)
        duplicate = ("widget", 200, 3)
        for result in (measure(both, [HELPER_ID, reused]),
                       measure(both + [duplicate], both + [duplicate])):
            self.assertTrue(result["partial_process_coverage"])
            self.assertEqual(result["role_coverage"]["widget"]["instances"], 2)
            self.assertTrue(result["role_coverage"]["helper"]["complete"])


    def test_bad_timing_or_counters_do_not_report_aggregate_deltas(self):
        def sample(t, writes):
            return t, {HELPER_ID: performance.Usage(written=writes)}

        for frames in ([], [sample(0, 1)], [sample(0, 1), sample(0, 2)],
                       [sample(0, 5), sample(5, 2), sample(10, 6)]):
            report = performance.summarize(frames, 1, True)
            self.assertTrue(report["partial_process_coverage"])
            self.assertNotIn("cpu_s", report)
            self.assertNotIn("disk_bytes_written", report)
        partial = measure([HELPER_ID], [HELPER_ID, WIDGET_ID])
        self.assertNotIn("cpu_s", partial)
        self.assertNotIn("cpu_s", partial["processes"][1])
        self.assertIn("cpu_s", partial["processes"][0])


class ReloadTests(unittest.TestCase):
    def events(self, *messages):
        lines = []
        for i, message in enumerate(messages):
            stamp = datetime.fromtimestamp(1000 + i / 10).isoformat(" ", timespec="milliseconds")
            lines.append(f"{stamp} {message} io.emeren.wattcher.power")
        return performance.parse_reloads("\n".join(lines), 1000, 1002, {100})

    def test_only_pair_each_success_once(self):
        request = "Wattcher[100:abc] reloadTimelines(ofKind:)"
        result = self.events(request, request, "timeline.store] Reload success", "timeline.store] Reload failed")
        self.assertEqual(result["evidence"], "observed")
        self.assertEqual((result["requests"], result["successes"], result["failures"]), (2, 1, 1))
        self.assertEqual(result["paired_ms"], [200])
        self.assertEqual(result["unpaired_requests"], 1)

    def test_compact_filter_header_and_other_installations(self):
        start = datetime(2026, 1, 1, 12).timestamp()
        lines = """Filtering the log data using "eventMessage CONTAINS io.emeren.wattcher.power"
Timestamp               Ty Process[PID:TID]
2026-01-01 12:00:00.010 Df Wattcher[100:abc] reloadTimelines(ofKind:) io.emeren.wattcher.power
2026-01-01 12:00:00.120 Df chronod[94:ab] [com.apple:timeline.store] Reload success io.emeren.wattcher.power"""
        result = performance.parse_reloads(lines, start, start + 1, {100})
        self.assertEqual(result["evidence"], "observed")
        self.assertEqual(result["paired_ms"], [110])
        other = performance.parse_reloads(lines, start, start + 1, {55})
        self.assertEqual(other, dict(evidence="ambiguous", requests=0))
        self.assertEqual(self.events("reloadTimelines(ofKind:)")["evidence"], "malformed")

    def test_unobservable_logs_are_not_counted_as_zero(self):
        for text in ("", "Timestamp   Process", "other widget timeline.store] Reload success"):
            self.assertEqual(performance.parse_reloads(text, 1000, 1001, {100}), {"evidence": "no_matching_events"})
        self.assertEqual(self.events("timeline.store] unknown"), {"evidence": "malformed"})
        mixed = self.events("timeline.store] unknown", "Wattcher[100:abc] reloadTimelines(ofKind:)")
        self.assertEqual(mixed["evidence"], "partial")
        malformed = "2026-99-99 00:00:00.001 io.emeren.wattcher.power"
        self.assertEqual(performance.parse_reloads(malformed, 0, 1, {100}), {"evidence": "malformed"})
        with patch("performance.subprocess.check_output", side_effect=[
                subprocess.TimeoutExpired("log", 30), subprocess.CalledProcessError(1, "log")]):
            for _ in range(2):
                self.assertEqual(performance.reloads(1000, 1002, {100}), {"evidence": "unavailable"})


class InstallationTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        home = Path(directory.name).resolve() / "Home Folder"
        self.user = home / "Applications/Wattcher.app"
        self.system = home.parent / "Applications/Wattcher.app"
        for mock in (patch.object(installed_app, "DEFAULT_APPS", (self.user, self.system)),
                     patch.dict("os.environ", {"HOME": str(home)})):
            mock.start()
            self.addCleanup(mock.stop)

    def install_fixture(self, app, identifier="io.emeren.wattcher"):
        (app / HELPER).parent.mkdir(parents=True)
        (app / HELPER).touch()
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=identifier, CFBundleShortVersionString="1.2.3", CFBundleVersion="45")))

    def test_find_both_standard_locations_and_require_selection_on_conflict(self):
        with self.assertRaisesRegex(ValueError, "--app"):
            resolve_app()
        self.install_fixture(self.system)
        self.assertEqual(resolve_app(), self.system)
        self.install_fixture(self.user)
        with self.assertRaisesRegex(ValueError, "--app"):
            resolve_app()
        self.assertEqual(resolve_app(str(self.system)), self.system)
        self.assertEqual(resolve_app("~/Applications/Wattcher.app"), self.user)

    def test_installation_metadata_redacts_all_custom_paths(self):
        labels = [(self.user, "~/Applications/Wattcher.app"),
                  (Path("/Applications/Wattcher.app"), "/Applications/Wattcher.app"),
                  (self.user.parent / "Private folder/Wattcher.app", "custom"),
                  (Path("/Volumes/Private client/Applications/Wattcher.app"), "custom"),
                  (Path("/Applications/Private name.app"), "custom")]
        info = dict(CFBundleShortVersionString="1.2.3", CFBundleVersion="45")
        with patch("performance.bundle_info", return_value=info), \
                patch("performance.platform.mac_ver", return_value=("14.0",)), \
                patch("performance.subprocess.check_output", return_value="MacTest,1"):
            for path, label in labels:
                report = performance.metadata(path)
                self.assertEqual(report["installation_path"], label)
                self.assertNotIn("Private", repr(report))

    def test_reject_unrelated_bundle(self):
        self.install_fixture(self.user, identifier="other.app")
        with self.assertRaises(ValueError):
            resolve_app(self.user)

    def test_malformed_bundle_metadata(self):
        self.install_fixture(self.user)
        path = self.user / "Contents/Info.plist"
        info = plistlib.loads(path.read_bytes())
        path.write_bytes(plistlib.dumps(dict(info, CFBundleVersion=b"17")))
        with self.assertRaises(ValueError):
            resolve_app()
        path.write_bytes(b"<?xml version='1.0'?><plist>")
        with self.assertRaises(ValueError):
            resolve_app()

    def run_audit(self, *, probes=(), battery=(None, None), events=None, batches=None, model="MacTest", **options):
        metadata = dict(hardware_model=model, macos_version="14.0")
        with patch("performance.metadata", return_value=metadata), \
                patch("performance.probe_status", side_effect=probes) as probe, \
                patch("performance.resource_api", return_value=(None, 1)), patch("performance.time") as clock, \
                patch("performance.battery_snapshot", side_effect=battery), \
                patch("performance.reloads", return_value=events or dict(evidence="no_matching_events")), \
                patch("performance.processes", side_effect=batches or [{HELPER_ID: performance.Usage()}] * 2):
            clock.time.side_effect = [t for t, raw in enumerate(battery, 1000) for _ in range(2 if raw else 1)]
            clock.monotonic.side_effect = [0, 0, 1]
            result = performance.audit(1, **options)
        if options.get("skip_placement"):
            probe.assert_not_called()
        return result

    def test_missing_metadata_and_reversed_sensor_time_are_inconclusive(self):
        self.install_fixture(self.user)
        battery = [dict(UpdateTime=stamp, ExternalConnected=False) for stamp in (999, 987)]
        result = self.run_audit(battery=battery, widget_optional=True, skip_placement=True, model=None)
        self.assertEqual(result["issues"], ["batteryTimeReversed", "metadataUnavailable"])
        self.assertEqual(performance.exit_code(result), 2)

    def test_skip_placement_and_run_without_a_widget(self):
        self.install_fixture(self.system)
        sample = dict(UpdateTime=998, ExternalConnected=False)
        result = self.run_audit(battery=[sample, sample], widget_optional=True, skip_placement=True)
        self.assertEqual(result["placed_widgets"], dict(before=None, after=None))
        self.assertFalse(result["placement_checked"])
        self.assertFalse(result["partial_process_coverage"])
        self.assertEqual(performance.exit_code(result), 0)

    def test_confirmed_placement_requires_widget_coverage_even_with_a_paired_reload(self):
        self.install_fixture(self.user)
        battery = [dict(UpdateTime=998, ExternalConnected=False)] * 2
        paired = dict(evidence="observed", requests=1, paired_within_1s=1)
        for events in (paired, None):
            result = self.run_audit(probes=[Status(placed_widgets=1)] * 2, battery=battery,
                                    events=events, widget_optional=True)
            self.assertEqual(result["expected_roles"], ["helper", "widget"])
            self.assertEqual(result["missing_roles"], ["widget"])
            self.assertIn("partialProcessCoverage", result["issues"])
            self.assertEqual("reloadsUnobservable" in result["issues"], events is None)
            self.assertNotIn("cpu_s", result)
            self.assertEqual(performance.exit_code(result), 2)

    def test_resident_widget_without_placement_does_not_need_reloads(self):
        self.install_fixture(self.user)
        both = {HELPER_ID: performance.Usage(footprint=performance.MIB),
                WIDGET_ID: performance.Usage(footprint=performance.MIB)}
        battery = [dict(UpdateTime=998, ExternalConnected=False)] * 2
        result = self.run_audit(probes=[Status(placed_widgets=0)] * 2, batches=[both, both],
                                battery=battery, widget_optional=True)
        self.assertEqual(result["expected_roles"], ["helper"])
        self.assertEqual(result["observed_roles"], ["helper", "widget"])
        self.assertEqual(result["footprint_mib"]["end"], 2)
        self.assertEqual(result["issues"], [])
        self.assertEqual(performance.exit_code(result), 0)

    def test_expect_idle_rejects_live_reload_even_with_a_valid_performance_sample(self):
        self.install_fixture(self.user)
        both = {HELPER_ID: performance.Usage(), WIDGET_ID: performance.Usage()}
        settings = dict(probes=[Status(version=1, placed_widgets=1, reading={"date": 998})] * 2,
                        batches=[both, both], events=dict(evidence="observed", requests=1, paired_within_1s=1),
                        battery=[dict(UpdateTime=t, ExternalConnected=False) for t in (998, 1001)])
        self.assertEqual(self.run_audit(widget_optional=True, **settings)["issues"], [])
        result = self.run_audit(expect_idle=True, **settings)
        self.assertIn("widgetStillReported", result["issues"])
        self.assertEqual(performance.exit_code(result), 2)

    def test_expect_idle_requires_confirmed_clear_and_sensor_advance(self):
        self.install_fixture(self.user)
        cleared = Status(version=1, placed_widgets=0)
        pending = Status(version=1, placed_widgets=0, reading={"date": 998})
        battery = [dict(UpdateTime=t, ExternalConnected=False) for t in (998, 1001)]
        for probes, samples, reason in [
                ([cleared, cleared], battery, None),
                ([pending, cleared], battery, "readingNotCleared"),
                ([cleared, pending], battery, "readingNotCleared"),
                ([cleared, Status(version=0, placed_widgets=0)], battery, "clearUnverified"),
                ([cleared, Status(errors=("statusTimeout",))], battery, "statusProbeFailed"),
                ([cleared, cleared], [battery[0]] * 2, "noSensorUpdate"),
                ([cleared, cleared], [battery[0], dict(UpdateTime=999, ExternalConnected=False)], "noSensorUpdate")]:
            with self.subTest(reason=reason, probes=probes):
                result = self.run_audit(probes=probes, battery=samples, expect_idle=True)
                self.assertEqual(performance.exit_code(result), 2 if reason else 0)
                if reason:
                    self.assertIn(reason, result["issues"])
        result = self.run_audit(probes=[cleared, cleared], battery=battery, expect_idle=True,
                                events=dict(evidence="observed", requests=1, paired_within_1s=1))
        self.assertIn("unexpectedReloadRequest", result["issues"])
        with self.assertRaisesRegex(ValueError, "placement"):
            self.run_audit(expect_idle=True, skip_placement=True)

    def test_expect_idle_rejects_helper_writes_even_when_both_probes_are_clear(self):
        self.install_fixture(self.user)
        initial = {HELPER_ID: performance.Usage()}
        for counter in ("written", "logical"):
            final = {HELPER_ID: performance.Usage(**{counter: 4096})}
            result = self.run_audit(probes=[Status(version=1, placed_widgets=0)] * 2,
                                    battery=[dict(UpdateTime=t, ExternalConnected=False) for t in (998, 1001)],
                                    batches=[initial, final], expect_idle=True)
            self.assertIn("helperWritesDuringIdle", result["issues"])
            self.assertEqual(performance.exit_code(result), 2)

    def test_idle_audit_distinguishes_helper_requests_from_system_reloads(self):
        self.install_fixture(self.user)
        battery = [dict(UpdateTime=998, ExternalConnected=False)] * 2
        for requests, expected in ((0, []), (1, ["unexpectedReloadRequest"])):
            events = dict(evidence="observed", requests=requests, successes=1, paired_within_1s=requests)
            result = self.run_audit(probes=[Status(placed_widgets=0)] * 2, battery=battery,
                                    events=events, widget_optional=True)
            self.assertEqual(result["issues"], expected)
        skipped = self.run_audit(skip_placement=True, widget_optional=True, battery=battery,
                                 events=dict(evidence="observed", requests=1, paired_within_1s=0))
        self.assertEqual(skipped["issues"], ["noPairedReloads"])

    def test_placed_and_skipped_workloads_with_running_widget(self):
        self.install_fixture(self.user)
        both = {HELPER_ID: performance.Usage(), WIDGET_ID: performance.Usage()}
        battery = [dict(UpdateTime=998, ExternalConnected=False)] * 2
        paired = dict(evidence="observed", requests=1, paired_within_1s=1)
        for skip in (False, True):
            for events in (paired, None):
                result = self.run_audit(probes=[Status(placed_widgets=1)] * 2, batches=[both, both],
                                        battery=battery, events=events, widget_optional=True, skip_placement=skip)
                self.assertEqual(result["issues"], [] if events else ["reloadsUnobservable"])
                self.assertEqual(performance.exit_code(result), 0 if events else 2)

    def test_unknown_placement_never_means_unplaced(self):
        self.install_fixture(self.user)
        probes = [Status(placed_widgets=0), Status(errors=("statusTimeout",))]
        result = self.run_audit(probes=probes, battery=[dict(UpdateTime=998, ExternalConnected=True)] * 2,
                                widget_optional=True)
        self.assertEqual(result["missing_roles"], ["widget"])
        self.assertIn("statusProbeFailed", result["issues"])
        self.assertEqual(performance.exit_code(result), 2)

    def test_timeout_unknowns_and_missing_processes_remain_inconclusive(self):
        self.install_fixture(self.system)
        probes = [Status(placed_widgets=0), Status(errors=("statusTimeout",))]
        result = self.run_audit(probes=probes, batches=[{}, subprocess.TimeoutExpired("ps", 5)])
        self.assertEqual(result["placed_widgets"], dict(before=0, after=None))
        self.assertEqual(result["status_errors"]["after"], ("statusTimeout",))
        self.assertTrue(result["partial_process_coverage"])
        for issue in ("noPlacedWidget", "statusProbeFailed", "partialProcessCoverage", "batteryUnavailable",
                      "processProbeFailed", "reloadsUnobservable"):
            self.assertIn(issue, result["issues"])
        self.assertEqual(performance.exit_code(result), 2)

    def test_retain_valid_process_data_when_conditions_change_or_logs_fail(self):
        self.install_fixture(self.user)
        probes = [Status(placed_widgets=1), Status(placed_widgets=2)]
        battery = [dict(UpdateTime=999, ExternalConnected=ac) for ac in (True, False)]
        both = {HELPER_ID: performance.Usage(), WIDGET_ID: performance.Usage()}
        result = self.run_audit(probes=probes, battery=battery, widget_optional=True,
                                batches=[both, both], events=dict(evidence="unavailable"))
        self.assertEqual(result["issues"], ["placementChanged", "powerSourceChanged", "reloadsUnobservable"])
        self.assertIn("cpu_s", result)
        self.assertEqual(performance.exit_code(result), 2)
        failed = self.run_audit(probes=probes, battery=battery, events=dict(evidence="observed", failures=1))
        self.assertEqual(performance.exit_code(failed), 1)

    def test_audit_measures_only_selected_executables_and_excludes_status_probes(self):
        self.install_fixture(self.user)
        events = []

        def output(command, **kwargs):
            if command[0] == "/usr/sbin/sysctl":
                return "MacTest,1\n"
            if command[0] == "/bin/ps":
                events.append("frame")
                return (f" 100 {self.user / HELPER}\n 101 {self.user / WIDGET}\n"
                        f" 102 {self.system / WIDGET}\n")
            self.fail(f"Unexpected probe {command[0]}")

        def status(command, **kwargs):
            self.assertEqual(command, [self.user / HELPER, "--status", "--json"])
            events.append("status")
            return subprocess.CompletedProcess(command, 0, stdout=LEGACY)

        with patch("performance.subprocess.check_output", side_effect=output), \
                patch("installed_app.subprocess.run", side_effect=status), \
                patch("performance.platform.mac_ver", return_value=("14.0",)), \
                patch("performance.resource_api") as api, patch("performance.time") as clock, \
                patch("performance.battery_snapshot", return_value=dict(UpdateTime=995, ExternalConnected=True)), \
                patch("performance.reloads", return_value=dict(evidence="observed", paired_within_1s=1)):
            api.return_value = (api, 1)
            api.proc_pid_rusage.return_value = 0
            clock.time.side_effect = [1000, 1000, 1005, 1005, 1007, 1007]
            clock.monotonic.side_effect = [10, 10, 15, 15, 17]
            result = performance.audit(7)
        self.assertEqual(events, ["status", "frame", "frame", "frame", "status"])
        self.assertEqual(result["installation_path"], "~/Applications/Wattcher.app")
        self.assertEqual((result["version"], result["build"]), ("1.2.3", "45"))
        self.assertEqual(result["hardware_model"], "MacTest,1")
        self.assertEqual(result["macos_version"], "14.0")
        self.assertEqual(result["placed_widgets"], dict(before=1, after=1))
        self.assertEqual(performance.exit_code(result), 0)
        self.assertEqual(result["requested_s"], 7)
        self.assertEqual(result["elapsed_s"], 7)
        self.assertFalse(result["partial_process_coverage"])
        self.assertEqual([p["pid"] for p in result["processes"]], [100, 101])
