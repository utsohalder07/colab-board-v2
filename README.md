# CollabBoard

**A real-time collaborative whiteboard that you host on your own PC.** One person starts the server, creates a room with a name and password, and everyone else joins from any phone, tablet or laptop browser to draw together live.

Built for **Assignment No. 4 (Build something with Agentic AI)**. The backend uses **TCP and UDP sockets**, and the app shows clearly why real applications need both.

Repository: https://github.com/utsohalder07/collab-board

| Drawing live, with the other person's name tag | Shapes, text, sticky notes and the laser pointer | Network panel: TCP vs UDP |
|---|---|---|
| ![live stroke](docs/screenshots/live-stroke.png) | ![board](docs/screenshots/board.png) | ![network](docs/screenshots/network-panel.png) |

---

## Contents
1. [Quick start: host it on your PC](#1-quick-start-host-it-on-your-pc)
2. [How others join](#2-how-others-join)
3. [The big picture](#3-the-big-picture)
4. [The flow, step by step](#4-the-flow-step-by-step)
5. [Why TCP for some things and UDP for others](#5-why-tcp-for-some-things-and-udp-for-others)
6. [Features](#6-features)
7. [Project structure](#7-project-structure)
8. [Mobile app (optional)](#8-mobile-app-optional)
9. [Demo script](#9-demo-script)
10. [Testing](#10-testing)
11. [How agentic AI was used](#11-how-agentic-ai-was-used)
12. [Troubleshooting](#12-troubleshooting)
13. [Limitations and next steps](#13-limitations-and-next-steps)

---

## 1. Quick start: host it on your PC

You only need **Python 3.8 or newer**. No other packages are required.

```bash
git clone https://github.com/utsohalder07/collab-board-v2.git
cd collab-board
python server/server.py
```

> On Mac or Linux, use `python3`. On Windows, `py` also works. If Windows asks about the firewall, allow Python on **Private networks**.

You should see:
```
[WEB] browsers: open http://<this computer's IP>:8080  (WebSocket at /ws)
[UDP] listening on 0.0.0.0:5001
[TCP] listening on 0.0.0.0:5000
```

Keep this window open. **Your PC is now the host.** Closing the window stops the server.

Open **http://localhost:8080** in your browser, tap **Create room**, and choose a room name and a password.

## 2. How others join

### People on the same Wi-Fi (classroom, home, office)
1. Find your PC's local IP address:
   - Windows: run `ipconfig` and look for **IPv4 Address** (for example `192.168.0.15`)
   - Mac: run `ipconfig getifaddr en0`
2. Everyone opens `http://192.168.0.15:8080` in any browser (Chrome, Safari, Edge, Firefox, on phone or laptop).
3. They tap **Join room** and type the same room name and password.

### People somewhere else (another city or country)
Your router blocks connections from outside, so use a free tunnel:
1. Create a free account at [ngrok.com](https://ngrok.com) and install ngrok (their site shows a one-time setup command).
2. While the server is running, open a **second** terminal and run:
   ```bash
   ngrok http 8080
   ```
3. ngrok prints a public link such as `https://abcd-1234.ngrok-free.app`. Send that link together with the room name and password.

| Who is joining | Address they open |
|---|---|
| You, on the host PC | `http://localhost:8080` |
| Same Wi-Fi | `http://<your PC's IP>:8080` |
| Anywhere on the internet | the `https://...ngrok-free.app` link |

## 3. The big picture

Your PC runs **one Python program** (`server/server.py`) that listens on three ports at the same time:

| Port | Protocol | Who uses it |
|---|---|---|
| **8080** | HTTP, then **WebSocket** (runs on TCP) | Web browsers |
| **5000** | **TCP** | The mobile app and the desktop prototype |
| **5001** | **UDP** | The mobile app and the desktop prototype (live pointers) |

```mermaid
flowchart LR
    subgraph HOST["Your PC (the host)"]
        GW["Web gateway<br/>port 8080<br/>sends the page, then WebSocket"]
        TCP["TCP server<br/>port 5000"]
        UDP["UDP server<br/>port 5001"]
        ROOMS[("Rooms in memory<br/>name, password hash,<br/>people, everything drawn")]
        GW <--> ROOMS
        TCP <--> ROOMS
        UDP <--> ROOMS
    end

    B1["Browser on a laptop"] <-->|"WebSocket (TCP)"| GW
    B2["Browser on a phone"] <-->|"WebSocket (TCP)"| GW
    APP["Mobile app<br/>(iOS / Android)"] <-->|"TCP: login, strokes, chat"| TCP
    APP <-->|"UDP: live pointer, laser"| UDP
```

Everyone in the same room shares one board, no matter how they connected. The server keeps the "official" copy of every room in memory and forwards each change to everyone else in that room.

> **Why browsers use WebSocket:** browsers are not allowed to open raw TCP or UDP sockets. A WebSocket starts as a normal HTTP request and then keeps that TCP connection open for messages in both directions. The server's gateway (`server/web_gateway.py`) implements this from scratch with Python's standard library.

## 4. The flow, step by step

### 4.1 Creating and joining a room

```mermaid
sequenceDiagram
    participant A as Minji (browser)
    participant S as Server (your PC)
    participant B as Rahim (browser)

    A->>S: open http://PC-IP:8080
    S-->>A: the web app (index.html)
    A->>S: WebSocket: create room "Network Class", password 1234
    Note over S: stores a salted hash of the password,<br/>never the password itself
    S-->>A: welcome (your id, empty board, people)

    B->>S: WebSocket: join "Network Class", password 9999
    S-->>B: error: Wrong password
    B->>S: WebSocket: join "Network Class", password 1234
    S-->>B: welcome (the WHOLE board so far, people)
    S-->>A: people list updated, "Rahim joined"
```

- The first person in a room is the **host**. Only the host can clear the board. If the host leaves, the next person becomes host automatically.
- Someone who joins late receives everything drawn so far in the `welcome` message.

### 4.2 Drawing a stroke (reliable, so it uses TCP)

```mermaid
sequenceDiagram
    participant A as Minji
    participant S as Server
    participant B as Rahim

    Note over A: pen touches the board
    A->>S: add (live stroke, first point)
    S->>B: add (live stroke)
    Note over B: starts drawing Minji's line
    loop every 40 ms while drawing
        A->>S: append (new points)
        S->>B: append (new points)
    end
    Note over A: pen lifts
    A->>S: end
    S->>B: end
    Note over S: stroke is now saved in the room
```

Rahim watches the line appear **while** Minji is drawing it. Because every message travels over TCP, no point is ever lost or out of order, so both boards always end up identical.

The same idea is used for shapes, text, sticky notes, erasing, moving, undo and chat: one message to the server, and the server forwards it to everyone else in the room.

### 4.3 Live pointer and laser (fast, so it uses UDP)

```mermaid
sequenceDiagram
    participant P as Phone app
    participant S as Server
    participant W as Browser

    loop 20 times per second while drawing or using the laser
        P-)S: UDP: my position (x, y), seq = 812
        S-)P: UDP: everyone's positions
        S-)W: same positions, relayed over WebSocket
    end
    Note over W: a lost or late packet is skipped,<br/>the next one arrives 50 ms later
```

- Every pointer packet has a **sequence number** (`seq`). If an old packet arrives after a newer one, it is ignored: only the newest position matters.
- App users send pointers over real **UDP**. Browsers cannot use UDP, so the server **relays** pointers between the UDP users and the WebSocket users.
- The app also sends a small UDP **heartbeat** once per second, so the server knows where to send packets even when the phone is behind a home router (NAT).

### 4.4 Leaving
- Closing the page or the app closes the connection, and the server removes that person at once and tells the others.
- An empty room is kept for 10 minutes, so people can rejoin, and is then deleted.

## 5. Why TCP for some things and UDP for others

| Data | Protocol | Reason |
|---|---|---|
| Create or join a room (name and password) | TCP | Must arrive exactly once. It decides whether you get in. |
| The whole board for late joiners | TCP | Everyone must see the same picture. |
| Strokes, shapes, text, notes | TCP | A lost or reordered stroke would make the boards different forever. |
| Erase, move, undo, clear, background | TCP | Edits must be applied in the same order on every screen. |
| Chat, people list, host changes | TCP | Must not be lost. |
| Live pointer and laser (20 per second) | UDP | Only the newest position matters. Re-sending an old position (what TCP would do) only adds lag. |

**Try it yourself:** open **More (three dots) > Network** and set **Simulated packet loss** to 50%. Other people's pointers and laser start to stutter, but every stroke still arrives perfectly. That is the difference between UDP and TCP, live on screen.

## 6. Features

**Rooms (like Zoom):** create or join with a room name and password, host role that passes on automatically, people list, chat, separate rooms that cannot see each other, late joiners get the full board.

**Drawing tools (iPad style floating toolbar):**
- Pen, pencil (with graphite texture), fountain pen (line width follows pressure or speed), marker, highlighter (see-through)
- Pixel eraser, object eraser (removes whole strokes), lasso to select and then move, duplicate or delete
- Line, arrow, rectangle, circle (optional fill), text, sticky notes
- Laser pointer that fades after a moment
- 24 color grid, custom color picker, recent colors, size and opacity for each tool with a live preview (tap a selected tool again)

**Apple Pencil and stylus:** pressure sensitivity, palm rejection (once a pencil is detected, fingers only pan and zoom), stylus eraser button.

**Board:** endless canvas, pinch to zoom and pan, undo and redo, backgrounds (blank, grid, dots, lined paper, chalkboard), host-only "clear board".

**Network panel:** live counters for TCP and UDP traffic, ping time, lost packets, and the packet loss simulator.

## 7. Project structure

```
collab-board/
├── server/
│   ├── server.py          main server: rooms, passwords, TCP + UDP, relay
│   ├── web_gateway.py     HTTP + WebSocket for browsers (standard library only)
│   ├── protocol.py        ports and message framing
│   └── test_server.py     automated end-to-end test
├── web/
│   ├── index.html         the whole web app (one file)
│   └── test/              browser tests
├── app/                   Flutter mobile app (iOS, iPadOS, Android)
│   └── lib/
│       ├── net/board_connection.dart    raw TCP + UDP sockets
│       ├── board/                       board state and drawing
│       ├── screens/                     join screen and board screen
│       └── widgets/                     toolbar, colors, side panel
├── prototype/desktop-whiteboard/   first version (Python desktop app)
├── docs/
│   ├── PROTOCOL.md        every message format
│   ├── AI_DEVELOPMENT.md  how agentic AI was used
│   └── screenshots/
└── render.yaml            optional free cloud hosting
```

Message formats are documented in [docs/PROTOCOL.md](docs/PROTOCOL.md).

## 8. Mobile app (optional)

The browser version is all you need. The Flutter app is a native alternative that talks to the server with **raw TCP and UDP sockets** (`app/lib/net/board_connection.dart`).

Requires [Flutter](https://docs.flutter.dev/get-started/install) 3.22 or newer:
```bash
cd app
flutter create --platforms=android,ios --org com.collabboard .
python configure_platforms.py
flutter run
```
In the app, type your PC's IP as the server address (use `10.0.2.2` from the Android emulator). iPhone and iPad builds need a Mac with Xcode.

## 9. Demo script

About 3 minutes:
1. **Minji** hosts: runs the server and creates the room "Network Class" with password `1234`.
2. **Rahim** opens the link on his phone and tries a wrong password (rejected), then joins with the right one.
3. Both draw at the same time. Each sees the other's line appear while it is being drawn (TCP).
4. Rahim uses the **laser pointer**. Minji sees a fading red trail (UDP).
5. Open **Network**, set packet loss to **50%**. The laser stutters, but strokes stay perfect.
6. A third person joins late and instantly receives the whole board.
7. Minji (host) leaves. The host role passes to Rahim automatically.

## 10. Testing

| Test | What it checks |
|---|---|
| `python server/test_server.py` | Create and join, duplicate room names, wrong password, unknown room, live stroke streaming, late joiner, move and erase, host-only clear, chat, UDP laser delivery, **rooms are isolated**, **50% UDP loss while TCP still delivers 100%**, host hand-over |
| `python web/test/test_standalone.py` | The real server with **two browsers and a raw TCP + UDP client in one room**: login, wrong password, browser stroke reaches the app, app shape and **UDP laser reach the browser**, chat, late joiner, host rights |
| `python prototype/desktop-whiteboard/test_headless.py` | The first prototype |

The browser tests need `pip install playwright` and `playwright install chromium`. The server tests also run automatically on every push with GitHub Actions.

## 11. How agentic AI was used

The project was built with **Claude (Anthropic)** as an agentic development partner. It suggested project ideas, designed the TCP and UDP split, wrote the server, the clients and the tests, ran the tests, and fixed the bugs they exposed (for example, a missing UDP heartbeat that stopped pointers from arriving). The full timeline is in [docs/AI_DEVELOPMENT.md](docs/AI_DEVELOPMENT.md).

## 12. Troubleshooting

| Problem | Fix |
|---|---|
| `python` is not recognized | Install Python from python.org and tick **Add Python to PATH**, or use `py` |
| `Address already in use` | Another program uses the port. Run `python server/server.py --http 8081` and open port 8081 |
| A phone cannot open the link | Make sure it is on the **same Wi-Fi** (not mobile data) and that Python is allowed through the firewall |
| Friends far away cannot connect | Use `ngrok http 8080` and send them the https link |
| Board disappeared | The board lives in the server's memory. Restarting the server clears all rooms |

## 13. Limitations and next steps

- The board is kept in memory only. Saving rooms to a database (for example SQLite) would let them survive a restart.
- Passwords are hashed on the server, but the connection itself is not encrypted on a local network. Adding TLS (HTTPS and WSS) would protect it. The ngrok link already uses HTTPS.
- Ideas: export the board as an image or PDF, insert pictures, shape recognition.

## License

MIT. See [LICENSE](LICENSE).
#   c o l a b - b o a r d - v 2  
 