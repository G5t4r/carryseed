# SPDX-License-Identifier: GPL-3.0-or-later
import runpy
import socket
import unittest
from pathlib import Path

Relay = runpy.run_path(str(Path(__file__).with_name("camera-relay.py")))["Relay"]


class CameraRelayTest(unittest.TestCase):
    def setUp(self):
        self.relay = Relay()
        self.addCleanup(self.relay.reset)

    def connect(self, side):
        client, peer = socket.socketpair()
        self.addCleanup(client.close)
        client.settimeout(1)
        self.relay.attach(side, peer)
        return client

    def test_pair_and_reconnect(self):
        for first in ("guest", "host"):
            clients = {first: self.connect(first)}
            if first == "guest":
                clients[first].sendall(b"\x05")
                self.relay.step([], 1)
            other = "host" if first == "guest" else "guest"
            clients[other] = self.connect(other)
            host, guest = clients["host"], clients["guest"]
            if first == "host":
                guest.sendall(b"\x05")
                self.relay.step([], 1)
            self.relay.step([], 1)
            self.assertEqual(host.recv(1), b"\x05")
            guest.sendall(b"\x01")
            host.sendall(b"frame")
            for _ in range(2):
                self.relay.step([], 1)
            self.assertEqual(host.recv(1), b"\x01")
            self.assertEqual(guest.recv(5), b"frame")
            clients[first].close()
            self.relay.step([], 1)
            self.assertEqual(clients[other].recv(1), b"")

    def test_closed_before_pairing(self):
        guest = self.connect("guest")
        guest.sendall(b"\x07")
        guest.close()
        self.relay.step([], 1)
        self.relay.step([], 1)
        self.assertFalse(self.relay.peers)

    def test_lens_switch(self):
        old = self.connect("guest")
        host = self.connect("host")
        self.connect("guest")
        self.assertEqual(old.recv(1), b"")
        self.assertEqual(host.recv(1), b"")
