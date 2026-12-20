"""Shared bundle selection, status protocol and registry probes for opt-in diagnostics."""
from dataclasses import dataclass
import json
from pathlib import Path
import plistlib
import re
import subprocess
from typing import Optional
from xml.parsers.expat import ExpatError


DEFAULT_APPS = (Path.home() / "Applications/Wattcher.app", Path("/Applications/Wattcher.app"))
HELPER = Path("Contents/MacOS/Wattcher")
WIDGET = Path("Contents/PlugIns/WattcherWidget.appex/Contents/MacOS/WattcherWidget")


def resolve_app(app=None):
    if app is None:
        candidates = {path.resolve() for path in DEFAULT_APPS if path.is_dir()}
        if not candidates:
            raise ValueError("No Wattcher installation found. Use --app /path/to/Wattcher.app")
        if len(candidates) != 1:
            raise ValueError("Multiple Wattcher installations found. Select one with --app")
        app = candidates.pop()
    path = Path(app).expanduser().resolve()
    if not (path / HELPER).is_file():
        raise ValueError("Missing Wattcher executable. Pass the app bundle to --app")
    bundle_info(path)
    return path


def bundle_info(app):
    try:
        with (app / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException, ExpatError) as error:
        raise ValueError("Cannot read Wattcher's Info.plist") from error
    if not isinstance(info, dict) or info.get("CFBundleIdentifier") != "io.emeren.wattcher":
        raise ValueError("Expected the Wattcher bundle identifier")
    versions = [info.get(key) for key in ("CFBundleShortVersionString", "CFBundleVersion")]
    if not all(isinstance(item, str) and item.strip() for item in versions):
        raise ValueError("Missing version or build number in Wattcher's Info.plist")
    return info


@dataclass(frozen=True)
class Status:
    """Version 0 denotes the human output emitted by Wattcher 0.2.4."""
    version: Optional[int] = None
    login: Optional[str] = None
    reading: Optional[dict] = None
    placed_widgets: Optional[int] = None
    errors: tuple = ()


LOGIN = {"Login enabled": "enabled", "Login unregistered": "unregistered",
         "Login requires approval": "requiresApproval", "Login item unavailable": "unavailable"}
QUERY_ERRORS = {"widgetQueryFailed", "widgetQueryTimedOut"}
READING_ERRORS = {"storeUnavailable", "readingUnavailable", "invalidReading", "expiredReading"}


def valid_integer(value, minimum=0, maximum=2 ** 63 - 1):
    # JSON booleans are Python ints but do not represent timestamps, counts or watts.
    return type(value) is int and minimum <= value <= maximum


def valid_reading(value):
    return (isinstance(value, dict) and valid_integer(value.get("date"), 1)
            and value.get("status") in ("CHARGING", "DRAINING", "IDLE")
            and type(value.get("plugged")) is bool
            and valid_integer(value.get("inputW"), 0, 1000)
            and valid_integer(value.get("usageW"), 0, 1000)
            and ("sampleCount" not in value or valid_integer(value["sampleCount"], 1, 10))
            and (value["plugged"] or (value["inputW"] == 0 and value["status"] != "CHARGING")))


def unique_fields(pairs):
    record = dict(pairs)
    if len(record) != len(pairs):
        raise ValueError("Duplicate status field")
    return record


def structured_status(output):
    record = json.loads(output, object_pairs_hook=unique_fields)
    if not isinstance(record, dict) or not valid_integer(record.get("schemaVersion"), 1, 1):
        raise ValueError("Unsupported status version")
    login, count = record.get("login"), record.get("placedWidgets")
    reading, errors = record.get("reading"), record.get("errors")
    if (login not in LOGIN.values() or not isinstance(errors, list)
            or not all(isinstance(e, str) for e in errors)
            or set(errors) - (QUERY_ERRORS | READING_ERRORS | {"loginUnavailable"})
            or len(errors) != len(set(errors))):
        raise ValueError("Invalid status fields")
    issues = set(errors)
    if (("loginUnavailable" in issues) != (login == "unavailable")
            or len(issues & QUERY_ERRORS) > 1 or len(issues & READING_ERRORS) > 1
            or bool(issues & QUERY_ERRORS) != ("placedWidgets" not in record)
            or ("placedWidgets" in record and not valid_integer(count))
            or ("reading" in record and (not valid_reading(reading) or issues & READING_ERRORS))
            or (reading is None and count != 0 and not issues & READING_ERRORS)):
        raise ValueError("Inconsistent status fields")
    return Status(1, login, reading, count, tuple(errors))


def legacy_status(output):
    """0.2.4 ignores --json and can exit successfully after a WidgetKit failure."""
    lines = output.splitlines()
    if len(lines) != 3 or lines[0] not in LOGIN:
        raise ValueError("Incomplete status")
    login = LOGIN[lines[0]]
    errors = ["loginUnavailable"] if login == "unavailable" else []
    count = reading = None
    placed = re.fullmatch(r"Placed Wattcher widgets: ([0-9]+)", lines[2])
    if placed:
        count = int(placed[1])
    elif lines[2].startswith("Widget query failed: "):
        errors.append("widgetQueryFailed")
    elif lines[2] == "Widget query timed out":
        errors.append("widgetQueryTimedOut")
    else:
        raise ValueError("Unknown placement")
    match = re.fullmatch(
        r"Source age ([0-9]+)s, (CHARGING|DRAINING|IDLE), input ([0-9]+) W, usage ([0-9]+) W"
        r"(?:, samples ([0-9]+))?", lines[1])
    if match:
        age, status, incoming, usage, samples = match.groups()
        if int(age) >= 300:
            errors.append("expiredReading")
        elif max(int(incoming), int(usage)) > 1000 or (samples and not 1 <= int(samples) <= 10):
            errors.append("invalidReading")
        else:
            reading = dict(age=int(age), status=status, inputW=int(incoming), usageW=int(usage))
            if samples:
                reading["sampleCount"] = int(samples)
    elif lines[1] == "No shared reading":
        if count != 0:
            errors.append("readingUnavailable")
    else:
        raise ValueError("Unrecognized reading")
    return Status(0, login, reading, count, tuple(errors))


def parse_status(output, returncode):
    try:
        # Never interpret malformed or unknown JSON as an older status format.
        result = legacy_status(output) if output.startswith("Login ") else structured_status(output)
    except (ValueError, RecursionError):
        return Status(errors=("malformedStatus",))
    if returncode and not result.errors:
        return Status(result.version, result.login, result.reading, result.placed_widgets, ("statusFailed",))
    return result


def probe_status(helper):
    try:
        process = subprocess.run([helper, "--status", "--json"], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        return Status(errors=("statusTimeout",))
    except (OSError, UnicodeError, subprocess.SubprocessError):
        return Status(errors=("statusUnavailable",))
    return parse_status(process.stdout, process.returncode)


def battery_snapshot():
    """Only accept one registry source with an observable timestamp and power state."""
    try:
        data = subprocess.check_output(
            ["/usr/sbin/ioreg", "-arc", "AppleSmartBattery", "-d", "1"],
            stderr=subprocess.DEVNULL, timeout=5)
        rows = plistlib.loads(data)
    except (OSError, subprocess.SubprocessError, plistlib.InvalidFileException, ExpatError, ValueError, OverflowError):
        return None
    if (not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict)
            or not valid_integer(rows[0].get("UpdateTime"), 1)
            or type(rows[0].get("ExternalConnected")) is not bool):
        return None
    return rows[0]
