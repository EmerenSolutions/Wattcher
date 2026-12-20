"""Read-only Wattcher audit. Run with python3 Tests/performance.py [--seconds 130].

Samples installed processes every five seconds, without launching or refreshing
Wattcher. CPU and I/O deltas exclude unsampled portions of a process lifetime.
Reload latency covers the system log events, not presentation on screen.
"""
import argparse
import ctypes as ct
from datetime import datetime
import json
from pathlib import Path
import plistlib
import re
import statistics
import subprocess
import time

CONTENTS = Path.home() / "Applications/Wattcher.app/Contents"
ROLES = {
    str(CONTENTS / "MacOS/Wattcher"): "helper",
    str(CONTENTS / "PlugIns/WattcherWidget.appex/Contents/MacOS/WattcherWidget"): "widget",
}
MIB = 1024 ** 2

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


libproc = ct.CDLL("/usr/lib/libproc.dylib", use_errno=True)
libproc.proc_pid_rusage.argtypes = [ct.c_int, ct.c_int, ct.POINTER(Usage)]
timebase = (ct.c_uint32 * 2)()
if ct.CDLL(None).mach_timebase_info(ct.byref(timebase)):
    raise RuntimeError("Cannot determine Mach timebase")
SECONDS_PER_TICK = timebase[0] / timebase[1] / 1e9


def processes():
    listing = subprocess.check_output(["/bin/ps", "-A", "-o", "pid=", "-o", "comm="], text=True)
    for line in listing.splitlines():
        fields = line.split(None, 1)
        if len(fields) != 2 or fields[1] not in ROLES:
            continue
        pid = int(fields[0])
        usage = Usage()
        if libproc.proc_pid_rusage(pid, 4, ct.byref(usage)):
            if ct.get_errno() == 3:  # Process disappeared between ps and proc_pid_rusage.
                continue
            raise OSError(ct.get_errno(), "Cannot read resource counters for PID %d" % pid)
        yield (ROLES[fields[1]], pid, usage.start), usage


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


def audit(seconds):
    tracks, footprints, readings = {}, [], []
    start, zero = time.time(), time.monotonic()
    offset = 0
    while True:
        time.sleep(max(0, zero + offset - time.monotonic()))
        batch = dict(processes())
        now = time.monotonic()
        footprints.append(sum(v.footprint for v in batch.values()))
        for key, value in batch.items():
            tracks.setdefault(key, []).append((now, value))
        sample = battery()
        if sample and (not readings or readings[-1] != sample):
            readings.append(sample)
        if offset == seconds:
            break
        offset = min(offset + 5, seconds)
    end = time.time()
    elapsed = now - zero
    if not tracks:
        raise RuntimeError("No running Wattcher processes at the installed paths")
    totals = dict(cpu=0, interrupt_wakes=0, package_wakes=0, disk_bytes_written=0, logical_bytes_written=0)
    detail = []
    for (role, pid, _), samples in tracks.items():
        first_t, a = samples[0]
        last_t, b = samples[-1]
        delta = dict(cpu=(b.user + b.system - a.user - a.system) * SECONDS_PER_TICK,
                     interrupt_wakes=b.interrupt_wakes - a.interrupt_wakes,
                     package_wakes=b.package_wakes - a.package_wakes,
                     disk_bytes_written=b.written - a.written,
                     logical_bytes_written=b.logical - a.logical)
        for key in totals:
            totals[key] += delta[key]
        detail.append(dict(role=role, pid=pid, observed_s=round(last_t-first_t, 2),
                           footprint_mib=round(b.footprint / MIB, 2),
                           cpu_s=round(delta.pop("cpu"), 5), **delta))
    cpu = totals.pop("cpu")
    return dict(start=local_stamp(start), end=local_stamp(end), elapsed_s=round(elapsed, 2),
                cpu_pct_one_core=round(100 * cpu / elapsed, 4), cpu_s=round(cpu, 5),
                footprint_mib=dict(start=round(footprints[0] / MIB, 2),
                                   end=round(footprints[-1] / MIB, 2),
                                   peak_sampled=round(max(footprints) / MIB, 2)),
                **totals, processes=detail,
                partial_process_coverage=any(len(v) != len(footprints) for v in tracks.values()),
                battery_snapshots=[dict(source_time=local_stamp(t) if t else None, plugged=plugged)
                                   for t, plugged in readings],
                widget_reloads=reloads(start, end))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=130)
    args = parser.parse_args()
    if args.seconds <= 0:
        parser.error("--seconds must be positive")
    print(json.dumps(audit(args.seconds), indent=2))
