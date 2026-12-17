#!/bin/bash
# Moves this PC to Ubuntu 24.04's current standard kernel (6.8.0-155 as of
# 2026-12-16), from 6.8.0-55 (February 2025). Keeps 6.8.0-55 installed as the
# fallback, and shows the boot menu for 5 seconds so you can pick it under
# "Advanced options for Ubuntu" if the new kernel misbehaves.
#
#   sudo bash ~/Desktop/GTX670-setup/kernel.sh              install it, make it the default
#   sudo bash ~/Desktop/GTX670-setup/kernel.sh --hide-menu  hide the boot menu again, once settled
#
# It installs kernel packages only (no apt upgrade, so Mesa and the rest stay
# as they are), then reboots nothing: reboot when you're ready.
#
# Why this kernel and not a newer kernel line. Checked 2026-12-16 by building
# the DKMS modules against each kernel's headers:
#   - NVIDIA 570.124.04 builds on 6.8, 6.11 and 6.14, and fails on 6.17 and
#     7.0 (6.15 dropped EXTRA_CFLAGS, and 7.0 changed APIs the driver relies
#     on). 7.0 would mean a different NVIDIA driver for the 1660 Ti.
#   - 6.11 and 6.14 no longer get security updates. 6.8 does, until 2029.
#   - 6.8.0-155 carries about 90 nouveau fixes 6.8.0-55 lacks, among them a GPU
#     hang after a buffer is evicted from VRAM ("reset the bo resource bus info
#     after an eviction"), two PRIME fixes and a fence-interrupt fix.
#   - it87 builds on all of them.
#
# Safety: the new kernel only stays the default if DKMS built nvidia and it87
# for it and nouveau isn't in its initramfs. Otherwise the boot menu is set to
# start 6.8.0-55, and the reason is printed. Everything goes to kernel.log.
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "It needs root: sudo bash $0" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HERE/kernel.log"
GRUB=/etc/default/grub
FALLBACK=6.8.0-55-generic

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
die() { log "STOPPED: $*"; exit 1; }

set_grub() {  # set_grub KEY VALUE
    if grep -q "^$1=" "$GRUB"; then
        sed -i "s|^$1=.*|$1=$2|" "$GRUB"
    else
        echo "$1=$2" >> "$GRUB"
    fi
}

if [[ "${1:-}" == --hide-menu ]]; then
    set_grub GRUB_TIMEOUT_STYLE hidden
    set_grub GRUB_TIMEOUT 0
    update-grub >/dev/null 2>&1 || die "update-grub failed"
    log "boot menu hidden again"
    exit 0
fi

echo >> "$LOG"
log "start: running $(uname -r)"

# Keep the known-good kernel through apt autoremove.
apt-mark manual "linux-image-$FALLBACK" "linux-modules-$FALLBACK" "linux-modules-extra-$FALLBACK" \
    "linux-headers-$FALLBACK" "linux-headers-${FALLBACK%-generic}" >/dev/null 2>&1 &&
    log "kept $FALLBACK as the fallback (marked manually installed)"

log "apt-get update"
apt-get update -q >/dev/null 2>&1 || die "apt-get update failed (network?)"

target="$(apt-cache depends linux-image-generic 2>/dev/null |
    sed -n 's/.*Depends: linux-image-\([0-9.]*-[0-9]*-generic\)$/\1/p' | head -1)"
[[ -n "$target" ]] || die "couldn't tell which kernel linux-image-generic installs"
log "installing kernel $target (linux-generic)"

log "  (DKMS compiles nvidia and it87 for it: a few minutes; full output in kernel.log)"
DEBIAN_FRONTEND=noninteractive apt-get install -y -q linux-generic linux-image-generic \
    linux-headers-generic >> "$LOG" 2>&1
apt_status=$?
[[ -e "/boot/vmlinuz-$target" ]] || die "/boot/vmlinuz-$target is missing after the install (apt-get exit $apt_status)"

problems=()
((apt_status == 0)) || problems+=("apt-get install exited $apt_status (see kernel.log; sudo dpkg --configure -a may finish it)")

# The 1660 Ti's driver and the sensors driver, rebuilt by DKMS for the new kernel.
status="$(dkms status -k "$target" 2>/dev/null)"
if ! grep -q 'nvidia/570.124.04.*installed' <<<"$status" || ! grep -q 'it87/.*installed' <<<"$status"; then
    log "DKMS didn't finish for $target; running dkms autoinstall"
    dkms autoinstall -k "$target" 2>&1 | tee -a "$LOG" | tail -5
    status="$(dkms status -k "$target" 2>/dev/null)"
fi
sed 's/^/        /' <<<"$status" | tee -a "$LOG"
grep -q 'nvidia/570.124.04.*installed' <<<"$status" || problems+=("nvidia 570.124.04 didn't build for $target")
grep -q 'it87/.*installed' <<<"$status" || problems+=("it87 didn't build for $target")

# The 670's driver ships in linux-modules-extra.
modinfo -k "$target" nouveau >/dev/null 2>&1 || problems+=("$target has no nouveau module")

# Nouveau must load from disk after nvidia, never from the initramfs.
initrd="/boot/initrd.img-$target"
if [[ ! -e "$initrd" ]]; then
    problems+=("$initrd is missing")
elif lsinitramfs "$initrd" 2>/dev/null | grep -q 'nouveau'; then
    problems+=("nouveau is in $initrd")
fi

# Show the boot menu for 5 seconds while the new kernel is on trial.
cp -a "$GRUB" "$GRUB.gtx670-bak"
set_grub GRUB_TIMEOUT_STYLE menu
set_grub GRUB_TIMEOUT 5

if ((${#problems[@]})); then
    for p in "${problems[@]}"; do log "PROBLEM: $p"; done
    uuid="$(grep -o "gnulinux-advanced-[0-9a-f-]*" /boot/grub/grub.cfg | head -1 | sed 's/gnulinux-advanced-//')"
    set_grub GRUB_DEFAULT "\"gnulinux-advanced-$uuid>gnulinux-$FALLBACK-advanced-$uuid\""
    update-grub >/dev/null 2>&1
    log "result: the PC keeps starting $FALLBACK. $target stays installed but isn't the default."
    log "        Nothing to reboot for. Send kernel.log to Claude."
    exit 1
fi

set_grub GRUB_DEFAULT 0
update-grub >/dev/null 2>&1 || die "update-grub failed (old copy: $GRUB.gtx670-bak)"
first="$(grep -m1 -oE "linux\s+/boot/vmlinuz-[^ ]+" /boot/grub/grub.cfg | sed 's|.*/vmlinuz-||')"
log "boot menu: first entry starts ${first:-?}, shown for 5 s; $FALLBACK is under Advanced options"
[[ "$first" == "$target" ]] || log "note: the first entry isn't $target; pick it under Advanced options"
log "result: ready. Reboot when your copying is done, then: bash $HERE/check.sh"
