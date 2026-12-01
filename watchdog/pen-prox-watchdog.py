#!/usr/bin/env python3
"""Clear a stuck ELAN2514 pen "in range" state.

While the pen is in range the touchscreen sends pen reports continuously
(~150/s). If the report that says "pen left" is lost to a corrupted I2C read,
the kernel keeps BTN_TOOL_PEN held forever and KDE/libinput ignores finger
touch (palm rejection). This daemon watches the Stylus event device: when a
tool key is held but no pen report has arrived for TIMEOUT seconds, it injects
the release (writes to the evdev node), so finger touch works again.

The kernel's HID layer still believes the pen tool is active after that, so it
won't send "pen entered" the next time; the daemon injects that itself on the
first pen report that arrives while no tool key is held.
"""
import fcntl, glob, os, select, struct, sys, time

NAME = b'ELAN2514:00 04F3:43EF Stylus'
TIMEOUT = 0.3
EV_SYN, EV_KEY, SYN_REPORT = 0, 1, 0
BTN_TOOL_PEN, BTN_TOOL_RUBBER = 0x140, 0x141
TOOLS = (BTN_TOOL_PEN, BTN_TOOL_RUBBER)
RELEASE_KEYS = (0x14a, 0x14b, 0x14c, 0x149)  # TOUCH, STYLUS, STYLUS2, STYLUS3
EVENT = struct.Struct('qqHHi')

def IOC(d, nr, size): return (d << 30) | (size << 16) | (ord('E') << 8) | nr

def log(msg): print(msg, flush=True)

def held(fd):
    b = bytearray(96); fcntl.ioctl(fd, IOC(2, 0x18, 96), b)
    return {c for c in range(768) if b[c // 8] >> (c % 8) & 1}

def inject(fd, pairs):
    os.write(fd, b''.join(EVENT.pack(0, 0, EV_KEY, c, v) for c, v in pairs)
             + EVENT.pack(0, 0, EV_SYN, SYN_REPORT, 0))

def find():
    for p in sorted(glob.glob('/dev/input/event*')):
        try: fd = os.open(p, os.O_RDWR | os.O_NONBLOCK)
        except OSError: continue
        b = bytearray(256)
        try: fcntl.ioctl(fd, IOC(2, 0x06, 256), b)
        except OSError: b = b''
        if bytes(b).split(b'\0')[0] == NAME: return p, fd
        os.close(fd)
    return None, None

def run(path, fd):
    log(f'watching {path}')
    last = time.monotonic()
    released_tool = None   # tool we released ourselves and must re-announce
    echo = []              # our injected key events, which we read back too
    def send(pairs):
        echo.extend(pairs)
        inject(fd, pairs)
    while True:
        r, _, _ = select.select([fd], [], [], TIMEOUT / 3)
        now = time.monotonic()
        if r:
            try: data = os.read(fd, EVENT.size * 64)
            except BlockingIOError: data = b''
            got_report = False
            for i in range(0, len(data), EVENT.size):
                _, _, typ, code, val = EVENT.unpack_from(data, i)
                if typ == EV_SYN:
                    continue
                if typ == EV_KEY and (code, val) in echo:
                    echo.remove((code, val)); continue
                got_report = True
                if typ == EV_KEY and code in TOOLS:
                    released_tool = None   # the kernel announced the tool itself
            if got_report:
                last = now
                if released_tool is not None and not (held(fd) & set(TOOLS)):
                    send([(released_tool, 1)])
                    log('pen back in range: re-announced it')
                    released_tool = None
        elif now - last > TIMEOUT:
            keys = held(fd)
            tools = [t for t in TOOLS if t in keys]
            if tools:
                send([(k, 0) for k in RELEASE_KEYS if k in keys] + [(t, 0) for t in tools])
                released_tool = tools[0]
                log(f'pen silent {now - last:.2f}s but still in range: released it')
            last = now

def main():
    while True:
        path, fd = find()
        if fd is None:
            time.sleep(2); continue
        try: run(path, fd)
        except OSError as e:
            log(f'{path}: {e}; re-scanning')
            try: os.close(fd)
            except OSError: pass
            time.sleep(1)

if __name__ == '__main__':
    if os.geteuid() != 0: sys.exit('run as root')
    main()
