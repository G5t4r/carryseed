# SPDX-License-Identifier: GPL-3.0-or-later
import importlib.util
import io
import json
import os
import plistlib
import stat
import sys
import tempfile
import unittest
import zipfile
import zlib
from pathlib import Path
from unittest.mock import Mock, patch

from setup_status import publish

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


class SetupTests(unittest.TestCase):
    def test_download_progress(self):
        spec = importlib.util.spec_from_file_location("fetch", Path(__file__).with_name("fetch-firmware.py"))
        fetch = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fetch)
        plan = [
            dict(name="Firmware/tree", basename="tree", usize=8, csize=4),
            dict(name="system", basename="system", usize=6, csize=6, method=0,
                 data=100, crc=zlib.crc32(b"abcdef")),
        ]
        response = io.BytesIO(b"cdef")
        response.status = 206
        response.headers = {"Content-Range": "bytes 102-105/200"}
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "tree").write_bytes(b"expanded")
            Path(tmp, "system.part").write_bytes(b"ab")
            with (
                patch.object(sys, "argv", ["fetch", "--out", tmp]),
                patch.object(fetch, "parse_zip_plan", return_value=plan),
                patch.object(fetch.urllib.request, "urlopen", return_value=response) as request,
                patch.object(fetch.time, "monotonic", return_value=1.0),
                patch.object(fetch, "publish") as report,
                patch("builtins.print"),
            ):
                self.assertEqual(fetch.main(), 0)
            self.assertEqual(request.call_args.args[0].get_header("Range"), "bytes=102-105")
            self.assertEqual(Path(tmp, "system").read_bytes(), b"abcdef")
            self.assertEqual([call.kwargs for call in report.call_args_list], [
                dict(done=4, total=10, detail="Firmware/tree"),
                dict(done=10, total=10, detail="system"),
            ])

    def test_setup(self):
        bridge = panel.PanelBridge("127.0.0.1", 27042)
        handler = panel.make_handler(bridge, None)

        def get():
            sock = Mock()
            sock.makefile.return_value = io.BytesIO(b"GET /api/setup HTTP/1.0\r\n\r\n")
            handler(sock, ("127.0.0.1", 1234), None)
            response = b"".join(call.args[0] for call in sock.sendall.call_args_list)
            self.assertTrue(response.startswith(b"HTTP/1.1 200"))
            return json.loads(response.split(b"\r\n\r\n", 1)[1])

        with tempfile.TemporaryDirectory() as tmp, patch.dict(
            os.environ, IDROID_SETUP_STATUS=str(Path(tmp) / "setup.json")
        ):
            self.assertEqual(get(), {"stage": "boot", "ready": False})
            progress = dict(done=5_000_000_000, total=10_000_000_000, detail="system")
            publish("download", "iPhone14,7", True, **progress)
            self.assertEqual(get(), dict(progress, stage="download", device="iPhone14,7",
                                         firstRun=True, ready=False))
            publish("boot", "iPhone14,7", False)
            bridge.connected = True
            self.assertFalse(get()["ready"])
            bridge.frames = 1
            self.assertEqual(get(), dict(stage="boot", device="iPhone14,7", firstRun=False, ready=True))
            bridge.connected = False
            self.assertFalse(get()["ready"])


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

class LocationTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        d = Path(self.dir.name)
        self.ready = d / "home-ready"
        self.fifo = d / "open-app.fifo"
        os.mkfifo(self.fifo)
        self.location = panel.Location(d / "location", self.fifo, self.ready)

    def tearDown(self):
        self.dir.cleanup()

    def reader(self):
        return os.open(self.fifo, os.O_RDONLY | os.O_NONBLOCK)

    def test_parse(self):
        self.assertEqual(panel.Location.parse({"latitude": -33.86, "longitude": 151.2, "accuracy": 20}),
                         {"latitude": -33.86, "longitude": 151.2, "accuracy": 20.0})
        self.assertIsNone(panel.Location.parse({"off": True}))
        for bad in ({"latitude": 91, "longitude": 0}, {"latitude": 0}, {"latitude": "x", "longitude": 1},
                    {"latitude": 0, "longitude": 0, "accuracy": 0}, []):
            with self.assertRaises(ValueError):
                panel.Location.parse(bad)
        self.assertEqual(panel.Location.line(None), b"-location off\n")
        self.assertEqual(panel.Location.line({"latitude": 1.5, "longitude": -2, "accuracy": 10}),
                         b"-location 1.5000000 -2.0000000 10.0\n")

    def test_saved_without_guest(self):
        result = self.location.set({"latitude": 10, "longitude": 20})
        self.assertFalse(result["delivered"])
        self.assertEqual(json.loads((Path(self.dir.name) / "location").read_text())["latitude"], 10)

    def test_given_once_per_boot(self):
        fd = self.reader()
        try:
            self.ready.write_text("1")
            self.assertTrue(self.location.set({"latitude": 10, "longitude": 20, "accuracy": 5})["delivered"])
            self.assertEqual(os.read(fd, 100), b"-location 10.0000000 20.0000000 5.0\n")
            boot = self.location._boot()
            self.assertEqual(self.location.given, boot)
            # A new boot makes home-ready anew: the watcher gives the saved position again.
            self.ready.unlink()
            self.ready.write_text("2")
            os.utime(self.ready, ns=(1, 1))
            with patch.object(panel.time, "sleep", side_effect=StopIteration):
                with self.assertRaises(StopIteration):
                    self.location.watch()
            self.assertEqual(os.read(fd, 100), b"-location 10.0000000 20.0000000 5.0\n")
        finally:
            os.close(fd)

    def test_enable_location_services(self):
        root = Path(self.dir.name) / "root"
        path = root / "private/var/mobile/Library/Preferences/com.apple.locationd.plist"
        self.assertTrue(panel.enable_location_services(root))
        self.assertTrue(plistlib.loads(path.read_bytes())["LocationServicesEnabledIn8.0"])
        path.write_bytes(plistlib.dumps({"LocationServicesEnabledIn8.0": False, "Other": 1}))
        self.assertFalse(panel.enable_location_services(root))
        self.assertFalse(plistlib.loads(path.read_bytes())["LocationServicesEnabledIn8.0"])


if __name__ == "__main__":
    unittest.main()
