#!/bin/bash
# Makes nouveau run NVIDIA's own context-switch firmware on the GTX 670's
# graphics engine, instead of nouveau's home-made one.
#
#   sudo bash ~/Desktop/GTX670-setup/fw.sh          install it, then reboot
#   sudo bash ~/Desktop/GTX670-setup/fw.sh --undo   back to nouveau's own, then reboot
#
# Why: every X crash on 2026-12-16 came when a second program put 3D work on
# the 670 next to X. At 14:24 the kernel said "SCHED_ERROR 0a [CTXSW_TIMEOUT]":
# the card didn't finish switching between X's context and the other one in
# time, and nouveau killed X's channel. Two small processors on the card
# (FECS and GPCCS) do that switch, running firmware the driver loads. For
# Kepler, nouveau writes its own; with nouveau.config=NvGrUseFW=1 it loads
# NVIDIA's instead, from /lib/firmware/nouveau/nve4_fuc409c, nve4_fuc409d
# (FECS) and nve4_fuc41ac, nve4_fuc41ad (GPCCS). In fd.o bug 93629 (GK106,
# the same error), the reporter saw no crashes with NVIDIA's firmware, though
# a later comment there doubts that test. A long shot.
#
# The four files come from NVIDIA's 325.15 driver through envytools'
# extract_firmware.py (a 2013 driver: Kepler's firmware is in it). NVIDIA
# doesn't allow passing them on, so they stay in firmware/ next to this script
# and in /lib/firmware/nouveau.
#
# If a file is missing or bad, nouveau logs "gr: failed to load fuc409c" and
# quietly goes on with its own firmware. check.sh looks for that.
#
# If X doesn't come back after the reboot: press Ctrl+Alt+F3, log in, run
#   sudo bash ~/Desktop/GTX670-setup/fw.sh --undo
# and reboot. If even that screen stays dark: in the boot menu press e, add
#   modprobe.blacklist=nouveau
# to the end of the line that starts with "linux", press Ctrl+X (the 670's
# monitors stay dark for that boot), then run the --undo line.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "It needs root: sudo bash $0" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/firmware"
DEST=/lib/firmware/nouveau
CONF=/etc/modprobe.d/gtx670-grfw.conf
FILES=(nve4_fuc409c nve4_fuc409d nve4_fuc41ac nve4_fuc41ad)
LOG="$HERE/fw.log"

exec > >(tee -a "$LOG") 2>&1
echo
echo "$(date '+%F %T')  fw.sh ${1:-install}, kernel $(uname -r)"
[[ -n "${SUDO_USER:-}" ]] && chown "$SUDO_USER:" "$LOG" 2>/dev/null || true

if [[ "${1:-}" == --undo ]]; then
    if [[ -e "$CONF" ]]; then rm -f "$CONF"; echo "removed $CONF"; fi
    for f in "${FILES[@]}"; do
        if [[ -e "$DEST/$f" ]]; then rm -f "$DEST/$f"; echo "removed $DEST/$f"; fi
    done
    rmdir "$DEST" 2>/dev/null || true
    echo "Done. Reboot to go back to nouveau's own firmware."
    exit 0
fi

# 1. The four files, as extract_firmware.py wrote them. It pads code (the "c"
#    files) to whole 512-byte blocks; data is whole 32-bit words.
for f in "${FILES[@]}"; do
    [[ -s "$SRC/$f" ]] || { echo "STOP  $SRC/$f is missing or empty" >&2; exit 1; }
    size=$(stat -c %s "$SRC/$f")
    case "$f" in
        *c) (( size % 512 == 0 )) || { echo "STOP  $f is $size bytes, not whole 512-byte blocks" >&2; exit 1; } ;;
        *d) (( size % 4 == 0 ))   || { echo "STOP  $f is $size bytes, not whole 32-bit words" >&2; exit 1; } ;;
    esac
done
(cd "$SRC" && sha256sum "${FILES[@]}") | sed 's/^/       /'

# 2. Nothing else may set nouveau's config option, or the two would fight.
others="$(grep -lsE '^[[:space:]]*options[[:space:]]+nouveau\b.*\bconfig=' \
            /etc/modprobe.d/*.conf /usr/lib/modprobe.d/*.conf /run/modprobe.d/*.conf |
          grep -vxF "$CONF" || true)"
if [[ -n "$others" ]]; then
    echo "STOP  these already set nouveau's config option; merge NvGrUseFW=1 into them by hand:" >&2
    sed 's/^/       /' <<<"$others" >&2
    exit 1
fi
grep -q 'nouveau.config=' /proc/cmdline &&
    echo "note  the kernel command line sets nouveau.config too: $(grep -o 'nouveau.config=[^ ]*' /proc/cmdline)"

# 3. nouveau must load from the disk, not the initramfs: the initramfs would
#    have neither the firmware nor this option. install.sh made sure of that.
for img in /boot/initrd.img-*; do
    if lsinitramfs "$img" 2>/dev/null | grep -q '/nouveau\.ko'; then
        echo "STOP  $img contains nouveau; that boot wouldn't see the firmware." >&2
        echo "      Take nouveau out of the initramfs first (see install.sh)." >&2
        exit 1
    fi
done
echo "ok    no initramfs contains nouveau, so it loads from the disk"

# 4. Install.
mkdir -p "$DEST"
for f in "${FILES[@]}"; do
    install -m 0644 -o root -g root "$SRC/$f" "$DEST/$f"
done
echo "ok    copied ${FILES[*]} to $DEST"
cat > "$CONF" <<EOF
# Written by $HERE/fw.sh: the GTX 670 runs NVIDIA's own
# context-switch firmware ($DEST/nve4_fuc4*), not nouveau's.
# Undo: sudo bash $HERE/fw.sh --undo
options nouveau config=NvGrUseFW=1
EOF
chmod 644 "$CONF"
echo "ok    wrote $CONF"
modprobe -c | grep -E '^options nouveau' | sed 's/^/      modprobe now gives: /'

echo
echo "Done. Reboot, then:"
echo "  bash $HERE/check.sh            (look at \"Context-switch firmware\")"
echo "  bash $HERE/context-test.sh     (save your work first: at 14:24 it logged you out)"
