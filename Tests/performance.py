"""Read-only Wattcher audit. Run with python3 Tests/performance.py [--seconds 130].

Samples running processes every five seconds. The read-only --status command
checks placement outside the timed interval unless --skip-placement is set.
Discard partial runs. CPU and I/O deltas exclude unobserved lifetimes. Reload
latency is from system-wide log events, not presentation on screen.
"""
import argparse
import ctypes as ct
from datetime import datetime
from functools import lru_cache
import json
from pathlib import Path
import platform
import plistlib
import re
import statistics
import subprocess
import time

from installed_app import HELPER, WIDGET, bundle_info, resolve_app

MIB = 1024 ** 2


def placement(app):
    """Keep unknown placement distinct from a confirmed count of zero."""
    try:
        output = subprocess.check_output([app / HELPER, "--status"], text=True,
                                         stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    match = re.search(r"^Placed Wattcher widgets: (\d+)$", output, re.MULTILINE)
    return int(match[1]) if match else None


def metadata(app):
    info = bundle_info(app)
    # Omit the account name and use only a model shared by many devices.
    path = Path("~") / app.relative_to(Path.home()) if app.is_relative_to(Path.home()) else app
    return dict(installation_path=str(path), version=info["CFBundleShortVersionString"],
                build=info["CFBundleVersion"], macos_version=platform.mac_ver()[0],
                hardware_model=subprocess.check_output(
                    ["/usr/sbin/sysctl", "-n", "hw.model"], text=True).strip())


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
    if ct.CDLL(None).mach_timebase_info(ct.byref(timebase)):
        raise RuntimeError("Cannot determine Mach timebase")
    return libproc, timebase[0] / timebase[1] / 1e9


def processes(roles):
    libproc, _ = resource_api()
    listing = subprocess.check_output(["/bin/ps", "-A", "-o", "pid=", "-o", "comm="], text=True)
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


def battery():
    raw = plistlib.loads(subprocess.check_output(
        ["/usr/sbin/ioreg", "-arc", "AppleSmartBattery", "-d", "1"]))
    if not raw:
        return None
    return (raw[0].get("UpdateTime"), raw[0].get("ExternalConnected"))


def local_stamp(t):
    return datetime.fromtimestamp(t).isoformat(timespec="milliseconds")


def reloads(start, end):
    predicate = ('(process == "Wattcher" AND eventMessage CONTAINS "reloadTimelines") OR '
                 '(process == "chronod" AND eventMessage CONTAINS "io.emeren.wattcher.power" '
                 'AND (eventMessage CONTAINS "Reload success" OR eventMessage CONTAINS "Reload failed"))')
    lines = subprocess.check_output([
        "/usr/bin/log", "show", "--style", "compact", "--info",
        "--start", datetime.fromtimestamp(start).strftime("%Y-%m-%d %H:%M:%S"),
        "--predicate", predicate], text=True)
    requests, successes, failures = [], [], []
    for line in lines.splitlines():
        if not re.match(r"^\d{4}-", line):
            continue
        when = datetime.fromisoformat(line[:23]).timestamp()
        if not start <= when <= end:
            continue
        if "reloadTimelines(ofKind:)" in line and "io.emeren.wattcher.power" in line:
            requests.append(when)
        elif "timeline.store]" in line:
            (successes if "Reload success" in line else failures).append(when)
    # Only pair one success per request in the following second. WidgetKit can
    # also reload on its own or coalesce requests.
    unmatched = successes.copy()
    delays = []
    for t in requests:
        match = next((s for s in unmatched if 0 <= s - t <= 1), None)
        if match is not None:
            unmatched.remove(match)
            delays.append(round(1000 * (match - t)))
    return dict(requests=len(requests), successes=len(successes), failures=len(failures),
                paired_within_1s=len(delays), median_ms=statistics.median(delays) if delays else None,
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

    elapsed = frames[-1][0] - frames[0][0]
    observed = {role for role, _, _ in tracks}
    # A missing optional widget is fine. If one ran for only part of the
    # measurement, the aggregate still omits some of its work.
    coverage = {}
    for role, count in counts.items():
        instances = sum(key[0] == role for key in tracks)
        coverage[role] = dict(samples=count, instances=instances,
                              complete=instances == 1 and count == len(frames))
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
        delta = dict(cpu=(b.user + b.system - a.user - a.system) * seconds_per_tick,
                     interrupt_wakes=b.interrupt_wakes - a.interrupt_wakes,
                     package_wakes=b.package_wakes - a.package_wakes,
                     disk_bytes_written=b.written - a.written,
                     logical_bytes_written=b.logical - a.logical)
        for key in totals:
            totals[key] += delta[key]
        report["processes"].append(dict(
            role=role, pid=pid, samples=len(samples), observed_s=round(last_t - first_t, 2),
            footprint_mib=round(b.footprint / MIB, 2), cpu_s=round(delta.pop("cpu"), 5), **delta))
    cpu = totals.pop("cpu")
    report.update(cpu_pct_one_core=round(100 * cpu / elapsed, 4), cpu_s=round(cpu, 5),
                  footprint_mib=dict(start=round(footprints[0] / MIB, 2),
                                     end=round(footprints[-1] / MIB, 2),
                                     peak_sampled=round(max(footprints) / MIB, 2)), **totals)
    return report


def audit(seconds, app=None, widget_optional=False, skip_placement=False):
    if seconds <= 0:
        raise ValueError("--seconds must be positive")
    app = resolve_app(app)
    roles = {str(app / HELPER): "helper", str(app / WIDGET): "widget"}
    info = metadata(app)
    _, seconds_per_tick = resource_api()
    before = None if skip_placement else placement(app)
    frames, readings = [], []
    offset = 0
    while True:
        batch = dict(processes(roles))
        now = time.monotonic()
        if not frames:
            start = time.time()
        frames.append((now, batch))
        sample = battery()
        if sample and (not readings or readings[-1] != sample):
            readings.append(sample)
        if offset == seconds:
            break
        offset = min(offset + 5, seconds)
        time.sleep(max(0, frames[0][0] + offset - time.monotonic()))
    end = time.time()
    after = None if skip_placement else placement(app)
    return dict(**info, start=local_stamp(start), end=local_stamp(end), requested_s=seconds,
                placed_widgets=dict(before=before, after=after),
                **summarize(frames, seconds_per_tick, widget_optional),
                battery_snapshots=[dict(source_time=local_stamp(t) if t else None, plugged=plugged)
                                   for t, plugged in readings],
                widget_reloads=reloads(start, end))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=130)
    parser.add_argument("--app", help="Wattcher.app path, required if both Applications folders contain it")
    parser.add_argument("--widget-optional", action="store_true",
                        help="Allow a completely absent widget process for a helper-only workload")
    parser.add_argument("--skip-placement", action="store_true",
                        help="Do not invoke the installed binary with --status")
    args = parser.parse_args()
    try:
        result = audit(**vars(args))
    except ValueError as error:
        parser.error(str(error))
    print(json.dumps(result, indent=2))
