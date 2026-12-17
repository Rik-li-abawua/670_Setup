#!/bin/bash
# Fixes the X config so X loads a driver for the GTX 670 again.
#
#   sudo bash ~/Desktop/GTX670-setup/fix-x.sh      then reboot
#
# The 20-gtx670.conf that install.sh first wrote had an OutputClass with no
# Driver line. X 21.1 adds that missing name to its driver list as an empty
# entry, and the list ends there: X loads "nvidia" and nothing after it, so no
# driver ever takes the 670 and its monitors show whatever junk is in its memory
# (the white static). Naming the driver keeps the list whole.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "It needs root: sudo bash $0" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
XORG_CONF=/etc/X11/xorg.conf.d/20-gtx670.conf
BACKUP="$HERE/backup-$(date +%Y%m%d-%H%M%S)"

if [[ -e "$XORG_CONF" ]]; then
    mkdir -p "$BACKUP$(dirname "$XORG_CONF")"
    cp -a "$XORG_CONF" "$BACKUP$XORG_CONF"
    echo "old copy saved in $BACKUP$XORG_CONF"
fi

cat > "$XORG_CONF" <<'EOF'
# The GTX 1660 Ti (NVIDIA) draws the whole desktop; the GTX 670 (nouveau) shows
# its part of it on the 670's own outputs (a RandR 1.4 "output sink").
# Written by ~/Desktop/GTX670-setup/install.sh (or fix-x.sh).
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
chmod 644 "$XORG_CONF"
echo "wrote $XORG_CONF"
echo "Done. Reboot, then run: bash $HERE/check.sh"
