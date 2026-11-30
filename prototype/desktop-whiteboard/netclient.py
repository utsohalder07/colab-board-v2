"""Networking part of the client (no GUI), so it can be tested on its own.

All incoming events are put on `self.events` (a queue); the GUI reads them.
"""

import json
import queue
import random
import socket
import threading
import time

from protocol import CURSOR_RATE_HZ, TCP_PORT, LineReader, encode


class NetClient:
    def __init__(self, host, name, tcp_port=TCP_PORT):
        self.host = host
        self.events = queue.Queue()
        self.loss = 0.0                     # simulated UDP packet loss (0.0 - 1.0)
        self.stats = {"tcp_sent": 0, "tcp_recv": 0, "udp_sent": 0, "udp_recv": 0,
                      "udp_dropped": 0, "udp_late": 0, "rtt_ms": None}
        self.cursor = None                  # our own mouse position
        self.running = True

        # --- TCP: connect + login (3-way handshake happens inside connect())
        self.tcp = socket.create_connection((host, tcp_port), timeout=10)
        self.tcp.settimeout(None)
        self.tcp.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.send_lock = threading.Lock()
        self.reader = LineReader(self.tcp)
        self.send({"type": "login", "name": name})
        welcome = next(self.reader.messages())
        if welcome.get("type") != "welcome":
            raise ConnectionError("login failed")
        self.stats["tcp_recv"] += 1
        self.id = welcome["id"]
        self.token = welcome["token"]
        self.color = welcome["color"]
        self.udp_port = welcome["udp_port"]
        self.welcome = welcome

        # --- UDP: a separate, connectionless socket for cursors
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.settimeout(0.5)
        self.udp_target = (host, self.udp_port)
        self.udp_seq = 0
        self.last_cursor_seq = -1

        for target in (self.tcp_recv_loop, self.udp_send_loop,
                       self.udp_recv_loop, self.ping_loop):
            threading.Thread(target=target, daemon=True).start()

    # ------------------------------------------------------------------ TCP
    def send(self, msg):
        data = encode(msg)
        with self.send_lock:
            self.tcp.sendall(data)
        self.stats["tcp_sent"] += 1

    def tcp_recv_loop(self):
        try:
            for msg in self.reader.messages():
                self.stats["tcp_recv"] += 1
                if msg.get("type") == "pong":
                    self.stats["rtt_ms"] = round((time.time() - msg["t"]) * 1000)
                    continue
                self.events.put(msg)
        except (OSError, ValueError):
            pass
        self.running = False
        self.events.put({"type": "disconnected"})

    def ping_loop(self):
        while self.running:
            try:
                self.send({"type": "ping", "t": time.time()})
            except OSError:
                return
            time.sleep(2)

    # ------------------------------------------------------------------ UDP
    def udp_send_loop(self):
        # Send our cursor 20x/sec. Even when the mouse is still we keep sending:
        # this is our "heartbeat" and lets the server learn our UDP address.
        while self.running:
            self.udp_seq += 1
            pkt = {"id": self.id, "token": self.token, "seq": self.udp_seq}
            if self.cursor:
                pkt["x"], pkt["y"] = self.cursor
            if random.random() < self.loss:
                self.stats["udp_dropped"] += 1        # simulated loss on the way out
            else:
                try:
                    self.udp.sendto(json.dumps(pkt).encode(), self.udp_target)
                    self.stats["udp_sent"] += 1
                except OSError:
                    pass
            time.sleep(1 / CURSOR_RATE_HZ)

    def udp_recv_loop(self):
        while self.running:
            try:
                data, _ = self.udp.recvfrom(65536)
            except socket.timeout:
                continue
            except OSError:
                return
            if random.random() < self.loss:
                self.stats["udp_dropped"] += 1        # simulated loss on the way in
                continue
            try:
                msg = json.loads(data.decode())
            except ValueError:
                continue
            if msg.get("seq", 0) <= self.last_cursor_seq:
                self.stats["udp_late"] += 1           # out-of-order: newer one already shown
                continue
            self.last_cursor_seq = msg["seq"]
            self.stats["udp_recv"] += 1
            self.events.put(msg)

    def close(self):
        self.running = False
        try:
            self.tcp.shutdown(socket.SHUT_RDWR)     # sends FIN -> server sees us leave
        except OSError:
            pass
        self.tcp.close()
        self.udp.close()
