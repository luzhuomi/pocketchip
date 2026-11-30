# pocketchip-bullseye kit

Take a PocketCHIP from the (dead) Next Thing Co. Jessie stack to **Debian 11 (bullseye)**,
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
| `files/home/chip/.config/i3/config` | i3 tuned for 480x272, `$mod` = Alt |
| `files/home/chip/.config/i3status/config` | bar: wifi quality, battery, clock |
| `files/home/chip/.Xresources`, `.xsessionrc` | xterm font sizing |

## Status of this kit

* **Rehearsed on armhf emulation** (Docker + qemu-user, `rehearse.sh full`) — **PASS**
  (2026-11-28): archive sources & `Check-Valid-Until` handling, keyring bootstrap,
  the `bullseye-security` rename, the buster→bullseye upgrade itself (glibc ends at
  `2.31-13+deb11u14`), the full §6 package set incl. `firefox-esr 140.14.0esr`,
  379 packages, and all config checks (i3 config valid inside a 480x272 Xvfb, fbdev
  driver present at `/usr/lib/xorg/modules/drivers/` — matches the `xorg.conf`
  `ModulePath`).
* **Not yet run on real hardware.** The kernel/sysfs-dependent bits (zram on
  4.4.13-ntc, backlight/battery nodes, touch matrix values, Wi-Fi firmware, FEL
  flashing) can only be validated on the device — runbook §8 is the on-device
  checklist.