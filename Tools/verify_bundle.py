"""Verify the assembled host and widget without launching either process."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess as sub

ROOT = Path(__file__).resolve().parents[1]
APP_ID = "io.emeren.wattcher"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def plist(path):
    return plistlib.loads(path.read_bytes())


def check_entry_point(binary):
    # The widget must enter Apple's extension runtime, even after stripping.
    commands = sub.check_output(["xcrun", "otool", "-l", binary], text=True)
    symbols = sub.check_output(["xcrun", "otool", "-Iv", binary], text=True)
    base = re.search(r"segname __TEXT\s+vmaddr (0x[0-9a-fA-F]+)", commands)
    offset = re.search(r"cmd LC_MAIN\s+cmdsize \d+\s+entryoff (\d+)", commands)
    stubs = re.search(r"\(__TEXT,__stubs\)(.*?)(?:Indirect symbols|\Z)", symbols, re.S)
    require(base and offset and stubs, "Missing widget entry point or symbol table")
    entry = int(base[1], 16) + int(offset[1])
    matches = re.findall(r"^(0x\w+)\s+\d+\s+_NSExtensionMain$", stubs[1], re.M)
    require(any(int(addr, 16) == entry for addr in matches), "Widget must start at _NSExtensionMain")


def verify(app, mode, team, build):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Expected a ten-character team ID")
    require(mode in ("ci", "development", "distribution"), "Invalid signing mode")
    require(app.name == "Wattcher.app", "Unexpected application name")
    version = plist(ROOT / "Resources/Info.plist")["CFBundleShortVersionString"]
    group = team + "." + APP_ID
    resources = app / "Contents/Resources"
    require((resources / "LICENSE").read_bytes() == (ROOT / "LICENSE").read_bytes(), "MIT license mismatch")
    require((resources / "Wattcher.icns").is_file(), "Missing application icon")
    if mode == "distribution":
        for path in app.rglob("*"):
            require(path.suffix.lower() not in {".p8", ".p12", ".pfx", ".pem", ".key", ".cer", ".log",
                                                ".xcarchive", ".mobileprovision", ".provisionprofile"}
                    and not path.name.startswith(".env"), f"Unexpected release content: {path.name}")
    widget = app / "Contents/PlugIns/WattcherWidget.appex"
    for path, name, identifier, kind in [(app, "Wattcher", APP_ID, "APPL"),
                                         (widget, "WattcherWidget", APP_ID + ".widget", "XPC!")]:
        info = plist(path / "Contents/Info.plist")
        expected = dict(CFBundleIdentifier=identifier, CFBundleExecutable=name, CFBundlePackageType=kind,
                        CFBundleVersion=build, CFBundleShortVersionString=version, WattcherAppGroup=group)
        for key, value in expected.items():
            require(info.get(key) == value, f"{name}: incorrect {key}")
        binary = path / "Contents/MacOS" / name
        require(sub.check_output(["xcrun", "lipo", "-archs", binary]).strip() == b"arm64",
                f"{name}: expected arm64")
        if path == widget:
            require(info.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension",
                    "Incorrect widget extension point")
            check_entry_point(binary)
        else:
            require(info.get("LSUIElement") is True, "Host must be a background app")

        command = ["codesign", "--verify", "--strict"]
        if mode != "ci":
            command.append(f'-R=identifier "{identifier}" and anchor apple generic and certificate leaf[subject.OU] = "{team}"')
        sub.run([*command, path], check=True)
        signature = sub.run(["codesign", "-dv", "--verbose=4", path], capture_output=True, text=True, check=True).stderr
        require(re.search(r"flags=0x[0-9a-f]+\([^)]*\bruntime\b", signature), f"{name}: missing hardened runtime")
        if mode == "ci":
            require("Signature=adhoc" in signature, f"{name}: expected ad hoc signing")
        else:
            authority = "Apple Development" if mode == "development" else "Developer ID Application"
            require(f"TeamIdentifier={team}" in signature and f"Authority={authority}:" in signature,
                    f"{name}: wrong signing identity")
            if mode == "distribution":
                require(re.search(r"^Timestamp=.+", signature, re.M), f"{name}: missing secure timestamp")
        ent = plistlib.loads(sub.check_output(["codesign", "-d", "--entitlements", "-", "--xml", path],
                                             stderr=sub.DEVNULL))
        require(ent.get("com.apple.security.app-sandbox") is True and not ent.get("com.apple.security.get-task-allow")
                and ent.get("com.apple.security.application-groups") == [group],
                f"{name}: missing sandbox, debugger enabled or incorrect app group")
    sub.run(["codesign", "--verify", "--deep", "--strict", app], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("mode", choices=["ci", "development", "distribution"])
    parser.add_argument("team")
    parser.add_argument("build")
    verify(**vars(parser.parse_args()))
