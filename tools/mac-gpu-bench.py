#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Measures the Mac's GPU path on a fresh clone of a data disk, so two builds (the Vulkan and the
Metal backend, docs/metal-backend-plan.md's M0) compare on the same numbers.

  tools/mac-gpu-bench.py --gpu GPU_DIR --out RESULT.json [--host gpu-host-metal] [--label NAME]
                         [--env K=V ...]
                         [--data DATA.img] [--image Image] [--rootfs rootfs.img] [--apps ID,...]

GPU_DIR is an app's Resources/gpu (bin/krun-vm, bin/gpu-host, lib/libkrun.dylib). The VM gets a
copy-on-write clone (`cp -c`) of DATA (default: the app's own data disk), so the user's disk is
never written. Measured:

- boot: seconds from the VM's start until an app opens (the Home Screen is up);
- idle: gpu-host's CPU share over 20 seconds at the Home Screen;
- swipes: frame times of Home Screen page swipes, from ikernel's `--log frames` (intervals
  under 250 ms: the pauses between swipes left out);
- apps: for each app, its first open after boot (shader compiles included): seconds until the
  screen stops changing (no swap for 1.5 s), and gpu-host's CPU seconds meanwhile.

The ports are bridged on 127.0.0.1 at PORT + 300, away from the app's (PORT) and a test VM's
(PORT + 200).
"""
import argparse
import http.client
import json
import os
import re
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OFFSET = 300
APPS = ["com.apple.mobileslideshow", "com.apple.Maps", "com.apple.mobilesafari", "com.apple.weather",
        "com.apple.Health", "com.apple.news", "com.apple.tv", "com.apple.Fitness", "com.apple.Passbook",
        "com.apple.mobilecal"]


def bridge(sockdir, port):
    def pipe(a, b):
        try:
            while (x := a.recv(65536)):
                b.sendall(x)
        except OSError:
            pass
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def serve():
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", port + OFFSET))
        listener.listen(16)
        while True:
            c, _ = listener.accept()
            u = socket.socket(socket.AF_UNIX)
            try:
                u.connect(f"{sockdir}/{port}.sock")
            except OSError:
                c.close()
                continue
            for a, b in ((c, u), (u, c)):
                threading.Thread(target=pipe, args=(a, b), daemon=True).start()

    threading.Thread(target=serve, daemon=True).start()


def api(method, path, body=None, timeout=5):
    c = http.client.HTTPConnection("127.0.0.1", 8080 + OFFSET, timeout=timeout)
    try:
        c.request(method, path, json.dumps(body) if body is not None else None,
                  {"Content-Type": "application/json"} if body is not None else {})
        return json.loads(c.getresponse().read() or b"{}")
    except (OSError, ValueError, http.client.HTTPException):
        return None
    finally:
        c.close()


def panel(*args):
    env = dict(os.environ, IDROID_PANEL_PORT=str(27042 + OFFSET))
    subprocess.run([sys.executable, os.path.join(ROOT, "tools/panel.py"), *map(str, args)], env=env,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)


class Console:
    """The console log's lines as they come, each with the time it was read."""

    def __init__(self, path):
        self.path, self.lines, self.lock = path, [], threading.Lock()
        threading.Thread(target=self.follow, daemon=True).start()

    def follow(self):
        while not os.path.exists(self.path):
            time.sleep(0.1)
        with open(self.path, "rb") as f:
            while True:
                line = f.readline()
                if not line:
                    time.sleep(0.05)
                    continue
                with self.lock:
                    self.lines.append((time.monotonic(), line.decode(errors="replace")))

    def frames(self, since, until=None):
        """Per swap milliseconds since the swap before, from `frames:` lines read in the window."""
        out = []
        with self.lock:
            for t, line in self.lines:
                if t < since or (until and t > until) or "frames:" not in line:
                    continue
                for a in re.findall(r" <?(\d+)\+\d+", line.split(";", 3)[-1]):
                    out.append(int(a))
        return out

    def last_swap_line(self):
        with self.lock:
            for t, line in reversed(self.lines):
                if "frames:" in line:
                    return t
        return 0.0


def cpu_seconds(pid):
    p = subprocess.run(["ps", "-o", "cputime=", "-p", str(pid)], capture_output=True, text=True)
    parts = [float(x) for x in p.stdout.strip().replace("-", ":").split(":") if x]
    secs = 0.0
    for x in parts:
        secs = secs * 60 + x
    return secs


def child_pid(parent, name):
    p = subprocess.run(["pgrep", "-P", str(parent), "-f", name], capture_output=True, text=True)
    pids = p.stdout.split()
    return int(pids[0]) if pids else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--label", default="")
    ap.add_argument("--host", default="gpu-host", help="gpu-host's name in GPU_DIR/bin (gpu-host-metal)")
    ap.add_argument("--env", action="append", default=[])
    ap.add_argument("--data", default=os.path.expanduser("~/Library/Application Support/Carryseed/data.img"))
    ap.add_argument("--image", default=os.path.join(ROOT, "build/vm/Image"))
    ap.add_argument("--rootfs", default=os.path.join(ROOT, "build/vm/rootfs.img"))
    ap.add_argument("--apps", default=",".join(APPS))
    ap.add_argument("--keep", action="store_true", help="leave the work directory")
    a = ap.parse_args()
    a.data, a.image, a.rootfs = (os.path.abspath(p) for p in (a.data, a.image, a.rootfs))

    work = tempfile.mkdtemp(prefix="gpu-bench-")
    sockdir = os.path.join(work, "s")
    os.makedirs(sockdir)
    data = os.path.join(work, "data.img")
    subprocess.run(["cp", "-c", a.data, data], check=True)
    console = os.path.join(sockdir, "console.log")
    open(console, "w").close()
    env = dict(os.environ, HOME=work, TMPDIR=work, CARRYSEED_KERNEL_ARGS="--log,frames")
    for kv in a.env:
        k, _, v = kv.partition("=")
        env[k] = v
    g = os.path.abspath(a.gpu)
    start = time.monotonic()
    vm = subprocess.Popen([f"{g}/bin/krun-vm", f"{g}/lib/libkrun.dylib", f"{g}/bin/{a.host}", a.image, a.rootfs,
                           data, sockdir, "4", "8192", console], cwd=work, env=env,
                          stdout=open(os.path.join(work, "vm.log"), "wb"), stderr=subprocess.STDOUT)
    log = Console(console)
    for p in (27042, 8080):
        bridge(sockdir, p)
    result = {"label": a.label, "env": a.env, "gpu": os.path.realpath(g), "when": time.strftime("%Y-%m-%d %H:%M")}
    try:
        host = None
        while time.monotonic() - start < 600:
            r = api("GET", "/api/setup")
            if r and r.get("ready"):
                break
            if vm.poll() is not None:
                raise SystemExit("the VM ended before the Home Screen")
            time.sleep(1)
        host = child_pid(vm.pid, "gpu-host")
        # The Home Screen is up once an app opens: that is the boot. The open also wakes the
        # screen; home and a swipe up then dismiss the Lock Screen.
        for _ in range(200):
            r = api("POST", "/api/open", {"bundle": "com.apple.Preferences"}, timeout=10)
            if r and r.get("opened") is True:
                break
            time.sleep(1)
        result["boot_s"] = round(time.monotonic() - start, 1)
        time.sleep(15)
        panel("key", "home")
        time.sleep(2)
        panel("swipe", 0.5, 0.98, 0.5, 0.4)
        time.sleep(3)
        panel("key", "home")
        time.sleep(10)

        c0, t0 = cpu_seconds(host), time.monotonic()
        time.sleep(20)
        result["idle_cpu_pct"] = round(100 * (cpu_seconds(host) - c0) / (time.monotonic() - t0), 1)

        t0 = time.monotonic()
        c0 = cpu_seconds(host)
        for i in range(6):
            x1, x2 = (0.85, 0.15) if i % 2 == 0 else (0.15, 0.85)
            panel("swipe", x1, 0.5, x2, 0.5, 0.35)
            time.sleep(1.2)
        t1 = time.monotonic()
        # Frame intervals inside the swipes: a gap over 250 ms is the pause between two.
        ms = [m for m in log.frames(t0, t1 + 1.5) if 0 < m < 250]
        result["swipes"] = {
            "frames": len(ms),
            "mean_ms": round(statistics.mean(ms), 1) if ms else None,
            "p95_ms": round(sorted(ms)[int(len(ms) * 0.95) - 1], 1) if len(ms) > 20 else None,
            "over_20ms": sum(m > 20 for m in ms),
            "cpu_s": round(cpu_seconds(host) - c0, 2),
        }

        apps = []
        for bundle in [b for b in a.apps.split(",") if b]:
            panel("key", "home")
            time.sleep(4)
            c0, t0 = cpu_seconds(host), time.monotonic()
            api("POST", "/api/open", {"bundle": bundle}, timeout=30)
            # Settled: a frames line came, then none for 1.5 s (a line comes each second of swaps).
            settled = None
            while time.monotonic() - t0 < 60:
                time.sleep(0.25)
                last = log.last_swap_line()
                if last > t0 and time.monotonic() - last > 2.5:
                    settled = last - t0
                    break
            apps.append({"bundle": bundle, "settled_s": round(settled, 2) if settled else None,
                         "cpu_s": round(cpu_seconds(host) - c0, 2)})
            print(apps[-1], flush=True)
        result["apps"] = apps
        done = [x["settled_s"] for x in apps if x["settled_s"]]
        result["apps_settled_total_s"] = round(sum(done), 1)
        result["apps_cpu_total_s"] = round(sum(x["cpu_s"] for x in apps), 1)
        result["gpu_dir_mb"] = round(sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(g)
                                         for f in fs if not os.path.islink(os.path.join(d, f))) / 1e6, 1)
    finally:
        try:
            s = socket.socket(socket.AF_UNIX)
            s.connect(os.path.join(sockdir, "27044.sock"))
            time.sleep(1)
            s.close()
            vm.wait(timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            vm.send_signal(signal.SIGTERM)
        json.dump(result, open(a.out, "w"), indent=1)
        print(json.dumps(result, indent=1))
        if not a.keep:
            shutil.rmtree(work, ignore_errors=True)
        else:
            print("work:", work)


if __name__ == "__main__":
    main()
