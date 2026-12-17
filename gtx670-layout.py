#!/usr/bin/env python3
"""Turn your saved LXQt monitor layout into one xrandr command.

The login screen runs this (through /usr/local/libexec/gtx670-xsetup) so it
starts with the same layout as your desktop. Then LXQt has nothing to move when
you log in. Each move gives the GTX 670 fresh, uncleared memory to show, so
every move costs you a flash of static and a monitor re-syncing.

    gtx670-layout.py LXQT-CONF      prints the xrandr arguments, one per line

It refuses (exit 1, the reason on stdout) unless the monitors plugged in now
are exactly the ones in the saved layout. The caller then falls back to
xrandr --auto. Installed by fix-login.sh as /usr/local/libexec/gtx670-layout.
"""
import re
import struct
import subprocess
import sys

SECTION = "currentConfig"


def unescape(value):
    """QSettings writes bytes as \\0, \\xHH and plain characters."""
    out = bytearray()
    i = 0
    while i < len(value):
        char = value[i]
        if char != "\\" or i + 1 == len(value):
            out += char.encode("latin-1", "replace")
            i += 1
            continue
        nxt = value[i + 1]
        if nxt == "x":
            match = re.match(r"[0-9a-fA-F]{1,2}", value[i + 2:])
            if not match:
                raise ValueError("bad \\x escape")
            out.append(int(match.group(0), 16))
            i += 2 + len(match.group(0))
        elif nxt in "01234567":
            match = re.match(r"[0-7]{1,3}", value[i + 1:])
            out.append(int(match.group(0), 8) & 0xFF)
            i += 1 + len(match.group(0))
        else:
            out += {"n": b"\n", "t": b"\t", "r": b"\r"}.get(nxt, nxt.encode("latin-1"))
            i += 2
    return bytes(out)


def refresh_rate(value):
    """@Variant(...) holding a QMetaType::Float (135) or Double (6); None if not.

    QSettings streams it in the Qt 4.0 format: the 4-byte type, then the value.
    """
    match = re.fullmatch(r"@Variant\((.*)\)", value or "")
    if not match:
        return None
    try:
        data = unescape(match.group(1))
    except ValueError:
        return None
    if len(data) == 8 and data[:4] == b"\0\0\0\x87":
        return struct.unpack(">f", data[4:8])[0]
    if len(data) == 12 and data[:4] == b"\0\0\0\x06":
        return struct.unpack(">d", data[4:12])[0]
    return None


def saved_layout(path):
    """{index: {key: value}} from the [currentConfig] section."""
    monitors = {}
    section = None
    with open(path, encoding="utf-8", errors="replace") as conf:
        for line in conf:
            line = line.rstrip("\n")
            if line.startswith("["):
                section = line.strip("[]")
                continue
            if section != SECTION:
                continue
            match = re.match(r"settings\\(\d+)\\(\w+)=(.*)$", line)
            if match:
                monitors.setdefault(int(match.group(1)), {})[match.group(2)] = match.group(3)
    return monitors


def plugged_in():
    out = subprocess.run(["xrandr", "--query"], capture_output=True, text=True,
                         timeout=20, check=True).stdout
    return {m.group(1) for m in re.finditer(r"^(\S+) connected", out, re.M)}


def main():
    if len(sys.argv) != 2:
        print("usage: gtx670-layout.py LXQT-CONF")
        return 2
    try:
        monitors = saved_layout(sys.argv[1])
    except OSError as error:
        print(f"no saved layout: {error}")
        return 1
    saved = {m["name"]: m for m in monitors.values()
             if m.get("connected") == "true" and m.get("name")}
    if not saved:
        print(f"no saved layout in [{SECTION}] of {sys.argv[1]}")
        return 1
    try:
        now = plugged_in()
    except (OSError, subprocess.SubprocessError) as error:
        print(f"xrandr --query failed: {error}")
        return 1
    if set(saved) != now:
        print("the saved layout is for other monitors: saved "
              f"{' '.join(sorted(saved))}; plugged in now {' '.join(sorted(now))}")
        return 1

    rotations = {"1": "normal", "2": "left", "4": "inverted", "8": "right"}
    args = []
    for name in sorted(saved, key=lambda n: int(saved[n].get("xPos", "0") or 0)):
        mon = saved[name]
        args += ["--output", name]
        if mon.get("enabled") != "true":
            args.append("--off")
            continue
        try:
            width, height = int(mon["currentModeWidth"]), int(mon["currentModeHeight"])
            x, y = int(mon["xPos"]), int(mon["yPos"])
        except (KeyError, ValueError):
            print(f"the saved layout for {name} has no size or position")
            return 1
        args += ["--mode", f"{width}x{height}", "--pos", f"{x}x{y}",
                 "--rotate", rotations.get(mon.get("rotation", "1"), "normal")]
        rate = refresh_rate(mon.get("currentModeRate"))
        if rate and 20 < rate < 500:
            args += ["--rate", f"{rate:.2f}"]
        if mon.get("primary") == "true":
            args.append("--primary")
    print("\n".join(args))
    return 0


if __name__ == "__main__":
    sys.exit(main())
