"""Automated test: starts the server and two fake clients (no GUI needed).

Run: python test_headless.py
"""

import queue
import subprocess
import sys
import time

from netclient import NetClient


def wait_for(client, mtype, timeout=3):
    end = time.time() + timeout
    while time.time() < end:
        try:
            m = client.events.get(timeout=0.1)
        except queue.Empty:
            continue
        if m.get("type") == mtype:
            return m
    raise AssertionError(f"did not receive {mtype}")


server = subprocess.Popen([sys.executable, "server.py", "--host", "127.0.0.1",
                           "--tcp", "5600", "--udp", "5601"])
time.sleep(0.8)
try:
    a = NetClient("127.0.0.1", "Minji", 5600)
    a.send({"type": "line", "sid": "1-1", "x1": 0, "y1": 0, "x2": 10, "y2": 10,
            "color": "#ff0000", "width": 3})
    time.sleep(0.2)

    b = NetClient("127.0.0.1", "Rahim", 5600)
    assert len(b.welcome["history"]) == 1, "late joiner should receive board history"
    print("OK  late joiner received board history over TCP")

    b.send({"type": "line", "sid": "2-1", "x1": 5, "y1": 5, "x2": 50, "y2": 50,
            "color": "#0000ff", "width": 4})
    m = wait_for(a, "line")
    assert m["sid"] == "2-1"
    print("OK  stroke delivered A <- B over TCP")

    b.send({"type": "undo", "sid": "2-1"})
    assert wait_for(a, "undo")["sid"] == "2-1"
    print("OK  undo delivered")

    a.send({"type": "chat", "text": "hello from Korea"})
    m = wait_for(b, "chat")
    while m["from"] == "server":
        m = wait_for(b, "chat")
    assert m["text"] == "hello from Korea"
    print("OK  chat delivered")

    a.cursor = (123, 456)
    end = time.time() + 3
    got = None
    while time.time() < end and not got:
        m = wait_for(b, "cursors")
        got = m["c"].get(str(a.id))
    assert got == [123, 456], got
    print("OK  live cursor delivered A -> B over UDP")

    # packet loss: UDP drops, TCP still perfect
    a.loss = b.loss = 0.5
    time.sleep(2)
    for i in range(50):
        a.send({"type": "line", "sid": f"1-{i+2}", "x1": i, "y1": i, "x2": i + 1, "y2": i + 1,
                "color": "#000", "width": 2})
    received = 0
    while received < 50:
        if wait_for(b, "line"):
            received += 1
    print(f"OK  with 50% UDP loss: {b.stats['udp_dropped']} UDP packets dropped, "
          f"but all 50/50 TCP strokes arrived")
    print(f"    ping {b.stats['rtt_ms']} ms")

    b.close()
    users = wait_for(a, "users")["users"]
    assert [u["name"] for u in users] == ["Minji"]
    print("OK  disconnect detected (TCP FIN), user list updated")
    a.close()
    print("\nALL TESTS PASSED")
finally:
    server.terminate()
