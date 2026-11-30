# CollabBoard

**A real-time collaborative whiteboard that you host on your own PC.** One person starts the server, creates a room with a name and password, and everyone else joins from any phone, tablet or laptop browser to draw together live.

Built for **Assignment No. 4 (Build something with Agentic AI)**. The backend uses **TCP and UDP sockets**, and the app shows clearly why real applications need both.

Repository: [https://github.com/utsohalder07/collab-board](https://github.com/utsohalder07/collab-board)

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

```text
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
2. Everyone opens `[http://192.168.0.15:8080](http://192.168.0.15:8080)` in any browser (Chrome, Safari, Edge, Firefox, on phone or laptop).
3. They tap **Join room** and type the same room name and password.

### People somewhere else (another city or country)

Your router blocks connections from outside, so use a free tunnel:

1. Create a free account at [ngrok.com](https://ngrok.com) and install ngrok (their site shows a one-time setup command).
2. While the server is running, open a **second** terminal and run:
   ```bash
   ngrok http 8080
   ```
3. ngrok prints a public link such as `[https://abcd-1234.ngrok-free.app](https://abcd-1234.ngrok-free.app)`. Send that link together with the room name and password.

| Who is joining | Address they open |
|---|---|
| You, on the host PC | `http://localhost:8080` |
| Same Wi-Fi | `http://<your PC's IP>:8080` |
| Anywhere on the internet | the `[https://...ngrok-free.app](https://...ngrok-free.app)` link |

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

The same idea is used for shapes, text, sticky notes, erasing,