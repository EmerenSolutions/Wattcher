"""Find the installed Wattcher bundle for the two opt-in diagnostics."""
from pathlib import Path
import plistlib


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
    except (OSError, plistlib.InvalidFileException) as error:
        raise ValueError("Cannot read Wattcher's Info.plist") from error
    if not isinstance(info, dict) or info.get("CFBundleIdentifier") != "io.emeren.wattcher":
        raise ValueError("Expected the Wattcher bundle identifier")
    if not info.get("CFBundleShortVersionString") or not info.get("CFBundleVersion"):
        raise ValueError("Missing version or build number in Wattcher's Info.plist")
    return info
