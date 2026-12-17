#!/usr/bin/env python3
"""
fstab-fix.py: /etc/fstab without its duplicate, its broken label line, or a
removable disk that holds up the boot when it is unplugged.

  fstab-fix.py IN OUT        write the fixed copy of IN to OUT, say what changed
  fstab-fix.py --find-media  print the Media partition, or exit 1 if it is unplugged

install.sh runs it. Nothing here writes /etc/fstab itself.

What it fixes, and nothing else:
  * A mount point listed more than once: the first line stays, the others go.
    /media/justin/Media was on both /dev/sdc2 and /dev/sdd2, and systemd refuses
    the second ("Duplicate entry in '/etc/fstab'?").
  * Media by UUID instead of /dev/sdc2: USB disks swap sdX names from boot to
    boot. The UUID comes from the NTFS partition on the Seagate ST3320620AS, so
    that disk must be plugged in; without it the line keeps its device name.
  * A label with spaces, written as is: "LABEL=HonestRepair Server 1" reads as
    a label "HonestRepair" and a mount point "Server", so every tool skipped the
    line. fstab spells a space \\040.
  * nofail on those two removable disks: without it, every boot with the disk
    unplugged waited 90 seconds for it (several times over on 2026-12-16).
"""

import json
import re
import subprocess
import sys

MEDIA_MOUNT = "/media/justin/Media"
MEDIA_MODEL = "ST3320620AS"  # the Seagate the Media partition is on
REMOVABLE_MOUNTS = {MEDIA_MOUNT, "/mnt"}
NOFAIL_NOTE = "nofail: the boot doesn't wait for it when it is unplugged."
MULTI_OK = {"none", "swap"}  # mount points that may appear more than once


def unescape(text):
    return re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), text)


def escape(text):
    return text.replace("\\", "\\134").replace(" ", "\\040").replace("\t", "\\011")


def find_media():
    """(path, uuid) of the NTFS partition on the Seagate, or None if it isn't plugged in."""
    try:
        out = subprocess.run(["lsblk", "-J", "-p", "-o", "PATH,TYPE,MODEL,FSTYPE,UUID"],
                             capture_output=True, text=True, check=True).stdout
        disks = json.loads(out)["blockdevices"]
    except (OSError, subprocess.SubprocessError, ValueError, KeyError):
        return None
    found = []
    for disk in disks:
        if MEDIA_MODEL not in (disk.get("model") or ""):
            continue
        for part in disk.get("children") or []:
            if part.get("fstype") == "ntfs" and part.get("uuid"):
                found.append((part["path"], part["uuid"]))
    if len(found) > 1:  # fstab had partition 2
        found = [p for p in found if p[0].endswith("2")] or found
    return found[0] if len(found) == 1 else None


def line_of(fields):
    """An fstab line in the file's own column layout."""
    fields = fields + ["auto", "defaults", "0", "0"][len(fields) - 2:]
    source, mount, fstype, options, dump, passno = fields[:6]
    return f"{source:<43} {mount:<21} {fstype:<6} {options:<12} {dump} {passno}"


def with_nofail(fields):
    fields = (fields + ["defaults", "0", "0"][len(fields) - 3:])[:6]
    options = fields[3].split(",")
    if "nofail" not in options:
        fields[3] = ",".join(options + ["nofail"])
    return fields


def fix(lines, media):
    out, changes, seen = [], [], set()

    def add_note(note):
        if not (out and out[-1].strip() == f"# {note}"):
            out.append(f"# {note}")

    for line in lines:
        text = line.strip()
        if not text or text.startswith("#"):
            out.append(line)
            continue
        fields = text.split()
        changed = False

        # LABEL=HonestRepair Server 1 /mnt ...: the label runs up to the mount point.
        if fields[0].startswith(("LABEL=", "PARTLABEL=")) and len(fields) > 6:
            at = next((i for i in range(1, len(fields)) if fields[i].startswith("/")), None)
            if at is not None and len(fields) - at <= 5:
                key, _, label = " ".join(fields[:at]).partition("=")
                fields = [f"{key}={escape(label)}"] + fields[at:]
                changes.append(f'label "{label}" written with \\040 for its spaces')
                add_note(f'The label is "{label}": \\040 is a space. {NOFAIL_NOTE}')
                changed = True

        if len(fields) < 2:
            out.append(line)
            continue
        mount = unescape(fields[1])
        if mount in seen and mount not in MULTI_OK:
            changes.append(f"removed the duplicate {mount} line: {text}")
            continue
        seen.add(mount)

        if mount == MEDIA_MOUNT:
            if media and fields[0] != f"UUID={media[1]}":
                changes.append(f"{mount} by UUID={media[1]} (now {media[0]}) instead of {fields[0]}")
                fields[0] = f"UUID={media[1]}"
                changed = True
            add_note(f"Seagate {MEDIA_MODEL} (USB), NTFS. {NOFAIL_NOTE}")

        if (mount in REMOVABLE_MOUNTS and len(fields) >= 3
                and "nofail" not in (fields[3:4] or [""])[0].split(",")):
            fields = with_nofail(fields)
            changes.append(f"{mount}: nofail added")
            changed = True

        out.append(line_of(fields) if changed else line)
    return out, changes


def main():
    if sys.argv[1:] == ["--find-media"]:
        media = find_media()
        if media:
            print(f"{media[0]} UUID={media[1]}")
        sys.exit(0 if media else 1)
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as f:
        lines = f.read().splitlines()
    media = find_media()
    out, changes = fix(lines, media)
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    if not media:
        print(f"  The {MEDIA_MODEL} disk isn't plugged in, so Media keeps its device name.")
    for change in changes:
        print(f"  {change}")
    if not changes:
        print("  nothing to change")


if __name__ == "__main__":
    main()
