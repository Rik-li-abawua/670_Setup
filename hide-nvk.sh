#!/bin/bash
# Hides NVK, Mesa's Vulkan driver for the GTX 670, from every program, so no
# program opens a second 3D context on the 670 just by starting Vulkan.
#
#   sudo bash ~/Desktop/GTX670-setup/hide-nvk.sh          hide it, then log out and in
#   sudo bash ~/Desktop/GTX670-setup/hide-nvk.sh --undo   put it back
#
# Why: when a program starts Vulkan, the Vulkan loader asks every installed
# driver for its GPUs. NVK answers for the 670 by opening it and creating a
# channel with 3D, compute and copy engines on it, only to read the card's
# features, and then turns the card down as unsupported (Mesa 24.2.8,
# nouveau_ws_device_new). A second 3D context on the 670 next to X froze or
# crashed X three times on 2026-12-16. The 13:19 one came from
# "on-670 glxinfo": OpenGL fell back to zink, zink started Vulkan, and NVK's
# probe touched the 670. Programs meant for the 1660 Ti probe it the same way:
# Steam, Proton/DXVK games, vulkaninfo, Flatpak and Snap apps.
#
# NVK refuses the 670 anyway unless NVK_I_WANT_A_BROKEN_VULKAN_DRIVER=1 is
# set, so hiding it takes no working GPU away from any program.
#
# Three parts, because Flatpak and Snap apps bring their own copy of NVK:
#   1. dpkg-divert moves Ubuntu's NVK manifest out of /usr/share/vulkan/icd.d,
#      and keeps it moved through Mesa updates.
#   2. VK_LOADER_DRIVERS_DISABLE=*nouveau* in /etc/environment, for every
#      program in your session, Snap apps included (takes effect at next login).
#   3. The same variable as a Flatpak override, for Flatpak apps.
# on-670 --vulkan clears the variable and loads NVK from its new place.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "It needs root: sudo bash $0" >&2; exit 1; }

ICD=/usr/share/vulkan/icd.d/nouveau_icd.x86_64.json
HIDDEN_DIR=/usr/share/vulkan/hidden-icd.d
HIDDEN="$HIDDEN_DIR/nouveau_icd.x86_64.json"
ENVFILE=/etc/environment
VAR=VK_LOADER_DRIVERS_DISABLE
VALUE='*nouveau*'

diverted() { [[ -n "$(dpkg-divert --list "$ICD")" ]]; }

if [[ "${1:-}" == --undo ]]; then
    if diverted; then
        dpkg-divert --local --rename --remove "$ICD"
        rmdir "$HIDDEN_DIR" 2>/dev/null || true
        echo "NVK's manifest is back in $ICD"
    fi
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

# 1. Ubuntu's own NVK.
if diverted; then
    echo "ok    NVK's manifest is already moved to $HIDDEN"
elif [[ -e "$ICD" ]]; then
    mkdir -p "$HIDDEN_DIR"
    dpkg-divert --local --rename --divert "$HIDDEN" --add "$ICD"
    echo "moved $ICD to $HIDDEN"
else
    echo "note  $ICD isn't installed (mesa-vulkan-drivers), nothing to move"
fi

# 2. Everything started in your session, Snap apps included.
if grep -qxF "$VAR=$VALUE" "$ENVFILE" 2>/dev/null; then
    echo "ok    $ENVFILE already sets $VAR"
else
    cp -a "$ENVFILE" "$ENVFILE.gtx670-bak" 2>/dev/null || true
    sed -i "/^$VAR=/d" "$ENVFILE" 2>/dev/null || true
    # Start on a new line even if the file doesn't end with one.
    [[ -s "$ENVFILE" && -n "$(tail -c 1 "$ENVFILE")" ]] && echo >> "$ENVFILE"
    echo "$VAR=$VALUE" >> "$ENVFILE"
    echo "added $VAR=$VALUE to $ENVFILE (old copy: $ENVFILE.gtx670-bak)"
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
