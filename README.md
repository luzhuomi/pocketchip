# pocketchip kit

Take a PocketCHIP from the (dead) Next Thing Co. Jessie stack to **Debian 11 (bullseye)**,
then onward to **Debian 12 (bookworm)**,
keeping the pinned `4.4.13-ntc` kernel, and replace the defunct `pocket-home` launcher
with a minimal **lightdm + i3 + xterm + NetSurf** desktop plus a small `yad` settings panel.

This is the continuation of
[luzhuomi's PocketCHIP Debian 10 gist](https://gist.github.com/luzhuomi/526fbcc30f3522f09eacf20d0f776fa5)
(that one covers Jessie → Buster; the drift since it was written is recorded in
`runbook.md` Appendix C).

## What's here

| path | what |
|---|---|
| `runbook.md` | the full step-by-step: flash → jessie → stretch → buster → bullseye → desktop |
| `install-files.sh` | copies every chip-specific config into place (run as root, on the CHIP) |
| `rehearse.sh` | emulation rehearsal (runbook Appendix B): apt-hop mechanics, package set, config checks |
| `kernel/` | **Tier 1 kernel rebuild** — `KERNEL.md` (source/config provenance, build, deploy), `build-kernel.sh`, `ntc-linux.config` (NTC production config), `chip-linux/` (source), `out/` (zImage + dtb + modules + `8723bs.ko`) |
| `files/etc/apt/sources.list.<suite>` | `sources.list` per hop, all pointing at `archive.debian.org` |
| `files/etc/apt/apt.conf.d/99archive` | `Check-Valid-Until off` (archive Release files are stale) |
| `files/etc/X11/xorg.conf` | fbdev X config for the 480x272 LCD (no KMS on the 4.4 kernel) |
| `files/usr/share/X11/xorg.conf.d/45-pocket-touch.conf` | touchscreen axis-flip (`TransformationMatrix`) |
| `files/etc/lightdm/lightdm.conf.d/60-pocket-autologin.conf` | autologin `chip` into i3 |
| `files/etc/systemd/logind.conf.d/60-pocket-power.conf` | "home button = shutdown" fix |
| `files/etc/sudoers.d/pocket-backlight` | NOPASSWD for the backlight helper only |
| `files/usr/local/bin/pocket-backlight` | sysfs backlight setter (percent) |
| `files/usr/local/bin/pocket-settings` | the settings panel (Wi-Fi / volume / brightness / battery) |
| `files/home/chip/.config/i3/config` | i3 tuned for 480x272, `$mod` = Alt; bar via `pocket-status` (battery via `pocket-battery`) |
| `files/home/chip/.Xresources`, `.xsessionrc` | xterm font sizing |

## Host requirements (the laptop driving capture/flashing)

Any Ubuntu/Debian-based laptop; this is the exact set the kit was validated
with:

```sh
sudo apt install sunxi-tools fastboot u-boot-tools docker.io openssh-client git python3
```

| tool | package | used by |
|---|---|---|
| `sunxi-fel` | `sunxi-tools` | FEL handoff (`host-flash-image.sh`) |
| `fastboot` | `fastboot` | writes the rootfs sparse over the gadget |
| `mkimage` | `u-boot-tools` | builds the U-Boot flash script |
| `docker` | `docker.io` (or Docker CE) | capture scrub+mkfs (`host-capture-image.sh`), `image/build-mkfs-ubifs.sh`, kernel build + `rehearse.sh` |
| `ssh`, `scp` | `openssh-client` | board access during capture (board IP from `~/chip-ip`) |
| `git`, `python3` | — | rebuilds; `image/ubinize-dist3.py` is stdlib-only |

Notes:

* the user running the scripts needs `docker` group membership (or sudo);
* `host-fel-prep.sh`, `host-fix-modemmanager.sh`, `host-reset-serial.sh`
  need nothing extra — they drive systemd/udev/sysfs already present on a
  desktop install;
* board-side, the detached-hop pattern uses `screen` (install once on the
  CHIP: `sudo apt install screen`);
* the board only accepts the kit's ed25519 key — add to the laptop's
  `~/.ssh/config`:
  `Host <board-ip>` → `User chip` + `IdentityFile ~/.ssh/id_ed25519_chip`.

## Status of this kit

* **Rehearsed on armhf emulation** (Docker + qemu-user, `rehearse.sh full`) — **PASS**
  (2026-11-28): archive sources & `Check-Valid-Until` handling, keyring bootstrap,
  the `bullseye-security` rename, the buster→bullseye upgrade itself (glibc ends at
  `2.31-13+deb11u14`), the full §6 package set incl. `firefox-esr 140.14.0esr`,
  379 packages, and all config checks (i3 config valid inside a 480x272 Xvfb, fbdev
  driver present at `/usr/lib/xorg/modules/drivers/` — matches the `xorg.conf`
  `ModulePath`).
* **Tested on real hardware.**
  - bullseye: full §8 on-device checklist passed (2026-11-29/30).
  - image pipeline: the captured bullseye image was flashed and booted on a
    second CHIP (test chip, 2026-11-30) — `host-capture-image.sh` →
    `host-flash-image.sh` round-trip proven, including the dist3 wrapper
    reproducing the factory artifact byte-for-byte.
  - bookworm: the bullseye→bookworm hop ran live on the dev board
    (2026-11-30, runbook §10), and the captured bookworm snapshot was
    flashed and booted on the test chip (2026-12-01).
  - what still can only be validated on the device is runbook §8, the
    on-device checklist.
