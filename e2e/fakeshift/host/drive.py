# Throwaway e2e (not for merge): drive the Windows VM over QMP and talk to its agent over HTTP.
# drive.py <qmp.sock> <out-dir> <qemu-stderr-log>
import datetime, http.server, json, os, re, socket, sys, threading, time

QMP, OUT, QLOG = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(OUT, exist_ok=True)
state = {'cmd': '', 'acks': set(), 'ready': False}


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%H:%M:%S.%f')[:-3]


def log(msg):
    line = f'{now()} {msg}'
    print(line, flush=True)
    with open(os.path.join(OUT, 'steps.log'), 'a') as f:
        f.write(line + '\n')


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _ok(self, body=b''):
        self.send_response(200)
        # Windows PowerShell returns a body without a text type as bytes, so the agent saw no command.
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == '/ready':
            if not state['ready']:
                log('guest ready')
            state['ready'] = True
            self._ok()
        elif self.path == '/cmd':
            self._ok(state['cmd'].encode())
        elif self.path.startswith('/ack/'):
            state['acks'].add(self.path[5:])
            self._ok()
        else:
            self._ok()

    def do_PUT(self):
        n = int(self.headers.get('Content-Length', 0))
        data = self.rfile.read(n)
        name = os.path.basename(self.path)
        if self.path.startswith('/up/') and re.fullmatch(r'[\w.-]+', name):
            with open(os.path.join(OUT, 'guest-' + name), 'wb') as f:
                f.write(data)
        self._ok()


srv = http.server.ThreadingHTTPServer(('127.0.0.1', 8000), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()


class Qmp:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(path)
        self.f = self.s.makefile('rw')
        self.f.readline()
        self.cmd('qmp_capabilities')

    def cmd(self, name, **args):
        self.f.write(json.dumps({'execute': name, 'arguments': args}) + '\n')
        self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if 'return' in r or 'error' in r:
                if 'error' in r:
                    log(f'qmp error {name}: {r["error"]}')
                return r


cmdid = [0]


def agent(cmd, timeout=60):
    cmdid[0] += 1
    i = str(cmdid[0])
    state['cmd'] = f'{i} {cmd}'
    t = time.time()
    while i not in state['acks']:
        if time.time() - t > timeout:
            log(f'agent timeout: {cmd}')
            return False
        time.sleep(0.3)
    return True


def wait_ready(q, limit):
    t = time.time()
    shot = 0
    while not state['ready']:
        if time.time() - t > limit:
            return False
        if time.time() - shot > 300:
            shot = time.time()
            q.cmd('screendump', filename=os.path.join(OUT, f'install-{int(shot - t):05d}.png'), format='png')
        time.sleep(5)
    return True


def main():
    q = Qmp(QMP)

    def key(code, down):
        q.cmd('input-send-event', events=[{'type': 'key', 'data': {'down': down, 'key': {'type': 'qcode', 'data': code}}}])

    def tap(code, hold=0.06):
        key(code, True)
        time.sleep(hold)
        key(code, False)

    def click(x, y):
        q.cmd('input-send-event', events=[{'type': 'abs', 'data': {'axis': 'x', 'value': x}},
                                          {'type': 'abs', 'data': {'axis': 'y', 'value': y}}])
        time.sleep(0.3)
        q.cmd('input-send-event', events=[{'type': 'btn', 'data': {'down': True, 'button': 'left'}}])
        time.sleep(0.08)
        q.cmd('input-send-event', events=[{'type': 'btn', 'data': {'down': False, 'button': 'left'}}])

    def shot(name):
        q.cmd('screendump', filename=os.path.join(OUT, name + '.png'), format='png')

    def leds():
        v = None
        for line in open(QLOG, errors='replace'):
            m = re.search(r'e2e-ps2: key .* leds=(\d+)', line)
            if m:
                v = int(m.group(1))
        return v

    def chord(mod, k, label):
        log(f'== {label}')
        log(f'{mod} down')
        key(mod, True)
        time.sleep(0.3)
        log(f'{k} tap')
        tap(k)
        time.sleep(0.3)
        log(f'{mod} up')
        key(mod, False)
        time.sleep(0.6)
        log('m tap')
        tap('m')
        time.sleep(1.2)

    def cleanup():
        log('== cleanup: tap both Shifts, Return')
        tap('shift')
        time.sleep(0.2)
        tap('shift_r')
        time.sleep(0.2)
        tap('ret')
        time.sleep(1)

    nl = {'on': None}

    def numlock(on):
        if nl['on'] is None:
            tap('shift')
            time.sleep(0.5)
            v = leds()
            nl['on'] = v is not None and bool(v & 2)
        if nl['on'] != on:
            tap('num_lock')
            time.sleep(1)
            nl['on'] = on
        log(f'numlock want={on} (ps2 leds last seen={leds()})')

    def scenarios(tag):
        numlock(False)
        for i in (1, 2):
            chord('shift', 'delete', f'LSD left Shift+Delete, NumLock off [{tag}-{i}]'); cleanup()
            chord('shift_r', 'delete', f'RSD right Shift+Delete, NumLock off [{tag}-{i}]'); cleanup()
            chord('shift_r', 'home', f'RSH right Shift+Home, NumLock off [{tag}-{i}]'); cleanup()
            chord('shift', 'up', f'LSU left Shift+Up, NumLock off [{tag}-{i}]'); cleanup()
            chord('shift_r', 'a', f'RSA right Shift+a (no gray key) [{tag}-{i}]'); cleanup()
        numlock(True)
        for i in (1, 2):
            log(f'== NLD Delete alone, NumLock on [{tag}-{i}]')
            tap('delete')
            time.sleep(0.6)
            log('m tap')
            tap('m')
            time.sleep(1.2)
            cleanup()
            chord('shift', 'delete', f'NLSD left Shift+Delete, NumLock on [{tag}-{i}]'); cleanup()
        numlock(False)

    def session(src, tag):
        log(f'== start controller, Input source {src} [{tag}]')
        agent(f'start {src}')
        time.sleep(25)
        shot(f'{tag}-start')
        # The first click may only close the network flyout of the first logon.
        click(16384, 16384)
        time.sleep(1.5)
        click(16384, 16384)
        time.sleep(1.5)
        scenarios(tag)
        shot(f'{tag}-end')
        agent('kill')
        time.sleep(3)

    log('first boot: press keys so the DVD boots')
    for _ in range(25):
        tap('spc')
        time.sleep(1)
    log('waiting for the guest agent')
    if not wait_ready(q, 100 * 60):
        log('guest never became ready')
        shot('never-ready')
        return 1
    time.sleep(20)
    shot('desktop')
    for src in (1, 2):
        session(src, f'ps2-is{src}')
    log('== add usb-kbd')
    q.cmd('device_add', driver='usb-kbd', id='uk', bus='xhci.0')
    time.sleep(15)
    for src in (1, 2):
        session(src, f'usb-is{src}')
    q.cmd('device_del', id='uk')
    agent('up', timeout=120)
    log('DONE')
    return 0


sys.exit(main())
