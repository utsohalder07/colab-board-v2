"""HTTP + WebSocket gateway: lets any web browser join CollabBoard rooms.

Browsers are not allowed to open raw TCP or UDP sockets. They can open a
WebSocket, which is a message protocol that runs on top of one TCP connection
and starts with an ordinary HTTP request ("Upgrade: websocket").

This module, written with only the Python standard library, does two things on
one port (default 8080):

  GET /     -> sends the web app (web/index.html)
  GET /ws   -> upgrades to a WebSocket; each frame carries one JSON message of
              the SAME protocol the TCP clients use, so browser users and
              phone/desktop users share the same rooms.

Browser users' live pointers also travel over the WebSocket (TCP), because
browsers cannot send UDP; the server relays pointers between the UDP world
(apps) and the WebSocket world (browsers).
"""

import base64
import hashlib
import json
import os
import socket
import struct
import threading

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"   # fixed by RFC 6455
MAX_FRAME = 2 * 1024 * 1024


class WsClosed(Exception):
    pass


class WsConn:
    """One WebSocket connection. Looks like a socket to the server: sendall()."""

    def __init__(self, sock):
        self.sock = sock
        self.lock = threading.Lock()
        self.closed = False

    def _recv_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise WsClosed()
            buf += chunk
        return buf

    def _send_frame(self, opcode, payload):
        header = bytes([0x80 | opcode])                 # FIN + opcode; server frames are unmasked
        n = len(payload)
        if n < 126:
            header += bytes([n])
        elif n < 65536:
            header += bytes([126]) + struct.pack("!H", n)
        else:
            header += bytes([127]) + struct.pack("!Q", n)
        with self.lock:
            self.sock.sendall(header + payload)

    def sendall(self, data: bytes):
        """Called by the server with one newline-terminated JSON message."""
        self._send_frame(0x1, data.rstrip(b"\n"))

    def messages(self):
        """Yield each incoming JSON message (one per text frame)."""
        parts, first_op = [], None
        while True:
            b1, b2 = self._recv_exact(2)
            fin, opcode = b1 & 0x80, b1 & 0x0F
            masked, n = b2 & 0x80, b2 & 0x7F
            if n == 126:
                n = struct.unpack("!H", self._recv_exact(2))[0]
            elif n == 127:
                n = struct.unpack("!Q", self._recv_exact(8))[0]
            if n > MAX_FRAME or not masked:              # browsers must mask their frames
                raise WsClosed()
            mask = self._recv_exact(4)
            data = bytearray(self._recv_exact(n))
            for i in range(n):
                data[i] ^= mask[i % 4]

            if opcode == 0x8:                            # close
                try:
                    self._send_frame(0x8, bytes(data[:2]))
                except OSError:
                    pass
                return
            if opcode == 0x9:                            # ping -> pong
                self._send_frame(0xA, bytes(data))
                continue
            if opcode == 0xA:                            # pong
                continue
            if opcode in (0x1, 0x2):
                parts, first_op = [bytes(data)], opcode
            elif opcode == 0x0 and first_op is not None:  # continuation
                parts.append(bytes(data))
            if fin and parts:
                raw = b"".join(parts)
                parts, first_op = [], None
                if len(raw) > MAX_FRAME:
                    raise WsClosed()
                yield json.loads(raw.decode("utf-8"))

    def close(self):
        if self.closed:
            return
        self.closed = True
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.sock.close()


def _http_response(sock, status, body=b"", ctype="text/plain; charset=utf-8"):
    head = (f"HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {len(body)}\r\n"
            "Cache-Control: no-cache\r\nConnection: close\r\n\r\n").encode()
    sock.sendall(head + body)


def _read_request(sock):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            return None, None, {}
        data += chunk
        if len(data) > 16384:
            return None, None, {}
    head = data.split(b"\r\n\r\n", 1)[0].decode("latin-1").split("\r\n")
    parts = head[0].split(" ")
    if len(parts) < 2:
        return None, None, {}
    headers = {}
    for line in head[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    return parts[0], parts[1].split("?", 1)[0], headers


class WebGateway:
    def __init__(self, server, host, port, web_root):
        self.server, self.host, self.port, self.web_root = server, host, port, web_root

    def handle(self, sock, addr):
        try:
            method, path, headers = _read_request(sock)
            if method not in ("GET", "HEAD"):
                _http_response(sock, "400 Bad Request", b"bad request")
                sock.close()
                return
            if path == "/ws" and headers.get("upgrade", "").lower() == "websocket":
                key = headers.get("sec-websocket-key", "")
                accept = base64.b64encode(hashlib.sha1((key + WS_GUID).encode()).digest()).decode()
                sock.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                              f"Connection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n").encode())
                # Behind a proxy (cloud hosting) the real client address is in X-Forwarded-For.
                ip = headers.get("x-forwarded-for", addr[0]).split(",")[0].strip()
                self.server.handle_ws(WsConn(sock), (ip, addr[1]))
                return
            if path in ("/", "/index.html"):
                with open(os.path.join(self.web_root, "index.html"), "rb") as f:
                    body = f.read()
                _http_response(sock, "200 OK", b"" if method == "HEAD" else body, "text/html; charset=utf-8")
            elif path == "/health":
                _http_response(sock, "200 OK", b"ok")
            else:
                _http_response(sock, "404 Not Found", b"not found")
            sock.close()
        except (OSError, ValueError):
            try:
                sock.close()
            except OSError:
                pass

    def serve_forever(self):
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((self.host, self.port))
        srv.listen()
        print(f"[WEB] browsers: open http://<this computer's IP>:{self.port}  (WebSocket at /ws)")
        while True:
            sock, addr = srv.accept()
            threading.Thread(target=self.handle, args=(sock, addr), daemon=True).start()
