"""CollabBoard server: rooms with passwords, shared whiteboard, live pointers.

    python server.py                 # TCP 5000 + UDP 5001 on all interfaces

TCP (reliable, ordered) carries everything that must not be lost:
    create / join room, board items (strokes, shapes, text, notes),
    erase, move, undo, clear, background, chat, participants, ping.
UDP (fast, lossy) carries what is only useful *right now*:
    live drawing pointers and the laser pointer, 20 times per second.
"""

import argparse
import os
import hashlib
import hmac
import json
import secrets
import socket
import threading
import time

from protocol import (CURSOR_RATE_HZ, CURSOR_TIMEOUT_S, TCP_PORT, UDP_PORT,
                      LineReader, encode)

COLORS = [0xFFE6194B, 0xFF3CB44B, 0xFF4363D8, 0xFFF58231, 0xFF911EB4,
          0xFF42D4F4, 0xFFF032E6, 0xFF9A6324, 0xFF469990, 0xFF808000]
MAX_USERS_PER_ROOM = 30
MAX_ITEMS_PER_ROOM = 20_000
MAX_POINTS_PER_STROKE = 30_000         # numbers (x, y, pressure triples)
EMPTY_ROOM_TTL_S = 600                 # keep an empty room 10 min so people can rejoin
POINTER_ACTIVE_S = 0.3                 # pointer hidden if no active packet for this long
ITEM_KINDS = {"stroke", "shape", "text", "note"}
BACKGROUNDS = {"blank", "grid", "dots", "lined", "dark"}


def hash_password(password, salt):
    return hashlib.pbkdf2_hmac("sha256", password.encode(), salt, 100_000)


class User:
    def __init__(self, uid, name, sock, addr):
        self.id, self.name, self.sock, self.addr = uid, name, sock, addr
        self.token = secrets.token_hex(8)
        self.color = COLORS[(uid - 1) % len(COLORS)]
        self.room = None
        self.send_lock = threading.Lock()
        self.udp_addr = None
        self.last_udp = 0.0
        self.last_seq = -1
        self.pointer = None             # (x, y, flag) flag: 1 drawing, 2 laser
        self.pointer_time = 0.0
        self.is_ws = False              # browser connected over WebSocket (no UDP)

    def public(self):
        return {"id": self.id, "name": self.name, "color": self.color}

    def send(self, msg):
        data = encode(msg)
        with self.send_lock:
            self.sock.sendall(data)


class Room:
    def __init__(self, name, password, host):
        self.name = name
        self.salt = secrets.token_bytes(16)
        self.pw_hash = hash_password(password, self.salt)
        self.host_id = host.id
        self.users = {}                 # id -> User (insertion order = join order)
        self.items = {}                 # item id -> item dict (insertion order = z-order)
        self.background = "grid"
        self.empty_since = None
        self.last_pointer_activity = 0.0

    def check_password(self, password):
        return hmac.compare_digest(self.pw_hash, hash_password(password, self.salt))


def translate_item(item, dx, dy):
    k = item.get("k")
    if k == "stroke":
        pts = item["pts"]
        for i in range(0, len(pts) - 2, 3):
            pts[i] += dx
            pts[i + 1] += dy
    elif k == "shape":
        item["x1"] += dx; item["y1"] += dy
        item["x2"] += dx; item["y2"] += dy
    elif k in ("text", "note"):
        item["x"] += dx; item["y"] += dy


class CollabServer:
    def __init__(self, host, tcp_port, udp_port):
        self.host, self.tcp_port, self.udp_port = host, tcp_port, udp_port
        self.lock = threading.RLock()
        self.rooms = {}                 # lower-case room name -> Room
        self.users = {}                 # id -> User (only users inside a room)
        self.next_id = 1
        self.stats = {"tcp_in": 0, "tcp_out": 0, "udp_in": 0, "udp_out": 0}

    # ------------------------------------------------------------ helpers
    def send(self, user, msg):
        try:
            user.send(msg)
            self.stats["tcp_out"] += 1
        except OSError:
            pass

    def room_broadcast(self, room, msg, exclude=None):
        with self.lock:
            targets = [u for u in room.users.values() if u is not exclude]
        for u in targets:
            self.send(u, msg)

    def users_msg(self, room):
        return {"type": "users", "host_id": room.host_id,
                "users": [u.public() for u in room.users.values()]}

    # ------------------------------------------------------- create / join
    def enter_room(self, msg, sock, addr):
        """Handles the first message. Returns the User on success, else None."""
        t = msg.get("type")
        name = str(msg.get("name", "")).strip()[:24]
        room_name = str(msg.get("room", "")).strip()[:40]
        password = str(msg.get("password", ""))[:64]
        if t not in ("create", "join"):
            return None, "First message must be create or join"
        if not name or not room_name:
            return None, "Name and room name are required"
        if t == "create" and len(password) < 4:
            return None, "Password must be at least 4 characters"

        with self.lock:
            key = room_name.lower()
            room = self.rooms.get(key)
            user = User(self.next_id, name, sock, addr)
            if t == "create":
                if room:
                    return None, "A room with this name already exists. Join it or pick another name."
                room = Room(room_name, password, user)
                self.rooms[key] = room
            else:
                if not room:
                    return None, "Room not found. Check the room name."
                if len(room.users) >= MAX_USERS_PER_ROOM:
                    return None, "Room is full"
            self.next_id += 1

        if t == "join" and not room.check_password(password):   # slow hash outside lock
            time.sleep(0.5)                                      # slows down password guessing
            return None, "Wrong password"

        with self.lock:
            if not room.users:
                room.host_id = user.id   # first person back in an empty room becomes host
            room.users[user.id] = user
            room.empty_since = None
            user.room = room
            self.users[user.id] = user
            welcome = {"type": "welcome", "id": user.id, "token": user.token,
                       "color": user.color, "udp_port": self.udp_port,
                       "room": room.name, "host_id": room.host_id,
                       "background": room.background,
                       "items": list(room.items.values()),
                       "users": [u.public() for u in room.users.values()]}
        self.send(user, welcome)
        self.room_broadcast(room, self.users_msg(room), exclude=user)
        self.room_broadcast(room, {"type": "chat", "from": "", "text": f"{name} joined"}, exclude=user)
        print(f"[TCP] {name} (id={user.id}) {'created' if t == 'create' else 'joined'} "
              f"room '{room.name}' from {addr[0]}")
        return user, None

    # -------------------------------------------------- board operations
    def handle_board_msg(self, user, msg):
        room = user.room
        t = msg.get("type")

        if t == "add":
            item = msg.get("item")
            if not isinstance(item, dict) or item.get("k") not in ITEM_KINDS:
                return
            item["id"] = str(item.get("id", ""))[:40]
            item["uid"] = user.id
            if item["k"] == "stroke":
                pts = item.get("pts") or []
                item["pts"] = [float(v) for v in pts[:MAX_POINTS_PER_STROKE]]
            with self.lock:
                if len(room.items) >= MAX_ITEMS_PER_ROOM or item["id"] in room.items:
                    return
                room.items[item["id"]] = item
            out = {"type": "add", "item": item}
            if msg.get("live"):
                out["live"] = True          # stroke still being drawn: points will follow
            self.room_broadcast(room, out, exclude=user)

        elif t == "append":                 # more points for a live stroke
            iid = str(msg.get("id"))
            pts = [float(v) for v in (msg.get("pts") or [])]
            with self.lock:
                item = room.items.get(iid)
                if not item or item["uid"] != user.id or item["k"] != "stroke":
                    return
                if len(item["pts"]) + len(pts) > MAX_POINTS_PER_STROKE:
                    return
                item["pts"].extend(pts)
            self.room_broadcast(room, {"type": "append", "id": iid, "pts": pts}, exclude=user)

        elif t == "end":                    # live stroke finished
            self.room_broadcast(room, {"type": "end", "id": str(msg.get("id"))}, exclude=user)

        elif t == "remove":                 # eraser, delete, undo
            ids = [str(i) for i in (msg.get("ids") or [])][:5000]
            with self.lock:
                ids = [i for i in ids if room.items.pop(i, None) is not None]
            if ids:
                self.room_broadcast(room, {"type": "remove", "ids": ids}, exclude=user)

        elif t == "move":                   # lasso move
            ids = [str(i) for i in (msg.get("ids") or [])][:5000]
            dx, dy = float(msg.get("dx", 0)), float(msg.get("dy", 0))
            with self.lock:
                ids = [i for i in ids if i in room.items]
                for i in ids:
                    translate_item(room.items[i], dx, dy)
            if ids:
                self.room_broadcast(room, {"type": "move", "ids": ids, "dx": dx, "dy": dy},
                                    exclude=user)

        elif t == "clear":
            if user.id != room.host_id:
                self.send(user, {"type": "error", "msg": "Only the host can clear the board"})
                return
            with self.lock:
                room.items.clear()
            self.room_broadcast(room, {"type": "clear", "by": user.name}, exclude=user)

        elif t == "background":
            bg = msg.get("background")
            if bg in BACKGROUNDS:
                with self.lock:
                    room.background = bg
                self.room_broadcast(room, {"type": "background", "background": bg}, exclude=user)

        elif t == "chat":
            text = str(msg.get("text", "")).strip()[:500]
            if text:
                self.room_broadcast(room, {"type": "chat", "from": user.name,
                                           "uid": user.id, "text": text})

        elif t == "ping":
            self.send(user, {"type": "pong", "t": msg.get("t")})

    # ------------------------------------------------------------ TCP loop
    def handle_client(self, sock, addr):
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        user = None
        try:
            for msg in LineReader(sock).messages():
                self.stats["tcp_in"] += 1
                if user is None:
                    user, error = self.enter_room(msg, sock, addr)
                    if error:
                        sock.sendall(encode({"type": "error", "msg": error}))
                        return
                    continue
                self.handle_board_msg(user, msg)
        except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as e:
            print(f"[TCP] {addr[0]} error: {e}")
        finally:
            sock.close()
            if user:
                self.leave(user)

    def handle_ws(self, conn, addr):
        """A browser over WebSocket: same protocol as TCP clients, plus 'pointer' messages."""
        user = None
        try:
            for msg in conn.messages():
                self.stats["tcp_in"] += 1
                if not isinstance(msg, dict):
                    continue
                if user is None:
                    user, error = self.enter_room(msg, conn, addr)
                    if error:
                        conn.sendall(encode({"type": "error", "msg": error}))
                        return
                    user.is_ws = True
                    continue
                if msg.get("type") == "pointer":
                    with self.lock:
                        self.set_pointer(user, int(msg.get("seq", 0)), msg, time.time())
                    continue
                self.handle_board_msg(user, msg)
        except Exception as e:                       # noqa: BLE001 - one bad client must not kill the server
            if not isinstance(e, (OSError, StopIteration)):
                print(f"[WS] {addr[0]} error: {e!r}")
        finally:
            conn.close()
            if user:
                self.leave(user)

    def leave(self, user):
        room = user.room
        with self.lock:
            self.users.pop(user.id, None)
            room.users.pop(user.id, None)
            if room.host_id == user.id and room.users:
                room.host_id = next(iter(room.users))      # oldest member becomes host
            if not room.users:
                room.empty_since = time.time()
        print(f"[TCP] {user.name} left room '{room.name}'")
        if room.users:
            self.room_broadcast(room, self.users_msg(room))
            self.room_broadcast(room, {"type": "chat", "from": "", "text": f"{user.name} left"})

    def tcp_loop(self):
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((self.host, self.tcp_port))
        srv.listen()
        print(f"[TCP] listening on {self.host}:{self.tcp_port}")
        while True:
            sock, addr = srv.accept()
            threading.Thread(target=self.handle_client, args=(sock, addr), daemon=True).start()

    # ------------------------------------------------------------ UDP
    def udp_recv_loop(self):
        while True:
            try:
                data, addr = self.udp.recvfrom(2048)
                msg = json.loads(data.decode())
                uid, seq = int(msg["id"]), int(msg["seq"])
            except (OSError, ValueError, KeyError, TypeError):
                continue
            self.stats["udp_in"] += 1
            now = time.time()
            with self.lock:
                user = self.users.get(uid)
                if not user or not hmac.compare_digest(str(msg.get("token", "")), user.token):
                    continue
                user.udp_addr = addr                 # reply here (works through NAT)
                user.last_udp = now
                self.set_pointer(user, seq, msg, now)

    def set_pointer(self, user, seq, msg, now):
        """Store a pointer update (from UDP, or from a browser's WebSocket). Lock held."""
        if seq <= user.last_seq:
            return                                   # old or duplicate packet
        user.last_seq = seq
        try:
            flag = int(msg.get("f", 0))
            if flag in (1, 2) and "x" in msg and "y" in msg:
                user.pointer = (round(float(msg["x"]), 1), round(float(msg["y"]), 1), flag)
                user.pointer_time = now
                user.room.last_pointer_activity = now
            else:
                user.pointer = None
        except (TypeError, ValueError):
            user.pointer = None

    def udp_broadcast_loop(self):
        seq = 0
        while True:
            time.sleep(1 / CURSOR_RATE_HZ)
            now = time.time()
            seq += 1
            with self.lock:
                rooms = list(self.rooms.values())
            for room in rooms:
                # Only talk while someone is drawing/lasering (+0.5 s so clients see it stop).
                if now - room.last_pointer_activity > 0.5:
                    continue
                with self.lock:
                    alive = [u for u in room.users.values()
                             if u.is_ws or (u.udp_addr and now - u.last_udp < CURSOR_TIMEOUT_S)]
                    pointers = {str(u.id): list(u.pointer) for u in room.users.values()
                                if u.pointer and now - u.pointer_time < POINTER_ACTIVE_S}
                msg = {"type": "pointers", "seq": seq, "p": pointers}
                packet = json.dumps(msg).encode()
                for u in alive:
                    if u.is_ws:
                        self.send(u, msg)            # browsers can't receive UDP: relay over WebSocket
                        continue
                    try:
                        self.udp.sendto(packet, u.udp_addr)
                        self.stats["udp_out"] += 1
                    except OSError:
                        pass

    def housekeeping_loop(self):
        while True:
            time.sleep(15)
            now = time.time()
            with self.lock:
                for key, room in list(self.rooms.items()):
                    if room.empty_since and now - room.empty_since > EMPTY_ROOM_TTL_S:
                        del self.rooms[key]
                        print(f"[ROOM] '{room.name}' closed (empty)")
                n_rooms, n_users = len(self.rooms), len(self.users)
            s = self.stats
            print(f"[STATS] rooms={n_rooms} users={n_users} tcp in/out={s['tcp_in']}/{s['tcp_out']} "
                  f"udp in/out={s['udp_in']}/{s['udp_out']}")

    def start(self, http_port=0, web_root=None):
        if http_port:
            from web_gateway import WebGateway
            gw = WebGateway(self, self.host, http_port, web_root)
            threading.Thread(target=gw.serve_forever, daemon=True).start()
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.bind((self.host, self.udp_port))
        print(f"[UDP] listening on {self.host}:{self.udp_port}")
        for target in (self.udp_recv_loop, self.udp_broadcast_loop, self.housekeeping_loop):
            threading.Thread(target=target, daemon=True).start()
        self.tcp_loop()


if __name__ == "__main__":
    p = argparse.ArgumentParser(description="CollabBoard server")
    p.add_argument("--host", default="0.0.0.0")
    p.add_argument("--tcp", type=int, default=TCP_PORT)
    p.add_argument("--udp", type=int, default=UDP_PORT)
    p.add_argument("--http", type=int, default=int(os.environ.get("PORT", 8080)),
                   help="port for web browsers (HTTP + WebSocket); 0 = off. Cloud hosts set $PORT.")
    p.add_argument("--web-root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "web"))
    a = p.parse_args()
    try:
        CollabServer(a.host, a.tcp, a.udp).start(a.http, a.web_root)
    except KeyboardInterrupt:
        print("\nserver stopped")
