"""Shared protocol helpers for the collaborative whiteboard.

TCP  (reliable, ordered)  -> login, drawing, undo, clear, chat, user list
UDP  (fast, may be lost)  -> live cursor positions

TCP messages are JSON objects, one per line ("newline-delimited JSON").
TCP is a *byte stream* with no message boundaries, so we add our own:
every message ends with "\n" and the receiver splits on it.

UDP messages are one JSON object per datagram. UDP keeps message
boundaries, but packets may be lost, duplicated or arrive out of order,
so every cursor packet carries a sequence number ("seq").
"""

import json

TCP_PORT = 5000
UDP_PORT = 5001
CURSOR_RATE_HZ = 20          # how often cursors are sent / broadcast
CURSOR_TIMEOUT_S = 5.0       # hide a cursor if no UDP packet for this long
MAX_LINE_BYTES = 1_000_000   # protect the server from giant messages


def encode(msg: dict) -> bytes:
    return (json.dumps(msg, separators=(",", ":")) + "\n").encode("utf-8")


class LineReader:
    """Turns a TCP byte stream into complete JSON messages."""

    def __init__(self, sock):
        self.sock = sock
        self.buf = b""

    def messages(self):
        """Yield messages until the connection closes."""
        while True:
            chunk = self.sock.recv(65536)
            if not chunk:                      # peer closed (FIN received)
                return
            self.buf += chunk
            if len(self.buf) > MAX_LINE_BYTES:
                raise ValueError("message too large")
            while b"\n" in self.buf:
                line, self.buf = self.buf.split(b"\n", 1)
                if line.strip():
                    yield json.loads(line.decode("utf-8"))
