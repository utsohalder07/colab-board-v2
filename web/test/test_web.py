"""Two/three-user browser test of the web edition.

Runs index.html in headless Chromium with a stand-in for Claude's db + room
capabilities (mock_capabilities.js), so several "people" share one board.

    pip install playwright && playwright install chromium
    python web/test/test_web.py
"""
import asyncio, json, os, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.path.dirname(HERE)
SHOTS = os.path.join(HERE, 'output')
os.makedirs(SHOTS, exist_ok=True)
from playwright.async_api import async_playwright

async def login(p, name, room, pw, create):
    await p.goto('http://127.0.0.1:8765/index.html')
    if create: await p.click('#mCreate')
    await p.fill('#fName', name); await p.fill('#fRoom', room); await p.fill('#fPw', pw)
    await p.click('#go')

async def main():
    srv = subprocess.Popen([sys.executable, '-m', 'http.server', '8765', '--bind', '127.0.0.1', '--directory', WEB], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.6)
    errors = []
    async with async_playwright() as pw:
        b = await pw.chromium.launch()
        ctx = await b.new_context(viewport={'width': 820, 'height': 1000})
        await ctx.add_init_script(path=os.path.join(HERE, 'mock_capabilities.js'))
        await ctx.route('**/fonts.googleapis.com/**', lambda r: r.abort())
        A = await ctx.new_page(); B = await ctx.new_page()
        for pg, n in ((A,'A'),(B,'B')):
            pg.on('pageerror', lambda e, n=n: errors.append(f'{n}: {e}'))
            pg.on('console', lambda m, n=n: m.type == 'error' and errors.append(f'{n} console: {m.text}'))

        await login(A, 'Minji', 'Network Class', '1234', True)
        await A.wait_for_selector('#app:not([hidden])', timeout=8000)
        print('OK  A created room; title =', await A.text_content('#rTitle'))

        await login(B, 'Rahim', 'network class', 'nope', False)
        await B.wait_for_function("document.querySelector('#lerr').textContent.length > 0", timeout=8000)
        print('OK  wrong password ->', await B.text_content('#lerr'))
        await B.fill('#fPw', '1234'); await B.click('#go')
        await B.wait_for_selector('#app:not([hidden])', timeout=8000)
        await B.wait_for_timeout(500)
        print('OK  B joined; B header:', await B.text_content('#rSub'), '| A header:', await A.text_content('#rSub'))

        # A draws a finished stroke
        box = await A.locator('#cv').bounding_box()
        await A.mouse.move(box['x']+100, box['y']+200); await A.mouse.down()
        for i in range(30): await A.mouse.move(box['x']+100+i*12, box['y']+200+ (i%10)*8)
        await A.mouse.up()
        await A.wait_for_timeout(400)
        store = await A.evaluate("JSON.parse(localStorage.getItem('mockdb'))")
        items = [k for k in store if '/items/' in k]
        print('OK  stroke saved to reliable store:', len(items), 'item(s),', len(store[items[0]]['pts'])//3, 'points')

        # live stroke: A holds the pen down, B should see it before release
        await A.mouse.move(box['x']+100, box['y']+500); await A.mouse.down()
        for i in range(25): await A.mouse.move(box['x']+100+i*14, box['y']+500)
        await A.wait_for_timeout(400)
        await B.screenshot(path=os.path.join(SHOTS, 'b_live.png'))
        await A.mouse.up(); await A.wait_for_timeout(400)

        # shapes, text via A
        await A.click('[data-t=rect]')
        await A.mouse.move(box['x']+500, box['y']+150); await A.mouse.down(); await A.mouse.move(box['x']+700, box['y']+300, steps=5); await A.mouse.up()
        await A.click('[data-t=text]')
        await A.mouse.click(box['x']+480, box['y']+380)
        await A.fill('#tx', 'TCP = reliable'); await A.click('.dlg .btn.p')
        await A.click('[data-t=note]')
        await A.mouse.click(box['x']+520, box['y']+600)
        await A.fill('#tx', 'UDP = fast, may drop'); await A.click('.dlg .btn.p')
        await A.wait_for_timeout(300)

        # B: highlighter + laser
        await B.click('[data-t=highlighter]')
        bb = await B.locator('#cv').bounding_box()
        await B.mouse.move(bb['x']+90, bb['y']+205); await B.mouse.down(); await B.mouse.move(bb['x']+420, bb['y']+205, steps=15); await B.mouse.up()
        await B.click('[data-t=laser]')
        await B.mouse.move(bb['x']+300, bb['y']+700); await B.mouse.down(); await B.mouse.move(bb['x']+600, bb['y']+760, steps=12)
        await A.wait_for_timeout(150)
        await A.screenshot(path=os.path.join(SHOTS, 'a_board.png'))
        await B.mouse.up()

        store = await A.evaluate("JSON.parse(localStorage.getItem('mockdb'))")
        kinds = sorted(v['k'] for k, v in store.items() if '/items/' in k)
        print('OK  items on board:', kinds)

        # undo on A removes the note
        await A.click('#bUndo'); await A.wait_for_timeout(300)
        store = await A.evaluate("JSON.parse(localStorage.getItem('mockdb'))")
        print('OK  after undo:', sorted(v['k'] for k, v in store.items() if '/items/' in k))

        # chat B -> A, unread badge on A
        await B.click('#bChat'); await B.fill('#cin', 'annyeong from Korea'); await B.press('#cin', 'Enter')
        await A.wait_for_timeout(500)
        print('OK  A unread badge:', await A.text_content('#unread'), 'hidden=', await A.get_attribute('#unread', 'hidden'))

        # network panel
        await A.click('#bMenu'); await A.click('[data-m=net]'); await A.wait_for_timeout(800)
        txt = await A.text_content('#pbody')
        print('OK  network panel shows:', ' '.join(txt.split())[:260])
        await A.screenshot(path=os.path.join(SHOTS, 'a_net.png'))
        await A.click('#scrim', position={'x': 20, 'y': 500})

        # B (not host) cannot clear; A can
        await B.click('#scrim', position={'x': 20, 'y': 500}) if await B.locator('#scrim').count() else None
        await B.click('#bMenu')
        print('OK  B clear disabled:', await B.is_disabled('[data-m=clear]'))
        await B.click('#scrim', position={'x': 10, 'y': 10})

        # phone-size view of B, with tool sheet
        await B.set_viewport_size({'width': 390, 'height': 844}); await B.wait_for_timeout(300)
        await B.screenshot(path=os.path.join(SHOTS, 'b_phone.png'))
        await B.click('[data-t=pen]'); await B.click('[data-t=pen]'); await B.wait_for_timeout(200)
        await B.screenshot(path=os.path.join(SHOTS, 'b_sheet.png'))
        await B.click('#scrim', position={'x': 10, 'y': 10})

        # late joiner C sees everything
        C = await ctx.new_page(); C.on('pageerror', lambda e: errors.append(f'C: {e}'))
        await login(C, 'Late', 'Network Class', '1234', False)
        await C.wait_for_selector('#app:not([hidden])', timeout=8000); await C.wait_for_timeout(600)
        await C.screenshot(path=os.path.join(SHOTS, 'c_late.png'))
        print('OK  late joiner header:', await C.text_content('#rSub'))
        await A.screenshot(path=os.path.join(SHOTS, 'a_final.png'))
        await b.close()
    srv.terminate()
    print('\nERRORS:', errors or 'none')

asyncio.run(main())
