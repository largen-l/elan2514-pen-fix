#!/usr/bin/env python3
"""Measure ELAN2514 pen quality, same metrics as stylustest.py's Metrics class.

    sudo python3 pen-measure.py [seconds=45]

Draw with the pen non-stop for the whole time. Prints reports/s, stalls
(gaps > 50 ms while the pen is in range, ignoring pauses > 1 s), max gap,
jumps (> 4% of the screen diagonal in one report while touching) and the
number of 'incomplete report' kernel warnings during the run, plus the ELAN
interrupt rate and the bus speed the kernel logged.
"""
import fcntl, glob, math, os, re, select, struct, subprocess, sys, time

STALL_MS, JUMP_FRACTION = 50, 0.04
EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
SYN_REPORT, SYN_DROPPED = 0, 3
ABS_X, ABS_Y = 0, 1
BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH = 0x140, 0x141, 0x14a
EVENT = struct.Struct('qqHHi')

def IOC(d, nr, size): return (d << 30) | (size << 16) | (ord('E') << 8) | nr

def find_pen():
    for p in sorted(glob.glob('/dev/input/event*')):
        fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK)
        b = bytearray(256); fcntl.ioctl(fd, IOC(2, 0x06, 256), b)
        if bytes(b).split(b'\0')[0] == b'ELAN2514:00 04F3:43EF Stylus':
            return p, fd
        os.close(fd)
    sys.exit('ELAN2514 stylus not found')

def absrange(fd, code):
    b = bytearray(24); fcntl.ioctl(fd, IOC(2, 0x40 + code, 24), b)
    _, lo, hi, *_ = struct.unpack('6i', b); return hi - lo

def irqs():
    for line in open('/proc/interrupts'):
        if 'ELAN' in line:
            n = 0
            for f in line.split()[1:]:
                if not f.isdigit(): break
                n += int(f)
            return n
    return 0

def kwarnings():
    out = subprocess.run(['dmesg'], capture_output=True, text=True).stdout
    return sum('ELAN2514' in l and 'incomplete report' in l for l in out.splitlines())

if os.geteuid() != 0: sys.exit('run with sudo')
secs = int(sys.argv[1]) if len(sys.argv) > 1 else 45
path, fd = find_pen()
jump_px = JUMP_FRACTION * math.hypot(absrange(fd, ABS_X), absrange(fd, ABS_Y))
speed = [l for l in subprocess.run(['dmesg'], capture_output=True, text=True).stdout.splitlines()
         if 'Bus speed' in l and 'i2c_designware.2' in l]

print(f'Draw with the PEN non-stop for {secs} s, starting now.')
kw0, irq0, t0 = kwarnings(), irqs(), time.time()
active = touching = dropping = False
x = y = last_t = last_pos = None
timed = stalls = jumps = 0; active_time = max_gap = 0.0
while time.time() - t0 < secs:
    if not select.select([fd], [], [], 0.5)[0]: continue
    try: data = os.read(fd, EVENT.size * 64)
    except BlockingIOError: continue
    for i in range(0, len(data), EVENT.size):
        s, us, typ, code, val = EVENT.unpack_from(data, i); t = s + us / 1e6
        if typ == EV_SYN and code == SYN_DROPPED:
            dropping = True; continue
        if dropping:
            if typ == EV_SYN and code == SYN_REPORT:
                dropping = False; last_t = last_pos = None
            continue
        if typ == EV_KEY and code in (BTN_TOOL_PEN, BTN_TOOL_RUBBER):
            active = bool(val)
        elif typ == EV_KEY and code == BTN_TOUCH:
            touching = bool(val)
            if not val: last_pos = None
        elif typ == EV_ABS and code == ABS_X: x = val
        elif typ == EV_ABS and code == ABS_Y: y = val
        elif typ == EV_SYN and code == SYN_REPORT:
            if not active:
                last_t = None; continue
            if last_t is not None:
                gap = t - last_t
                if gap < 1.0:
                    active_time += gap; timed += 1
                    max_gap = max(max_gap, gap * 1000)
                    if gap * 1000 > STALL_MS: stalls += 1
            last_t = t
            if touching and x is not None:
                if last_pos and math.hypot(x - last_pos[0], y - last_pos[1]) > jump_px:
                    jumps += 1
                last_pos = (x, y)
dt = time.time() - t0
rate = timed / active_time if active_time > 0.2 else 0.0
print(f'\npen {rate:5.0f}/s  stalls {stalls}  max gap {max_gap:.0f} ms  jumps {jumps}  '
      f'kernel warnings {kwarnings() - kw0}  irq/s {(irqs() - irq0) / dt:.0f}  '
      f'(pen in range for {active_time:.1f} s of {dt:.0f} s)')
print('bus speed log:', speed[-1].split(': ', 1)[-1] if speed else 'not logged this boot (use verify-fix.sh --rebind)')
