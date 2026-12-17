#!/bin/bash
# After install.sh and a reboot: did each part take? No sudo needed.
#
#   bash ~/Desktop/GTX670-setup/check.sh

GTX1660TI="10de:2182"
GTX670="10de:1189"

driver_of() {
    local address link
    address="$(lspci -D -n -d "$1" | awk 'NR == 1 { print $1 }')"
    link="/sys/bus/pci/devices/$address/driver"
    if [[ -L "$link" ]]; then basename "$(readlink "$link")"; else echo "none"; fi
}
verdict() {  # verdict OK-OR-NOT TEXT
    if [[ "$1" == ok ]]; then printf '  ok    %s\n' "$2"; else printf '  FIX   %s\n' "$2"; fi
}

echo "== Cards"
ti="$(driver_of "$GTX1660TI")"
kepler="$(driver_of "$GTX670")"
[[ "$ti" == nvidia ]] && r=ok || r=no; verdict "$r" "GTX 1660 Ti on: $ti (wants nvidia)"
[[ "$kepler" == nouveau ]] && r=ok || r=no; verdict "$r" "GTX 670 on: $kepler (wants nouveau)"

echo "== Kernel"
kver="$(uname -r)"
kdkms="$(dkms status -k "$kver" 2>/dev/null)"
missing=""
grep -q 'nvidia/570.124.04.*installed' <<<"$kdkms" || missing+=" nvidia"
grep -q 'it87/.*installed' <<<"$kdkms" || missing+=" it87"
[[ -z "$missing" ]] && verdict ok "kernel $kver, with nvidia 570.124.04 and it87 built for it" ||
    verdict no "kernel $kver is missing DKMS modules:$missing (see $HOME/Desktop/GTX670-setup/kernel.log)"
knewest="$(ls /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)"
[[ "$knewest" == "$kver" ]] ||
    echo "        newest installed kernel is $knewest, but $kver is running (see kernel.log)"

echo "== X"
providers="$(xrandr --listproviders 2>&1)"
sed 's/^/        /' <<<"$providers"
if grep -q 'name:NVIDIA' <<<"$providers" && grep -v 'name:NVIDIA' <<<"$providers" |
        grep -q -E 'associated providers: [1-9]'; then
    verdict ok "the 670 is linked to the 1660 Ti's desktop"
else
    verdict no "the 670 isn't linked to the desktop (see: journalctl -b -t gtx670-xsetup)"
fi
xlog=/var/log/Xorg.0.log
if grep -q 'Matched (null) as autoconfigured' "$xlog" 2>/dev/null; then
    verdict no "X's driver list has an empty entry, so only nvidia loads (sudo bash $HOME/Desktop/GTX670-setup/fix-x.sh)"
elif grep -q -E 'LoadModule: "(modesetting|nouveau)"' "$xlog" 2>/dev/null; then
    verdict ok "X loaded a driver for the 670"
else
    verdict no "X loaded no driver for the 670 (see: grep LoadModule $xlog)"
fi
echo "        monitors:"
xrandr --listmonitors 2>&1 | sed 's/^/        /'
journalctl -b -t gtx670-xsetup --no-pager -o cat 2>/dev/null | sed 's/^/        login screen: /'
if grep -q gtx670-layout /usr/local/libexec/gtx670-xsetup 2>/dev/null &&
        [[ -e /etc/udev/rules.d/71-gtx670-blank-fb.rules ]]; then
    verdict ok "the login screen uses your saved layout, and the 670's console is blanked at boot"
else
    verdict no "the static fix isn't in (sudo bash $HOME/Desktop/GTX670-setup/fix-login.sh)"
fi

# Each port of the 670 reads its monitor's name (EDID) over that port's DDC
# wires. A monitor that answers on one of those wires while no port shows it as
# connected is plugged in, but nouveau doesn't see it at that port.
echo "== The 670's ports"
python3 -I - "$GTX670" <<'EOF'
import fcntl, glob, os, sys
vendor, device = ("0x" + part for part in sys.argv[1].split(":"))

def name_of(edid):
    for i in range(54, 126, 18):
        block = edid[i:i + 18]
        if len(block) == 18 and block[:3] == b"\0\0\0" and block[3] == 0xFC:
            return block[5:].decode("cp437").strip()
    return "unnamed monitor"

def card_of(path):  # ("0x10de", "0x1189"): the PCI card a sysfs entry sits under
    path = os.path.realpath(path)
    while path != "/":
        if os.path.exists(f"{path}/vendor") and os.path.exists(f"{path}/class"):
            return open(f"{path}/vendor").read().strip(), open(f"{path}/device").read().strip()
        path = os.path.dirname(path)
    return None

shown = set()
for conn in sorted(glob.glob("/sys/class/drm/card*-*")):
    if card_of(conn) != (vendor, device):
        continue
    status = open(f"{conn}/status").read().strip()
    edid = open(f"{conn}/edid", "rb").read()
    who = name_of(edid) if edid else ""
    if who and status == "connected":
        shown.add(who)
    port = os.path.basename(conn).split("-", 1)[1]
    print(f"        {port:9} {status:12} {who}")

answering = []
for dev in sorted(glob.glob("/sys/class/i2c-dev/i2c-*")):
    if card_of(dev) != (vendor, device):
        continue
    bus = open(f"{dev}/name").read().strip()
    if "-bus-" not in bus:
        continue  # DisplayPort AUX channels: not DDC wires
    try:
        fd = os.open(f"/dev/{os.path.basename(dev)}", os.O_RDWR)
    except OSError:
        print("        (can't read the 670's DDC wires from this account; skipped that check)")
        sys.exit(0)
    try:
        fcntl.ioctl(fd, 0x0703, 0x50)  # I2C_SLAVE: the EDID memory
        os.write(fd, b"\0")
        edid = os.read(fd, 128)
        if edid[:8] == bytes.fromhex("00ffffffffffff00"):
            answering.append((bus.rsplit("-", 1)[1], name_of(edid)))
    except OSError:
        pass
    finally:
        os.close(fd)

lost = [(line, who) for line, who in answering if who not in shown]
for line, who in lost:
    print(f"  FIX   {who} answers on the 670's DDC line {line}, but no port shows it connected")
if not lost:
    print("  ok    every monitor that answers on the 670 shows up on a port")
EOF
# keep-1908.sh: the Dell 1908FP's port forced on at boot, with its EDID.
if grep -q 'drm.edid_firmware=DVI-D-1:' /proc/cmdline; then
    echo "  ok    DVI-D-1 is forced on with the 1908FP's EDID (keep-1908.sh)"
elif [[ -f /etc/default/grub.d/gtx670-1908.cfg ]]; then
    echo "  FIX   keep-1908.sh is installed, but this boot didn't use it: reboot"
fi
# A monitor that is on but shows no framebuffer (black, static by the pointer):
# X's reverse-PRIME code deleted the id it was showing. heal-670.sh fixes it.
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if dead="$(python3 -I "$kit/kms-state.py" --dead 2>/dev/null)"; then
    if [[ -z "$dead" ]]; then
        echo "  ok    every monitor on the 670 has a picture"
    else
        echo "  FIX   no picture on $(tr '\n' ' ' <<<"$dead")(black, static by the pointer): bash $kit/heal-670.sh"
    fi
fi
if [[ -f "$HOME/.config/autostart/gtx670-heal.desktop" ]]; then
    if pgrep -u "$USER" -f "heal-670-watch.py" >/dev/null; then
        echo "  ok    heal-670-watch.py is running: a 670 monitor that loses its picture gets it back"
    else
        echo "  FIX   heal-670-watch.py starts at login but isn't running now: bash $kit/heal-670.sh --install"
    fi
fi

echo "== The 670's speed"
kaddr="$(lspci -D -n -d "$GTX670" | awk 'NR == 1 { print $1 }')"
if [[ -n "$kaddr" ]]; then
    kspeed="$(cat "/sys/bus/pci/devices/$kaddr/current_link_speed" 2>/dev/null)"
    printf '        PCIe link %s x%s' "$kspeed" "$(cat "/sys/bus/pci/devices/$kaddr/current_link_width" 2>/dev/null)"
    if [[ "$kspeed" == 2.5* ]]; then
        echo " (boot speed: sudo bash $HOME/Desktop/GTX670-setup/clock.sh)"
    else
        echo " (faster than boot speed)"
    fi
fi
if systemctl is-enabled gtx670-clock.service >/dev/null 2>&1; then
    journalctl -b -t gtx670-clock --no-pager -o cat 2>/dev/null | sed 's/^/        at boot: /'
fi
tail -n 1 "$HOME/Desktop/GTX670-setup/context-test.log" 2>/dev/null | sed 's/^/        last context test: /'

echo "== Programs that probe the 670 (Vulkan, VA-API video)"
nvk_visible=no
[[ -e /usr/share/vulkan/icd.d/nouveau_icd.x86_64.json ]] && nvk_visible=yes
if [[ "$nvk_visible" == no ]] && grep -qxF 'VK_LOADER_DRIVERS_DISABLE=*nouveau*' /etc/environment 2>/dev/null; then
    verdict ok "NVK is hidden, so Vulkan programs don't open a 3D context on the 670"
    [[ "${VK_LOADER_DRIVERS_DISABLE:-}" == '*nouveau*' ]] ||
        echo "        (this login predates it: log out and in so every program gets it)"
else
    verdict no "any Vulkan program opens a 3D context on the 670, which can freeze X (sudo bash $HOME/Desktop/GTX670-setup/hide-nvk.sh)"
fi
# Mesa's VA-API driver for the 670: Chromium (Steam's web helper, Electron
# apps), Firefox, mpv and VLC load it when they look for hardware video
# decoding, and it opens a 3D context on the 670 (X crash 2026-12-17 00:59).
va_visible=""
for f in /usr/lib/x86_64-linux-gnu/dri/nouveau_drv_video.so /usr/lib/i386-linux-gnu/dri/nouveau_drv_video.so; do
    [[ -e "$f" || -L "$f" ]] && va_visible+=" $f"
done
if [[ -z "$va_visible" ]] && grep -qxF 'LIBVA_DRIVER_NAME=nvidia' /etc/environment 2>/dev/null; then
    verdict ok "nouveau's VA-API driver is hidden, so video players and browsers (Steam's too) don't open a 3D context on the 670"
    [[ "${LIBVA_DRIVER_NAME:-}" == nvidia ]] ||
        echo "        (this login predates it: log out and in so every program gets it)"
else
    verdict no "Steam, browsers, Electron apps and video players open a 3D context on the 670 when they look for video decoding, which crashes X (sudo bash $HOME/Desktop/GTX670-setup/hide-va.sh)"
fi

echo "== Context-switch firmware on the 670"
fwconf=/etc/modprobe.d/gtx670-grfw.conf
if [[ -e "$fwconf" ]]; then
    fwmissing=""
    for f in nve4_fuc409c nve4_fuc409d nve4_fuc41ac nve4_fuc41ad; do
        [[ -s "/lib/firmware/nouveau/$f" ]] || fwmissing+=" $f"
    done
    # nouveau logs nothing when NVIDIA's firmware loads, only when it doesn't.
    # Only the context-switch firmware (fuc409*, fuc41a*): when a program
    # probes the 670's video engine, nouveau also logs missing nve4_fuc084*
    # (video firmware, never installed), which doesn't matter here.
    fwerr="$(journalctl -b -k --no-pager -o cat 2>/dev/null |
             grep -E 'gr: failed to load|firmware load for nouveau/nve4_fuc4(09|1a)' | head -4)"
    if [[ -n "$fwmissing" ]]; then
        verdict no "NvGrUseFW=1 is set, but /lib/firmware/nouveau lacks:$fwmissing (sudo bash $HOME/Desktop/GTX670-setup/fw.sh)"
    elif (( $(stat -c %Y "$fwconf") > $(date -d "$(uptime -s)" +%s) )); then
        verdict no "NVIDIA's firmware is installed but this boot is older: reboot to use it"
    elif [[ -n "$fwerr" ]]; then
        verdict no "nouveau couldn't load NVIDIA's firmware this boot, so it runs its own:"
        sed 's/^/        /' <<<"$fwerr"
    else
        verdict ok "the 670 runs NVIDIA's context-switch firmware (NvGrUseFW=1, from fw.sh)"
    fi
else
    echo "        nouveau's own (NVIDIA's instead: sudo bash $HOME/Desktop/GTX670-setup/fw.sh)"
fi
# After X dies, SDDM starts a new one, so only errors since the running X
# started count; earlier ones are reported as history.
xpid="$(pgrep -o -x Xorg || true)"
xsince=""
[[ -n "$xpid" ]] && xsince="@$(( $(date +%s) - $(ps -o etimes= -p "$xpid" | tr -d ' ') ))"
count_k() {  # count_k SINCE REGEX: kernel lines this boot (since SINCE, if set)
    journalctl -b -k --no-pager -o cat ${1:+--since "$1"} 2>/dev/null | grep -cE "$2"
}
earlier() {  # earlier TOTAL NOW WHAT
    (( $1 > $2 )) && echo "        ($(( $1 - $2 )) $3 earlier this boot, from an X server that has since ended)"
    return 0
}
xstart=""
[[ -n "$xsince" ]] && xstart="$(date -d "$xsince" +%H:%M)"
pat='CTXSW_TIMEOUT'
total="$(count_k "" "$pat")"; n="$(count_k "$xsince" "$pat")"
if [[ "$n" == 0 ]]; then
    verdict ok "no context-switch timeouts${xstart:+ since X started at $xstart}"
else
    verdict no "$n context-switch timeout(s)${xstart:+ since X started at $xstart}: journalctl -b -k | grep -A4 CTXSW_TIMEOUT"
fi
earlier "$total" "$n" "timeout(s)"
# X's own channel on the 670 (the PRIME copy). After a second 3D program, it
# can lose its state (ILLEGAL_CLASS) and then stall (nv50cal_space: -16): X
# keeps running, but the 670's monitors stop updating and X spins a CPU core.
pat='Xorg\[[0-9]+\].*(ILLEGAL_CLASS|nv50cal_space|killed)|ILLEGAL_CLASS ch [0-9]+ \[[0-9a-f]+ Xorg'
total="$(count_k "" "$pat")"; n="$(count_k "$xsince" "$pat")"
if [[ "$n" == 0 ]]; then
    verdict ok "X's channel on the 670 logged no errors${xstart:+ since X started at $xstart}"
else
    last="$(journalctl -b -k --no-pager -o short ${xsince:+--since "$xsince"} 2>/dev/null | grep -E "$pat" | tail -1 | awk '{print $3}')"
    verdict no "X's channel on the 670 logged $n errors${xstart:+ since X started at $xstart} (last at $last): if its monitors are frozen, reboot"
fi
earlier "$total" "$n" "error(s) on X's channel"

echo "== fstab"
if findmnt --verify 2>&1 | grep -q -E 'parse error at|more than once'; then
    verdict no "findmnt --verify still finds a parse error or a duplicate"
else
    verdict ok "no parse errors or duplicates"
fi
if journalctl -b --no-pager -o cat 2>/dev/null |
        grep -q -E 'Duplicate entry in|Mount point .* is not a valid path'; then
    verdict no "this boot still logged fstab trouble: journalctl -b | grep fstab"
else
    verdict ok "this boot logged no fstab errors"
fi
# With nofail, a disk that isn't plugged in still logs a 90 s timeout, but in
# the background: the boot doesn't wait for it.
journalctl -b --no-pager -o cat 2>/dev/null | grep -o 'Timed out waiting for device .*' |
    sed 's/^/        unplugged, not waited for (nofail): /'
findmnt -n -o TARGET,SOURCE /media/justin/Media 2>/dev/null | sed 's/^/        mounted: /'
findmnt -n -o TARGET,SOURCE /mnt 2>/dev/null | sed 's/^/        mounted: /'

echo "== elecdex"
"$HOME/.config/elecdex-monitors.py" --list | sed 's/^/        /'
