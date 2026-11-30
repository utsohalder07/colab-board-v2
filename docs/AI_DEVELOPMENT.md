# How agentic AI was used

This project was developed with **Claude** (Anthropic) working as an agentic development partner: it planned, wrote code, ran it, read the results and fixed its own mistakes, instead of only answering questions.

## Timeline

| Step | What the AI did | What I did |
|---|---|---|
| 1. Understand the brief | Read the assignment screenshots and summarised the requirements (TCP/UDP backend, real application, agentic AI) | Shared the assignment |
| 2. Choose an idea | Suggested 15+ project ideas; explained the multiplayer-game and whiteboard designs in terms of TCP vs UDP | Picked the collaborative whiteboard |
| 3. Prototype | Built the desktop prototype (`prototype/`) and an automated test, then ran it | Reviewed how it works |
| 4. Mobile app + rooms | Asked for iOS/Android, Zoom-style rooms with passwords and iPad-like pencils. The AI redesigned the protocol, rewrote the server with rooms, PBKDF2 passwords, host role and per-room UDP, then wrote the Flutter app | Gave requirements |
| 5. Test, find, fix | Wrote `test_server.py` (15 checks). The first run **failed**: the test client never sent a UDP heartbeat, so the server had no address to send pointers to. The AI explained the NAT/heartbeat reason and fixed it | |
| 6. Instant demo | Built the web edition so it runs with no install, then tested it with three simulated users in a headless browser. A test showed two tabs sharing one user ID (so they appeared as one person). The AI changed IDs to per-tab and re-ran the tests | Asked for something that works "right now" |
| 7. Any browser | Asked for a version that works without Claude. The AI explained that browsers can't open raw TCP/UDP sockets, then wrote a WebSocket gateway from scratch into the server (HTTP upgrade, frame parsing) and a relay between UDP app users and WebSocket browser users. It tested it end to end with a real server, two browsers and a raw TCP/UDP client in one room | Asked for it to work for everyone |
| 8. Packaging | Assembled this repository, README, protocol spec and CI | Pushed to GitHub |

## Examples of agentic behaviour
- **Running its own tests and reacting to failures** (steps 5 and 6) instead of assuming the code worked.
- **Checking the environment first**, e.g. finding that tkinter and Flutter were not installed in its sandbox, and testing the networking part separately.
- **Explaining trade-offs**, e.g. why TCP tunnels like ngrok break the UDP part, and why the web edition cannot use raw sockets.

## What I made sure I understand
- Why TCP needs message framing (`\n`-delimited JSON) and UDP does not.
- Why pointers use UDP with sequence numbers, and what head-of-line blocking is.
- How the UDP heartbeat lets the server reach clients behind NAT.
- How a stroke is streamed live (`add` → `append` → `end`) and replayed to late joiners.
