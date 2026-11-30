# Real-Time Collaborative Whiteboard (TCP + UDP)

Several people draw on the same board at the same time, on one Wi-Fi network or across countries.

| What | Protocol | Why |
|---|---|---|
| Login, board history for late joiners | TCP | Must arrive exactly once and in order |
| Drawing strokes, undo, clear | TCP | A lost stroke would make the boards different |
| Chat, user list, ping | TCP | Must not be lost |
| Live cursors (20 per second) | UDP | Speed matters most; a lost update is replaced 50 ms later |

## Files
- `server.py`: server (TCP port 5000 + UDP port 5001)
- `client.py`: whiteboard app (tkinter GUI)
- `netclient.py`: client networking (TCP + UDP threads)
- `protocol.py`: message format, shared by both
- `test_headless.py`: automated test, no GUI needed

Requires only Python 3.8+. No extra packages are needed (tkinter is included with Python on Windows and macOS; on Linux, run `sudo apt install python3-tk`).

## Run on one computer
```
python server.py
python client.py --host 127.0.0.1 --name Minji
python client.py --host 127.0.0.1 --name Rahim
```

## Run on the same Wi-Fi
Start `server.py` on one laptop and find its IP (`ipconfig` on Windows, `ifconfig` on Mac). Others run:
```
python client.py --host 192.168.0.15 --name Rahim
```
Allow Python through the firewall if it asks.

## Run across countries (e.g. Korea + Bangladesh)
- **Option A, Tailscale:** everyone installs Tailscale and joins the same network. Clients connect with `--host 100.x.x.x` (the server laptop's Tailscale IP).
- **Option B, cloud server:** run `server.py` on a VPS (a Singapore region is closest to both countries), open TCP 5000 and UDP 5001 in its firewall, and connect to its public IP.

## Demo script
1. Two users draw. Strokes show up for both, and cursors move live.
2. Close one client and reopen it. The whole board comes back (TCP history).
3. Move the **Simulated UDP loss** slider to 50%. The cursors get choppy and "UDP dropped" climbs, but every stroke still arrives perfectly. **This is TCP vs UDP.**
4. Point to the stats panel: TCP and UDP packet counts, plus ping.

## How it works
- **TCP framing:** TCP is a byte stream, so every message is JSON followed by `\n`, and the receiver splits on newlines.
- **UDP sequence numbers:** each cursor packet has a `seq` number. Older or out-of-order packets are ignored.
- **UDP through NAT:** the client keeps sending cursor packets (a heartbeat). The server replies to the address those packets came from, so it works behind home routers.
- **Security:** UDP packets must include a secret token that the client received over TCP at login, so nobody can fake another user's cursor.
- **Cursor smoothing:** remote cursors glide toward their newest position, which hides lag and lost packets.
- **Disconnects:** closing the app sends a TCP FIN, and the server removes the user immediately. A cursor with no UDP packets for 5 seconds is hidden.

## Built with agentic AI
Developed with Claude (Anthropic) as an AI development partner, which helped design the protocol split, write the code and create automated tests.
