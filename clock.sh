#!/bin/bash
# The GTX 670's speed. nouveau leaves the card at the level it boots at, usually
# its slowest, with the PCIe link at 2.5 GT/s (a quarter of what the slot can do).
# Every frame X sends to the 670's monitors crosses that link and goes through
# the 670's 3D engine, so at boot speed those copies are slow. That may be why a
# second 3D program on the 670 crashes X (the card has to pause X's copy for it,
# and gives up when that takes too long). Faster levels also make games faster.
#
#   sudo bash ~/Desktop/GTX670-setup/clock.sh              list the levels, show the speed now
#   sudo bash ~/Desktop/GTX670-setup/clock.sh 0f           try level 0f; it switches back after
#                                                          30 s unless you type yes
#   sudo bash ~/Desktop/GTX670-setup/clock.sh reset        back to the boot speed
#   sudo bash ~/Desktop/GTX670-setup/clock.sh at-boot 0f   use level 0f from every boot on
#   sudo bash ~/Desktop/GTX670-setup/clock.sh at-boot off  stop that
#
# Changing levels (reclocking) is experimental in nouveau: save your work
# before you try one. Only at-boot outlasts a reboot, so a reboot always puts
# the card back to boot speed. Each change is logged to clock.log next to this
# script.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GTX670="10de:1189"
LOG="$HERE/clock.log"
SERVICE=/etc/systemd/system/gtx670-clock.service
HELPER=/usr/local/libexec/gtx670-clock
TRY_SECONDS=30

note() { printf '   %s\n' "$*"; }
die()  { printf '\nStopped: %s\n' "$*" >&2; exit 1; }
log()  { printf '%s  %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

find_pstate() {  # sets ADDR (the 670's PCI address) and PSTATE (nouveau's debugfs file)
    ADDR="$(lspci -D -n -d "$GTX670" | awk 'NR == 1 { print $1 }')"
    [[ -n "$ADDR" ]] || die "there's no GTX 670 ($GTX670) in this machine"
    [[ -d /sys/kernel/debug/dri ]] || mount -t debugfs none /sys/kernel/debug 2>/dev/null || true
    PSTATE=""
    local name
    for name in /sys/kernel/debug/dri/*/name; do
        if grep -q "$ADDR" "$name" 2>/dev/null && [[ -e "${name%/name}/pstate" ]]; then
            PSTATE="${name%/name}/pstate"
            return
        fi
    done
    die "nouveau shows no speed levels for the GTX 670 at $ADDR (no pstate file under /sys/kernel/debug/dri). Is the 670 on nouveau? Run check.sh."
}

levels()  { grep -E '^[0-9a-f]{2}:' "$PSTATE" | cut -d: -f1; }
now()     { grep -E '^(AC|DC|--):' "$PSTATE" | cut -d: -f2- | sed 's/^ *//'; }
link()    { echo "$(cat "/sys/bus/pci/devices/$ADDR/current_link_speed") x$(cat "/sys/bus/pci/devices/$ADDR/current_link_width")"; }
sensors() {  # temperature and fan, from nouveau's hwmon
    local hw
    for hw in /sys/bus/pci/devices/"$ADDR"/hwmon/hwmon*; do
        [[ -r "$hw/temp1_input" ]] || continue
        printf '%s°C' "$(( $(cat "$hw/temp1_input") / 1000 ))"
        [[ -r "$hw/fan1_input" ]] && printf ', fan %s rpm' "$(cat "$hw/fan1_input")"
        return
    done
    printf 'no temperature reading'
}
status()  {
    note "speed now:  $(now)"
    note "PCIe link:  $(link)"
    note "sensors:    $(sensors)"
}
set_level() {  # set_level ID|none: nouveau reads the level as hex; "none" means boot speed
    printf '%s' "$1" > "$PSTATE"
}
valid_level() { levels | grep -qx "$1"; }

show() {
    echo "The GTX 670's speed levels ($PSTATE):"
    grep -E '^[0-9a-f]{2}:' "$PSTATE" | sed 's/^/   /'
    echo
    status
    if [[ -f "$SERVICE" ]]; then
        note "at boot:    level $(sed -n 's/^ExecStart=.* //p' "$SERVICE") ($SERVICE)"
    else
        note "at boot:    boot speed (nothing set)"
    fi
    echo
    echo "To try the fastest one: sudo bash $0 $(levels | tail -1)"
}

try() {  # try ID
    local level="${1,,}" answer since
    valid_level "$level" || die "there's no level $level. The levels are: $(levels | xargs)"
    echo "Before:"
    status
    log "try $level: before: $(now); link $(link); $(sensors)"

    # If the terminal goes away during the try (X restarting, say), go back to
    # boot speed rather than leave an untested level set.
    trap 'set_level none; log "try $level: terminal closed, back to boot speed"; exit 1' HUP TERM
    since="$(date '+%F %T')"
    echo
    echo "Switching to level $level..."
    set_level "$level" || die "nouveau refused level $level"
    sleep 3
    echo "After:"
    status
    log "try $level: after: $(now); link $(link); $(sensors)"
    local errors
    errors="$(journalctl -k --since "$since" --no-pager -o cat 2>/dev/null | grep -i nouveau || true)"
    if [[ -n "$errors" ]]; then
        echo "nouveau logged this while switching:"
        sed 's/^/   /' <<<"$errors"
        log "try $level: kernel: $(tr '\n' '|' <<<"$errors")"
    fi
    echo
    echo "Check the 670's monitors (the left and right ones): is the picture still right?"
    if read -r -t "$TRY_SECONDS" -p "Type yes and press Enter within $TRY_SECONDS s to keep level $level until the next reboot: " answer &&
            [[ "$answer" == yes ]]; then
        trap - HUP TERM
        log "try $level: kept until reboot"
        echo
        echo "Kept. A reboot puts it back to boot speed. If it holds up, make it stay:"
        echo "   sudo bash $0 at-boot $level"
    else
        echo
        set_level none
        trap - HUP TERM
        log "try $level: not kept, back to boot speed"
        echo "Back to boot speed:"
        status
    fi
}

at_boot() {  # at_boot ID|off
    if [[ "$1" == off ]]; then
        if [[ -f "$SERVICE" ]]; then
            systemctl disable gtx670-clock.service >/dev/null 2>&1 || true
            rm -f "$SERVICE" "$HELPER"
            systemctl daemon-reload
            log "at-boot: off"
            note "removed $SERVICE and $HELPER: the 670 starts at boot speed again"
        else
            note "nothing was set at boot"
        fi
        return
    fi
    local level="${1,,}"
    valid_level "$level" || die "there's no level $level. The levels are: $(levels | xargs)"
    grep -q "try $level: kept until reboot" "$LOG" 2>/dev/null ||
        note "Note: clock.log shows no kept try of level $level yet (sudo bash $0 $level)."
    install -D -m 755 /dev/stdin "$HELPER" <<EOF
#!/bin/bash
# Sets the GTX 670 ($ADDR) to a nouveau speed level at boot.
# Written by $HERE/clock.sh at-boot; remove it with: sudo bash $HERE/clock.sh at-boot off
level="\${1:?level}"
for _ in \$(seq 20); do  # nouveau may still be loading: wait up to 20 s
    for name in /sys/kernel/debug/dri/*/name; do
        if grep -q "$ADDR" "\$name" 2>/dev/null && [[ -e "\${name%/name}/pstate" ]]; then
            printf '%s' "\$level" > "\${name%/name}/pstate" || exit 1
            echo "GTX 670 at level \$level: \$(grep -E '^(AC|DC|--):' "\${name%/name}/pstate" | cut -d: -f2-)"
            exit 0
        fi
    done
    sleep 1
done
echo "nouveau shows no speed levels for the GTX 670 ($ADDR); left at boot speed" >&2
exit 1
EOF
    cat > "$SERVICE" <<EOF
# Written by $HERE/clock.sh at-boot; remove it with: sudo bash $HERE/clock.sh at-boot off
[Unit]
Description=GTX 670 speed level (nouveau)
After=sys-kernel-debug.mount
Before=display-manager.service

[Service]
Type=oneshot
SyslogIdentifier=gtx670-clock
ExecStart=$HELPER $level

[Install]
WantedBy=multi-user.target
EOF
    chmod 644 "$SERVICE"
    systemctl daemon-reload
    systemctl enable gtx670-clock.service >/dev/null 2>&1
    log "at-boot: level $level"
    note "wrote $SERVICE and $HELPER: level $level from the next boot on"
    note "it logs to: journalctl -b -t gtx670-clock"
}

main() {
    [[ $EUID -eq 0 ]] || die "it needs root: sudo bash $0 $*"
    find_pstate
    # The log lives in your folder: keep it yours.
    trap '[[ -f "$LOG" ]] && chown "${SUDO_USER:-root}:" "$LOG" 2>/dev/null' EXIT
    case "${1:-}" in
        "")      show ;;
        reset)   set_level none; log "reset to boot speed"; echo "Back to boot speed:"; status ;;
        at-boot) at_boot "${2:?say a level, or off: sudo bash $0 at-boot 0f}" ;;
        *)       try "$1" ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
