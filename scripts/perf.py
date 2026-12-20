#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Measures one device the same way every time (docs/performance.md):

  start    seconds from `carryseed start` until the device is Running (with --start: the
           device is stopped first)
  idle     CPU of the device's processes (krun-vm, gpu-host, gvproxy) on the Home Screen with
           nothing happening, in percent of one core, over --idle seconds
  rtbench  tests/perf/rtbench run inside the device (build/guest/perf-rtbench, made by
           scripts/build-guest.sh), beside the same program on this Mac's XNU

  scripts/perf.py device="Test 14" [--start] [--idle 30] [--settle 20] [--runs 1]

The `carryseed` command is taken from PATH, else /Applications/Carryseed.app (it talks to the
running app; CARRYSEED_CONTROL_SOCKET picks another one). The device needs Develop on (Settings >
General) for the benchmark, which is pushed into it and run there.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def carryseed_path():
    found = shutil.which("carryseed")
    return found or "/Applications/Carryseed.app/Contents/MacOS/carryseed"


def cs(*args, timeout=1900):
    out = subprocess.run([carryseed_path(), *args], capture_output=True, text=True, timeout=timeout)
    try:
        return json.loads(out.stdout)
    except json.JSONDecodeError:
        sys.exit(f"carryseed {' '.join(args)}: {out.stdout or out.stderr}")


def device_id(name):
    for d in cs("devices").get("devices", []):
        if d.get("name") == name or d.get("id") == name:
            return d["id"], d.get("running", False)
    sys.exit(f"no device {name!r} (carryseed devices)")


def cpu_seconds(text):
    # ps's TIME: [[dd-]hh:]mm:ss.cc
    days = 0
    if "-" in text:
        d, text = text.split("-", 1)
        days = int(d)
    parts = [float(p) for p in text.split(":")]
    secs = 0.0
    for p in parts:
        secs = secs * 60 + p
    return days * 86400 + secs


def device_processes(uuid):
    rows = subprocess.run(["ps", "-axo", "pid=,ppid=,time=,args="], capture_output=True, text=True).stdout
    procs = {}
    for line in rows.splitlines():
        m = re.match(r"\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)", line)
        if m:
            procs[int(m[1])] = (int(m[2]), cpu_seconds(m[3]), m[4])
    roots = {pid for pid, (_, _, args) in procs.items() if "/krun-vm " in args and uuid in args}
    mine = set(roots)
    grew = True
    while grew:
        grew = False
        for pid, (ppid, _, _) in procs.items():
            if ppid in mine and pid not in mine:
                mine.add(pid)
                grew = True
    groups = {}
    for pid in mine:
        _, secs, args = procs[pid]
        name = os.path.basename(args.split()[0])
        groups[name] = groups.get(name, 0.0) + secs
    return groups


FAILED = {}  # benchmark -> calls that failed in its last loop (its time then means little)


def rtbench_lines(text, where):
    out = {}
    for line in text.splitlines():
        m = re.match(r"(\w+): ([\d.]+)(?: failed (\d+))?$", line.strip())
        if m:
            out[m[1]] = float(m[2])
            if m[3]:
                FAILED[f"{m[1]} ({where})"] = int(m[3])
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("device", help='device="NAME" or NAME')
    ap.add_argument("--start", action="store_true", help="stop the device, then time its start")
    ap.add_argument("--idle", type=float, default=30, help="seconds of idle CPU measurement")
    ap.add_argument("--settle", type=float, default=20, help="seconds to wait on the Home Screen first")
    ap.add_argument("--runs", type=int, default=1, help="rtbench runs (each its best of three)")
    ap.add_argument("--no-rtbench", action="store_true")
    a = ap.parse_args()
    name = a.device.split("=", 1)[1] if a.device.startswith("device=") else a.device
    uuid, running = device_id(name)
    result = {}

    if a.start:
        if running:
            cs("stop", f"device={name}")
            time.sleep(3)
        t0 = time.monotonic()
        r = cs("start", f"device={name}", "timeout=1800")
        if not r.get("running"):
            sys.exit(f"start: {r}")
        result["start_s"] = round(time.monotonic() - t0, 1)
    elif not running:
        sys.exit(f"{name} is not running (start it, or pass --start)")

    cs("key", f"device={name}", "name=home")
    time.sleep(a.settle)
    before = device_processes(uuid)
    time.sleep(a.idle)
    after = device_processes(uuid)
    result["idle_cpu_percent"] = {k: round(100 * (after.get(k, 0) - v) / a.idle, 1) for k, v in before.items()}

    if not a.no_rtbench:
        exe = os.path.join(REPO, "build/guest/perf-rtbench")
        if not os.path.exists(exe):
            sys.exit("no build/guest/perf-rtbench (scripts/build-guest.sh)")
        r = cs("push", f"device={name}", f"file={exe}", "path=/var/mobile/perf-rtbench", "mode=755")
        if not r.get("ok"):
            sys.exit(f"push: {r.get('error', r)}")
        runs = []
        for _ in range(a.runs):
            r = cs("exec", f"device={name}", "timeout=600", "--", "/var/mobile/perf-rtbench", "/var/mobile")
            if not r.get("ok"):
                sys.exit(f"exec: {r.get('error', r)}")
            runs.append(rtbench_lines(r.get("output", ""), "ikernel"))
        guest = {k: min(run[k] for run in runs if k in run) for k in runs[0]}
        mac = {}
        xnu = os.path.join(REPO, "build/perf/xnu/rtbench")
        if os.path.exists(xnu):
            tmp = os.environ.get("TMPDIR", "/tmp")
            mac = rtbench_lines(subprocess.run([xnu, tmp], capture_output=True, text=True).stdout, "xnu")
        result["rtbench_ms"] = {k: {"ikernel": v, "xnu": mac.get(k)} for k, v in guest.items()}
        if FAILED:
            result["rtbench_failed_calls"] = FAILED

    print(json.dumps({"device": name, **result}, indent=2))


if __name__ == "__main__":
    main()
