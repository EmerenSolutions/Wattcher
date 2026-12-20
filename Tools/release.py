"""Prepare, submit or finish one Xcode archive. Never publish to GitHub."""
import argparse
from datetime import datetime, timezone
import hashlib
from pathlib import Path
import plistlib
import re
import subprocess as sub
import sys
import tempfile
import zipfile

from verify_bundle import APP_ID, ROOT, plist, require, verify

ARCHIVE = "Wattcher.xcarchive"
APP = "Wattcher.app"
RELEASES = Path.home() / "Library/Developer/Wattcher/Releases"


def run(*args, **kwargs):
    sub.run(args, check=True, **kwargs)


def revision():
    return sub.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()


def candidate_folder():
    require(not sub.check_output(["git", "status", "--porcelain", "--untracked-files=all"], cwd=ROOT),
            "Prepare and submit from a clean checkout")
    version = plist(ROOT / "Resources/Info.plist")["CFBundleShortVersionString"]
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), "Expected MAJOR.MINOR.PATCH")
    tag = "v" + version
    require(not sub.check_output(["git", "tag", "--list", tag], cwd=ROOT), f"Local tag {tag} already exists")
    remote = sub.check_output(["git", "ls-remote", "--refs", "--tags", "origin", "refs/tags/" + tag], cwd=ROOT)
    require(not remote, f"Remote tag {tag} already exists")
    return RELEASES / version


def prepare(team, last_build):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Expected a ten-character team ID")
    require(0 <= last_build < 999999999, "Invalid previous build number")
    commit = revision()
    folder = candidate_folder()
    # Reserve the version before any signing. All worktrees share this directory.
    try:
        folder.mkdir(parents=True, mode=0o700)
    except FileExistsError:
        raise SystemExit(f"Release workspace already exists. Inspect {folder} before continuing.")
    build_archive(folder, commit, team, last_build)
    print(folder)


def build_archive(folder, commit, team, last_build):
    counter = ROOT / "build-number.txt"
    if counter.is_file():
        last_build = max(last_build, int(counter.read_text()))
    # Do not let ignored files in the working copy become release inputs.
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp)
        run("git", "archive", "--output", source / "source.tar", commit, cwd=ROOT)
        run("tar", "-xf", "source.tar", cwd=source)
        (source / "build-number.txt").write_text(str(last_build))
        app = Path(sub.check_output(["./build.sh"], cwd=source, text=True).strip())
    info = plist(app / "Contents/Info.plist")
    build = info["CFBundleVersion"]
    require(int(build) > last_build, "Build number failed to advance")
    verify(app, "development", team, build)
    identity = sub.run(["codesign", "-dv", "--verbose=4", app], check=True, capture_output=True, text=True).stderr
    authority = next(line.split("=", 1)[1] for line in identity.splitlines() if line.startswith("Authority="))
    archive = folder / ARCHIVE
    products = archive / "Products/Applications"
    products.mkdir(parents=True)
    run("ditto", app, products / APP)
    properties = dict(ApplicationPath="Applications/" + APP, Architectures=["arm64"],
                      CFBundleIdentifier=APP_ID, CFBundleShortVersionString=info["CFBundleShortVersionString"],
                      CFBundleVersion=build, SigningIdentity=authority, Team=team)
    metadata = dict(ArchiveVersion=2, ApplicationProperties=properties, Name="Wattcher", SchemeName="Wattcher",
                    CreationDate=datetime.now(timezone.utc).replace(tzinfo=None))
    (archive / "Info.plist").write_bytes(plistlib.dumps(metadata))
    options = dict(method="developer-id", signingStyle="automatic", teamID=team, destination="upload",
                   manageAppVersionAndBuildNumber=False, uploadSymbols=False)
    (folder / "upload.plist").write_bytes(plistlib.dumps(options))
    (folder / "commit").write_text(commit)
    print(f"Prepared {commit}, version {info['CFBundleShortVersionString']}, build {build}", file=sys.stderr)


def checksum(archive):
    return f"{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive.name}\n"


def verify_download(archive, team, build):
    require(Path(str(archive) + ".sha256").read_text() == checksum(archive), "ZIP checksum mismatch")
    with zipfile.ZipFile(archive) as zipped:
        for item in zipped.infolist():
            path = Path(item.filename)
            require(path.parts and path.parts[0] == APP and ".." not in path.parts,
                    "Unexpected ZIP entry outside the app")
    with tempfile.TemporaryDirectory() as tmp:
        run("ditto", "-x", "-k", archive, tmp)
        app = Path(tmp) / APP
        verify(app, "distribution", team, build)
        run("xcrun", "stapler", "validate", app)
        run("spctl", "--assess", "--type", "execute", "--verbose", app)
        run("syspolicy_check", "distribution", app)


def process(folder, submit):
    archive = folder / ARCHIVE
    require((folder / "commit").read_text() == revision(), "Return to the exact commit used for prepare")
    props = plist(archive / "Info.plist")["ApplicationProperties"]
    team, build = props["Team"], props["CFBundleVersion"]
    marker = folder / "submission-started"
    if submit:
        require(folder == candidate_folder().resolve() and folder.name == props["CFBundleShortVersionString"],
                "Submit only the original workspace for the current version")
        verify(archive / "Products/Applications" / APP, "development", team, build)
        # Keep the marker even after an interrupted command. The upload may have reached Apple.
        require(not marker.exists(), "Submission already attempted. Check the original archive with finish.")
        marker.touch(exist_ok=False)
        run("xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", folder / "Upload",
            "-exportOptionsPlist", folder / "upload.plist")
        return

    require(marker.exists(), "Submit this archive before requesting a notarized export")
    assets = folder / "assets"
    require(not assets.exists(), "Assets already exist. Use verify to recheck the ZIP.")
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        accepted = Path(tmp) / "Accepted"
        run("xcodebuild", "-exportNotarizedApp", "-archivePath", archive, "-exportPath", accepted)
        staging = Path(tmp) / "assets"
        staging.mkdir()
        target = staging / f"Wattcher-{props['CFBundleShortVersionString']}-arm64.zip"
        run("ditto", "-c", "-k", "--keepParent", accepted / APP, target)
        Path(str(target) + ".sha256").write_text(checksum(target))
        verify_download(target, team, build)
        staging.rename(assets)
    print(f"Verified build {build}. Release assets in {assets}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    start = commands.add_parser("prepare", help="Build committed source with an existing Apple Development identity")
    start.add_argument("team")
    start.add_argument("--last-build", type=int, required=True)
    commands.add_parser("submit", help="Upload once to Apple").add_argument("folder", type=Path)
    commands.add_parser("finish", help="Export and verify an accepted app").add_argument("folder", type=Path)
    check = commands.add_parser("verify", help="Check a downloaded ZIP and adjacent .sha256 file")
    check.add_argument("zip", type=Path)
    check.add_argument("team")
    check.add_argument("build")
    args = parser.parse_args()
    if args.action == "prepare":
        prepare(args.team, args.last_build)
    elif args.action == "verify":
        verify_download(args.zip.resolve(), args.team, args.build)
    else:
        process(args.folder.resolve(), args.action == "submit")


if __name__ == "__main__":
    main()
