# SPDX-License-Identifier: GPL-3.0-or-later
"""Pair incoming camera.sock and Mac TCP connections, one active lens at a time."""
import os
import select
import socket
import struct
import sys


class Relay:
    def __init__(self):
        self.peers = {}
        self.pending = {}

    def reset(self):
        for peer in self.peers.values():
            peer.close()
        self.peers.clear()
        self.pending.clear()

    def attach(self, side, peer):
        # A lens switch can open the next stream before closing the previous one.
        if side in self.peers:
            self.reset()
        peer.setblocking(False)
        self.peers[side] = peer
        self.pending[peer] = b""

    def step(self, listeners, timeout=None):
        # Keep at most one chunk per direction, including while waiting for a peer.
        targets = {}
        if len(self.peers) == 2:
            a, b = self.peers.values()
            targets = {a: b, b: a}
        reads = [s for s, data in self.pending.items() if len(data) < 65536]
        writes = [dst for src, dst in targets.items() if self.pending[src]]
        ready, writable, _ = select.select(reads + list(listeners), writes, [], timeout)
        for s in ready:
            if s in listeners:
                peer, _ = s.accept()
                if s.family == socket.AF_UNIX and hasattr(socket, "SO_PEERCRED"):
                    _, uid, _ = struct.unpack("iII", peer.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
                    if uid != os.getuid():
                        peer.close()
                        continue
                self.attach(s.family, peer)
                return
            try:
                chunk = s.recv(65536 - len(self.pending[s]))
                if not chunk:
                    return self.reset()
                self.pending[s] += chunk
            except BlockingIOError:
                continue
            except OSError:
                return self.reset()
        for dst in writable:
            src = targets[dst]
            try:
                sent = dst.send(self.pending[src])
                self.pending[src] = self.pending[src][sent:]
            except BlockingIOError:
                continue
            except OSError:
                return self.reset()


def main(path, port):
    with socket.socket(socket.AF_UNIX) as guest, socket.socket() as host:
        host.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        host.bind((os.environ.get("IDROID_CAMERA_BIND", "0.0.0.0"), port))
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        guest.bind(path)
        os.chmod(path, 0o600)
        guest.listen(4)
        host.listen(4)
        relay = Relay()
        while True:
            relay.step([guest, host])


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]))
