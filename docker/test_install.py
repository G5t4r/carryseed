# SPDX-License-Identifier: GPL-3.0-or-later
import importlib.util
import io
import os
import plistlib
import stat
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("web_panel", Path(__file__).with_name("web-panel.py"))
panel = importlib.util.module_from_spec(spec)
spec.loader.exec_module(panel)


def ipa(files):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as archive:
        for name, value in files.items():
            info = zipfile.ZipInfo(name)
            info.external_attr = (stat.S_IFLNK | 0o777 if isinstance(value, str) else 0o755) << 16
            archive.writestr(info, value)
    data.seek(0)
    return data


class InstallTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.out = Path(temp.name)
        self.app = self.out / "Payload/X.app"

    def test_extract(self):
        data = ipa({
            "Payload/X.app/Info.plist": plistlib.dumps({"CFBundleIdentifier": "dev.test.x"},
                                                      fmt=plistlib.FMT_BINARY),
            "Payload/X.app/X": b"binary",
            "Payload/X.app/sub/link": "../X",
            "Payload/._X.app": b"",
            "Payload/X.app/__MACOSX/file": b"",
            "ignored": b"",
        })
        self.assertEqual(panel.extract_ipa(data, self.out), ("X.app", "dev.test.x"))
        self.assertEqual((self.app / "X").stat().st_mode & 0o777, 0o755)
        self.assertTrue((self.app / "sub/link").is_symlink())
        self.assertEqual((self.app / "sub/link").read_bytes(), b"binary")
        self.assertFalse((self.app / "__MACOSX").exists())
        self.assertFalse((self.out / "ignored").exists())

    def test_tracked_install(self):
        data = ipa({"Payload/X.app/Info.plist": plistlib.dumps({"CFBundleIdentifier": "dev.test.x"})})
        with patch.object(panel, "DATA", self.out):
            inbox = panel.inbox()
            inbox.mkdir(parents=True)
            os.mkfifo(inbox / ".wake")  # No reader until the guest boots.
            job = panel.queue_ipa(data, len(data.getvalue()))
            entry = job["entry"]
            self.assertEqual(job["bundle"], "dev.test.x")
            self.assertTrue((inbox / entry / "Payload/X.app").is_dir())
            self.assertTrue((self.out / "root/private/var/idroid/install-jobs" / entry).is_file())
            self.assertEqual(panel.install_result(entry), {"state": "pending"})
            receipt = inbox / ".results" / entry
            receipt.parent.mkdir()
            receipt.write_text("registering\n")
            self.assertFalse(panel.install_result(entry)["done"])
            receipt.write_text("invalid\nfirst\nsecond")
            self.assertEqual(panel.install_result(entry),
                             {"state": "invalid", "detail": "first\nsecond", "done": True})

    def test_traversal(self):
        with self.assertRaises(ValueError):
            panel.extract_ipa(ipa({"Payload/X.app/X": b"", "Payload/../../bad": b""}), self.out)

    def test_unsafe_links(self):
        data = ipa({"Payload/X.app/X": b"", "Payload/X.app/abs": "/etc/passwd",
                    "Payload/X.app/chain": "escape", "Payload/X.app/escape": "../outside",
                    "Payload/outside": b""})
        panel.extract_ipa(data, self.out)
        self.assertEqual(list(self.app.iterdir()), [self.app / "X"])

    def test_two_apps(self):
        with self.assertRaises(ValueError):
            panel.extract_ipa(ipa({"Payload/X.app/X": b"", "Payload/Y.app/Y": b""}), self.out)

    def test_no_payload(self):
        with self.assertRaises(ValueError):
            panel.extract_ipa(ipa({"X.app/X": b""}), self.out)



class TimeZoneTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "root"
        (self.root / "usr/share/zoneinfo.default/Europe").mkdir(parents=True)
        (self.root / "usr/share/zoneinfo.default/Europe/Paris").write_bytes(b"TZif")
        for d in ("private/var/db/timezone", "private/etc"):
            (self.root / d).mkdir(parents=True)
        (self.root / "private/var/db/timezone/localtime").symlink_to("/var/db/timezone/zoneinfo/UTC")
        self.saved = Path(self.tmp.name) / "timezone"

    def tearDown(self):
        self.tmp.cleanup()

    def test_sets_both_links_and_saves(self):
        self.assertTrue(panel.set_time_zone("Europe/Paris", self.root, self.saved))
        for link in ("private/var/db/timezone/localtime", "private/etc/localtime"):
            self.assertEqual(os.readlink(self.root / link), "/var/db/timezone/zoneinfo/Europe/Paris")
        self.assertEqual(self.saved.read_text(), "Europe/Paris\n")
        self.assertFalse(panel.set_time_zone("Europe/Paris", self.root, self.saved))

    def test_rejects_unknown_and_bad_names(self):
        for zone in ("Mars/Olympus", "../etc", "Europe/../../x", "", None, "a b"):
            with self.assertRaises(ValueError):
                panel.set_time_zone(zone, self.root, self.saved)
        self.assertFalse(self.saved.exists())

    def test_no_reader_is_not_announced(self):
        fifo = Path(self.tmp.name) / "fifo"
        os.mkfifo(fifo)
        self.assertFalse(panel.announce_time_zone(fifo))

if __name__ == "__main__":
    unittest.main()
