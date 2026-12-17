#!/usr/bin/env python3
"""Which picture each display head of a card shows. Read-only, no sudo.

    python3 -I kms-state.py [CARD]          table of ports, heads, framebuffers
    python3 -I kms-state.py [CARD] --dead   X names of monitors that are on
                                            but have no framebuffer (one a line)

CARD defaults to the GTX 670 (/dev/dri/by-path/pci-0000:0c:00.0-card).
A head that is on with "fb 0" still sends a signal, but shows black (white
static under the mouse pointer on nouveau). heal-670.sh fixes that.
Uses only the kernel's read-only display ioctls: no rendering, no GPU context,
so it is safe next to X on the GTX 670. If no one holds the card (X stopped or
switched away), opening it makes this process its DRM master; open_card() gives
that up at once, so X can always take the card.
heal-670-watch.py imports this file (open_card, read_state).
"""
import ctypes, fcntl, os, struct, sys

GTX670_CARD = '/dev/dri/by-path/pci-0000:0c:00.0-card'


def IOC(d, nr, size):
    return (d << 30) | (size << 16) | (ord('d') << 8) | nr
IOWR = lambda nr, size: IOC(3, nr, size)
IOW = lambda nr, size: IOC(1, nr, size)
DROP_MASTER = IOC(0, 0x1f, 0)


def ioctl(fd, req, buf):
    fcntl.ioctl(fd, req, buf, True)
    return buf


def open_card(path=GTX670_CARD):
    fd = os.open(path, os.O_RDWR | os.O_CLOEXEC)
    try:
        fcntl.ioctl(fd, DROP_MASTER)   # only succeeds if this open made us master
    except OSError:
        pass                           # EACCES/EINVAL: X (or someone) is master
    # universal planes, so the primary planes are listed
    ioctl(fd, IOW(0x0d, 16), bytearray(struct.pack('QQ', 2, 1)))
    return fd


def get_res(fd):
    fmt = '4Q8I'
    b = ioctl(fd, IOWR(0xA0, 64), bytearray(64))
    v = struct.unpack(fmt, b)
    nfb, ncrtc, nconn, nenc = v[4:8]
    arrs = [(ctypes.c_uint32 * max(n, 1))() for n in (nfb, ncrtc, nconn, nenc)]
    b = bytearray(struct.pack(fmt, *[ctypes.addressof(a) for a in arrs],
                              nfb, ncrtc, nconn, nenc, 0, 0, 0, 0))
    ioctl(fd, IOWR(0xA0, 64), b)
    v = struct.unpack(fmt, b)
    return [list(a)[:n] for a, n in zip(arrs, v[4:8])], v[8:12]


MODE = 'I5H5H3I32s'
def get_crtc(fd, cid):
    b = bytearray(104)
    struct.pack_into('QI6I', b, 0, 0, 0, cid, 0, 0, 0, 0, 0)
    ioctl(fd, IOWR(0xA1, 104), b)
    _, _, crtc_id, fb, x, y, gamma, valid = struct.unpack_from('QI6I', b, 0)
    m = struct.unpack_from(MODE, b, 36)
    return dict(id=crtc_id, fb=fb, x=x, y=y, valid=valid,
                mode='%dx%d@%d' % (m[1], m[6], m[11]) if valid else '-')


def get_fb(fd, fid):
    b = bytearray(struct.pack('7I', fid, 0, 0, 0, 0, 0, 0))
    try:
        ioctl(fd, IOWR(0xAD, 28), b)
    except OSError as e:
        return 'fb %d: %s' % (fid, e.strerror)
    _, w, h, pitch, bpp, depth, _ = struct.unpack('7I', b)
    return 'fb %d: %dx%d pitch %d' % (fid, w, h, pitch)


def get_planes(fd):
    b = bytearray(16)
    ioctl(fd, IOWR(0xB5, 16), b)
    n = struct.unpack_from('QI', b)[1]
    arr = (ctypes.c_uint32 * max(n, 1))()
    b = bytearray(struct.pack('QI4x', ctypes.addressof(arr), n))
    ioctl(fd, IOWR(0xB5, 16), b)
    out = []
    for pid in list(arr)[:n]:
        b = bytearray(struct.pack('6IQ', pid, 0, 0, 0, 0, 0, 0))
        ioctl(fd, IOWR(0xB6, 32), b)
        p = struct.unpack('6IQ', b)
        out.append(dict(id=p[0], crtc=p[1], fb=p[2], possible=p[3]))
    return out


def get_conn(fd, cid):
    # struct drm_mode_get_connector with every count 0: only the scalar fields.
    # Not DRM master, so the kernel answers from its last probe (no new probe).
    b = bytearray(80)
    struct.pack_into('I', b, 48, cid)  # connector_id
    ioctl(fd, IOWR(0xA7, 80), b)
    enc, conn_id, ctype, ctid, connection = struct.unpack_from('5I', b, 44)
    return dict(id=conn_id, encoder=enc, type=ctype, type_id=ctid, connection=connection)


def get_enc(fd, eid):
    b = bytearray(struct.pack('5I', eid, 0, 0, 0, 0))
    ioctl(fd, IOWR(0xA6, 20), b)
    e = struct.unpack('5I', b)
    return dict(id=e[0], crtc=e[2])


TYPES = {1: 'VGA', 2: 'DVI-I', 3: 'DVI-D', 10: 'DP', 11: 'HDMI-A'}
XTYPES = {'HDMI-A': 'HDMI'}  # X's modesetting driver calls HDMI-A "HDMI"


def read_state(fd, with_planes=False):
    """{'lines': report lines, 'dead': X output names on with no framebuffer}"""
    (fbs, crtcs, conns, encs), lim = get_res(fd)
    lines = ['limits ' + str(lim)]
    crtc_of = {}
    for c in conns:
        k = get_conn(fd, c)
        kname = TYPES.get(k['type'], str(k['type']))
        name = '%s-%d' % (kname, k['type_id'])
        # X names a second GPU's outputs TYPE-1-ID, e.g. DVI-D-1 -> DVI-D-1-1
        xname = '%s-1-%d' % (XTYPES.get(kname, kname), k['type_id'])
        crtc = get_enc(fd, k['encoder'])['crtc'] if k['encoder'] else 0
        lines.append('connector %-9s %-13s encoder %d -> crtc %d' % (
            name, {1: 'connected', 2: 'disconnected'}.get(k['connection'], '?'), k['encoder'], crtc))
        if crtc:
            crtc_of[crtc] = (name, xname)
    dead = []
    for c in crtcs:
        s = get_crtc(fd, c)
        name, xname = crtc_of.get(s['id'], ('unused', ''))
        lines.append('crtc %d (%s): mode %s, fb %d, x %d y %d%s' % (
            s['id'], name, s['mode'], s['fb'], s['x'], s['y'],
            '   <- ON BUT NO PICTURE' if s['valid'] and not s['fb'] else ''))
        if s['valid'] and not s['fb'] and xname:
            dead.append(xname)
    if with_planes:
        for p in get_planes(fd):
            if p['crtc'] or p['fb']:
                lines.append('plane %d on crtc %d: %s' % (
                    p['id'], p['crtc'], get_fb(fd, p['fb']) if p['fb'] else 'NO FRAMEBUFFER'))
    return dict(lines=lines, dead=dead)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    card = args[0] if args else GTX670_CARD
    fd = open_card(card)
    st = read_state(fd, with_planes=True)
    if '--dead' in sys.argv[1:]:
        if st['dead']:
            print('\n'.join(st['dead']))
    else:
        print(card + ' ' + st['lines'][0])
        print('\n'.join(st['lines'][1:]))


if __name__ == '__main__':
    main()
