#!/bin/bash
# Keeps the Dell 1908FP lit at every boot: forces the GTX 670's DVI-D port on
# and hands it the monitor's own EDID, with two kernel boot options.
#
#   sudo bash ~/Desktop/GTX670-setup/keep-1908.sh          install, then reboot
#   sudo bash ~/Desktop/GTX670-setup/keep-1908.sh --undo   remove, then reboot
#
# Why: force-1908.sh showed on 2026-12-16 at 20:08 that the 1908FP works.
# Forced on with its EDID, it locked onto the signal (1280x1024, 75 Hz).
# nouveau just never finds it by itself. In kernel 6.8 it trusts a DVI port's
# hotplug pin (pin 16) alone: pin low means empty, and it doesn't look on the
# DDC line, though a comment in its code says it should. The 1908FP's pin reads
# low, likely because the monitor only raises it while awake on its DVI input;
# with no signal it sleeps or shows its VGA input, so it never does: a loop.
# When the pin did read high (02:53 and 14:09), nouveau still couldn't read the
# EDID through that port ("DDC responded, but no EDID"), while the 1908FP's
# EDID answers fine on the 670's DDC line 0008: the card's BIOS table likely
# names another line for the port. force-1908.sh's force lasts only until a
# reboot; this one stays:
#   video=DVI-D-1:e                                  the port is always on
#   drm.edid_firmware=DVI-D-1:edid/dell-1908fp.bin   with the 1908FP's EDID
# The EDID goes to /lib/firmware/edid/dell-1908fp.bin and the options to
# /etc/default/grub.d/gtx670-1908.cfg; update-grub adds them to the boot
# menu's normal entries (not the recovery ones). nouveau isn't in the
# initramfs, so the EDID is read from the disk, and the initramfs isn't touched.
#
# The port then counts as connected even with nothing plugged in: run --undo
# if the 1908FP goes away.
#
# If a boot goes wrong: pick "Advanced options" > a "(recovery mode)" entry in
# the boot menu (it boots without these options), or press e on the normal
# entry, delete the two options from the line that starts with "linux" and
# press Ctrl+X. Then run --undo.
set -euo pipefail
if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then
    sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"
    exit 0
fi
[[ $EUID -eq 0 ]] || { echo "It needs root: sudo bash $0" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HERE/keep-1908.log"
EDID_SRC="$HERE/dell-1908fp.edid"   # saved from the 1908FP itself (force-1908.sh's session)
EDID_NAME="dell-1908fp.bin"
EDID_DEST="/lib/firmware/edid/$EDID_NAME"
PORT="DVI-D-1"                      # nouveau's name for the 670's DVI-D port
CFG="/etc/default/grub.d/gtx670-1908.cfg"
OPTIONS="video=$PORT:e drm.edid_firmware=$PORT:edid/$EDID_NAME"
GRUB_CFG="/boot/grub/grub.cfg"

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
in_menu() { grep -c "drm.edid_firmware=$PORT:" "$GRUB_CFG" || true; }

echo >> "$LOG"
case "${1:-}" in
    "") ;;
    --undo)
        rm -f "$CFG" "$EDID_DEST"
        rmdir /lib/firmware/edid 2>/dev/null || true
        update-grub 2>&1 | tail -1
        if (($(in_menu) > 0)); then
            log "undo: update-grub ran, but $GRUB_CFG still has the options: look for them in /etc/default/grub"
            exit 1
        fi
        log "undo: the boot options and the EDID are gone. Reboot to apply."
        exit 0
        ;;
    *) echo "keep-1908.sh: unknown option $1 (--undo, or nothing)" >&2; exit 2 ;;
esac

# The EDID must be the 1908FP's, whole and valid.
if ! python3 -I - "$EDID_SRC" <<'EOF'
import sys
try:
    e = open(sys.argv[1], "rb").read()
except OSError:
    sys.exit(1)
ok = len(e) == 128 and e[:8] == bytes.fromhex("00ffffffffffff00") and sum(e) % 256 == 0
sys.exit(0 if ok and b"1908FP" in e else 1)
EOF
then
    log "stopped: $EDID_SRC is missing or isn't the 1908FP's EDID"
    exit 1
fi

# Another forced port or EDID elsewhere in the boot options would clash.
others="$(grep -lE 'video=|edid_firmware' /etc/default/grub /etc/default/grub.d/*.cfg 2>/dev/null | grep -vx "$CFG" || true)"
if [[ -n "$others" ]]; then
    log "stopped: $others already sets video= or edid_firmware; merge by hand"
    exit 1
fi

log "installing: $OPTIONS"
install -D -m 644 "$EDID_SRC" "$EDID_DEST"
cat > "$CFG" <<EOF
# From $HERE/keep-1908.sh: drive the Dell 1908FP on the GTX 670's
# $PORT port, which nouveau can't detect. Remove it with:
#   sudo bash $HERE/keep-1908.sh --undo
GRUB_CMDLINE_LINUX_DEFAULT="\$GRUB_CMDLINE_LINUX_DEFAULT $OPTIONS"
EOF
update-grub 2>&1 | tail -1
n="$(in_menu)"
if ((n == 0)); then
    log "stopped: update-grub didn't put the options in $GRUB_CFG"
    exit 1
fi
log "done: $n boot menu entries have the options. Reboot to apply."
