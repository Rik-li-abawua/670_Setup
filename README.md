Regarding the 670 setup, a GTX 670 card utilizing the Kepler architecture and nouveau drivers is being used to power additional monitors alongside a GTX 1660 Ti running on NVIDIA's 570 driver, all within a single X11 desktop environment on Lubuntu 24.04, LXQt, SDDM, and kernel 6.8. While the 1660 Ti handles all rendering tasks, the 670 is responsible solely for displaying its designated portion of the screen.
desktop: X copies it over with reverse PRIME ("Sink Output").

Each script explains itself in its first lines. Scripts marked *sudo*
change the system. `fw.sh`, `hide-nvk.sh`, `hide-va.sh`, `keep-1908.sh` and
`heal-670.sh` take `--undo`, and `undo-gpu.sh` undoes everything except the kernel.

## Setup, in order

| Script | What it does |
| --- | --- |
| `install.sh` *(sudo)* | nouveau for the 670, the X config, the SDDM display hook, `hide-nvk.sh`, `hide-va.sh`, the fstab fix; then reboot |
| `check.sh` | after each reboot: did every part take? Lines marked `FIX` say what to run |
| `kernel.sh` *(sudo)* | Ubuntu's current 6.8 kernel, and checks that the NVIDIA and it87 DKMS modules build for it |
| `fw.sh` *(sudo)* | nouveau runs NVIDIA's context-switch firmware on the 670 (needs `firmware/`, see below) |
| `keep-1908.sh` *(sudo)* | forces the 670's DVI-D port on at boot, with the Dell 1908FP's EDID (`dell-1908fp.edid`) |
| `heal-670.sh --install` | gives a 670 monitor its picture back automatically when X drops it (see below) |
| `undo-gpu.sh` *(sudo)* | puts everything back the way nvidia-installer left it |

Parts that `install.sh` runs, and that also run alone: `fix-x.sh` (X loading
no driver for the 670), `fix-login.sh` (static during login; uses
`gtx670-layout.py`), `hide-nvk.sh` (hides NVK, Mesa's Vulkan for the 670, so
no program opens a second 3D context on it), `hide-va.sh` (the same for
Mesa's VA-API video driver for the 670, which Steam, browsers and video
players load when they look for hardware decoding), `fstab-fix.py`.

## Tools

| Script | What it does |
| --- | --- |
| `kms-state.py` | which picture each of the 670's outputs shows: read-only, safe next to X |
| `heal-670.sh` | one manual heal; `--check` only reports |
| `heal-670-watch.py` | the auto-heal that `heal-670.sh --install` starts at every login |
| `clock.sh` *(sudo)* | lists or sets the 670's clock level |
| `context-test.sh` | can a game render on the 670 while X uses it? (on this card: no, it breaks X's channel) |
| `force-1908.sh` *(sudo)* | forces the 1908FP's port on, until the next reboot |
| `no670.py` | runs a command that cannot open the given device files (Landlock) |
| `on-670` | runs a Vulkan program on the 670 |
| `gpu-load.c` | a windowless Vulkan load test: `gcc -O2 -Wall -o gpu-load gpu-load.c -lvulkan` |

## Known limits

- **The 670 is display-only.** A second 3D context on it next to X's own
  (any game, `vulkaninfo`, Mesa GL) stalls or kills X's channel on the card,
  with nouveau's firmware and with NVIDIA's. Don't run Vulkan or Mesa GL
  programs on this desktop unless they are wrapped in `no670.py`.
- **A 670 monitor can lose its picture** (black, white static near the mouse
  pointer, windows invisible) when another of the 670's monitors gets re-set:
  at login, in Monitor Settings, or with xrandr. That's a bug in X's
  modesetting driver (xserver 21.1, still in upstream master). With reverse
  PRIME, every monitor on the 670 gets its own framebuffer id for one shared
  buffer, and re-setting a monitor deletes the newest id, even when another
  monitor is showing it. `heal-670.sh` switches that monitor to a narrower mode
  and back, which makes X rebuild the buffer and give every monitor a fresh id.
  Then it repaints. `heal-670.sh --install` does this automatically.
  `xserver-issue.md` is a draft bug report for X, with an untested fix.

## Not in the repo

- `firmware/`: NVIDIA's GK104 context-switch firmware (`nve4_fuc409c`,
  `nve4_fuc409d`, `nve4_fuc41ac`, `nve4_fuc41ad`), extracted from
  `NVIDIA-Linux-x86-325.15.run` with envytools' `extract_firmware.py`.
  NVIDIA doesn't allow passing these files on.
- Logs (`*.log`), the `backup-*` folders the sudo scripts write, and the
  `gpu-load` binary.

## See also

[Desktop_Aura](https://github.com/zelon88/Desktop_Aura): the keyboard and
case lighting, elecdex on each of the five monitors, and the Codestream
screensaver on this machine (`machines/PuterVIIII`).

## License

GPL-3.0: see `LICENSE`.
