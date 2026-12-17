#!/bin/bash
# Can a game render on the GTX 670 while X uses the 670 for its monitors?
# Step 1 repeats what froze X on 2026-12-16 13:19 (a Vulkan program probing the
# 670). Step 2 keeps the 670's 3D engine busy for 20 s next to X with gpu-load
# (no window, so presenting through the NVIDIA X screen can't get in the way).
#
#   bash ~/Desktop/GTX670-setup/context-test.sh
#
# Save your work first. On kernel 6.8.0-55 this froze or crashed X three times on
# 2026-12-16: a second 3D context on the 670 next to X's own stops X's channel.
# On 6.8.0-155 (14:24) step 1 passed, and step 2 crashed X within a second
# (CTXSW_TIMEOUT), which logged you out. With NVIDIA's firmware (fw.sh, 15:09)
# there was no timeout and X kept running, but NVIDIA's FECS raised an
# interrupt nouveau doesn't handle, X's channel lost its state (ILLEGAL_CLASS)
# and stalled (nv50cal_space: -16): the 670's monitors froze and X spun a CPU
# core until a reboot. Run it again only after something changed.
# OpenGL isn't tested: it can't reach the 670 on this desktop (see on-670).
# Each step goes to context-test.log next to this script as it happens, so the
# result survives a crash. No sudo needed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GTX670="10de:1189"
LOG="$HERE/context-test.log"
SECONDS_TO_RUN=20

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }

on670="$(command -v on-670 || echo "$HERE/on-670")"
[[ -x "$on670" ]] || { echo "on-670 isn't installed (expected $HERE/on-670)" >&2; exit 1; }
command -v vulkaninfo >/dev/null ||
    { echo "vulkaninfo is missing: sudo apt install vulkan-tools" >&2; exit 1; }
if [[ ! -x "$HERE/gpu-load" || "$HERE/gpu-load.c" -nt "$HERE/gpu-load" ]]; then
    gcc -O2 -Wall -o "$HERE/gpu-load" "$HERE/gpu-load.c" -lvulkan ||
        { echo "couldn't build gpu-load (needs gcc and libvulkan-dev)" >&2; exit 1; }
fi
[[ -n "${DISPLAY:-}" ]] || { echo "Run it in a terminal on the desktop (no DISPLAY here)." >&2; exit 1; }

addr="$(lspci -D -n -d "$GTX670" | awk 'NR == 1 { print $1 }')"
link="$(cat "/sys/bus/pci/devices/$addr/current_link_speed" 2>/dev/null) x$(cat "/sys/bus/pci/devices/$addr/current_link_width" 2>/dev/null)"

echo "This puts a second 3D program on the GTX 670 for $SECONDS_TO_RUN seconds."
echo "If the 670 still can't take a second 3D program, X restarts: save your work first."
echo "If the screen freezes instead: hold Alt and PrtSc, then press S, U, B about a second"
echo "apart. That writes the disks, makes them read-only and reboots: safer than the reset button."
read -r -p "Type go and press Enter to start: " answer
[[ "$answer" == go ]] || { echo "Not started."; exit 0; }

since="$(date '+%F %T')"
echo >> "$LOG"
fw="nouveau's own ctxsw firmware"
[[ -e /etc/modprobe.d/gtx670-grfw.conf ]] && fw="NVIDIA's ctxsw firmware (fw.sh)"
log "start: kernel $(uname -r), the 670's PCIe link $link, $fw"

log "step 1: on-670 --vulkan vulkaninfo --summary"
info="$(timeout 20 "$on670" --vulkan vulkaninfo --summary 2>&1)"
driver="$(grep -m1 'driverName' <<<"$info" | cut -d= -f2- | sed 's/^ *//')"
device="$(grep -m1 'deviceName' <<<"$info" | cut -d= -f2- | sed 's/^ *//')"
log "step 1: driver: ${driver:-none}; device: ${device:-none}"
if [[ "$driver" != *NVK* ]]; then
    log "result: NVK found no GPU, so nothing ran on the 670"
    grep -iE 'error|fail|warn' <<<"$info" | head -5 | while read -r line; do log "   $line"; done
    exit 1
fi

log "step 2: on-670 --vulkan gpu-load $SECONDS_TO_RUN"
"$on670" --vulkan "$HERE/gpu-load" "$SECONDS_TO_RUN" 2>&1 | while read -r line; do log "   $line"; done
status=${PIPESTATUS[0]}
log "step 2: gpu-load exit $status (0 = ran the whole time, 3 = the 670 hung, 4 = device lost)"

# X's channel can break a moment after the test program's, so wait before looking.
sleep 5
errors="$(journalctl -k --since "$since" --no-pager -o cat 2>/dev/null |
          grep -iE 'nouveau.*(SCHED_ERROR|killed|TRAP|fault|error|cal_space|ILLEGAL_CLASS|FECS)' || true)"
if [[ -n "$errors" ]]; then
    # One line per kind of error, with how many times it came.
    sed -E 's/warp [0-9a-f]+/warp N/; s/GPC[0-9]+\/TPC[0-9]+/GPCn\/TPCn/; s/(mthd|data) [0-9a-f]+/\1 N/g' <<<"$errors" |
        awk '{ n[$0]++; if (n[$0] == 1) order[++k] = $0 } END { for (i = 1; i <= k; i++) printf "%5dx %s\n", n[order[i]], order[i] }' |
        while read -r line; do log "kernel: $line"; done
    if grep -qE 'Xorg\[[0-9]+\].*(ILLEGAL_CLASS|cal_space|killed)|ILLEGAL_CLASS ch [0-9]+ \[[0-9a-f]+ Xorg' <<<"$errors"; then
        log "result: failed. X's own channel on the 670 broke (above): the 670's monitors stop updating. Reboot."
    elif ! pgrep -x Xorg >/dev/null; then
        log "result: failed. X stopped"
    else
        log "result: X's channel is fine, but the 670 logged errors (above)"
    fi
    exit 1
fi
if [[ $status -ne 0 ]]; then
    log "result: X survived, but gpu-load didn't run to the end (exit $status)"
    exit 1
fi
log "result: passed. A second 3D program ran on the 670 next to X, with no driver errors"
