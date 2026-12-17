#!/bin/bash
# Gives a monitor on the GTX 670 its picture back when it shows black (and
# white static around the mouse pointer) while the 670's other monitors work.
# No sudo.
#
#   bash ~/Desktop/GTX670-setup/heal-670.sh            check, and fix if needed
#   bash ~/Desktop/GTX670-setup/heal-670.sh --check    only check (exit 1 = broken)
#   bash ~/Desktop/GTX670-setup/heal-670.sh --install  heal on its own: starts
#        heal-670-watch.py now and at every login (~/.config/autostart)
#   bash ~/Desktop/GTX670-setup/heal-670.sh --undo     stop that
#
# Why: the 670's monitors show parts of one shared buffer, but X's modesetting
# driver (xserver 21.1; same code in upstream master) gives each monitor its
# own framebuffer id for that buffer. When X re-sets one of them, it first
# deletes the id it made LAST, whichever monitor uses it. The kernel then takes
# the picture away from that monitor: it keeps its signal and shows black.
# With the pointer near it, nouveau shows the start of video memory (the white
# static) and draws the pointer on top. Windows on it can't be seen.
# It happens whenever something re-sets a 670 monitor after the last one was
# set: login (LXQt re-applies its monitor layout), Monitor Settings, xrandr.
#
# Fix: switch the dark monitor to a narrower mode and back. A change in width
# makes X rebuild the 670's buffer and re-set every monitor on it with a new
# id. The new buffer starts black, so xrefresh then repaints the desktop.
# The 670's monitors flicker for about 3 seconds. Each step goes to heal-670.log.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HERE/heal-670.log"
CARD=/dev/dri/by-path/pci-0000:0c:00.0-card   # the GTX 670 (nouveau)
WATCH="$HERE/heal-670-watch.py"

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
dead_heads() { python3 -I "$HERE/kms-state.py" "$CARD" --dead; }

# --install / --undo act for this user, or for sudo's user (undo-gpu.sh)
user="${SUDO_USER:-$USER}"
home="$(getent passwd "$user" | cut -d: -f6)"
AUTOSTART="$home/.config/autostart/gtx670-heal.desktop"
stop_watch() {
    if pkill -u "$user" -f "python3 -I $WATCH"; then log "stopped the running heal-670-watch.py"; fi
}

check_only=""
case "${1:-}" in
    "") ;;
    --check) check_only=1 ;;
    --install)
        [[ $EUID -ne 0 ]] || { echo "heal-670.sh --install: run it without sudo" >&2; exit 2; }
        mkdir -p "$(dirname "$AUTOSTART")"
        printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=GTX 670 monitor heal' \
            'Comment=Gives a GTX 670 monitor its picture back when X drops it (heal-670.sh --undo removes this)' \
            "Exec=python3 -I $WATCH" 'NoDisplay=true' > "$AUTOSTART"
        log "installed $AUTOSTART: heal-670-watch.py starts at every login"
        if [[ -n "${DISPLAY:-}" ]]; then
            stop_watch
            setsid -f python3 -I "$WATCH" </dev/null >/dev/null 2>&1
            sleep 1
            if pgrep -u "$user" -f "python3 -I $WATCH" >/dev/null; then
                log "heal-670-watch.py is running now"
            else
                log "error: heal-670-watch.py didn't start; try: python3 -I $WATCH"; exit 1
            fi
        fi
        exit 0 ;;
    --undo)
        if [[ -f "$AUTOSTART" ]]; then rm -f "$AUTOSTART"; log "removed $AUTOSTART"; fi
        stop_watch
        exit 0 ;;
    -h|--help) sed -n '2,/^set -uo/{/^set -uo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
    *) echo "heal-670.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
esac

if [[ -z "${DISPLAY:-}" ]]; then
    echo "heal-670.sh: run it from the desktop (no DISPLAY here)" >&2; exit 2
fi
if ! dead="$(dead_heads)"; then
    log "error: can't read the 670's display state from $CARD"; exit 2
fi
if [[ -z "$dead" ]]; then
    log "ok: every monitor on the 670 has a picture"; exit 0
fi
log "no picture on: $(tr '\n' ' ' <<<"$dead")"
[[ -n "$check_only" ]] && exit 1

out="$(head -n 1 <<<"$dead")"
xr="$(xrandr)"
xv="$(xrandr --verbose)"
geom="$(grep -m1 "^$out connected" <<<"$xr" | grep -oE '[0-9]+x[0-9]+\+[0-9]+\+[0-9]+')"
if [[ -z "$geom" ]]; then
    log "error: X has no enabled output $out; nothing changed"; exit 1
fi
mode="${geom%%+*}"                      # 1280x1024
pos="${geom#*+}"; pos="${pos/+/x}"      # 7200x0
fb="$(sed -n 's/.*current \([0-9]*\) x \([0-9]*\),.*/\1x\2/p' <<<"$xr")"
# the exact current mode, by its id (two modes can share a name and rate)
modeid="$(awk -v o="$out" '$1 == o { f = 1; next } f && /^[^ \t]/ { exit }
    f && /\*current/ { if (match($0, /\(0x[0-9a-f]+\)/)) print substr($0, RSTART + 1, RLENGTH - 2); exit }' <<<"$xv")"
# the first mode in its list with another width: the next one down
alt="$(awk -v o="$out" -v w="${mode%x*}" '$1 == o { f = 1; next } f && /^[^ \t]/ { exit }
    f { split($1, a, "x"); if (a[1] != w) { print $1; exit } }' <<<"$xr")"
if [[ -z "$modeid" || -z "$alt" || -z "$fb" ]]; then
    log "error: couldn't read $out's modes from xrandr (mode id '$modeid', other width '$alt', screen '$fb'); nothing changed"
    exit 1
fi

log "re-setting $out: $alt for 2 s, then back to $mode (mode $modeid) at $pos; screen stays $fb"
if ! xrandr --fb "$fb" --output "$out" --mode "$alt" --pos "$pos"; then
    log "error: xrandr refused $alt on $out; nothing changed"; exit 1
fi
sleep 2
if ! xrandr --fb "$fb" --output "$out" --mode "$modeid" --pos "$pos"; then
    log "error: xrandr refused to put $out back to $mode: set it in Monitor Settings"; exit 1
fi
sleep 1
xrefresh
sleep 1

dead="$(dead_heads)"
if [[ -z "$dead" ]]; then
    log "fixed: every monitor on the 670 has a picture again"
else
    log "still no picture on: $(tr '\n' ' ' <<<"$dead") (details: python3 -I $HERE/kms-state.py)"
    exit 1
fi
