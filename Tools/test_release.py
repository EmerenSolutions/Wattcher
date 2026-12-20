"""Offline release guards. Never invoke signing tools, Xcode or a network remote."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import release


class ReleaseGuards(unittest.TestCase):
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
