#!/usr/bin/env python3
"""ELAN2514 finger-touch diagnostic.   sudo python3 touch-diag.py [seconds]

Shows whether the kernel thinks the pen is still "in range" (which makes
KDE/libinput ignore finger touch), whether any finger contacts are stuck,
and then records 15 s of events: touch the screen with a finger during it.
"""
import fcntl, glob, os, select, struct, subprocess, sys, time

def IOC(d, nr, size): return (d << 30) | (size << 16) | (ord('E') << 8) | nr
EVIOCGNAME = lambda n: IOC(2, 0x06, n)
EVIOCGKEY = lambda n: IOC(2, 0x18, n)
EVIOCGABS = lambda a: IOC(2, 0x40 + a, 24)
EVIOCGMTSLOTS = lambda n: IOC(2, 0x0a, n)

BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH, BTN_TOOL_FINGER = 0x140, 0x141, 0x14a, 0x145
ABS_MT_SLOT, ABS_MT_TRACKING_ID = 0x2f, 0x39
EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
KEYN = {BTN_TOOL_PEN: 'TOOL_PEN', BTN_TOOL_RUBBER: 'TOOL_RUBBER', BTN_TOUCH: 'TOUCH',
        BTN_TOOL_FINGER: 'TOOL_FINGER', 0x14b: 'STYLUS', 0x14c: 'STYLUS2', 0x149: 'STYLUS3'}

def name(fd):
    b = bytearray(256); fcntl.ioctl(fd, EVIOCGNAME(256), b); return b.split(b'\0')[0].decode()

def keys(fd):
    b = bytearray(96); fcntl.ioctl(fd, EVIOCGKEY(96), b)
    return {c for c in range(768) if b[c // 8] >> (c % 8) & 1}

def slots(fd):
    try:
        ai = bytearray(24); fcntl.ioctl(fd, EVIOCGABS(ABS_MT_SLOT), ai)
        n = struct.unpack('6i', ai)[2] + 1
        b = bytearray(4 * (n + 1)); struct.pack_into('i', b, 0, ABS_MT_TRACKING_ID)
        fcntl.ioctl(fd, EVIOCGMTSLOTS(len(b)), b)
        return list(struct.unpack(f'{n}i', b[4:]))
    except OSError:
        return None

if os.geteuid() != 0: sys.exit('run with sudo')
dev = {}
for p in sorted(glob.glob('/dev/input/event*')):
    fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK)
    n = name(fd)
    if n == 'ELAN2514:00 04F3:43EF': dev['touch'] = (p, fd)
    elif n == 'ELAN2514:00 04F3:43EF Stylus': dev['pen'] = (p, fd)
    else: os.close(fd)
if set(dev) != {'touch', 'pen'}: sys.exit(f'ELAN devices not found: {dev}')

def state(label):
    print(f'== State {label}')
    for k, (p, fd) in dev.items():
        down = sorted(KEYN.get(c, hex(c)) for c in keys(fd))
        print(f'   {k:5} {p}: keys held = {down or "none"}')
    s = slots(dev['touch'][1])
    if s is not None:
        active = [i for i, t in enumerate(s) if t != -1]
        print(f'   touch slots with an active contact: {active or "none"}')
    pk = keys(dev['pen'][1])
    if BTN_TOOL_PEN in pk or BTN_TOOL_RUBBER in pk:
        print('   !! kernel says the pen is IN RANGE -> KDE ignores finger touch while this is so')

state('now (pen away from the screen)')
secs = int(sys.argv[1]) if len(sys.argv) > 1 else 15
print(f'\n== Recording {secs} s: touch the screen with ONE finger a few times (don\'t use the pen)')
fds = {fd: k for k, (p, fd) in dev.items()}
cnt = {'touch': 0, 'pen': 0}; t0 = time.time(); log = []
while time.time() - t0 < secs:
    r, _, _ = select.select(list(fds), [], [], 0.5)
    for fd in r:
        try: data = os.read(fd, 24 * 64)
        except BlockingIOError: continue
        for i in range(0, len(data), 24):
            _, _, typ, code, val = struct.unpack('qqHHi', data[i:i + 24])
            k = fds[fd]
            if typ == EV_SYN: continue
            cnt[k] += 1
            if typ == EV_KEY or (typ == EV_ABS and code == ABS_MT_TRACKING_ID):
                what = KEYN.get(code, hex(code)) if typ == EV_KEY else 'TRACKING_ID'
                log.append(f'   {time.time() - t0:6.2f}s {k:5} {what}={val}')
print('\n'.join(log[:60]) or '   (no key/contact events)')
if len(log) > 60: print(f'   ... {len(log) - 60} more')
print(f'   event counts: touch={cnt["touch"]} pen={cnt["pen"]}')
if cnt['touch'] == 0:
    print('   !! no finger events from the kernel at all: problem is below KDE (driver/firmware)')
else:
    print('   kernel delivers finger events: if KDE still ignores them, it is touch/pen arbitration')
print()
state('after recording')
print('\n== Corrupted reads this boot')
out = subprocess.run(['dmesg', '-T'], capture_output=True, text=True).stdout
bad = [l for l in out.splitlines() if 'ELAN2514' in l and 'incomplete report' in l]
print('\n'.join('   ' + l for l in bad[-10:]) or '   none')
