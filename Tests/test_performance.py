"""Offline regression tests. No installed app, logs or hardware are accessed."""
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import installed_app
from installed_app import HELPER, WIDGET, resolve_app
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

    def test_reject_unrelated_bundle(self):
        self.install_fixture(self.user, identifier="other.app")
        with self.assertRaises(ValueError):
            resolve_app(self.user)

    def test_placement_never_guesses_zero(self):
        with patch("performance.subprocess.check_output", side_effect=[
                "Placed Wattcher widgets: 0\n", "Widget query failed\n",
                subprocess.TimeoutExpired("status", 10)]):
            self.assertEqual(performance.placement(self.user), 0)
            self.assertIsNone(performance.placement(self.user))
            self.assertIsNone(performance.placement(self.user))

    def test_skip_placement_and_run_without_a_widget(self):
        self.install_fixture(self.system)
        with patch("performance.metadata", return_value={}), patch("performance.placement") as probe, \
                patch("performance.resource_api", return_value=(None, 1)), patch("performance.time") as clock, \
                patch("performance.battery", return_value=None), patch("performance.reloads", return_value={}), \
                patch("performance.processes", return_value={HELPER_ID: performance.Usage()}):
            clock.time.side_effect = [1000, 1001]
            clock.monotonic.side_effect = [0, 0, 1]
            result = performance.audit(1, widget_optional=True, skip_placement=True)
        probe.assert_not_called()
        self.assertEqual(result["placed_widgets"], dict(before=None, after=None))
        self.assertFalse(result["partial_process_coverage"])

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
            self.assertEqual(command, [self.user / HELPER, "--status"])
            events.append("status")
            return "Source age 5s, IDLE, input 0 W, usage 0 W\nPlaced Wattcher widgets: 1\n"

        with patch("performance.subprocess.check_output", side_effect=output), \
                patch("performance.platform.mac_ver", return_value=("14.0",)), \
                patch("performance.resource_api") as api, patch("performance.time") as clock, \
                patch("performance.battery", return_value=None), patch("performance.reloads", return_value={}):
            api.return_value = (api, 1)
            api.proc_pid_rusage.return_value = 0
            clock.time.side_effect = [1000, 1007]
            clock.monotonic.side_effect = [10, 10, 15, 15, 17]
            result = performance.audit(7)
        self.assertEqual(events, ["status", "frame", "frame", "frame", "status"])
        self.assertEqual(result["installation_path"], "~/Applications/Wattcher.app")
        self.assertEqual((result["version"], result["build"]), ("1.2.3", "45"))
        self.assertEqual(result["hardware_model"], "MacTest,1")
        self.assertEqual(result["macos_version"], "14.0")
        self.assertEqual(result["placed_widgets"], dict(before=1, after=1))
        self.assertEqual(result["requested_s"], 7)
        self.assertEqual(result["elapsed_s"], 7)
        self.assertFalse(result["partial_process_coverage"])
        self.assertEqual([p["pid"] for p in result["processes"]], [100, 101])
