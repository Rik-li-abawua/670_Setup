#!/bin/bash
# Stops the GTX 670's monitors from showing static before and during login.
#
#   sudo bash ~/Desktop/GTX670-setup/fix-login.sh      then reboot
#
# Where the static comes from: the 670's memory isn't cleared at power-on, and
# a new buffer on it holds whatever was there until something draws into it.
#  - Before X starts, nouveau's console framebuffer on the 670 is shown. The
#    console stays on the 1660 Ti, so nothing ever draws into it.
#  - SDDM starts X with "-background none": nothing is painted until the login
#    screen appears.
#  - The login screen lined the monitors up in its own order (SDDM's Xsetup),
#    and LXQt moved all four to your saved layout when you logged in. Each move
#    gives the 670 new, uncleared buffers, and the monitors re-sync.
#
# What this does:
#  1. A udev rule fills the 670's console framebuffer with black as soon as
#     nouveau makes it (/etc/udev/rules.d/71-gtx670-blank-fb.rules).
#  2. The login-screen script paints the screen black first, then sets your
#     saved LXQt layout in one go (/usr/local/libexec/gtx670-xsetup and
#     /usr/local/libexec/gtx670-layout). When you log in, LXQt finds nothing
#     to move. If the monitors plugged in don't match the saved layout, it does
#     what it did before: turns them all on and lets SDDM line them up.
#
# install.sh runs this too. Old copies of every file go to backup-<date>/.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
XSETUP=/usr/local/libexec/gtx670-xsetup
LAYOUT=/usr/local/libexec/gtx670-layout
BLANK=/usr/local/libexec/gtx670-blank-fb
UDEV_RULE=/etc/udev/rules.d/71-gtx670-blank-fb.rules
SDDM_CONF=/etc/sddm.conf.d/20-gtx670.conf
SDDM_XSETUP=/usr/share/sddm/scripts/Xsetup  # SDDM's own, used as the fallback
GTX670_VENDOR=0x10de
GTX670_DEVICE=0x1189
BACKUP="$HERE/backup-$(date +%Y%m%d-%H%M%S)"

note() { printf '   %s\n' "$*"; }
die()  { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

backup() {  # backup FILE: copy it under $BACKUP, at its full path
    [[ -e "$1" ]] || return 0
    mkdir -p "$BACKUP$(dirname "$1")"
    cp -a "$1" "$BACKUP$1"
}

put() {  # put FILE MODE < content: write FILE unless it already says that
    local tmp
    tmp="$(mktemp)"
    cat > "$tmp"
    if [[ -f "$1" ]] && cmp -s "$tmp" "$1"; then
        rm -f "$tmp"
        note "$1 is already in place"
        return
    fi
    backup "$1"
    install -D -m "$2" "$tmp" "$1"
    rm -f "$tmp"
    note "wrote $1"
}

[[ $EUID -eq 0 ]] || die "it needs root: sudo bash $0"
user="${SUDO_USER:-}"
[[ -n "$user" && "$user" != root ]] ||
    die "run it with sudo from your own account, so it knows whose monitor layout to use"
home="$(getent passwd "$user" | cut -d: -f6)"
[[ -d "$home" ]] || die "couldn't find $user's home folder"
LAYOUT_FILE="$home/.config/lxqt/lxqt-config-monitor.conf"
trap '[[ -d "$BACKUP" ]] && chown -R "$user:" "$BACKUP" 2>/dev/null' EXIT

command -v xsetroot >/dev/null || die "xsetroot is missing (sudo apt install x11-xserver-utils)"
python3 -I -c 'import struct' 2>/dev/null || die "python3 is missing"

printf '\n== Login screen: same layout as your desktop, black instead of static\n'
put "$LAYOUT" 755 < "$HERE/gtx670-layout.py"
put "$XSETUP" 755 <<EOF
#!/bin/bash
# SDDM runs this as root when it starts X, before the login screen, in place of
# its own Xsetup ($SDDM_XSETUP).
# Written by ~/Desktop/GTX670-setup/fix-login.sh; SDDM finds it through
# $SDDM_CONF.
#
# 1. Paints the screen black: SDDM starts X with "-background none", so until
#    the login screen draws, the GTX 670's monitors would show its uncleared
#    memory (static).
# 2. Links the 670's outputs to the GTX 1660 Ti's desktop if X hasn't already
#    (AutoBindGPU usually has).
# 3. Sets your saved LXQt monitor layout in one go, so nothing has to move when
#    you log in. If the monitors plugged in aren't the ones in that layout, it
#    turns every monitor on and runs SDDM's Xsetup, which lines them up from
#    the left, as before.
# What it did: journalctl -b -t gtx670-xsetup

LAYOUT_FILE="$LAYOUT_FILE"

log() { logger -t gtx670-xsetup -- "\$*" 2>/dev/null || true; }
black() { xsetroot -solid black 2>/dev/null || log "xsetroot failed"; }

black
providers="\$(xrandr --listproviders 2>&1)"
log "providers: \${providers//\$'\n'/ | }"
id_of='{ for (i = 1; i < NF; i++) if (\$i == "id:") print \$(i + 1) }'
nvidia="\$(awk "/name:NVIDIA/ \$id_of" <<<"\$providers" | head -n 1)"
if [[ -n "\$nvidia" ]]; then
    for sink in \$(awk "/Sink Output/ && /associated providers: 0/ && !/name:NVIDIA/ \$id_of" <<<"\$providers"); do
        if xrandr --setprovideroutputsource "\$sink" "\$nvidia"; then
            log "linked provider \$sink to \$nvidia"
        else
            log "couldn't link provider \$sink to \$nvidia"
        fi
    done
fi

if layout="\$(python3 -I $LAYOUT "\$LAYOUT_FILE" 2>&1)"; then
    mapfile -t args <<<"\$layout"
    if xrandr "\${args[@]}"; then
        log "set your saved layout: \${args[*]}"
        black
        # The one other thing SDDM's Xsetup does:
        if [[ -e /sbin/prime-offload ]]; then /sbin/prime-offload; fi
        exit 0
    fi
    log "xrandr refused your saved layout: \${args[*]}"
else
    log "not using your saved layout: \$layout"
fi
if xrandr --auto; then log "turned on every connected monitor"; else log "xrandr --auto failed"; fi
black
exec $SDDM_XSETUP "\$@"
EOF
bash -n "$XSETUP" || die "$XSETUP has a syntax error"
put "$SDDM_CONF" 644 <<EOF
# Written by ~/Desktop/GTX670-setup/install.sh: links the GTX 670's monitors to
# the desktop before the login screen and sets your saved monitor layout.
[X11]
DisplayCommand=$XSETUP
EOF
if [[ -f "$LAYOUT_FILE" ]]; then
    note "it will use the layout saved in $LAYOUT_FILE"
    note "(LXQt's Monitor settings save it there; change it there and the login screen follows)"
else
    note "$LAYOUT_FILE doesn't exist yet, so the login screen lines the monitors up"
    note "as before until you save a layout in LXQt's Monitor settings"
fi

printf '\n== Boot: black instead of static on the 670 before X starts\n'
put "$BLANK" 755 <<'EOF'
#!/bin/sh
# udev runs this when nouveau makes the GTX 670's console framebuffer, to fill
# it with black. The console stays on the GTX 1660 Ti, so nothing else ever
# draws into it, and it would hold the card's uncleared memory: the static the
# 670's monitors show whenever they fall back to it, as before X starts.
# Written by ~/Desktop/GTX670-setup/fix-login.sh.
case "$1" in
    /dev/fb[0-9]*) dd if=/dev/zero of="$1" bs=65536 2>/dev/null ;;  # stops at the end of it
esac
exit 0
EOF
put "$UDEV_RULE" 644 <<EOF
# Written by ~/Desktop/GTX670-setup/fix-login.sh: as soon as nouveau makes the
# GTX 670's console framebuffer, fill it with black ($BLANK), so the 670's
# monitors show black, not static, before X starts.
ACTION=="add", SUBSYSTEM=="graphics", KERNEL=="fb[0-9]*", ATTRS{vendor}=="$GTX670_VENDOR", ATTRS{device}=="$GTX670_DEVICE", RUN+="$BLANK \$devnode"
EOF
udevadm control --reload || note "udevadm couldn't reload its rules; the reboot will"
for fb in /sys/class/graphics/fb[0-9]*; do
    pci="$(readlink -f "$fb/device" 2>/dev/null)" || continue
    [[ "$(cat "$pci/vendor" 2>/dev/null)" == "$GTX670_VENDOR" &&
       "$(cat "$pci/device" 2>/dev/null)" == "$GTX670_DEVICE" ]] || continue
    "$BLANK" "/dev/$(basename "$fb")"
    note "blanked /dev/$(basename "$fb") (the 670's) now, too"
done

[[ -d "$BACKUP" ]] && printf '\n== The old files are in %s\n' "$BACKUP"
printf '\n== Done. Reboot, then run: bash %s/check.sh\n' "$HERE"
