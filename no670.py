#!/usr/bin/env python3
"""Run a command that cannot open the given device files (Landlock, kernel-enforced).
A diagnostic aid: test what a program would do to the 670 without letting it
reach the card. Pair it with strace -f -k to see which library tries.

    python3 -I ~/Desktop/GTX670-setup/no670.py /dev/dri/renderD128 /dev/dri/card1 -- cmd args...

Read/write of regular and device files is allowed everywhere except the listed
paths. Opening a listed path fails with EACCES, whatever the process does.
"""
import ctypes, os, sys

SYS_create_ruleset, SYS_add_rule, SYS_restrict_self = 444, 445, 446
READ_FILE, WRITE_FILE = 1 << 2, 1 << 1
HANDLED = READ_FILE | WRITE_FILE
PATH_BENEATH = 1
PR_SET_NO_NEW_PRIVS = 38

libc = ctypes.CDLL(None, use_errno=True)
libc.syscall.restype = ctypes.c_long


class RulesetAttr(ctypes.Structure):
    _fields_ = [("handled_access_fs", ctypes.c_uint64)]


class PathBeneath(ctypes.Structure):
    _pack_ = 1
    _fields_ = [("allowed_access", ctypes.c_uint64), ("parent_fd", ctypes.c_int32)]


def check(ret, what):
    if ret < 0:
        err = ctypes.get_errno()
        sys.exit(f"no670: {what}: {os.strerror(err)}")
    return ret


sep = sys.argv.index("--")
blocked = {os.path.realpath(p) for p in sys.argv[1:sep]}
cmd = sys.argv[sep + 1:]

attr = RulesetAttr(HANDLED)
rs = check(libc.syscall(SYS_create_ruleset, ctypes.byref(attr), ctypes.sizeof(attr), 0), "create_ruleset")


def allow(path):
    try:
        fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
    except OSError:
        return
    access = HANDLED
    rule = PathBeneath(access, fd)
    check(libc.syscall(SYS_add_rule, rs, PATH_BENEATH, ctypes.byref(rule), 0), f"add_rule {path}")
    os.close(fd)


def allow_all_but(directory):
    """Allow everything under directory except the blocked paths."""
    for name in os.listdir(directory):
        path = os.path.join(directory, name)
        # A link needs no rule: the kernel checks the file it leads to. And
        # /dev/stdin and the like lead to pipes, which can't take one.
        if path in blocked or os.path.islink(path):
            continue
        if any(b.startswith(path + "/") for b in blocked):
            allow_all_but(path)
        else:
            allow(path)


allow_all_but("/")
check(libc.prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0), "no_new_privs")
check(libc.syscall(SYS_restrict_self, rs, 0), "restrict_self")

for b in blocked:
    try:
        os.close(os.open(b, os.O_RDWR))
        sys.exit(f"no670: {b} still opens: refusing to run")
    except PermissionError:
        pass
os.execvp(cmd[0], cmd)
