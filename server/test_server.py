"""Automated protocol test for the CollabBoard server (no phone needed).

    python test_server.py
"""

import json
import queue
import random
import socket
import subprocess
import sys
import threading
import time

from protocol import LineReader, encode

TCP, UDP = 5700, 5701


class Bot:
    """A tiny scripted client that speaks the same protocol as the app."""

    def __init__(self, kind, name, room, password):
        self.events = queue.Queue()
        self.sock = socket.create_connection(("127.0.0.1", TCP))
        self.sock.sendall(encode({"type": kind, "name": name, "room": room, "password": password}))
        self.reader = LineReader(self.sock)
        self.first = next(self.reader.messages())
        self.ok = self.first["type"] == "welcome"
        if not self.ok:
            return
        self.id, self.token = self.first["id"], self.first["token"]
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.settimeout(0.2)
        self.seq = 0
        self.loss = 0.0
        self.dropped = 0
        threading.Thread(target=self._tcp, daemon=True).start()
        threading.Thread(target=self._udp, daemon=True).start()

    def _tcp(self):
        try:
            for m in self.reader.messages():
                self.events.put(m)
        except OSError:
            pass

    def _udp(self):
        while True:
            try:
                data, _ = self.udp.recvfrom(65536)
            except socket.timeout:
                continue
            except OSError:
                return
            self.events.put(json.loads(data))

    def send(self, m):
        self.sock.sendall(encode(m))

    def pointer(self, x, y, f=1):
        self.seq += 1
        if random.random() < self.loss:
            self.dropped += 1
            return
        self.udp.sendto(json.dumps({"id": self.id, "token": self.token, "seq": self.seq,
                                    "x": x, "y": y, "f": f}).encode(), ("127.0.0.1", UDP))

    def wait(self, mtype, timeout=3, cond=lambda m: True):
        end = time.time() + timeout
        while time.time() < end:
            try:
                m = self.events.get(timeout=0.1)
            except queue.Empty:
                continue
            if m.get("type") == mtype and cond(m):
                return m
        raise AssertionError(f"no '{mtype}' received")

    def close(self):
        self.sock.shutdown(socket.SHUT_RDWR)
        self.sock.close()


def stroke(iid, pts):
    return {"id": iid, "k": "stroke", "tool": "pen", "c": 0xFF000000, "w": 3, "o": 1, "pts": pts}


srv = subprocess.Popen([sys.executable, "server.py", "--host", "127.0.0.1",
                        "--tcp", str(TCP), "--udp", str(UDP), "--http", "0"], stdout=subprocess.DEVNULL)
time.sleep(0.8)
try:
    a = Bot("create", "Minji", "Network Class", "1234")
    assert a.ok, a.first
    print("OK  room created")

    assert not Bot("create", "X", "network class", "9999").ok
    print("OK  duplicate room name rejected (case-insensitive)")
    bad = Bot("join", "Hacker", "Network Class", "wrong")
    assert not bad.ok and bad.first["msg"] == "Wrong password"
    print("OK  wrong password rejected")
    assert Bot("join", "X", "No Such Room", "1234").first["msg"].startswith("Room not found")
    print("OK  unknown room rejected")

    # live stroke: add (live) -> append -> end, plus a shape
    a.send({"type": "add", "live": True, "item": stroke("1-1", [10, 10, 1])})
    a.send({"type": "append", "id": "1-1", "pts": [20, 20, 1, 30, 30, 0.5]})
    a.send({"type": "end", "id": "1-1"})
    a.send({"type": "add", "item": {"id": "1-2", "k": "shape", "shape": "rect", "c": 0xFFFF0000,
                                    "w": 2, "fill": False, "x1": 0, "y1": 0, "x2": 50, "y2": 50}})
    time.sleep(0.2)

    b = Bot("join", "Rahim", "network class", "1234")
    assert b.ok
    items = {i["id"]: i for i in b.first["items"]}
    assert items["1-1"]["pts"] == [10, 10, 1, 20, 20, 1, 30, 30, 0.5], items["1-1"]
    assert items["1-2"]["shape"] == "rect"
    assert b.first["host_id"] == a.id
    print("OK  late joiner got full board (live stroke points merged) over TCP")
    a.wait("users", cond=lambda m: len(m["users"]) == 2)
    print("OK  participants list updated")

    b.send({"type": "add", "live": True, "item": stroke("2-1", [1, 1, 1])})
    m = a.wait("add")
    assert m["item"]["uid"] == b.id and m["live"]
    b.send({"type": "append", "id": "2-1", "pts": [2, 2, 1]})
    assert a.wait("append")["pts"] == [2, 2, 1]
    print("OK  live stroke streamed to other user")

    b.send({"type": "move", "ids": ["1-2"], "dx": 100, "dy": 5})
    assert a.wait("move")["dx"] == 100
    b.send({"type": "remove", "ids": ["1-1"]})
    assert a.wait("remove")["ids"] == ["1-1"]
    print("OK  move (lasso) and remove (eraser/undo) synced")

    b.send({"type": "clear"})
    assert "host" in b.wait("error")["msg"]
    print("OK  only host can clear")

    b.send({"type": "background", "background": "dots"})
    assert a.wait("background")["background"] == "dots"
    a.send({"type": "chat", "text": "annyeong from Korea"})
    assert b.wait("chat", cond=lambda m: m["from"] == "Minji")["text"] == "annyeong from Korea"
    print("OK  background + chat synced")

    # UDP pointers / laser (b sends a heartbeat first so the server learns its UDP address)
    b.pointer(0, 0, f=0)
    time.sleep(0.1)
    for i in range(10):
        a.pointer(100 + i, 200, f=2)
        time.sleep(0.05)
    m = b.wait("pointers", cond=lambda m: str(a.id) in m["p"])
    assert m["p"][str(a.id)][2] == 2
    print("OK  laser pointer delivered over UDP")

    # outsider in another room never sees this room's traffic
    c = Bot("create", "Other", "Room B", "abcd")
    c.pointer(0, 0, f=0)
    for i in range(10):
        a.pointer(1, 1)
        time.sleep(0.05)
    try:
        c.wait("pointers", timeout=0.6, cond=lambda m: str(a.id) in m["p"])
        raise SystemExit("FAIL: pointer leaked to another room")
    except AssertionError:
        print("OK  rooms are isolated")

    # packet loss demo
    a.loss = 0.5
    for i in range(40):
        a.pointer(i, i)
        a.send({"type": "add", "item": stroke(f"1-x{i}", [i, i, 1])})
    got = 0
    while got < 40:
        b.wait("add")
        got += 1
    print(f"OK  50% UDP loss: {a.dropped}/40 pointer packets lost, but 40/40 strokes arrived via TCP")

    a.close()
    m = b.wait("users", cond=lambda m: len(m["users"]) == 1)
    assert m["host_id"] == b.id
    print("OK  host left -> host role passed to Rahim")

    b.send({"type": "clear"})
    time.sleep(0.2)
    d = Bot("join", "Late", "Network Class", "1234")
    assert d.first["items"] == []
    print("OK  new host cleared board")
    print("\nALL SERVER TESTS PASSED")
finally:
    srv.terminate()
