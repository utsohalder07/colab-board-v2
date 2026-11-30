"""End-to-end test of the standalone web edition (no Claude needed).

Starts the real server.py, opens two ordinary browser pages at http://127.0.0.1:<port>/
(WebSocket mode), and connects a raw TCP + UDP client in the same room, like the phone app.

    pip install playwright && playwright install chromium
    python web/test/test_standalone.py
"""
import asyncio, json, os, socket, subprocess, sys, threading, time
from playwright.async_api import async_playwright

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, 'server'))
from protocol import LineReader, encode   # noqa: E402

TCP, UDP, HTTP = 5810, 5811, 5812
URL = f'http://127.0.0.1:{HTTP}/'
SHOTS = os.path.join(HERE, 'output'); os.makedirs(SHOTS, exist_ok=True)


class AppClient:
    """Speaks the raw TCP + UDP protocol, exactly like the Flutter app."""
    def __init__(self, name, room, pw):
        self.sock = socket.create_connection(('127.0.0.1', TCP))
        self.sock.sendall(encode({'type': 'join', 'name': name, 'room': room, 'password': pw}))
        self.reader = LineReader(self.sock)
        self.welcome = next(self.reader.messages())
        self.msgs = []
        threading.Thread(target=lambda: [self.msgs.append(m) for m in self.reader.messages()], daemon=True).start()
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.seq = 0

    def send(self, m): self.sock.sendall(encode(m))

    def pointer(self, x, y, f):
        self.seq += 1
        self.udp.sendto(json.dumps({'id': self.welcome['id'], 'token': self.welcome['token'], 'seq': self.seq,
                                    'x': x, 'y': y, 'f': f}).encode(), ('127.0.0.1', UDP))


async def login(p, name, room, pw, create):
    await p.goto(URL)
    if create: await p.click('#mCreate')
    await p.fill('#fName', name); await p.fill('#fRoom', room); await p.fill('#fPw', pw)
    await p.click('#go')


async def main():
    srv = subprocess.Popen([sys.executable, os.path.join(ROOT, 'server', 'server.py'), '--host', '127.0.0.1',
                            '--tcp', str(TCP), '--udp', str(UDP), '--http', str(HTTP)], stdout=subprocess.DEVNULL)
    time.sleep(0.8)
    errors = []
    try:
        async with async_playwright() as pw:
            b = await pw.chromium.launch()
            ctx = await b.new_context(viewport={'width': 820, 'height': 1000})
            await ctx.route('**/fonts.googleapis.com/**', lambda r: r.abort())
            A, B = await ctx.new_page(), await ctx.new_page()
            for pg, n in ((A, 'A'), (B, 'B')):
                pg.on('pageerror', lambda e, n=n: errors.append(f'{n}: {e}'))

            await login(A, 'Minji', 'Network Class', '1234', True)
            await A.wait_for_selector('#app:not([hidden])', timeout=8000)
            print('OK  browser A created the room over WebSocket:', await A.text_content('#liveTxt'))

            await login(B, 'Rahim', 'network class', 'bad', False)
            await B.wait_for_function("document.querySelector('#lerr').textContent.length > 0", timeout=8000)
            print('OK  wrong password rejected by server:', await B.text_content('#lerr'))
            await B.fill('#fPw', '1234'); await B.click('#go')
            await B.wait_for_selector('#app:not([hidden])', timeout=8000)

            app = AppClient('PhoneUser', 'Network Class', '1234')
            assert app.welcome['type'] == 'welcome'
            await A.wait_for_timeout(400)
            print('OK  raw TCP app joined same room; A header:', await A.text_content('#rSub'))

            # A draws; B and the app must get it
            box = await A.locator('#cv').bounding_box()
            await A.mouse.move(box['x'] + 100, box['y'] + 200); await A.mouse.down()
            for i in range(30): await A.mouse.move(box['x'] + 100 + i * 12, box['y'] + 200 + (i % 10) * 8)
            await B.wait_for_timeout(250); await B.screenshot(path=os.path.join(SHOTS, 'ws_live.png'))
            await A.mouse.up(); await A.wait_for_timeout(400)
            types = [m['type'] for m in app.msgs]
            print('OK  app received stroke stream:', 'add' in types, types.count('append'), 'appends,', 'end' in types)

            # the app draws a shape + sends UDP laser; browsers must see both
            app.send({'type': 'add', 'item': {'id': 'app-1', 'k': 'shape', 'shape': 'ellipse', 'c': 0xFFD32F2F, 'w': 4,
                                              'fill': True, 'x1': 450, 'y1': 150, 'x2': 700, 'y2': 330}})
            for i in range(14):
                app.pointer(300 + i * 25, 650 + i * 6, 2); await A.wait_for_timeout(50)
            await A.screenshot(path=os.path.join(SHOTS, 'ws_from_app.png'))

            # chat from app, text from B
            app.send({'type': 'chat', 'text': 'hello from the phone app'})
            await B.click('[data-t=text]'); bb = await B.locator('#cv').bounding_box()
            await B.mouse.click(bb['x'] + 120, bb['y'] + 420); await B.fill('#tx', 'drawn in a plain browser'); await B.click('.dlg .btn.p')
            await A.wait_for_timeout(500)
            await A.click('#bChat'); await A.wait_for_timeout(200)
            print('OK  A chat shows:', ' | '.join(t.strip() for t in await A.locator('#pbody .m, #pbody .sys').all_text_contents()))
            await A.click('#scrim', position={'x': 20, 'y': 500})

            await A.click('#bMenu'); await A.click('[data-m=net]'); await A.wait_for_timeout(900)
            print('OK  A network panel:', ' '.join((await A.text_content('#pbody')).split())[:230])
            await A.screenshot(path=os.path.join(SHOTS, 'ws_net.png'))
            await A.click('#scrim', position={'x': 20, 'y': 500})

            # late browser joiner gets everything, incl. the app's shape
            C = await ctx.new_page(); C.on('pageerror', lambda e: errors.append(f'C: {e}'))
            await login(C, 'Late', 'Network Class', '1234', False)
            await C.wait_for_selector('#app:not([hidden])', timeout=8000); await C.wait_for_timeout(500)
            await C.screenshot(path=os.path.join(SHOTS, 'ws_late.png'))
            print('OK  late joiner header:', await C.text_content('#rSub'))

            # host-only clear: B is not host
            await B.click('#bMenu'); print('OK  B (not host) clear disabled:', await B.is_disabled('[data-m=clear]'))
            await b.close()
    finally:
        srv.terminate()
    print('\nERRORS:', errors or 'none')
    assert not errors

asyncio.run(main())
