"""Offline release guards. Never invoke signing tools, Xcode or a network remote."""
from contextlib import redirect_stdout
from io import StringIO
import os
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest
from unittest.mock import Mock, patch
from zipfile import ZipFile, ZipInfo

import release


class ReleaseGuards(unittest.TestCase):
    def test_round_trip_with_restrictive_umask(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app, target, extracted = root / release.APP, root / "test.zip", root / "unpacked"
            previous = os.umask(0o077)
            try:
                for path, mode in release.layout().items():
                    if stat.S_ISREG(mode):
                        (app / path).parent.mkdir(parents=True, exist_ok=True)
                        (app / path).write_bytes(str(path).encode())
                approved = release.distribution_files(app, normalize=True)
                release.run("ditto", "-c", "-k", "--norsrc", "--keepParent", app, target)
                with ZipFile(target) as archive:
                    release.check_entries(archive, legacy=False)
                release.run("ditto", "-x", "-k", target, extracted)
            finally:
                os.umask(previous)
            copy = extracted / release.APP
            self.assertEqual(release.distribution_files(copy), approved)
            (copy / "Contents/Resources/LICENSE").chmod(0o600)
            with self.assertRaisesRegex(SystemExit, "permissions"):
                release.distribution_files(copy)
            alias = root / "alias"
            alias.symlink_to(app)
            with self.assertRaisesRegex(SystemExit, "directory"):
                release.distribution_files(alias, normalize=True)
            os.link(app / "Contents/Info.plist", root / "linked")
            with self.assertRaisesRegex(SystemExit, "hard link"):
                release.distribution_files(app, normalize=True)

    def test_exact_zip_layout(self):
        modes = release.layout()
        entries = []
        for path, mode in modes.items():
            directory = stat.S_ISDIR(mode)
            entry = ZipInfo(str(Path(release.APP) / path) + ("/" if directory else ""))
            entry.external_attr = mode << 16
            entries.append(entry)

        def verify(items):
            archive = Mock()
            archive.infolist.return_value = items
            release.check_entries(archive, legacy=False)

        verify(entries)
        for bad in (entries[:-1], entries * 2, entries + [ZipInfo("Wattcher.app/Contents/debug.log")],
                    entries + [ZipInfo("Wattcher.app/../other")]):
            with self.assertRaises(SystemExit):
                verify(bad)
        for mode in (stat.S_IFLNK | 0o644, stat.S_IFREG | 0o600):
            entries[0].external_attr = mode << 16
            with self.assertRaises(SystemExit):
                verify(entries)

    def test_prepare_submit_and_resume(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            (root / "Resources").mkdir()
            (root / "Resources/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "1.2.3"}))
            responses = {"rev-parse": b"commit", "status": b"", "tag": b"", "ls-remote": b""}

            def git(command, **kwargs):
                self.assertEqual(command[0], "git")
                if command[1] in ("tag", "ls-remote"):
                    self.assertTrue(command[-1].endswith("v1.2.3"))
                return responses[command[1]].decode() if kwargs.get("text") else responses[command[1]]

            with patch.object(release, "ROOT", root), patch.object(release, "RELEASES", root / "releases"), \
                 patch.object(release.sub, "check_output", git), patch.object(release, "build_archive") as build, \
                 patch.object(release, "verify"), patch.object(release, "run") as run, redirect_stdout(StringIO()):
                for key in ("status", "tag", "ls-remote"):
                    responses[key] = b"occupied"
                    with self.assertRaises(SystemExit):
                        release.prepare("CI00000000", 40)
                    responses[key] = b""
                build.assert_not_called()
                release.prepare("CI00000000", 40)
                with self.assertRaises(SystemExit):
                    release.prepare("CI00000000", 40)
                build.assert_called_once()

                folder = release.RELEASES / "1.2.3"
                (folder / "commit").write_text("commit")
                archive = folder / release.ARCHIVE
                archive.mkdir()
                props = dict(Team="CI00000000", CFBundleVersion="41", CFBundleShortVersionString="1.2.3")
                (archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": props}))
                (folder / "upload.plist").write_bytes(b"options")
                (folder / "prepared.sha256").write_text(release.prepared_inputs(folder))
                (folder / "upload.plist").write_bytes(b"changed")
                with self.assertRaisesRegex(SystemExit, "options changed"):
                    release.process(folder, True)
                (folder / "upload.plist").write_bytes(b"options")
                for key in ("status", "tag", "ls-remote", "rev-parse"):
                    old, responses[key] = responses[key], b"changed"
                    with self.assertRaises(SystemExit):
                        release.process(folder, True)
                    responses[key] = old
                run.assert_not_called()
                run.side_effect = RuntimeError("interrupted upload")
                with self.assertRaises(RuntimeError):
                    release.process(folder, True)
                with self.assertRaises(SystemExit):
                    release.process(folder, True)
                run.assert_called_once()
                self.assertEqual(run.call_args.args[1], "-exportArchive")
                run.side_effect = RuntimeError("processing")
                with self.assertRaises(RuntimeError):
                    release.process(folder, False)
                self.assertEqual(run.call_args.args[1], "-exportNotarizedApp")
                self.assertFalse((folder / "assets").exists())


if __name__ == "__main__":
    unittest.main()
