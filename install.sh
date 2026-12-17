#!/bin/bash
# GTX670-setup: the GTX 670 on nouveau next to the GTX 1660 Ti on NVIDIA 570,
# the 670's monitors joined to the desktop, and /etc/fstab without duplicates.
#
#   sudo bash ~/Desktop/GTX670-setup/install.sh     then reboot
#   bash ~/Desktop/GTX670-setup/check.sh            after the reboot
#
# The 1660 Ti keeps the driver it has: nothing here touches NVIDIA's files
# except the two that blacklist nouveau. Every file this replaces or removes is
# copied to backup-<date>/ next to this script first, under its full path.
# Running it again is safe: it only changes what still needs changing.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GTX1660TI="10de:2182"  # TU116: stays on NVIDIA 570
GTX670="10de:1189"     # GK104: nouveau (NVIDIA dropped Kepler after 470)
NVIDIA_BLACKLISTS=(    # written by nvidia-installer: "blacklist nouveau", "modeset=0"
    /etc/modprobe.d/nvidia-installer-disable-nouveau.conf
    /usr/lib/modprobe.d/nvidia-installer-disable-nouveau.conf
)
MODPROBE_CONF=/etc/modprobe.d/gtx670-nouveau.conf
XORG_CONF=/etc/X11/xorg.conf.d/20-gtx670.conf
BACKUP="$HERE/backup-$(date +%Y%m%d-%H%M%S)"

step() { printf '\n== %s\n' "$*"; }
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

driver_of() {  # driver_of PCI-ADDRESS
    local link="/sys/bus/pci/devices/$1/driver"
    if [[ -L "$link" ]]; then basename "$(readlink "$link")"; else echo "none"; fi
}

[[ $EUID -eq 0 ]] || die "it needs root: sudo bash $0"

# The backups land in your folder: make them yours, however the script ends.
trap '[[ -d "$BACKUP" ]] && chown -R "${SUDO_USER:-root}:" "$BACKUP" 2>/dev/null' EXIT

# --- Checks first: nothing changes unless they all pass ----------------------

step "Checking the cards"
ti="$(lspci -D -n -d "$GTX1660TI" | awk 'NR == 1 { print $1 }')"
kepler="$(lspci -D -n -d "$GTX670" | awk 'NR == 1 { print $1 }')"
[[ -n "$ti" ]] || die "there's no GTX 1660 Ti ($GTX1660TI) in this machine"
[[ -n "$kepler" ]] || die "there's no GTX 670 ($GTX670) in this machine"
[[ "$(driver_of "$ti")" == nvidia ]] ||
    die "the GTX 1660 Ti ($ti) is on '$(driver_of "$ti")', not nvidia. Nothing was changed."
note "GTX 1660 Ti at $ti: nvidia $(cat /sys/module/nvidia/version 2>/dev/null || echo '?')"
note "GTX 670 at $kepler: $(driver_of "$kepler")"

# nouveau must not start before the NVIDIA driver, or it takes the 1660 Ti too.
# In the running system the softdep below sees to that; the initramfs has no
# NVIDIA driver in it, so nouveau must not be in there either.
step "Checking that nouveau isn't in the initramfs"
for initrd in /boot/initrd.img-*; do
    [[ -f "$initrd" ]] || continue
    contents="$(lsinitramfs "$initrd")" || die "couldn't read $initrd"
    if grep -q '/nouveau\.ko' <<<"$contents"; then
        die "$initrd has nouveau in it, so nouveau would start before the NVIDIA driver and could take the 1660 Ti. Nothing was changed."
    fi
    note "$(basename "$initrd"): no nouveau"
done
if grep -q nouveau /proc/cmdline; then
    die "the kernel command line mentions nouveau ($(cat /proc/cmdline)). Nothing was changed."
fi

# --- GPU ---------------------------------------------------------------------

step "Unblocking nouveau"
for file in "${NVIDIA_BLACKLISTS[@]}"; do
    if [[ -e "$file" ]]; then
        backup "$file"
        rm -f "$file"
        note "removed $file"
    fi
done
put "$MODPROBE_CONF" 644 <<'EOF'
# GTX 670 on nouveau, GTX 1660 Ti on NVIDIA's own driver (570).
# Written by ~/Desktop/GTX670-setup/install.sh.
#
# Both drivers claim every NVIDIA card. Loading NVIDIA first lets it take the
# 1660 Ti and pass over the 670 (570 says it "will ignore this GPU": Kepler
# needs 470), so by the time nouveau looks, only the 670 is free.
softdep nouveau pre: nvidia
EOF
left="$(modprobe -c | grep -E '^(blacklist nouveau|options nouveau .*modeset=0)' || true)"
[[ -z "$left" ]] || die "nouveau is still blocked somewhere in modprobe.d: $left"
note "modprobe: nouveau isn't blacklisted any more and loads after nvidia"

step "Joining the 670's monitors to the desktop"
put "$XORG_CONF" 644 <<'EOF'
# The GTX 1660 Ti (NVIDIA) draws the whole desktop; the GTX 670 (nouveau) shows
# its part of it on the 670's own outputs (a RandR 1.4 "output sink").
# Written by ~/Desktop/GTX670-setup/install.sh.
#
# X links the 670 to the 1660 Ti by itself (AutoBindGPU, on by default). This
# keeps the 1660 Ti the card that draws, whichever card the BIOS starts on.
# Keep the Driver line: without it X 21.1 stops loading drivers after "nvidia",
# and the 670 gets none.
Section "OutputClass"
    Identifier "GTX 1660 Ti draws the desktop"
    MatchDriver "nvidia-drm"
    Driver "nvidia"
    Option "PrimaryGPU" "yes"
EndSection
EOF
# The login screen (SDDM's DisplayCommand), and black instead of static on the
# 670 before and during login: see fix-login.sh.
bash "$HERE/fix-login.sh" || die "fix-login.sh stopped"
# Keep Vulkan programs from probing the 670: see hide-nvk.sh.
bash "$HERE/hide-nvk.sh" || die "hide-nvk.sh stopped"
# Keep video decoding (VA-API) from probing the 670: see hide-va.sh.
bash "$HERE/hide-va.sh" || die "hide-va.sh stopped"

# --- fstab -------------------------------------------------------------------

step "Fixing /etc/fstab"
if ! python3 -I "$HERE/fstab-fix.py" --find-media >/dev/null && [[ -t 0 ]]; then
    note "The Seagate ST3320620AS USB disk (Media) isn't plugged in. With it, Media"
    note "goes in by UUID, which stays put; without it, it keeps the name /dev/sdc2."
    read -r -p "   Plug it in and press Enter, or type skip and press Enter: " answer
    if [[ "$answer" != skip ]]; then
        sleep 2
        udevadm settle --timeout=15 || true
    fi
fi
new="$(mktemp)"
python3 -I "$HERE/fstab-fix.py" /etc/fstab "$new"
verify="$(findmnt --verify --tab-file "$new" 2>&1 || true)"
if grep -q -E 'parse error at|more than once' <<<"$verify"; then
    die "the fixed fstab still has problems, so /etc/fstab was left alone:
$verify"
fi
gen="$(mktemp -d)"
SYSTEMD_FSTAB="$new" SYSTEMD_LOG_TARGET=console \
    /usr/lib/systemd/system-generators/systemd-fstab-generator \
    "$gen" "$gen" "$gen" 2>"$gen/log" ||
    die "systemd's fstab generator rejects the fixed fstab, so /etc/fstab was left alone:
$(cat "$gen/log")"
rm -rf "$gen"
if cmp -s "$new" /etc/fstab; then
    note "/etc/fstab is already fixed"
    rm -f "$new"
else
    backup /etc/fstab
    diff -u /etc/fstab "$new" | sed 's/^/   /' || true
    install -m 644 "$new" /etc/fstab.gtx670-new
    mv -f /etc/fstab.gtx670-new /etc/fstab
    rm -f "$new"
    systemctl daemon-reload
    note "wrote /etc/fstab"
fi

# --- Done --------------------------------------------------------------------

[[ -d "$BACKUP" ]] && step "The old files are in $BACKUP"
step "Done. Reboot, then run: bash $HERE/check.sh"
note "If the screens come up wrong: sudo bash $HERE/undo-gpu.sh, then reboot"
