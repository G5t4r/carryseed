#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later

"""Opens each built-in iOS app of a booted system and records what happens.

  scripts/app-audit.py OUTDIR [NAME...]

For each Home Screen app (all 49 or the NAMEs given), press Home twice, send its bundle
identifier to /data/open-app.fifo, wait, then save a screenshot, check the process and
collect guest-crash lines from ikernel. Writes OUTDIR/report.md, OUTDIR/report.json
and one PNG per app. "opened" records whether the FIFO write succeeded.

Talks to the panel link like tools/panel.py (IDROID_PANEL_PORT, default 27042) and reads
the container's processes and log through Docker (CARRYSEED_CONTAINER, default
carryseed-idroid-1; IDROID_AUDIT_WAIT seconds after launching, default 8).

For the Mac's libkrun VM, set CARRYSEED_WEB to its web panel (http://127.0.0.1:PORT, which
opens apps through POST /api/open) and CARRYSEED_CONSOLE to the VM's console log (ikernel's
crash lines). "running" is then left unknown: the VM has no `docker exec`. With
CARRYSEED_HOST_LOG set to gpu-host's log (the VM's vm.log), each app also records the host's
warnings and errors that came while it opened, to compare the GPU backends app by app.
"""
import json
import os
import re
import socket
import struct
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import panel  # noqa: E402

# (name on the Home Screen, bundle identifier, executable): the apps of iOS 27.2.1 for
# iPhone14,7 that the Home Screen shows (no `hidden` SBAppTag, launch not prohibited).
APPS = [
    ("App Store", "com.apple.AppStore", "AppStore"), ("TV", "com.apple.tv", "AppleTV"),
    ("Apple Vision Pro", "com.apple.visionproapp", "AppleVisionProApp"),
    ("Books", "com.apple.iBooks", "Books"), ("Watch", "com.apple.Bridge", "Bridge"),
    ("Calculator", "com.apple.calculator", "Calculator"), ("Camera", "com.apple.camera", "Camera"),
    ("Compass", "com.apple.compass", "Compass"),
    ("Contacts", "com.apple.MobileAddressBook", "Contacts"),
    ("Field Test", "com.apple.FTMInternal", "FTMInternal"),
    ("FaceTime", "com.apple.facetime", "FaceTime"),
    ("Feedback", "com.apple.appleseed.FeedbackAssistant", "Feedback Assistant iOS"),
    ("Files", "com.apple.DocumentsApp", "Files"), ("Find My", "com.apple.findmy", "FindMy"),
    ("Fitness", "com.apple.Fitness", "Fitness"), ("Freeform", "com.apple.freeform", "Freeform"),
    ("Games", "com.apple.games", "Games"), ("Health", "com.apple.Health", "Health"),
    ("Home", "com.apple.Home", "Home"), ("Journal", "com.apple.journal", "Journal"),
    ("Magnifier", "com.apple.Magnifier", "Magnifier"), ("Maps", "com.apple.Maps", "Maps"),
    ("Measure", "com.apple.measure", "Measure"), ("Calendar", "com.apple.mobilecal", "MobileCal"),
    ("Mail", "com.apple.mobilemail", "MobileMail"), ("Notes", "com.apple.mobilenotes", "MobileNotes"),
    ("Phone", "com.apple.mobilephone", "MobilePhone"), ("Messages", "com.apple.MobileSMS", "MobileSMS"),
    ("Safari", "com.apple.mobilesafari", "MobileSafari"),
    ("iTunes Store", "com.apple.MobileStore", "MobileStore"),
    ("Clock", "com.apple.mobiletimer", "MobileTimer"), ("Music", "com.apple.Music", "Music"),
    ("News", "com.apple.news", "News"), ("Wallet", "com.apple.Passbook", "Passbook"),
    ("Passwords", "com.apple.Passwords", "Passwords"),
    ("Photos", "com.apple.mobileslideshow", "Photos"), ("Podcasts", "com.apple.podcasts", "Podcasts"),
    ("Settings", "com.apple.Preferences", "Preferences"), ("Preview", "com.apple.Preview", "Preview"),
    ("Xcode Previews", "com.apple.PreviewShell", "PreviewShell"),
    ("Reminders", "com.apple.reminders", "Reminders"),
    ("Translate", "com.apple.Translate", "SequoiaTranslator"),
    ("Shortcuts", "com.apple.shortcuts", "Shortcuts"), ("Continuity", "com.apple.sidecar", "Sidecar"),
    ("Stocks", "com.apple.stocks", "Stocks"), ("Remote", "com.apple.TVRemoteApp", "TVRemote"),
    ("Tips", "com.apple.tips", "Tips"), ("Voice Memos", "com.apple.VoiceMemos", "VoiceMemos"),
    ("Weather", "com.apple.weather", "Weather"),
]

CONTAINER = os.environ.get("CARRYSEED_CONTAINER", "carryseed-idroid-1")
WAIT = float(os.environ.get("IDROID_AUDIT_WAIT", "8"))
WEB = os.environ.get("CARRYSEED_WEB")
CONSOLE = os.environ.get("CARRYSEED_CONSOLE")
HOST_LOG = os.environ.get("CARRYSEED_HOST_LOG")


class Panel:
    def __init__(self):
        port = int(os.environ.get("IDROID_PANEL_PORT", "27042"))
        self.s = socket.create_connection(("127.0.0.1", port))
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.frames = panel.Frames(self.s)
        self.frames.start()

    def home(self):
        self.s.sendall(struct.pack("<5I", panel.KEY, 0x0C, 0x40, 1, 0))
        time.sleep(0.06)
        self.s.sendall(struct.pack("<5I", panel.KEY, 0x0C, 0x40, 0, 0))
        time.sleep(0.04)

    def shot(self, path):
        w, h, seq, px = self.frames.settled(1.0)
        panel.write_png(path, w, h, px)
        return px


def docker(*args):
    return subprocess.run(["docker", *args], capture_output=True, text=True).stdout


def open_app(bid):
    if WEB:
        req = urllib.request.Request(WEB.rstrip("/") + "/api/open", json.dumps({"bundle": bid}).encode(),
                                     {"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return json.load(r).get("opened") is True
        except (OSError, ValueError):
            return False
    # Without the FIFO check, redirection could create a regular file before the daemon starts.
    command = 'test -p /data/open-app.fifo && printf "%s\\n" "$0" > /data/open-app.fifo'
    try:
        result = subprocess.run(["docker", "exec", CONTAINER, "sh", "-c", command, bid], timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return result.returncode == 0


def running():
    """Names (`comm`, at most 15 characters) of the container's processes."""
    if WEB:
        return None
    out = docker("exec", CONTAINER, "sh", "-c", "cat /proc/[0-9]*/comm 2>/dev/null")
    return set(out.split("\n"))


def console_size():
    try:
        return os.path.getsize(CONSOLE) if CONSOLE else 0
    except OSError:
        return 0


def crashes(since, exe):
    if CONSOLE:
        with open(CONSOLE, "rb") as f:
            f.seek(since)
            text = f.read().decode("utf-8", "replace")
    else:
        lines = subprocess.run(["docker", "logs", "--since", since, CONTAINER],
                               capture_output=True, text=True)
        text = lines.stdout + lines.stderr
    short = exe[:15]
    # "ikernel: guest fault (/Applications/Games.app/Games pid 453): signal 11 ..."
    pat = re.compile(r"ikernel: guest .*\((?:\S*/)?(%s|%s) pid" % (re.escape(exe), re.escape(short)))
    return [l for l in text.splitlines() if pat.search(l)][:5]


def host_size():
    try:
        return os.path.getsize(HOST_LOG) if HOST_LOG else 0
    except OSError:
        return 0


def host_warnings(since):
    """gpu-host's distinct WARN/ERROR lines (numbers masked) written since `since`."""
    if not HOST_LOG:
        return []
    with open(HOST_LOG, "rb") as f:
        f.seek(since)
        text = f.read().decode("utf-8", "replace")
    seen = []
    for line in text.splitlines():
        if re.search(r"reims-vgpu (WARN|ERROR)|panicked", line):
            key = re.sub(r"0x[0-9a-f]+|\d+", "N", line)[:160]
            if key not in seen:
                seen.append(key)
    return seen[:8]


# SpringBoard's "Turn On Location Services" alert (Location Services are off) stays over
# every app opened after the one that asked. Its Cancel button sits here.
ALERT_CANCEL = (0.684, 0.562)


def alert_up(frame):
    w, h, _, px = frame
    for x, y in (ALERT_CANCEL, (0.70, 0.565)):
        i = (int(y * h) * w + int(x * w)) * 4
        r, g, b = px[i], px[i + 1], px[i + 2]
        if not (r < 60 and 40 < g < 140 and b > 130):
            return False
    return True


def blank(px):
    """Share of the frame's pixels equal to its first pixel (one flat colour = nothing drawn)."""
    first = px[:4]
    step = 4 * 97
    same = sum(1 for i in range(0, len(px), step) if px[i:i + 4] == first)
    return same / (len(px) // step)


def audit(out, names):
    os.makedirs(out, exist_ok=True)
    p = Panel()
    p.frames.settled(0.3)
    results = []
    # Find My's location dialog stays over every app opened after it, so Find My goes last.
    for name, bid, exe in sorted(APPS, key=lambda a: a[0] == "Find My"):
        if names and name not in names:
            continue
        p.home()
        time.sleep(1.2)
        p.home()  # a second press leaves a folder or the search the first press left open
        time.sleep(1.0)
        since = (console_size() if CONSOLE else
                 time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(time.time() - 1)) + "Z")
        host_since = host_size()
        opened = open_app(bid)
        time.sleep(WAIT)
        alert = alert_up(p.frames.settled(1.0))
        if alert:
            panel.touch(p.s, 0, *ALERT_CANCEL)
            time.sleep(0.08)
            panel.touch(p.s, 2, *ALERT_CANCEL)
            time.sleep(1.5)
        procs = running()
        alive = None if procs is None else exe[:15] in procs
        file = re.sub(r"[^A-Za-z0-9]+", "-", name).strip("-") + ".png"
        px = p.shot(os.path.join(out, file))
        crash = crashes(since, exe)
        r = {"name": name, "bundle": bid, "exe": exe, "opened": opened,
             "running": alive, "crashes": crash,
             "flat": round(blank(px), 2), "shot": file, "alert": alert,
             "host_warnings": host_warnings(host_since)}
        results.append(r)
        print(f"{name:18} opened={opened!s:5} running={alive!s:5} "
              f"flat={r['flat']:.2f} crashes={len(crash)} host_warnings={len(r['host_warnings'])}",
              flush=True)
    p.home()
    with open(os.path.join(out, "report.json"), "w") as f:
        json.dump(results, f, indent=1)
    with open(os.path.join(out, "report.md"), "w") as f:
        f.write("| App | Request sent | Running after %gs | Crash lines | Host warnings | Flat share "
                "| Screenshot |\n" % WAIT)
        f.write("| --- | --- | --- | --- | --- | --- | --- |\n")
        for r in results:
            f.write(f"| {r['name']} | {'yes' if r['opened'] else 'no'} | "
                    f"{ {True: 'yes', False: 'no', None: '?'}[r['running']]} | {len(r['crashes'])} | "
                    f"{len(r['host_warnings'])} | "
                    f"{r['flat']} | {r['shot']} |\n")
    return results


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    audit(sys.argv[1], set(sys.argv[2:]))
