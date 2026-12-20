"""Read-only Wattcher audit. Run with python3 Tests/performance.py [--seconds 130].

Samples running processes every five seconds. The read-only --status command
checks placement outside the timed interval unless --skip-placement is set.
Discard partial runs. CPU and I/O deltas exclude unobserved lifetimes. Reload
latency estimates pair helper requests with system-wide WidgetKit events.
Exit codes are 0 for complete, 1 for observed reload failure and 2 for inconclusive.
"""
import argparse
import ctypes as ct
from datetime import datetime
from functools import lru_cache
import json
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys
import time

from installed_app import HELPER, WIDGET, battery_snapshot, bundle_info, probe_status, resolve_app

MIB = 1024 ** 2


def installation_label(app):
    """Only standard installation paths are safe to include in a shared report."""
    if app == Path.home() / "Applications/Wattcher.app":
        return "~/Applications/Wattcher.app"
    if app == Path("/Applications/Wattcher.app"):
        return "/Applications/Wattcher.app"
    return "custom"


def metadata(app):
    info = bundle_info(app)
    try:
        model = subprocess.check_output(
            ["/usr/sbin/sysctl", "-n", "hw.model"], text=True, timeout=5).strip() or None
    except (OSError, UnicodeError, subprocess.SubprocessError):
        model = None
    return dict(installation_path=installation_label(app), version=info["CFBundleShortVersionString"],
                build=info["CFBundleVersion"], macos_version=platform.mac_ver()[0],
                hardware_model=model)


# sys/resource.h, struct rusage_info_v4. Keep all trailing fields allocated.
class Usage(ct.Structure):
    _fields_ = [
        ("uuid", ct.c_uint8 * 16),
        ("user", ct.c_uint64), ("system", ct.c_uint64),
        ("package_wakes", ct.c_uint64), ("interrupt_wakes", ct.c_uint64),
        ("pageins", ct.c_uint64), ("wired", ct.c_uint64),
        ("resident", ct.c_uint64), ("footprint", ct.c_uint64),
        ("start", ct.c_uint64), ("exit_and_children", ct.c_uint64 * 7),
        ("read", ct.c_uint64), ("written", ct.c_uint64),
        ("qos_and_billing", ct.c_uint64 * 9), ("logical", ct.c_uint64),
        ("remaining", ct.c_uint64 * 7),
    ]


@lru_cache(maxsize=1)
def resource_api():
    libproc = ct.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    libproc.proc_pid_rusage.argtypes = [ct.c_int, ct.c_int, ct.POINTER(Usage)]
    timebase = (ct.c_uint32 * 2)()
    if ct.CDLL(None).mach_timebase_info(ct.byref(timebase)) or not all(timebase):
        raise RuntimeError("Cannot determine Mach timebase")
    return libproc, timebase[0] / timebase[1] / 1e9


def processes(roles):
    libproc, _ = resource_api()
    listing = subprocess.check_output(
        ["/bin/ps", "-Aww", "-o", "pid=", "-o", "comm="], text=True, timeout=5)
    for line in listing.splitlines():
        fields = line.split(None, 1)
        if len(fields) != 2 or fields[1] not in roles:
            continue
        pid = int(fields[0])
        usage = Usage()
        if libproc.proc_pid_rusage(pid, 4, ct.byref(usage)):
            if ct.get_errno() == 3:  # Process disappeared between ps and proc_pid_rusage.
                continue
            raise OSError(ct.get_errno(), "Cannot read resource counters for PID %d" % pid)
        yield (roles[fields[1]], pid, usage.start), usage


def local_stamp(t):
    return datetime.fromtimestamp(t).isoformat(timespec="milliseconds")


def reloads(start, end, helper_pids):
    predicate = ('(process == "Wattcher" AND eventMessage CONTAINS "reloadTimelines") OR '
                 '(process == "chronod" AND eventMessage CONTAINS "io.emeren.wattcher.power" '
                 'AND (eventMessage CONTAINS "Reload success" OR eventMessage CONTAINS "Reload failed"))')
    try:
        lines = subprocess.check_output([
            "/usr/bin/log", "show", "--style", "compact", "--info",
            "--start", datetime.fromtimestamp(start).strftime("%Y-%m-%d %H:%M:%S"),
            "--predicate", predicate], text=True, stderr=subprocess.DEVNULL, timeout=30)
    except (OSError, UnicodeError, subprocess.SubprocessError):
        return dict(evidence="unavailable")
    return parse_reloads(lines, start, end, helper_pids)


def parse_reloads(lines, start, end, helper_pids):
    """Count only explicit, attributable events. Missing logs cannot establish zero reloads."""
    requests, successes, failures = [], [], []
    malformed = False
    other_helper = False
    for line in lines.splitlines():
        if line.startswith("Filtering the log data using") or not re.search(r"\bio\.emeren\.wattcher\.power\b", line):
            continue
        try:
            when = datetime.fromisoformat(line[:23]).timestamp()
        except (ValueError, OverflowError, OSError):
            malformed = True
            continue
        if not start <= when <= end:
            continue
        if "reloadTimelines(ofKind:)" in line:
            helper = re.search(r"\bWattcher\[([0-9]+)[:\]]", line)
            if not helper:
                malformed = True
            elif int(helper[1]) not in helper_pids:
                other_helper = True
            else:
                requests.append(when)
        elif "timeline.store]" in line and "Reload success" in line:
            successes.append(when)
        elif "timeline.store]" in line and "Reload failed" in line:
            failures.append(when)
        else:
            malformed = True
    if other_helper:
        # chronod does not identify which installed copy initiated its reload.
        return dict(evidence="ambiguous", requests=len(requests))
    if not (requests or successes or failures):
        return dict(evidence="malformed" if malformed else "no_matching_events")
    # Only pair one success per request in the following second. WidgetKit can
    # also reload on its own or coalesce requests.
    unmatched = successes.copy()
    delays = []
    for t in requests:
        match = next((s for s in unmatched if 0 <= s - t <= 1), None)
        if match is not None:
            unmatched.remove(match)
            delays.append(round(1000 * (match - t)))
    return dict(evidence="partial" if malformed else "observed",
                requests=len(requests), successes=len(successes), failures=len(failures),
                paired_within_1s=len(delays), unpaired_requests=len(requests) - len(delays),
                median_ms=statistics.median(delays) if delays else None,
                paired_ms=delays)


def summarize(frames, seconds_per_tick, widget_optional):
    """Require one continuous process per role. A PID can be reused after a restart."""
    expected = {"helper"} if widget_optional else {"helper", "widget"}
    tracks, footprints = {}, []
    counts = {"helper": 0, "widget": 0}
    for now, batch in frames:
        footprints.append(sum(v.footprint for v in batch.values()))
        for role in {key[0] for key in batch}:
            counts[role] += 1
        for key, value in batch.items():
            tracks.setdefault(key, []).append((now, value))

    elapsed = frames[-1][0] - frames[0][0] if frames else 0
    timed = len(frames) >= 2 and all(b[0] > a[0] for a, b in zip(frames, frames[1:]))
    observed = {role for role, _, _ in tracks}
    # A missing optional widget is fine. If one ran for only part of the
    # measurement, the aggregate still omits some of its work.
    coverage = {}
    for role, count in counts.items():
        instances = sum(key[0] == role for key in tracks)
        coverage[role] = dict(samples=count, instances=instances,
                              complete=timed and instances == 1 and count == len(frames))
    partial = any(not coverage[role]["complete"] for role in expected | observed)
    report = dict(expected_roles=sorted(expected), observed_roles=sorted(observed),
                  missing_roles=sorted(expected - observed), partial_process_coverage=partial,
                  sample_count=len(frames), role_coverage=coverage, elapsed_s=round(elapsed, 2),
                  processes=[])
    if not tracks:
        return report  # No measurements. Do not report zero resource consumption.

    totals = dict(cpu=0, interrupt_wakes=0, package_wakes=0, disk_bytes_written=0, logical_bytes_written=0)
    for (role, pid, _), samples in tracks.items():
        first_t, a = samples[0]
        last_t, b = samples[-1]
        details = dict(role=role, pid=pid, samples=len(samples), footprint_mib=round(b.footprint / MIB, 2))
        report["processes"].append(details)
        if not coverage[role]["complete"]:
            continue
        counters = ("user", "system", "interrupt_wakes", "package_wakes", "written", "logical")
        if any(getattr(current, key) < getattr(previous, key)
               for (_, previous), (_, current) in zip(samples, samples[1:]) for key in counters):
            details["counter_reset"] = True
            coverage[role]["complete"] = False
            report["partial_process_coverage"] = True
            continue
        delta = dict(cpu=(b.user + b.system - a.user - a.system) * seconds_per_tick,
                     interrupt_wakes=b.interrupt_wakes - a.interrupt_wakes,
                     package_wakes=b.package_wakes - a.package_wakes,
                     disk_bytes_written=b.written - a.written,
                     logical_bytes_written=b.logical - a.logical)
        for key in totals:
            totals[key] += delta[key]
        details.update(observed_s=round(last_t - first_t, 2), cpu_s=round(delta.pop("cpu"), 5), **delta)
    if report["partial_process_coverage"]:
        return report
    cpu = totals.pop("cpu")
    report.update(cpu_pct_one_core=round(100 * cpu / elapsed, 4), cpu_s=round(cpu, 5),
                  footprint_mib=dict(start=round(footprints[0] / MIB, 2),
                                     end=round(footprints[-1] / MIB, 2),
                                     peak_sampled=round(max(footprints) / MIB, 2)), **totals)
    return report


def audit(seconds, app=None, widget_optional=False, skip_placement=False, expect_idle=False):
    if expect_idle and skip_placement:
        raise ValueError("--expect-idle requires placement checks")
    if seconds <= 0:
        raise ValueError("--seconds must be positive")
    app = resolve_app(app)
    roles = {str(app / HELPER): "helper", str(app / WIDGET): "widget"}
    info = metadata(app)
    _, seconds_per_tick = resource_api()
    issues = set()
    if not info["hardware_model"] or not info["macos_version"]:
        issues.add("metadataUnavailable")
    before = None if skip_placement else probe_status(app / HELPER)
    frames, readings = [], []
    offset = 0
    while True:
        try:
            batch = dict(processes(roles))
        except (OSError, ValueError, subprocess.SubprocessError):
            issues.add("processProbeFailed")
            batch = {}
        now, wall = time.monotonic(), time.time()
        if not frames:
            start = wall
        elif abs(now - frames[0][0] - offset) > 1:
            issues.add("timingDiscontinuity")
        frames.append((now, batch))
        raw = battery_snapshot()
        if raw is None or not 0 <= time.time() - raw["UpdateTime"] < 300:
            issues.add("batteryUnavailable")
        else:
            sample = (raw["UpdateTime"], raw["ExternalConnected"])
            if readings and readings[-1][1] != sample[1]:
                issues.add("powerSourceChanged")
            if readings and sample[0] < readings[-1][0]:
                issues.add("batteryTimeReversed")
            if not readings or readings[-1] != sample:
                readings.append(sample)
        if offset == seconds:
            break
        offset = min(offset + 5, seconds)
        time.sleep(max(0, frames[0][0] + offset - time.monotonic()))
    end = wall
    after = None if skip_placement else probe_status(app / HELPER)
    probes = {"before": before, "after": after}
    counts = {key: status.placed_widgets if status else None for key, status in probes.items()}
    if not skip_placement:
        if before.errors or after.errors or None in counts.values():
            issues.add("statusProbeFailed")
        if None not in counts.values() and counts["before"] != counts["after"]:
            issues.add("placementChanged")
        if not (widget_optional or expect_idle) and 0 in counts.values():
            issues.add("noPlacedWidget")

    # A placed widget can run between samples. A resident extension can also
    # outlive removal. Only two confirmed zero counts establish an idle workload.
    unplaced = counts["before"] == counts["after"] == 0
    if expect_idle:
        # A stale WidgetKit registration can yield a perfectly good active
        # measurement after removal. It cannot establish an idle interval.
        if any(counts.values()):
            issues.add("widgetStillReported")
        if any(s.placed_widgets == 0 and s.reading is not None for s in probes.values()):
            issues.add("readingNotCleared")
        if any(s.version == 0 for s in probes.values()):
            issues.add("clearUnverified")  # Legacy text conflates missing and cleared snapshots.
        if not any(start <= stamp <= end and stamp > readings[0][0] for stamp, _ in readings[1:]):
            issues.add("noSensorUpdate")
    allow_absent = (widget_optional or expect_idle) and (unplaced or skip_placement)
    usage = summarize(frames, seconds_per_tick, allow_absent)
    if usage["partial_process_coverage"]:
        issues.add("partialProcessCoverage")
    if abs(end - start - usage["elapsed_s"]) > 1 or abs(usage["elapsed_s"] - seconds) > 1:
        issues.add("timingDiscontinuity")
    helpers = [p for p in usage["processes"] if p["role"] == "helper"]
    if expect_idle and unplaced and any(p.get("disk_bytes_written") or p.get("logical_bytes_written") for p in helpers):
        issues.add("helperWritesDuringIdle")
    helper_pids = {p["pid"] for p in helpers}
    events = reloads(start, end, helper_pids)
    # Without placement probes, retain the opt-in fallback to process evidence.
    idle = allow_absent and (unplaced or "widget" not in usage["observed_roles"])
    if events["evidence"] != "observed":
        if not (idle and events["evidence"] == "no_matching_events"):
            issues.add("reloadsUnobservable")
    elif idle and unplaced and events.get("requests"):
        issues.add("unexpectedReloadRequest")
    elif (not idle or events.get("requests")) and not events.get("paired_within_1s"):
        issues.add("noPairedReloads")
    if events.get("failures"):
        issues.add("reloadFailed")

    return dict(**info, start=local_stamp(start), end=local_stamp(end), requested_s=seconds,
                placement_checked=not skip_placement, expect_idle=expect_idle, placed_widgets=counts,
                status_errors={key: status.errors if status else None for key, status in probes.items()},
                **usage, battery_snapshots=[dict(source_time=local_stamp(t), plugged=plugged)
                                            for t, plugged in readings],
                widget_reloads=events, issues=sorted(issues))


def exit_code(report):
    if "reloadFailed" in report["issues"]:
        return 1
    return 2 if report["issues"] else 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=130)
    parser.add_argument("--app", help="Wattcher.app path, required if both Applications folders contain it")
    parser.add_argument("--widget-optional", action="store_true",
                        help="Allow an absent widget when both placement counts are zero or placement checks are skipped")
    parser.add_argument("--expect-idle", action="store_true",
                        help="Require zero widgets, cleared JSON readings and a battery update after removal")
    parser.add_argument("--skip-placement", action="store_true",
                        help="Do not invoke the installed binary with --status")
    args = parser.parse_args()
    try:
        result = audit(**vars(args))
    except (OSError, ValueError, RuntimeError) as error:
        parser.error(str(error))
    print(json.dumps(result, indent=2))
    sys.exit(exit_code(result))
