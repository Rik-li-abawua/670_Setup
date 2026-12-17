#!/bin/bash
# Is the Dell 1908FP alive? Forces the GTX 670's DVI-D port on, with the
# monitor's own EDID, so the card sends it a picture; turns that output on in
# X; then asks the monitor itself (DDC/CI) whether it sees a signal.
#
#   bash ~/Desktop/GTX670-setup/force-1908.sh               (asks for sudo once)
#   bash ~/Desktop/GTX670-setup/force-1908.sh --port DP-1   (if it's on the DisplayPort)
#   bash ~/Desktop/GTX670-setup/force-1908.sh --undo
#
# Why: the 1908FP's controller answers DDC/CI, set to its DVI input, but it
# reports power mode Off and 0 Hz. The port's hotplug pin (DVI pin 16) reads
# low, and nouveau 6.8 then calls a DVI port empty without looking on its DDC
# line, so the card never sends the signal that would wake the monitor. Forcing the port on breaks that
# loop. If the monitor then reports a frequency, its input works;
# if it stays at 0 Hz with a signal on the cable, its input side has failed.
#
# The 670's ports, as the kernel names them: DVI-I-1 (the U2211H), DVI-D-1 (the
# other DVI port: the default), HDMI-A-1 (the P2213), DP-1 (DisplayPort).
#
# The force lasts until the next reboot (or --undo). No change to any file
# outside this folder. Each step goes to force-1908.log.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HERE/force-1908.log"
EDID="$HERE/dell-1908fp.edid"
GPU="0000:0c:00.0"          # the GTX 670
PORT="DVI-D-1"              # nouveau's name for the port the 1908FP is in
UNDO_PORTS=(DVI-D-1 DP-1)   # the ports this script may have forced
NEXT_TO="HDMI-1-1"          # put it right of this monitor
DDC_LINE="nvkm-$GPU-bus-0008"  # the 1908FP's DDC wires

undo=""
while (($#)); do
    case "$1" in
        --undo) undo=1 ;;
        --port) PORT="${2:-}"; shift ;;
        --port=*) PORT="${1#*=}" ;;
        -h|--help) sed -n '2,/^set -uo/{/^set -uo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
        *) echo "force-1908.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done
case "$PORT" in
    DVI-D-1|DP-1) ;;
    DVI-I-1|HDMI-A-1) echo "force-1908.sh: $PORT has a working monitor on it" >&2; exit 2 ;;
    *) echo "force-1908.sh: --port is DVI-D-1 or DP-1, not '$PORT'" >&2; exit 2 ;;
esac
XOUT="${PORT/HDMI-A/HDMI}-1"  # X's name for the port: DVI-D-1-1, DP-1-1

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
die() { log "stopped: $*"; exit 1; }

# The i2c bus number changes from boot to boot; its name doesn't.
bus=""
for a in /sys/bus/i2c/devices/i2c-*; do
    [[ "$(cat "$a/name" 2>/dev/null)" == "$DDC_LINE" ]] && bus="${a##*-}"
done
status_of() { local found=(/sys/class/drm/card*-"$1"); printf '%s\n' "${found[0]}/status"; }
status_file="$(status_of "$PORT")"

monitor_reads() {  # the 1908FP's own view: power mode, horizontal and vertical frequency
    timeout 30 ddcutil --bus "$bus" getvcp d6 ac ae 2>&1 |
        sed -nE 's/^VCP code 0x(d6|ac|ae) \(([^)]*[^ )]) *\): (.*)/\2: \3/p' | paste -sd ';' | sed 's/;/; /g'
}

echo >> "$LOG"
if [[ -n "$undo" ]]; then
    log "undo: ${UNDO_PORTS[*]} off in X, back to normal detection, EDID overrides removed"
    args=()
    for port in "${UNDO_PORTS[@]}"; do
        xrandr --output "${port}-1" --off 2>/dev/null
        args+=("$port" "$(status_of "$port")")
    done
    sudo bash -c '
        gpu="$1"; shift
        while (($#)); do
            for d in /sys/kernel/debug/dri/*/; do
                grep -q "dev=$gpu" "$d/name" 2>/dev/null && [[ -e "$d/$1/edid_override" ]] &&
                    echo reset > "$d/$1/edid_override"
            done
            [[ -e "$2" ]] && echo detect > "$2"
            shift 2
        done' _ "$GPU" "${args[@]}" || die "the sudo step failed"
    for port in "${UNDO_PORTS[@]}"; do log "done: $port is $(cat "$(status_of "$port")")"; done
    exit 0
fi

command -v ddcutil >/dev/null || die "ddcutil isn't installed (sudo apt install ddcutil)"
[[ -n "$bus" ]] || die "no i2c bus named $DDC_LINE: is nouveau driving the 670?"
[[ -f "$status_file" ]] || die "no $PORT connector on the 670"
[[ -s "$EDID" ]] || die "$EDID is missing"
# A stalled X channel on the 670 (after a second 3D program) can't draw a new monitor.
if journalctl -b -k --no-pager -o cat 2>/dev/null |
        grep -qE 'Xorg\[[0-9]+\].*(ILLEGAL_CLASS|nv50cal_space|killed)|ILLEGAL_CLASS ch [0-9]+ \[[0-9a-f]+ Xorg'; then
    die "X's channel on the 670 broke earlier this boot (check.sh shows it): reboot first"
fi

log "start: $PORT is $(cat "$status_file"); the 1908FP answers DDC/CI on i2c-$bus"
before="$(monitor_reads)"
log "1908FP before: ${before:-no DDC/CI answer}"

log "forcing $PORT on with the 1908FP's EDID (sudo)"
sudo bash -c '
    done=""
    for d in /sys/kernel/debug/dri/*/; do
        if grep -q "dev=$1" "$d/name" 2>/dev/null && [[ -e "$d/$2/edid_override" ]]; then
            cat "$3" > "$d/$2/edid_override" && done=1
        fi
    done
    [[ -n "$done" ]] || { echo "no edid_override for $2 in /sys/kernel/debug/dri" >&2; exit 1; }
    echo on-digital > "$4"' _ "$GPU" "$PORT" "$EDID" "$status_file" || die "the sudo step failed"
log "$PORT is now $(cat "$status_file")"

for _ in $(seq 10); do
    xrandr | grep -q "^$XOUT connected" && break
    sleep 0.5
done
xrandr | grep -q "^$XOUT connected" || die "X doesn't show $XOUT as connected"
log "X sees $XOUT: $(xrandr | grep -A1 "^$XOUT" | tail -1 | xargs)"
xrandr --output "$XOUT" --auto --right-of "$NEXT_TO" || die "xrandr couldn't turn $XOUT on"
log "X sends a picture to $XOUT (right of $NEXT_TO). Look at the 1908FP now."

hz=0
for _ in $(seq 6); do
    sleep 2
    now="$(monitor_reads)"
    hz="$(sed -nE 's/.*Horizontal frequency: ([0-9]+) hz.*/\1/p' <<<"$now")"
    [[ "${hz:-0}" -gt 0 ]] && break
done
log "1908FP after: ${now:-no DDC/CI answer}"
if [[ "${hz:-0}" -gt 0 ]]; then
    log "result: the 1908FP locks onto the signal, so its DVI input works. If its screen stays"
    log "        dark, the backlight or panel has failed; if it shows the desktop, it was only asleep."
else
    log "result: the card sends a picture to $PORT, but the 1908FP sees no signal. If its cable"
    log "        is in that port, its DVI input side (or the cable) has failed; its controller"
    log "        still runs. If the cable is in another port, run again with --port."
fi
log "undo now, or reboot: bash $HERE/force-1908.sh --undo"
