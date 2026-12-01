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

## Host requirements (the host machine driving capture/flashing)

Any Ubuntu/Debian-based host machine; this is the exact set the kit was validated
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
* the board only accepts the kit's ed25519 key — add to the host machine's
  `~/.ssh/config`:
  `Host <board-ip>` → `User chip` + `IdentityFile ~/.ssh/id_ed25519_chip`.

## Connectivity: getting the board on wifi

A flashed or freshly captured image **deliberately ships with no wifi state** —
the capture scrub removes the PSK profile (so snapshots are shareable), and a
fresh flash therefore has no network config. First connectivity has to be set
up **on the board**. Three ways in:

**On a PocketCHIP (screen + keyboard):**

1. Boot to the i3 desktop; open a terminal (`$mod+Return`; `$mod` is Alt).
2. `nmtui` — or press `$mod+s` for the `pocket-settings` panel, which has a
   **Wi-Fi** button that launches it.
3. *Activate a connection* → pick your SSID → enter the PSK. Then back in the
   terminal, make it stick across reboots:

   ```sh
   nmcli c m "<SSID>" connection.autoconnect yes
   ```

**On a headless CHIP (USB serial console):**

The board exposes `/dev/ttyACM0` (the `0525:a4aa` CDC gadget). From the host machine:

```sh
sudo bash host-fix-modemmanager.sh      # once — stops ModemManager stealing the port
screen /dev/ttyACM0 115200              # login chip/chip
nmcli dev wifi connect "<SSID>" password "<psk>"
nmcli c m "<SSID>" connection.autoconnect yes
```

**Over the USB gadget (no serial, no wifi):**

The board ships a `usb0_linklocal` NetworkManager profile. Plug the USB cable
into the host machine, get the board's link-local address (visible on the serial
console, or `ping chip.local`), then `ssh chip@<that-address>` and run the
`nmcli` steps above.

Notes:

* `connection.autoconnect yes` matters: hops and captures reboot the board
  unattended, and wifi must come back on its own.
* The kit already disables the 8723bs driver's aggressive power-save
  (`/etc/modprobe.d/8723bs-powersave.conf` on the board) — without it, wifi
  dies mid-download on an otherwise healthy link (runbook §9).
* The board only accepts the kit's ed25519 key for ssh; see the
  `~/.ssh/config` snippet in *Host requirements* above.

## Downloading a released snapshot

Prebuilt, flash-validated snapshots are attached to this repo's
[GitHub Releases](https://github.com/luzhuomi/pocketchip/releases) — you don't
have to run the capture pipeline to get a bootable image. The release assets
are flat files, so use the fetch script to lay them out the way the flasher
expects (and verify them):

```sh
bash host-fetch-release.sh                    # latest release, into ./chip-flash
bash host-fetch-release.sh bookworm-20261130 ~/chip-flash
```

Result: `~/chip-flash/flash-dir/` holding the sparse UBI image, u-boot env and
SPL/u-boot artifacts, checksum-verified — ready for:

```sh
sudo bash host-flash-image.sh ~/chip-flash/flash-dir
```

The fetcher downloads only the flashable set (`rootfs.ubifs`, the other build
intermediate, is optional — for inspecting or re-deriving the image). Re-running the script resumes interrupted downloads.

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
  - trixie: the bookworm→trixie hop ran live on the dev board (2026-12-01,
    runbook §11), and the captured trixie snapshot was flashed and booted on
    the test chip (same day) — desktop, LCD and wifi fine; a touch-digitizer
    drift on that unit turned out to be per-unit hardware, unrelated to the
    image.
  - what still can only be validated on the device is runbook §8, the
    on-device checklist.

![PocketCHIP running the flashed bookworm snapshot: neofetch in xterm under i3, Debian 12, kernel 4.4.13-ntc-mlc, pocket-status bar showing net/battery/clock](screenshots/bookworm-kernel44.jpg)

*The test chip after being flashed with the bookworm snapshot (2026-11-30):
Debian 12 on the pinned `4.4.13-ntc-mlc` kernel, i3 + xterm on the §7b LCD
config, `pocket-status` bar (net / battery / clock) at the bottom.*

* **Prebuilt images** (flash-validated snapshots on GitHub Releases):
  - [`trixie-20261201`](https://github.com/luzhuomi/pocketchip/releases/tag/trixie-20261201)
    — Debian 13 snapshot; boots with the desktop working out of the box
    (ships the §11 fbdev-seat rule + timesyncd).
  - [`bookworm-20261130`](https://github.com/luzhuomi/pocketchip/releases/tag/bookworm-20261130)
    — Debian 12 snapshot.
  See *Downloading a released snapshot* above; the shipped `rootfs.tar.gz`
  is always the scrubbed tree.
