"""Collaborative whiteboard server.

Run:  python server.py            (listens on TCP 5000 + UDP 5001)
      python server.py --host 0.0.0.0 --tcp 5000 --udp 5001
"""

import argparse
import json
import secrets
import socket
import threading
import time

from protocol import (CURSOR_RATE_HZ, CURSOR_TIMEOUT_S, TCP_PORT, UDP_PORT,
                      LineReader, encode)

COLORS = ["#e6194b", "#3cb44b", "#4363d8", "#f58231", "#911eb4",
          "#42d4f4", "#f032e6", "#9a6324", "#469990", "#808000"]


class User:
    def __init__(self, uid, name, sock, addr):
        self.id = uid
        self.name = name
        self.sock = sock
        self.addr = addr
        self.token = secrets.token_hex(8)      # proves UDP packets are really from this user
        self.color = COLORS[(uid - 1) % len(COLORS)]
        self.send_lock = threading.Lock()
        # UDP state
        self.udp_addr = None
        self.cursor = None                     # (x, y)
        self.last_seq = -1
        self.last_udp = 0.0

    def public(self):
        return {"id": self.id, "name": self.name, "color": self.color}

    def send(self, msg):
        data = encode(msg)
        with self.send_lock:
            self.sock.sendall(data)


class WhiteboardServer:
    def __init__(self, host, tcp_port, udp_port):
        self.host, self.tcp_port, self.udp_port = host, tcp_port, udp_port
        self.lock = threading.Lock()
        self.users = {}            # id -> User
        self.history = []          # list of "line" messages (the whole board)
        self.next_id = 1
        self.stats = {"tcp_in": 0, "tcp_out": 0, "udp_in": 0, "udp_out": 0}
        self.running = True

    # ---------------------------------------------------------------- TCP
    def broadcast(self, msg, exclude=None):
        with self.lock:
            targets = [u for u in self.users.values() if u is not exclude]
        for u in targets:
            try:
                u.send(msg)
                self.stats["tcp_out"] += 1
            except OSError:
                pass                                # its own thread will clean up

    def handle_client(self, sock, addr):
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)  # send small msgs now
        user = None
        try:
            reader = LineReader(sock)
            for msg in reader.messages():
                self.stats["tcp_in"] += 1
                t = msg.get("type")

                if user is None:
                    if t != "login":
                        return
                    name = str(msg.get("name", "guest"))[:20] or "guest"
                    with self.lock:
                        user = User(self.next_id, name, sock, addr)
                        self.next_id += 1
                        self.users[user.id] = user
                        history = list(self.history)
                        users = [u.public() for u in self.users.values()]
                    # Late joiners get the full board so everyone sees the same picture.
                    user.send({"type": "welcome", "id": user.id, "token": user.token,
                               "color": user.color, "udp_port": self.udp_port,
                               "history": history, "users": users})
                    self.broadcast({"type": "users", "users": users}, exclude=user)
                    self.broadcast({"type": "chat", "from": "server",
                                    "text": f"{name} joined"})
                    print(f"[TCP] {name} (id={user.id}) joined from {addr[0]}:{addr[1]}")
                    continue

                if t == "line":
                    line = {"type": "line", "uid": user.id, "sid": str(msg["sid"]),
                            "x1": float(msg["x1"]), "y1": float(msg["y1"]),
                            "x2": float(msg["x2"]), "y2": float(msg["y2"]),
                            "color": str(msg.get("color", user.color))[:16],
                            "width": max(1, min(40, int(msg.get("width", 3))))}
                    with self.lock:
                        self.history.append(line)
                    self.broadcast(line, exclude=user)

                elif t == "undo":
                    sid = str(msg.get("sid"))
                    with self.lock:
                        before = len(self.history)
                        self.history = [l for l in self.history
                                        if not (l["sid"] == sid and l["uid"] == user.id)]
                        removed = before != len(self.history)
                    if removed:
                        self.broadcast({"type": "undo", "sid": sid}, exclude=user)

                elif t == "clear":
                    with self.lock:
                        self.history.clear()
                    self.broadcast({"type": "clear", "by": user.name}, exclude=user)

                elif t == "chat":
                    text = str(msg.get("text", ""))[:300]
                    if text:
                        self.broadcast({"type": "chat", "from": user.name, "text": text})

                elif t == "ping":
                    user.send({"type": "pong", "t": msg.get("t")})
                    self.stats["tcp_out"] += 1

        except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as e:
            print(f"[TCP] connection {addr} error: {e}")
        finally:
            sock.close()
            if user:
                with self.lock:
                    self.users.pop(user.id, None)
                    users = [u.public() for u in self.users.values()]
                print(f"[TCP] {user.name} (id={user.id}) left")
                self.broadcast({"type": "users", "users": users})
                self.broadcast({"type": "chat", "from": "server", "text": f"{user.name} left"})

    def tcp_loop(self):
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((self.host, self.tcp_port))
        srv.listen()
        print(f"[TCP] listening on {self.host}:{self.tcp_port}")
        while self.running:
            sock, addr = srv.accept()
            threading.Thread(target=self.handle_client, args=(sock, addr), daemon=True).start()

    # ---------------------------------------------------------------- UDP
    def udp_recv_loop(self):
        while self.running:
            try:
                data, addr = self.udp.recvfrom(2048)
                msg = json.loads(data.decode("utf-8"))
                uid, seq = int(msg["id"]), int(msg["seq"])
            except (OSError, ValueError, KeyError, TypeError):
                continue
            self.stats["udp_in"] += 1
            with self.lock:
                user = self.users.get(uid)
                if not user or msg.get("token") != user.token:
                    continue                    # unknown or spoofed sender
                user.udp_addr = addr            # remember where to send cursors (works through NAT)
                user.last_udp = time.time()
                if seq <= user.last_seq:
                    continue                    # late / duplicate packet: ignore it
                user.last_seq = seq
                if "x" in msg and "y" in msg:
                    user.cursor = (float(msg["x"]), float(msg["y"]))

    def udp_broadcast_loop(self):
        seq = 0
        while self.running:
            time.sleep(1 / CURSOR_RATE_HZ)
            now = time.time()
            with self.lock:
                alive = [u for u in self.users.values()
                         if u.udp_addr and now - u.last_udp < CURSOR_TIMEOUT_S]
                cursors = {str(u.id): [round(u.cursor[0], 1), round(u.cursor[1], 1)]
                           for u in alive if u.cursor}
            seq += 1
            packet = json.dumps({"type": "cursors", "seq": seq, "c": cursors}).encode()
            for u in alive:
                try:
                    self.udp.sendto(packet, u.udp_addr)
                    self.stats["udp_out"] += 1
                except OSError:
                    pass

    def stats_loop(self):
        while self.running:
            time.sleep(10)
            with self.lock:
                n = len(self.users)
            s = self.stats
            print(f"[STATS] users={n} strokes={len(self.history)} "
                  f"tcp in/out={s['tcp_in']}/{s['tcp_out']} udp in/out={s['udp_in']}/{s['udp_out']}")

    def start(self):
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.bind((self.host, self.udp_port))
        print(f"[UDP] listening on {self.host}:{self.udp_port}")
        for target in (self.udp_recv_loop, self.udp_broadcast_loop, self.stats_loop):
            threading.Thread(target=target, daemon=True).start()
        self.tcp_loop()


if __name__ == "__main__":
    p = argparse.ArgumentParser(description="Collaborative whiteboard server")
    p.add_argument("--host", default="0.0.0.0", help="0.0.0.0 = accept from any network")
    p.add_argument("--tcp", type=int, default=TCP_PORT)
    p.add_argument("--udp", type=int, default=UDP_PORT)
    a = p.parse_args()
    try:
        WhiteboardServer(a.host, a.tcp, a.udp).start()
    except KeyboardInterrupt:
        print("\nserver stopped")
