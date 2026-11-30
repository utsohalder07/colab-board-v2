# CollabBoard protocol

Ports: **TCP 5000** (reliable messages), **UDP 5001** (live pointers) and **8080** (web browsers: HTTP + WebSocket).

## TCP: newline-delimited JSON

TCP delivers a byte stream, not messages. A single `recv()` may hold half a message or three of them, so every message is one JSON object followed by `\n`. The receiver buffers bytes and splits on `\n` (`LineReader` in `server/protocol.py`, `LineSplitter` in the app).

### Entering a room (first message on a connection)
| Client → server | Server → client |
|---|---|
| `{"type":"create","name":"Minji","room":"Network Class","password":"1234"}` | `welcome` or `error` |
| `{"type":"join", ...same fields...}` | `welcome` or `error` |

`welcome` contains: `id`, `token` (secret for UDP), `color`, `udp_port`, `room`, `host_id`, `background`, `items` (the whole board) and `users`.

Errors: room already exists, room not found, wrong password (answered after a 0.5 s delay), room full, password shorter than 4 characters.

### Board messages (both directions; the server adds `uid` and forwards to the rest of the room)
| Message | Meaning |
|---|---|
| `{"type":"add","live":true,"item":{...}}` | A stroke has started; points will follow |
| `{"type":"append","id":"3-7","pts":[x,y,p, ...]}` | More points for a live stroke (batched every 40 ms) |
| `{"type":"end","id":"3-7"}` | Stroke finished |
| `{"type":"add","item":{...}}` | A finished item: shape, text, note, redo, duplicate |
| `{"type":"remove","ids":[...]}` | Erase, delete, undo |
| `{"type":"move","ids":[...],"dx":10,"dy":-4}` | Lasso move |
| `{"type":"clear"}` | Clear the board (host only) |
| `{"type":"background","background":"dots"}` | blank · grid · dots · lined · dark |
| `{"type":"chat","text":"hi"}` | Chat message |
| `{"type":"ping","t":...}` → `{"type":"pong","t":...}` | Round-trip time |

Server only: `users` (participant list + `host_id`), `error`.

### Item format (shared by server, app and web)
```json
{"id":"3-7","uid":3,"k":"stroke","tool":"fountain","c":4278190080,"w":4,"o":1,"pts":[10.5,20,0.8, 11,21.5,0.9]}
{"id":"3-8","uid":3,"k":"shape","shape":"arrow","c":4294198070,"w":3,"fill":false,"x1":0,"y1":0,"x2":80,"y2":40}
{"id":"3-9","uid":3,"k":"text","x":100,"y":50,"text":"TCP = reliable","c":4278190080,"size":24}
{"id":"3-10","uid":3,"k":"note","x":300,"y":80,"text":"UDP = fast","c":4294964637}
```
`pts` is a flat list of (x, y, pressure) triples, rounded to one decimal place to save bandwidth.

## UDP: one JSON object per datagram

Client → server, 20 per second while drawing or using the laser, otherwise a heartbeat once per second:
```json
{"id":3,"token":"9f2c...","seq":812,"f":2,"x":120.5,"y":45}
```
`f`: 0 = idle/heartbeat, 1 = drawing, 2 = laser.

Server → each member of the room, 20 per second while anyone is active:
```json
{"type":"pointers","seq":5531,"p":{"3":[120.5,45,2],"5":[300,210,1]}}
```

Rules:
- **Sequence numbers:** a packet whose `seq` is not newer than the last one seen is dropped. Old positions are worthless.
- **NAT:** the server learns each client's public UDP address from that client's own packets, so the heartbeat keeps the router mapping open.
- **Authentication:** packets without the right `token` (given over TCP) are ignored.
- **Timeouts:** a pointer is hidden after 0.3 s without an active packet; a client is considered gone from UDP after 5 s.
- **Smoothing:** clients glide each pointer toward its newest position, which hides jitter and lost packets.

## Why not everything over TCP?
TCP retransmits lost segments and delivers in order. For a pointer, that means a lost packet blocks every newer position behind it (head-of-line blocking). With UDP the next packet, 50 ms later, simply replaces the lost one.

## Why not everything over UDP?
A lost stroke or eraser action would leave participants with different boards forever. Making UDP reliable would mean re-implementing acknowledgements, retransmission and ordering, which is TCP.

## WebSocket (browsers), port 8080

`GET /` returns the web app. `GET /ws` with `Upgrade: websocket` switches the connection to WebSocket (RFC 6455). The server answers `101 Switching Protocols` with `Sec-WebSocket-Accept = base64(SHA1(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))`.

- Each text frame holds one JSON message of the TCP protocol above, so framing is done by WebSocket instead of `\n`.
- Browser frames are masked (required by the standard); server frames are not.
- Browsers cannot use UDP, so they send pointers as `{"type":"pointer","x":..,"y":..,"f":1,"seq":..}` over the WebSocket and receive the same `pointers` packets the UDP clients get. The server relays between UDP and WebSocket users in the same room.
- `GET /health` returns `ok` (used by cloud hosts).
