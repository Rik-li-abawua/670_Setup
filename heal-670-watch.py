#!/usr/bin/env python3
"""Watches the GTX 670's monitors and runs heal-670.sh when one loses its picture.

    python3 -I ~/Desktop/GTX670-setup/heal-670-watch.py

heal-670.sh --install starts it now and at every login (through
~/.config/autostart/gtx670-heal.desktop); heal-670.sh --undo stops it.
Every 2 seconds it reads the 670's display state with the same read-only
ioctls as kms-state.py (no rendering, no GPU context). A monitor that is on
with no framebuffer on two reads in a row (so a layout change in progress can
finish) gets healed. At most 3 heals in 10 minutes: if that isn't enough, it
logs that it gave up and waits until every monitor has a picture again.
One copy per X display; it exits when that X server goes away.
Logs to heal-670.log, next to this file.
"""
import collections, ctypes, fcntl, importlib.util, os, select, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(HERE, 'heal-670.log')
HEAL = os.path.join(HERE, 'heal-670.sh')
INTERVAL = 2.0          # seconds between reads
MAX_HEALS = 3           # per WINDOW seconds
WINDOW = 600.0


def log(text):
    line = '%s  watch: %s\n' % (time.strftime('%Y-%m-%d %H:%M:%S'), text)
    with open(LOG, 'a') as f:
        f.write(line)


def load_kms():
    spec = importlib.util.spec_from_file_location('kms_state', os.path.join(HERE, 'kms-state.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main():
    display = os.environ.get('DISPLAY', '')
    if not display:
        sys.exit('heal-670-watch.py: no DISPLAY; start it from the desktop session')

    # one copy per display
    run = os.environ.get('XDG_RUNTIME_DIR') or '/tmp'
    lock = open(os.path.join(run, 'gtx670-heal%s.lock' % display.replace('/', '_')), 'w')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        sys.exit(0)   # already running

    # The X connection only tells us when X goes away: then Xlib calls the
    # I/O error handler, which ends this process.
    x11 = ctypes.CDLL('libX11.so.6')
    x11.XOpenDisplay.restype = ctypes.c_void_p
    x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x11.XConnectionNumber.argtypes = [ctypes.c_void_p]
    x11.XPending.argtypes = [ctypes.c_void_p]
    x11.XNextEvent.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    dpy = x11.XOpenDisplay(None)
    if not dpy:
        sys.exit('heal-670-watch.py: cannot open display %s' % display)

    @ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p)
    def on_x_gone(_dpy):
        log('X on %s went away; stopping' % display)
        os._exit(0)
    x11.XSetIOErrorHandler(on_x_gone)
    xfd = x11.XConnectionNumber(dpy)
    event = ctypes.create_string_buffer(256)   # an XEvent is 192 bytes

    kms = load_kms()
    card = kms.GTX670_CARD
    fd = kms.open_card(card)   # opened while X holds the card, kept open
    log('started on %s (pid %d), watching %s' % (display, os.getpid(), os.path.realpath(card)))

    heals = collections.deque()
    bad_reads = 0
    gave_up = False
    while True:
        ready, _, _ = select.select([xfd], [], [], INTERVAL)
        if ready:
            while x11.XPending(dpy):
                x11.XNextEvent(dpy, event)
        try:
            dead = kms.read_state(fd)['dead']
        except OSError as e:
            log('cannot read %s (%s); stopping' % (card, e.strerror))
            return 1
        if not dead:
            bad_reads = 0
            if gave_up:
                log('every monitor on the 670 has a picture again')
                gave_up = False
            continue
        bad_reads += 1
        if bad_reads < 2 or gave_up:
            continue
        now = time.monotonic()
        while heals and now - heals[0] > WINDOW:
            heals.popleft()
        if len(heals) >= MAX_HEALS:
            log('gave up: still no picture on %s after %d heals in %d minutes; '
                'run heal-670.sh by hand or change the layout' % (' '.join(dead), MAX_HEALS, WINDOW // 60))
            gave_up = True
            continue
        heals.append(now)
        log('no picture on %s: healing' % ' '.join(dead))
        subprocess.run(['bash', HEAL], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        bad_reads = 0


if __name__ == '__main__':
    sys.exit(main())
