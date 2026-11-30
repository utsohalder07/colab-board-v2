"""Collaborative whiteboard client (GUI).

Run:  python client.py --host 127.0.0.1 --name Minji
"""

import argparse
import queue
import tkinter as tk
from tkinter import colorchooser, messagebox, simpledialog

from netclient import NetClient
from protocol import TCP_PORT

PALETTE = ["#000000", "#e6194b", "#3cb44b", "#4363d8", "#f58231", "#911eb4", "#ffffff"]
W, H = 900, 600


class WhiteboardApp:
    def __init__(self, root, net: NetClient):
        self.root, self.net = root, net
        self.color = "#000000"
        self.width = 3
        self.stroke_n = 0
        self.current_sid = None
        self.last_xy = None
        self.my_strokes = []            # stack of my stroke ids, for undo
        self.users = {}                 # id -> {"name", "color"}
        self.cursors = {}               # id -> {"dot", "label", "pos", "target"}

        root.title(f"Whiteboard - {net.welcome['users'][-1]['name']} @ {net.host}")
        self.build_ui()

        for u in net.welcome["users"]:
            self.users[u["id"]] = u
        self.refresh_users()
        for line in net.welcome["history"]:     # catch up with the existing board
            self.draw_line(line)

        self.root.after(30, self.tick)
        self.root.after(500, self.update_stats)
        root.protocol("WM_DELETE_WINDOW", self.on_close)

    # ------------------------------------------------------------------ UI
    def build_ui(self):
        bar = tk.Frame(self.root, pady=4)
        bar.pack(side=tk.TOP, fill=tk.X)
        for c in PALETTE:
            tk.Button(bar, bg=c, width=2, relief=tk.RAISED,
                      command=lambda c=c: self.set_color(c)).pack(side=tk.LEFT, padx=1)
        tk.Button(bar, text="More...", command=self.pick_color).pack(side=tk.LEFT, padx=4)
        self.swatch = tk.Label(bar, bg=self.color, width=3)
        self.swatch.pack(side=tk.LEFT, padx=4)

        tk.Label(bar, text="Size").pack(side=tk.LEFT, padx=(10, 0))
        self.size = tk.Scale(bar, from_=1, to=30, orient=tk.HORIZONTAL, length=100,
                             command=lambda v: setattr(self, "width", int(v)))
        self.size.set(self.width)
        self.size.pack(side=tk.LEFT)

        tk.Button(bar, text="Undo (Ctrl+Z)", command=self.undo).pack(side=tk.LEFT, padx=4)
        tk.Button(bar, text="Clear all", command=self.clear).pack(side=tk.LEFT, padx=4)

        tk.Label(bar, text="Simulated UDP loss %").pack(side=tk.LEFT, padx=(16, 0))
        self.loss = tk.Scale(bar, from_=0, to=90, orient=tk.HORIZONTAL, length=120,
                             command=lambda v: setattr(self.net, "loss", int(v) / 100))
        self.loss.pack(side=tk.LEFT)

        body = tk.Frame(self.root)
        body.pack(fill=tk.BOTH, expand=True)

        self.canvas = tk.Canvas(body, width=W, height=H, bg="white", cursor="pencil")
        self.canvas.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        self.canvas.bind("<ButtonPress-1>", self.on_press)
        self.canvas.bind("<B1-Motion>", self.on_drag)
        self.canvas.bind("<ButtonRelease-1>", self.on_release)
        self.canvas.bind("<Motion>", self.on_move)
        self.root.bind("<Control-z>", lambda e: self.undo())
        self.root.bind("<Command-z>", lambda e: self.undo())

        side = tk.Frame(body, width=240, padx=6)
        side.pack(side=tk.RIGHT, fill=tk.Y)
        side.pack_propagate(False)

        tk.Label(side, text="Online", font=("Arial", 11, "bold")).pack(anchor="w")
        self.user_box = tk.Frame(side)
        self.user_box.pack(anchor="w", fill=tk.X)

        tk.Label(side, text="Network stats", font=("Arial", 11, "bold")).pack(anchor="w", pady=(10, 0))
        self.stats_lbl = tk.Label(side, justify=tk.LEFT, font=("Courier", 9), anchor="w")
        self.stats_lbl.pack(anchor="w", fill=tk.X)

        tk.Label(side, text="Chat (TCP)", font=("Arial", 11, "bold")).pack(anchor="w", pady=(10, 0))
        self.chat_log = tk.Text(side, height=12, width=30, state=tk.DISABLED, wrap=tk.WORD)
        self.chat_log.pack(fill=tk.BOTH, expand=True)
        self.chat_in = tk.Entry(side)
        self.chat_in.pack(fill=tk.X, pady=4)
        self.chat_in.bind("<Return>", self.send_chat)

    def set_color(self, c):
        self.color = c
        self.swatch.config(bg=c)

    def pick_color(self):
        c = colorchooser.askcolor(color=self.color)[1]
        if c:
            self.set_color(c)

    # -------------------------------------------------------------- drawing
    def on_press(self, e):
        self.stroke_n += 1
        self.current_sid = f"{self.net.id}-{self.stroke_n}"
        self.last_xy = (e.x, e.y)
        self.on_drag(e)                          # a click alone draws a dot

    def on_drag(self, e):
        if not self.current_sid:
            return
        x1, y1 = self.last_xy
        line = {"type": "line", "sid": self.current_sid, "x1": x1, "y1": y1,
                "x2": e.x, "y2": e.y, "color": self.color, "width": self.width}
        self.draw_line(line)                     # draw locally right away
        self.safe_send(line)                     # every segment goes over TCP
        self.last_xy = (e.x, e.y)
        self.net.cursor = (e.x, e.y)

    def on_release(self, e):
        if self.current_sid:
            self.my_strokes.append(self.current_sid)
        self.current_sid = None

    def on_move(self, e):
        self.net.cursor = (e.x, e.y)             # picked up by the UDP sender thread

    def draw_line(self, l):
        self.canvas.create_line(l["x1"], l["y1"], l["x2"], l["y2"], fill=l["color"],
                                width=l["width"], capstyle=tk.ROUND, smooth=True,
                                tags=("stroke", "s:" + l["sid"]))
        self.canvas.tag_raise("cursor")

    def undo(self):
        if self.my_strokes:
            sid = self.my_strokes.pop()
            self.canvas.delete("s:" + sid)
            self.safe_send({"type": "undo", "sid": sid})

    def clear(self):
        if messagebox.askyesno("Clear", "Clear the board for everyone?"):
            self.canvas.delete("stroke")
            self.my_strokes.clear()
            self.safe_send({"type": "clear"})

    def send_chat(self, _e=None):
        text = self.chat_in.get().strip()
        if text:
            self.safe_send({"type": "chat", "text": text})
            self.chat_in.delete(0, tk.END)

    def safe_send(self, msg):
        try:
            self.net.send(msg)
        except OSError:
            self.add_chat("system", "connection lost")

    # ------------------------------------------------------- network events
    def tick(self):
        try:
            while True:
                self.handle(self.net.events.get_nowait())
        except queue.Empty:
            pass
        self.animate_cursors()
        self.root.after(30, self.tick)

    def handle(self, m):
        t = m.get("type")
        if t == "line":
            self.draw_line(m)
        elif t == "undo":
            self.canvas.delete("s:" + m["sid"])
        elif t == "clear":
            self.canvas.delete("stroke")
            self.my_strokes.clear()
            self.add_chat("server", f"{m['by']} cleared the board")
        elif t == "users":
            self.users = {u["id"]: u for u in m["users"]}
            self.refresh_users()
        elif t == "chat":
            self.add_chat(m["from"], m["text"])
        elif t == "cursors":
            self.update_cursor_targets(m["c"])
        elif t == "disconnected":
            self.add_chat("system", "disconnected from server")

    def add_chat(self, who, text):
        self.chat_log.config(state=tk.NORMAL)
        self.chat_log.insert(tk.END, f"{who}: {text}\n")
        self.chat_log.see(tk.END)
        self.chat_log.config(state=tk.DISABLED)

    def refresh_users(self):
        for w in self.user_box.winfo_children():
            w.destroy()
        for u in self.users.values():
            me = " (you)" if u["id"] == self.net.id else ""
            tk.Label(self.user_box, text="● " + u["name"] + me, fg=u["color"],
                     anchor="w").pack(anchor="w")

    # ------------------------------------------------------- live cursors
    def update_cursor_targets(self, cursors):
        seen = set()
        for uid_s, (x, y) in cursors.items():
            uid = int(uid_s)
            if uid == self.net.id or uid not in self.users:
                continue
            seen.add(uid)
            u = self.users[uid]
            if uid not in self.cursors:
                dot = self.canvas.create_oval(x - 5, y - 5, x + 5, y + 5, fill=u["color"],
                                              outline="white", tags="cursor")
                label = self.canvas.create_text(x + 10, y + 12, text=u["name"], anchor="w",
                                                fill=u["color"], font=("Arial", 9, "bold"),
                                                tags="cursor")
                self.cursors[uid] = {"dot": dot, "label": label, "pos": [x, y], "target": [x, y]}
            self.cursors[uid]["target"] = [x, y]
        for uid in list(self.cursors):          # user left or timed out
            if uid not in seen:
                c = self.cursors.pop(uid)
                self.canvas.delete(c["dot"])
                self.canvas.delete(c["label"])

    def animate_cursors(self):
        # Glide toward the newest position instead of jumping: hides lag and lost packets.
        for c in self.cursors.values():
            px, py = c["pos"]
            tx, ty = c["target"]
            nx, ny = px + (tx - px) * 0.35, py + (ty - py) * 0.35
            c["pos"] = [nx, ny]
            self.canvas.coords(c["dot"], nx - 5, ny - 5, nx + 5, ny + 5)
            self.canvas.coords(c["label"], nx + 10, ny + 12)

    def update_stats(self):
        s = self.net.stats
        rtt = f"{s['rtt_ms']} ms" if s["rtt_ms"] is not None else "-"
        self.stats_lbl.config(text=(
            f"TCP sent     {s['tcp_sent']}\n"
            f"TCP received {s['tcp_recv']}\n"
            f"UDP sent     {s['udp_sent']}\n"
            f"UDP received {s['udp_recv']}\n"
            f"UDP dropped  {s['udp_dropped']}\n"
            f"UDP late     {s['udp_late']}\n"
            f"Ping (TCP)   {rtt}"))
        self.root.after(500, self.update_stats)

    def on_close(self):
        self.net.close()
        self.root.destroy()


def main():
    p = argparse.ArgumentParser(description="Collaborative whiteboard client")
    p.add_argument("--host", help="server IP, e.g. 127.0.0.1 or 192.168.0.15")
    p.add_argument("--name", help="your display name")
    p.add_argument("--tcp", type=int, default=TCP_PORT)
    a = p.parse_args()

    root = tk.Tk()
    root.withdraw()
    host = a.host or simpledialog.askstring("Server", "Server IP:", initialvalue="127.0.0.1")
    name = a.name or simpledialog.askstring("Name", "Your name:")
    if not host or not name:
        return
    try:
        net = NetClient(host, name, a.tcp)
    except OSError as e:
        messagebox.showerror("Connection failed", f"Could not reach {host}:{a.tcp}\n{e}")
        return
    root.deiconify()
    WhiteboardApp(root, net)
    root.mainloop()


if __name__ == "__main__":
    main()
