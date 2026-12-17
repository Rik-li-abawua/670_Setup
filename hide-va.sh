#!/bin/bash
# Hides Mesa's VA-API video driver for the GTX 670 (nouveau_drv_video.so) from
# every program, so no program opens a second 3D context on the 670 just by
# looking for hardware video decoding.
#
#   sudo bash ~/Desktop/GTX670-setup/hide-va.sh          hide it, then log out and in
#   sudo bash ~/Desktop/GTX670-setup/hide-va.sh --undo   put it back
#
# Why: X crashed at 2026-12-17 00:59 one second after Steam started. Steam's
# built-in browser (steamwebhelper, Chromium 126) looks for VA-API on the
# first render node that isn't nvidia-drm, which is now the 670. libva loads
# nouveau_drv_video.so for it, that driver opens the 670 with a full 3D
# context and probes its video engine (kernel: "gr: FECS 00000001",
# "msvld: unable to load firmware data"), and 4 s later the kernel killed X's
# channel on the 670 (CTXSW_TIMEOUT), which ended the session. Every
# Chromium or Electron app (Slack), Firefox, mpv and VLC looks for VA-API the
# same way.
#
# Hiding it takes nothing away: nouveau can't decode video on the 670 without
# NVIDIA's video firmware (not installed: "nve4_fuc084 failed"), decoding
# there would be a second 3D context anyway, and the host has no VA-API
# driver for the 1660 Ti (Chromium skips NVIDIA cards).
#
# Three parts, because Snap and Flatpak apps bring their own copy of Mesa:
#   1. dpkg-divert moves Ubuntu's nouveau_drv_video.so (64- and 32-bit) out of
#      libva's folder, and keeps it moved through Mesa updates. Steam's
#      container (pressure-vessel) copies its drivers from the host, so this
#      covers Steam and its games too.
#   2. LIBVA_DRIVER_NAME=nvidia in /etc/environment, for every program in your
#      session, Snap apps included (Slack and Firefox use the mesa-2404 snap,
#      which has its own nouveau_drv_video.so). libva then asks for NVIDIA's
#      VA-API driver (nvidia-vaapi-driver) on every GPU. It isn't installed on
#      the host or in the snaps, so those programs decode in software, as
#      before the 670. If it's installed later, it serves the 1660 Ti and
#      turns the 670 down without opening a channel on it.
#   3. The same variable as a Flatpak override, for Flatpak apps (their GL
#      runtime has nouveau_drv_video.so; their VAAPI.nvidia extension has
#      NVIDIA's driver).
# Takes effect for each program the next time it starts; log out and in for
# the variable.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "It needs root: sudo bash $0" >&2; exit 1; }

DRIVERS=(/usr/lib/x86_64-linux-gnu/dri/nouveau_drv_video.so
         /usr/lib/i386-linux-gnu/dri/nouveau_drv_video.so)
ENVFILE=/etc/environment
VAR=LIBVA_DRIVER_NAME
VALUE=nvidia

# /usr/lib/<arch>/dri-hidden/: outside every folder libva and Steam's
# container search, and the driver is a relative symlink
# (../libgallium-*.so) that still resolves from there.
hidden_path() { echo "$(dirname "$(dirname "$1")")/dri-hidden/$(basename "$1")"; }
diverted() { [[ -n "$(dpkg-divert --list "$1")" ]]; }

if [[ "${1:-}" == --undo ]]; then
    for f in "${DRIVERS[@]}"; do
        if diverted "$f"; then
            dpkg-divert --local --rename --remove "$f"
            rmdir "$(dirname "$(hidden_path "$f")")" 2>/dev/null || true
            echo "nouveau's VA-API driver is back in $f"
        fi
    done
    if grep -q "^$VAR=" "$ENVFILE" 2>/dev/null; then
        sed -i "/^$VAR=/d" "$ENVFILE"
        echo "removed $VAR from $ENVFILE"
    fi
    if command -v flatpak >/dev/null; then
        flatpak override --system --unset-env="$VAR" 2>/dev/null &&
            echo "removed $VAR from the Flatpak overrides"
    fi
    echo "Done. Log out and back in to finish."
    exit 0
fi

# 1. Ubuntu's own driver, both architectures.
for f in "${DRIVERS[@]}"; do
    h="$(hidden_path "$f")"
    if diverted "$f"; then
        echo "ok    $f is already moved to $h"
    elif [[ -e "$f" || -L "$f" ]]; then
        mkdir -p "$(dirname "$h")"
        dpkg-divert --local --rename --divert "$h" --add "$f"
        echo "moved $f to $h"
    else
        echo "note  $f isn't installed (mesa-va-drivers), nothing to move"
    fi
done

# 2. Everything started in your session, Snap apps included.
if grep -qxF "$VAR=$VALUE" "$ENVFILE" 2>/dev/null; then
    echo "ok    $ENVFILE already sets $VAR"
else
    cp -a "$ENVFILE" "$ENVFILE.gtx670-va-bak" 2>/dev/null || true
    sed -i "/^$VAR=/d" "$ENVFILE" 2>/dev/null || true
    # Start on a new line even if the file doesn't end with one.
    [[ -s "$ENVFILE" && -n "$(tail -c 1 "$ENVFILE")" ]] && echo >> "$ENVFILE"
    echo "$VAR=$VALUE" >> "$ENVFILE"
    echo "added $VAR=$VALUE to $ENVFILE (old copy: $ENVFILE.gtx670-va-bak)"
fi

# 3. Flatpak apps.
if command -v flatpak >/dev/null; then
    if flatpak override --system --env="$VAR=$VALUE"; then
        echo "set $VAR for all Flatpak apps"
    else
        echo "note  couldn't set the Flatpak override; Flatpak apps can still probe the 670"
    fi
fi

echo
echo "Done. Log out and back in (or reboot) so every program gets the new setting."
echo "Then check:  bash $(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check.sh"
