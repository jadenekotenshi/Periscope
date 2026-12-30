#!/usr/bin/env python3
"""Runs build/periscoped with a page of our own and does what a client does.

    make && python3 tests/test_server.py [directory for screenshots]
"""
import ctypes, http.server, os, socket, struct, subprocess, sys, tempfile, threading, time, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
TMP = tempfile.mkdtemp()
LIB = os.path.join(TMP, 'proto.dylib')
subprocess.run(['clang', '-O2', '-dynamiclib', '-o', LIB, HERE + '/../core/proto.c'], check=True)
C = ctypes.CDLL(LIB)
PORT = 17333
logs, bad = [], 0


class Picture(ctypes.Structure):
    _fields_ = [('format', ctypes.c_int), ('w', ctypes.c_int), ('h', ctypes.c_int), ('stride', ctypes.c_long),
                ('px', ctypes.POINTER(ctypes.c_ubyte))]


class Site(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a): super().__init__(*a, directory=HERE)
    def log_message(self, *a): pass
    def do_GET(self):
        if not self.path.startswith('/log?'): return super().do_GET()
        logs.append(tuple(urllib.parse.parse_qsl(self.path[5:], keep_blank_values=True)[0]))
        self.send_response(204); self.end_headers()


class Client:
    def __init__(self, fmt, w=640, h=480, charset=0):
        self.s = socket.create_connection(('127.0.0.1', PORT)); self.buf = b''
        self.pic, self.got, self.frames, self.bytes, self.shifts = Picture(), {}, 0, 0, 0
        self.fmt, self.charset = fmt, charset
        self.send(1, struct.pack('>HHHHB', 1, fmt, w, h, charset))
    def send(self, t, b=b''): self.s.sendall(struct.pack('>B3xI', t, len(b)) + b)
    def go(self, url): self.send(3, b'\0' + url.encode())
    def pointer(self, what, x, y, clicks=1): self.send(4, struct.pack('>BBBBHH', what, clicks, 0, 0, x, y))
    def click(self, x, y): self.pointer(0, x, y); self.pointer(1, x, y); self.pointer(2, x, y)
    def type(self, s):
        for c in s: self.send(5, bytes([0, 0]) + (c.encode() if isinstance(c, str) else bytes([c])))
    def step(self, end):
        while len(self.buf) < 8 or len(self.buf) < 8 + struct.unpack('>I', self.buf[4:8])[0]:
            self.s.settimeout(max(.001, end - time.time()))
            try: d = self.s.recv(1 << 20)
            except TimeoutError: return False
            if not d: raise EOFError
            self.buf += d; self.bytes += len(d)
        n = struct.unpack('>I', self.buf[4:8])[0]; t, b = self.buf[0], self.buf[8:8 + n]; self.buf = self.buf[8 + n:]
        if t == 66: C.ps_size(ctypes.byref(self.pic), self.fmt, *struct.unpack('>HH', b))
        elif t == 67: C.ps_shift(ctypes.byref(self.pic), struct.unpack('>h', b)[0]); self.shifts += 1
        elif t == 68:
            o = [ctypes.c_int() for _ in range(4)]
            assert C.ps_rect(ctypes.byref(self.pic), b, ctypes.c_long(n), *map(ctypes.byref, o)), 'bad rectangle'
        elif t == 69: self.frames += 1; self.send(7, b)
        self.got[t] = b
        return True
    def run(self, secs=6, until=None):
        end = time.time() + secs
        while time.time() < end and not (until and until()): self.step(min(end, time.time() + .05))
        return bool(until and until())
    def rows(self): return ctypes.string_at(self.pic.px, self.pic.stride * self.pic.h)
    def pixel(self, x, y):
        p = self.rows(); o = y * self.pic.stride
        if self.fmt == 1: return p[o + x // 4] >> (6 - x % 4 * 2) & 3
        if self.fmt == 2: return (p[o + 2 * x] >> 4, p[o + 2 * x] & 15, p[o + 2 * x + 1] >> 4)
        return tuple(p[o + 3 * x:o + 3 * x + 3]) if self.fmt == 3 else p[o + x]
    def save(self, name):
        if len(sys.argv) < 2: return
        from_ = [self.pixel(x, y) for y in range(self.pic.h) for x in range(self.pic.w)] if self.fmt == 1 else None
        with open(f'{sys.argv[1]}/{name}.ppm', 'wb') as f:
            if self.fmt == 1: f.write(b'P5 %d %d 255\n' % (self.pic.w, self.pic.h) + bytes(v * 85 for v in from_))
            if self.fmt == 3: f.write(b'P6 %d %d 255\n' % (self.pic.w, self.pic.h) + self.rows())


def ok(what, cond, more=''):
    global bad
    bad += not cond
    print('ok  ' if cond else 'FAIL', what, more if not cond else '')


def main():
    web = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Site)
    threading.Thread(target=web.serve_forever, daemon=True).start()
    base = f'http://127.0.0.1:{web.server_port}'
    server = subprocess.Popen([HERE + '/../build/periscoped', '--port', str(PORT)], stderr=open(TMP + '/log', 'w'))
    try:
        time.sleep(1)
        c = Client(3)
        ok('welcome', c.run(until=lambda: 65 in c.got and 66 in c.got) and c.got[65] == b'\0\1')
        c.go(base + '/page.html')
        ok('loads', c.run(until=lambda: c.got.get(70) == 'Test page – “one”'.encode() and c.got.get(72, b'\0')[0] == 100), c.got)
        ok('red box drawn', c.run(until=lambda: c.pixel(630, 30)[0] > 180 and c.pixel(630, 30)[1] < 80), c.pixel(630, 30))
        c.run(.5); c.save('rgb')
        ok('page size', struct.unpack('>4i', c.got[73])[1] >= 3000, c.got[73])
        n = c.frames; c.run(1); ok('still page sends nothing', c.frames == n, c.frames - n)

        c.pointer(0, 40, 30)
        ok('link', c.run(until=lambda: c.got.get(75, b'').endswith(b'two.html') and c.got.get(74) == b'\1'), c.got.get(75))
        c.click(60, 72); c.type('Hi, b3!'); c.type([0x7f])
        ok('typing', c.run(until=lambda: ('text', 'Hi, b3') in logs), logs)
        ok('key codes', ('key', 'H/KeyH/') in logs and ('key', ',/Comma/') in logs and ('key', 'Backspace/Backspace/') in logs, logs)
        c.send(10, b'\2'); c.send(10, b'\0')
        ok('copy', c.run(until=lambda: c.got.get(78) == b'Hi, b3'), c.got.get(78))
        c.send(11, 'é pasted'.encode())
        ok('paste', c.run(until=lambda: ('text', 'é pasted') in logs), logs)

        c.click(60, 110)
        ok('menu', c.run(until=lambda: 76 in c.got), logs)
        m = c.got.get(76, b'\0' * 14); ident, x, y, w, h, sel = struct.unpack('>I5H', m[:14])
        ok('menu place and items', (x, y, sel) == (20, 100, 0) and m[14:] == b'\1\0\3Red\0\0\4Grey\1\0\4Blue', m)
        c.send(8, struct.pack('>IH', ident, 2))
        ok('menu choice', c.run(until=lambda: ('menu', 'Blue') in logs), logs)
        c.click(60, 150)
        ok('question', c.run(until=lambda: 77 in c.got) and c.got[77][4:] == b'\1Really?', c.got.get(77))
        c.send(9, c.got.get(77, b'\0' * 4)[:4] + b'\1')
        ok('answer', c.run(until=lambda: ('ask', 'true') in logs), logs)
        c.click(40, 190); c.run(.3)

        n, s = c.bytes, c.shifts
        for y in range(40, 641, 40): c.send(6, struct.pack('>ii', 0, y)); c.run(.06)
        ok('scrolls', c.run(until=lambda: struct.unpack('>4i', c.got[73])[3] == 640), c.got[73])
        ok('by shifting', c.shifts > s, c.shifts - s); print('     640 rows in', c.bytes - n, 'bytes')
        c.run(.5); shot = c.rows()
        c.send(2, struct.pack('>HH', 501, 333))
        ok('resizes', c.run(until=lambda: (c.pic.w, c.pic.h) == (501, 333) and c.pixel(490, 30)[0] > 180 and c.pixel(490, 30)[1] < 80))
        c.send(2, struct.pack('>HH', 640, 480)); c.run(1)
        # what came by shifts and pieces is what a whole new picture shows
        now = c.rows(); differ = sum(a != b for a, b in zip(shot, now))
        ok('pieces add up', differ < 200, differ)

        g = Client(1, charset=1); g.go(base + '/page.html')
        ok('grey, NEXTSTEP text', g.run(until=lambda: g.got.get(70) == b'Test page \xb1 \xaaone\xba'), g.got.get(70))
        g.run(1); g.save('grey'); ok('grey picture', g.pixel(20, 400) in (2, 3) and g.pixel(630, 30) in (0, 1, 2))
        r = Client(2); r.go(base + '/page.html'); r.run(1.5); ok('12-bit picture', r.pixel(630, 30)[0] > 10 and r.pixel(630, 30)[1] < 5, r.pixel(630, 30))
        g.s.close(); r.s.close()

        c.send(6, struct.pack('>ii', 0, 0)); c.run(.5); c.click(40, 30)
        ok('target=_blank opens here', c.run(until=lambda: c.got.get(70) == b'Two'), c.got.get(70))
        ok('can go back', c.run(until=lambda: c.got[72] == b'\x64\1\0'), c.got[72])
        c.send(3, b'\1'); ok('goes back', c.run(until=lambda: c.got[72] == b'\x64\0\1'), c.got[72])
        c.got.pop(75, 0); c.go('file:///etc/passwd'); ok('no files', c.run(until=lambda: b'Cannot open' in c.got.get(75, b'')), c.got.get(75))
        c.got.pop(75, 0); c.go('http://nowhere.invalid/'); ok('says what went wrong', c.run(until=lambda: 75 in c.got), c.got.get(75))

        j = socket.create_connection(('127.0.0.1', PORT)); j.sendall(b'GET / HTTP/1.0\r\n\r\n'); j.settimeout(3)
        ok('other protocols are dropped', j.recv(10) == b'')
        c.s.close(); time.sleep(.3)
        ok('still running', server.poll() is None)
        cpu = float(subprocess.check_output(['ps', '-o', '%cpu=', '-p', str(server.pid)])); print('     cpu', cpu)
    finally:
        server.terminate()
    print('failed:', bad); sys.exit(bad != 0)


if __name__ == '__main__': main()
