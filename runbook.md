# PocketCHIP → Debian 11 (bullseye) — runbook

Continuation of the
[Debian 10 gist](https://gist.github.com/luzhuomi/526fbcc30f3522f09eacf20d0f776fa5)
(that one ends at Buster). Goal: **bullseye** on the pinned `4.4.13-ntc` kernel, with a
simple desktop (lightdm + i3 + xterm + NetSurf) and a small settings panel instead of
the long-dead `pocket-home` launcher.

**Companion documents:** the state-capture pipeline (board → flashable image,
with the NTC disk-format reverse engineering) lives in
[IMAGE-CAPTURE.md](IMAGE-CAPTURE.md). This runbook stays focused on the
jessie→bullseye upgrade itself.

## Ground rules (read first)

1. **The 4.4.13-ntc kernel never changes.** Mainline U-Boot/kernel cannot use the CHIP's
   internal NAND (linux-sunxi), so `linux-image-4.4.13-ntc-mlc` (or whatever ntc kernel
   deb your image runs) stays while the whole userland moves around it.
   Bullseye needs kernel ≥ 3.2 — 4.4.13 is fine.
2. **Every suite involved is archived.** jessie, stretch, buster *and* bullseye now live
   on `http://archive.debian.org` (bullseye LTS ended 2026-08-31). All sources in this
   kit point there, and `Check-Valid-Until` stays off permanently (`99archive`).
   The final system is frozen-at-last-security-state; that's the deal with bullseye.
3. **One hop at a time**: jessie → stretch → buster → bullseye. apt cannot skip suites.
   Reboot and verify between hops.
4. **Run each hop detached on the CHIP itself**, and keep the USB serial console open
   as your eyes (`screen /dev/ttyACM0 115200` from the host). Do not run the hop
   *inside* a serial or ssh session: NetworkManager *and* ssh both get restarted
   mid-upgrade (dag7dev's gist lockout report is exactly this failure), and pulling
   the USB cable kills the getty holding the session. On the CHIP:
   `sudo screen -dmS hop /root/hop.sh`, where the script logs to a file under `/root`,
   ends with `echo EXIT_CODE=$? >>log`, and **exports `DEBIAN_FRONTEND=noninteractive`**
   — otherwise the first debconf dialog waits forever inside the detached session
   (hit live: stretch's libc6 asks "Restart services during package upgrades without
   asking?" and the hop sat unanswered for 90 minutes). **Never log to `/tmp` — it's tmpfs**; a
   brown-out erases the log along with the session (hit live: a power-cut mid-hop
   left no trace of the log, only dpkg state to read).
5. **~1.5 GB free on `/` per hop.** Most boards have a 4 GB NAND, some 8 GB (this
   kit's test board is an 8 GB Hynix with 6.4 G free). `df -h /` before every hop;
   `sudo apt clean` between hops.
6. **Backups/rollback**: the FEL flash (`Flash-CHIP` / CHIP-tools) is the safety net and
   always available. If a hop goes sideways, reflash and retry — nothing here is brave.
7. **Never swap the power cable while the board runs.** Pulling micro-USB live is an
   unclean power cut; journal replay after repeated cuts can roll back committed-looking
   writes — on the test board this progressively ate `login`/PAM until no auth path
   worked (serial login failed at the username stage, taking wifi repair and ssh with
   it; only a reflash recovered it). Protocol: `sudo shutdown -h now` → swap the cable →
   1 s on the button. Run heavy hops on wall power (micro-USB from a ≥1 A charger,
   board blind but the detached hop doesn't care), and use a systemd oneshot
   (`After=network-online.target`) to auto-launch each hop at boot so nothing needs
   a console while the wall cable is in. Verify between hops on the laptop cable.

## 1. Preparation (fresh start from stock)

* Flash the newest stock NTC image from a Linux host
  (`git clone https://github.com/thore-krug/Flash-CHIP.git && ./Flash.sh`,
  FEL+GND pin bridged, or the CHIP-tools route). `chip.jfpossibilities.com` still hosts
  the images (server build 149 verified live 2026-11-28);
  [ossmalta.eu](https://ossmalta.eu/the-chip-flash-collection/) mirrors them.
  Answer the flavour prompt `sn` = headless **s**erver + no-limit power mode **n**
  (`p` for the PocketCHIP image). Host-side gotchas, all hit live on Ubuntu 24.04:
  * `android-tools-fastboot` no longer exists as a package — it's just `fastboot` now;
    Flash.sh's apt line aborts until you drop the dead name (and its duplicate
    `u-boot-tools` entries).
  * drop `-i 0x1f3a -u` from every fastboot call — 5 places (`common.sh` ×3,
    `chip-fel-flash.sh` ×2); modern fastboot (34.x) rejects them.
  * `sunxi-tools` 1.4.1 remains the fallback for `usb_bulk_send ERROR -7`; the
    packaged 1.4.2+git worked fine here.
  * **ModemManager steals `/dev/ttyACM0`.** It probes the CHIP's CDC gadget
    (0525:a4aa) as a modem and holds the port exclusively — every other open
    fails with `EBUSY`, and the serial console looks dead even though the board
    is fine. Run `sudo bash host-fix-modemmanager.sh` from this kit once; it
    installs a udev rule (`ID_MM_DEVICE_IGNORE=1`) and restarts ModemManager.
    Hit live on Ubuntu 24.04.
  * After several board reboots-without-replug, `cdc_acm` itself can wedge:
    `EBUSY` on open with **no** process holding the port. `sudo bash
    host-reset-serial.sh` unbinds/rebinds the driver and recreates the tty —
    no cable touch, so the board keeps running. (Plain replug also works but
    power-glitches the board into a reboot.)
  * **Power is the #1 gotcha.** The flash runs U-Boot on the board for minutes; with
    no battery the board browns out mid-flash — it just vanishes from USB at
    `waiting for fel`/`waiting for fastboot`. A spec-compliant 900 mA laptop USB-A
    port proved marginal too: the test board browned out twice on a ThinkPad P52
    USB 3.1 port (once mid-flash, once in the heavy dpkg/NAND phase of a hop). NTC's
    numbers (900 mA minimum, 2 A ideal) describe *sustained* load, which port current
    alone doesn't cover. For long operations prefer 5 V ≥1 A into `CHG-IN` (U13 right
    column pin 1; GND is its left-column neighbour), or any 1S LiPo on the JST-PH
    socket (− toward the board edge). FEL itself is ~80 mA and always works — that is
    exactly why flashing seems fine while booting fails.
  * **After a successful flash the board does NOT reboot** — the script's default
    ending leaves U-Boot in a `sleep 10` loop (only `-r` resets it). Power-cycle:
    hold the button next to U13 for 10 s (white PWR LED off), then 1 s (on).
  * A CHIP whose NAND boot image is corrupt **drops into FEL by itself** — no bridge
    needed. `1f3a:efe8` in `lsusb` with the header untouched *is* the diagnosis:
    reflash. (LEDs: white = PWR, purple = charge. White off + purple on = board is
    off-but-charging; 1 s on the button turns it on.)
* First boot, then get your two ways in:
  * serial console: the headless server image runs the getty stock — the host sees
    `/dev/ttyACM0` (the `0525:a4aa` CDC composite gadget; older `g_serial` images show
    up as `/dev/ttyUSB0` instead). `screen /dev/ttyACM0 115200`, login `chip`/`chip`.
    If there's no prompt: `sudo systemctl status serial-getty@ttyGS0.service` — enable
    it (`sudo systemctl enable --now serial-getty@ttyGS0.service`).
  * ssh over wifi + NetworkManager: connect, then
    `nmcli c m <SSID> connection.autoconnect yes` so it reconnects unattended.
* **Keyring once, covers every hop**: the stock Jessie keyring is too old to verify the
  later suites' Release signatures. Install the bullseye-era keyring by hand:

  ```sh
  sudo apt install --no-install-recommends wget ca-certificates
  # NOTE: the bullseye-era keyring is archived under its +deb11u1 point-release name
  wget http://archive.debian.org/debian/pool/main/d/debian-archive-keyring/debian-archive-keyring_2021.1.1+deb11u1_all.deb
  sudo dpkg -i debian-archive-keyring_2021.1.1+deb11u1_all.deb
  # if that ever 404s, browse the pool dir and take the newest *_all.deb:
  # http://archive.debian.org/debian/pool/main/d/debian-archive-keyring/
  ```

  (If that filename 404s, browse the same pool dir and take the newest `_all.deb`.)
  Note: this fixes *missing* keys for later suites. The **jessie** repos still print
  `KEYEXPIRED`/`NO_PUBKEY` warnings afterwards — those signing keys are genuinely
  expired in 2026 and no keyring fixes that. The lists still fetch, but jessie's
  apt 1.0.9 refuses `-y` installs while anything is unauthenticated: add
  `--force-yes` whenever a hop reports unauthenticated repos (definitely needed for
  the jessie hop; later apt versions may accept plain `-y` — check the warnings).
* **Hold the kernel now**, so no hop ever touches it:

  ```sh
  dpkg -l | grep -i -E "ntc|chip"        # note the exact kernel package name(s)
  sudo apt-mark hold linux-image-4.4.13-ntc-mlc \
    chip-mali-modules-4.4.13-ntc-mlc rtl8723bs-mp-driver-modules-4.4.13-ntc-mlc
  # the kernel-coupled -mlc module packages are what apt actually tries to touch in a
  # hop — hold them alongside the kernel image (names verified on server build 149)
  ```
* Purge the NTC UI stuff before the first hop — it depends on jessie libs and only gets
  in the way (it's what this kit replaces):

  ```sh
  dpkg -l | grep -i -E "pocket|chip"    # review first!
  sudo apt purge pocket-home pocket-ui  # ...whatever the list shows; keep kernel/u-boot debs
  ```
  On the headless server image there is no pocket-home/pocket-ui — what you get is
  `chip-power`, `chip-hwtest`, `chip-dt-overlays` and the `-mlc` module packages.
  Those are small and functional; leave them, and let a hop remove only what it must.
* Fix the ssh host key bug (vigliag, gist comments): `sudo mv /etc/rc.local.orig /etc/rc.local`
  (the NTC rc.local regenerates host keys every boot once rsa1 goes away).
* Point sources at archived jessie and update:

  ```sh
  sudo install -m 0644 files/etc/apt/sources.list.jessie /etc/apt/sources.list
  sudo install -m 0644 files/etc/apt/apt.conf.d/99archive /etc/apt/apt.conf.d/99archive
  # stock jessie has no `apt` frontend and no `full-upgrade` verb (both arrived in
  # apt 1.1 / stretch); on the stock image the correct form is:
  sudo apt-get update && sudo apt-get -y --force-yes dist-upgrade
  sudo reboot
  ```

## 2. Hop: jessie → stretch

From the serial console, in tmux/screen:

```sh
sudo install -m 0644 files/etc/apt/sources.list.stretch /etc/apt/sources.list
sudo apt update
sudo apt full-upgrade          # watch conffile prompts: keep YOURS (N) for chip-specific
                               # files (NM config, xorg.conf); default (Y) for the rest
sudo apt autoremove --purge
df -h /                         # ≥ ~1 GB free before rebooting
sudo reboot
```

Post-reboot checks (do these after **every** hop):

```sh
cat /etc/os-release | head -n2         # expected suite
uname -r                               # 4.4.13-ntc-…  (must never change)
apt-mark showhold                     # kernel still held
ls /boot | grep -i ntc                 # kernel + dtb still there
```

Known stretch notes: `update-initramfs` may warn about missing modules for the ntc kernel
— harmless, U-Boot boots the kernel directly. If X broke, don't fix it here: we don't
need X until the end (the armsoc/xorg dance from the gist is only for people who want a
GUI at every stage).

## 3. Hop: stretch → buster

```sh
sudo install -m 0644 files/etc/apt/sources.list.buster /etc/apt/sources.list
sudo apt update
sudo apt full-upgrade
sudo apt autoremove --purge && sudo apt clean
df -h /
sudo reboot
```

Then the post-reboot checks above. This hop is the one the gist covers fully.

## 4. Hop: buster → bullseye (last hop)

Note the security-suite rename (`buster/updates` → `bullseye-security`) — it's already
baked into `sources.list.bullseye`.

```sh
sudo install -m 0644 files/etc/apt/sources.list.bullseye /etc/apt/sources.list
sudo apt update
sudo apt full-upgrade
```

* **python2 goes away in this hop.** dpkg will list `python-*` removals — accept them.
  The remaining NTC helper scripts (if any survived the prep purge) die here; that's fine,
  the CHIP doesn't need them post-upgrade.
* If it offers `linux-image-*`, `firmware-*` or `bluez-firmware`: decline — useless on the
  pinned kernel and pure NAND waste. Find what pulls them (`apt-cache rdeps <pkg>`) if
  something insists.
* iptables/nftables, AppArmor defaults change — irrelevant on a stock CHIP config.

```sh
sudo apt autoremove --purge && sudo apt clean
df -h /
sudo reboot
```

## 5. Finalize bullseye

```sh
cat /etc/os-release                     # Debian GNU/Linux 11 (bullseye)
sudo apt-mark showhold                  # kernel package(s) still held
grep -r "" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -v "^#"
                                        # → archive.debian.org bullseye + bullseye-security
                                        #   and nothing about chip.jfpossibilities or ntc
```

The ntc kernel deb survives fine with its repo lines gone (rhaberkorn's gist question):
installed packages don't need their repo. `99archive` stays — bullseye is archived now.

## 6. Install the desktop stack

This replaces the stock `pocket-home` shell with: lightdm autologin → i3 → dmenu/xterm,
the settings panel, and NetSurf as the browser. (Firefox ESR is **out**: no zram module
on the ntc kernel → no swap → it OOM-kills.)

```sh
sudo apt install --no-install-recommends \
    xserver-xorg-core xserver-xorg-video-fbdev \
    xserver-xorg-input-evdev xserver-xorg-input-libinput \
    lightdm lightdm-gtk-greeter i3 dmenu \
    xterm fonts-dejavu-core alsa-utils network-manager \
    netsurf-gtk yad lxappearance \
    x11-xserver-utils xinput
# optional diagnostics: evtest (raw input events), xdotool (pointer poll)
```

(`xserver-xorg-core` explicitly: with `--no-install-recommends` nothing else
guarantees the X server binary itself gets installed.)

`--no-install-recommends` roughly halves the footprint; you can add packages back later.

Swap: the only option on UBIFS would be zram (no swapfile), but **verified on
4.4.13-ntc-mlc: the kernel ships no zram module** — `modprobe zram` fails. No swap, so
keep the workload NetSurf-sized; `zram-tools` is not worth installing.

Disable what you don't need: `sudo systemctl disable bluetooth cups 2>/dev/null || true`.

## 7. Apply the pocket configs

Copy this kit to the CHIP (`scp -r` it over, or from USB), then on the CHIP:

```sh
sudo ./install-files.sh
```

That installs, in one shot:

* `files/etc/X11/xorg.conf` — fbdev X on the LCD (no KMS on 4.4; `/dev/fb0`).
* `files/usr/share/X11/xorg.conf.d/45-pocket-touch.conf` — the touchscreen
  `TransformationMatrix` flip from the gist (the `Calibration`/`SwapAxes` lines only act
  if X loads evdev for the touch panel; the matrix works under libinput too).
* lightdm autologin for `chip` straight into i3 (`user-session=i3`).
* the logind drop-in (`HandlePowerKey=ignore`) — the PocketCHIP "home button is wired to
  the power key" fix, as a drop-in so upgrades can't take it away.
* `sudoers.d/pocket-backlight` + `pocket-backlight` helper + `pocket-settings` panel.
* `sudoers.d/pocket-battery` + `pocket-battery` fuel gauge: the ntc kernel ships **no
  AXP209 battery driver** (MFD registers only the regulator and the USB supply — there is
  no `/sys/class/power_supply/battery`), so the script reads the PMU's battery registers
  straight from the regmap debugfs and estimates charge from the cell voltage. The bar
  shows `C 85%` (charging) / `D 42%` / `no bat`. Two quirks: the PMU latches "battery
  present" (reg 0x00 bit 3) **only while charge current flows** — off-charger the gauge
  detects the pack by plausible cell voltage instead (hit live: unplugged, the board
  keeps running at 4.07 V while bit 3 reads 0) — and the estimate is optimistic while
  charging (CV phase reads high).
* `pocket-home` — home-button handler (i3 binds the power key to it): press = clean
  `home` workspace, press again = back where you were.
* i3 + xterm config for the 480x272 screen (fonts bumped for the small glass —
  12pt across the board: xterm (42x12 geometry), window titles, bar, dmenu — tuned on
  the panel, not guessed). The bar's status line is **`pocket-status`**, not i3status:
  Debian's i3status 2.13 rejects `custom` block definitions ("no such option 'custom'" —
  hit live, bar down) and silently ignores order-only custom entries; `pocket-status`
  emits the same i3bar stream itself (net / battery / clock).

Then:

```sh
sudo systemctl enable lightdm NetworkManager
sudo systemctl set-default graphical.target
sudo reboot
```

## 7b. LCD fix — server image in a PocketCHIP case (verified live)

If you flashed the **server** image (or jessie-upgraded from one) and the desktop renders
squeezed into the **left half** of the glass, the kernel is scanning the panel with the
wrong timing. Root cause chain:

* the 4.4.13-ntc kernel's `sun4i-drm` + `panel-simple` know exactly one CHIP-era panel:
  `olimex,lcd-olinuxino-43-ts` (9 MHz, 480x272 — the wrong scan timings for the pocket
  panel; the desktop lands in the left half, right half dark);
* there is **no** `sun5i-r8-pocketchip.dts` anywhere in NTC's kernel repo — every branch
  builds only `sun5i-r8-chip.dtb`, and U-Boot *injects* the Olimex panel node into the
  FDT at boot;
* the stock PocketCHIP image never had this problem because its U-Boot initialized the
  LCD itself and handed off a framebuffer the kernel never took back.

The fix replicates that stock mechanism, in three parts.

**Part 1 — U-Boot env: `video-mode`.** The server (b149) and pocket (b126) U-Boots both
contain the pocket-LCD mode + power sequence (`lcd_reset`/`lcd_power`/
`lcd_backlight_pwm`); only the env variable differs. Env ground truth on the stock flash
layout: `/dev/mtd3`, `ENV_SIZE = 0x400000` (the whole 4 MB partition), CRC32 stored
**little-endian** at offset 0 over the remaining `0x400000 - 4` bytes, `key=value\0`
entries double-null-terminated, zero padding, and the erase block (4 MB) equals the
whole partition. Bullseye's `fw_setenv` **cannot** set it (§9: libubootenv 0.3.2 rejects
`MTD_MLCNANDFLASH`) — rewrite the partition directly. The board has no python3, so patch
on the laptop:

```sh
# laptop: dump, verify CRC, replace video-mode, rebuild
ssh chip@CHIP 'sudo dd if=/dev/mtd3 bs=1024k 2>/dev/null | base64 -w0' > env.b64
python3 - <<'EOF'
import base64, zlib, struct
data = base64.b64decode(open("env.b64").read())
assert len(data) == 0x400000
stored = struct.unpack("<I", data[:4])[0]
assert stored == zlib.crc32(data[4:]) & 0xffffffff, "CRC mismatch - do not write"
payload = data[4:]; end = payload.find(b"\0\0")
entries = payload[:end].split(b"\0")
out = [b"video-mode=sunxi:480x272-16@60,monitor=lcd" if e.startswith(b"video-mode=")
       else e for e in entries]
body = b"\0".join(out) + b"\0\0"
pad = b"\0" * (0x400000 - 4 - len(body))
open("env-new.bin","wb").write(
    struct.pack("<I", zlib.crc32(body + pad) & 0xffffffff) + body + pad)
EOF
scp env-new.bin chip@CHIP:/tmp/
# board: backup, erase, write, verify byte-exact
sudo cp /dev/mtd3 /root/env-backup.bin      # snapshot first
sudo mv /tmp/env-new.bin /root/
sudo flash_erase /dev/mtd3 0 1              # one 4 MB erase block = whole partition
sudo nandwrite -p /dev/mtd3 /root/env-new.bin
sudo dd if=/dev/mtd3 bs=1024k 2>/dev/null | md5sum   # must equal md5sum /root/env-new.bin
```

**Part 2 — DTB: stop the kernel takeover.** With `video-mode` set, U-Boot hands the
kernel a `simple-framebuffer` — but 2 s into boot `sun4i-drm` still binds
(`fb: switching to sun4i-drm-fb from simple`) and re-squeezes. Disable the kernel's
display master so the handoff survives (the DIP-overlay template stubs in the DTB are
inert — all-zero phandles, no compatible):

```sh
# laptop (dtc from device-tree-compiler)
scp chip@CHIP:/boot/sun5i-r8-chip.dtb .
cp sun5i-r8-chip.dtb sun5i-r8-chip.dtb.orig
dtc -I dtb -O dts sun5i-r8-chip.dtb > chip.dts
python3 - <<'EOF'
text = open("chip.dts").read()
pat = '\t\tcompatible = "allwinner,sun5i-a13-display-engine";'
assert text.count(pat) == 1
open("chip-patched.dts","w").write(
    text.replace(pat, '\t\tstatus = "disabled";\n' + pat))
EOF
dtc -I dts -O dtb -o sun5i-r8-chip.dtb.new chip-patched.dts
scp sun5i-r8-chip.dtb.new chip@CHIP:/tmp/
# board: backup, install, flush
sudo cp /boot/sun5i-r8-chip.dtb /root/sun5i-r8-chip.dtb.pre-display-off
sudo mv /tmp/sun5i-r8-chip.dtb.new /boot/sun5i-r8-chip.dtb && sudo sync
```

**Part 3 — xorg.conf depth.** U-Boot's simplefb is fixed-format **32 bpp** (`x8r8g8b8`);
the kernel cannot re-format it, and the old `DefaultDepth 16` (tuned to the 16 bpp DRM
framebuffer) makes fbdev fail with `FBIOPUT_VSCREENINFO succeeded but modified mode`.
The kit's `files/etc/X11/xorg.conf` already says `DefaultDepth 24`.

**Verify after reboot:**

```sh
readlink -f /sys/class/graphics/fb0/device   # want .../5ff80000.framebuffer (simplefb)
cat /sys/class/graphics/fb0/modes            # want U:480x272p-0
dmesg | grep -iE "sun4i|switching to"        # want: no sun4i-drm lines, no takeover
```

## 8. On-device verification checklist

```sh
# after reboot you should land straight in i3, as chip, on the LCD.
cat /etc/os-release                    # bullseye
uname -r                               # 4.4.13-ntc-*
zramctl                                # fails on 4.4.13-ntc-mlc: no zram module — expected, skip
xinput list                            # shows the touchscreen
cat /sys/class/backlight/*/max_brightness
cat /sys/class/power_supply/*/uevent  # only axp20x-usb: ntc kernel has no battery driver
/usr/local/bin/pocket-battery          # want "C n%" / "D n%" (the bar's battery block)
```

For driving the desktop — every keybinding and the touch behavior — see **§8b, the
desktop cheat sheet** below.

Functional checks:

* [ ] display: desktop fills the glass full-width, right half alive (§7b) — fb0 is the
      U-Boot simplefb, not sun4i-drm
* [ ] touch: tap correct spot, cursor lands there (not mirrored) — else fix matrix values
* [ ] press the home button → jumps to the clean `home` workspace, press again returns
      (`pocket-home`), and the chip stays on throughout
* [ ] battery: the bar shows a charge estimate (`C n%` on charger, `D n%` off) — not
      "no bat". The pack charges (PMU reg 0x00 bit 2/3) even though sysfs has no battery
      node; userspace gauge via `pocket-battery` (§7)
* [ ] Wi-Fi reconnects after a bounce (autoconnect yes)
* [ ] volume keys / `alsamixer` make noise (`speaker-test -c2` in xterm)
* [ ] NetSurf renders (Firefox ESR skipped: no zram module → no swap on the ntc kernel)
* [ ] brightness slider actually dims the LCD
* [ ] serial console (`screen /dev/ttyACM0 115200`) still gives you a login

## 8b. Desktop cheat sheet — driving i3 from the PocketCHIP keyboard

`$mod` is **Alt** — the hardware keyboard has no Super key. (Attached a USB keyboard and
want the standard Super-based config? `i3-config-wizard` regenerates one; this kit's
config keeps working alongside it only if you don't overwrite it.)

**Launch things**

| keys | does |
|---|---|
| `Alt+Enter` | xterm |
| `Alt+d` | dmenu — type to filter installed apps, Enter runs, Esc closes |
| `Alt+s` | settings panel (Wi-Fi `nmtui`, volume `alsamixer`, brightness, battery info) |
| `Alt+b` | NetSurf browser |
| **home button** | phone-style: jump to the clean `home` workspace; press again → back where you were (bound to the power key via `pocket-home`; the board never powers off from it) |

**Windows**

| keys | does |
|---|---|
| `Alt+arrows` | move focus between windows |
| `Alt+Shift+arrows` | move the window |
| `Alt+Shift+q` | close window |
| `Alt+f` | fullscreen toggle |
| `Alt+h` / `Alt+v` | split next window horizontally / vertically |
| `Alt+Shift+space` | toggle floating (pop-out) |
| `Alt+space` | jump focus between tiling and floating windows |
| `Alt+r` then arrows | resize mode (Enter/Esc to leave) |
| hold `Alt` + drag | move a floating window (works with the touchscreen) |

New windows stack **vertically, full-width** (`default_orientation vertical`) — 480 px is
too narrow to split sideways. Think of the screen as a deck of full-width strips.

**Minimize / recall** — i3 has no minimize; the **scratchpad** is the equivalent:

| keys | does |
|---|---|
| `Alt+Shift+-` | minimize: hide the focused window |
| `Alt+-` | recall: bring it back; press again to cycle through everything hidden |

Hidden windows survive workspace switches; recall pops them over whatever you're on.

**Workspaces**

| keys | does |
|---|---|
| `Alt+1` … `Alt+4` | switch to workspace 1-4 |
| `Alt+Shift+1` … `Alt+Shift+4` | send the focused window there |

**Volume** — `Alt+PgUp` / `Alt+PgDn` (5% steps); on keyboards that emit them,
`XF86AudioRaiseVolume`/`Lower`/`Mute` do the same.

**Exit** — `Alt+Shift+e` brings up a confirm bar; Yes exits i3 and lightdm logs you back
in (autologin). There is no lock screen and nothing sleeps.

## 9. Troubleshooting

| symptom | fix |
|---|---|
| apt: `NO_PUBKEY` / unverified Release | rerun the keyring `dpkg -i` from §1 (newer `_all.deb` from the pool dir if needed) |
| apt: Release "expired" / Valid-Until | `99archive` must exist (`Acquire::Check-Valid-Until "false"`) |
| locked out after a reboot | you skipped the serial console. FEL reflash, start over, keep serial attached |
| dpkg wants to remove the ntc kernel | say no; `apt-mark hold` should have prevented it |
| conffile prompt mid-hop | keep yours (N) for chip configs, maintainer version for stock stuff |
| `update-initramfs` warnings re ntc kernel | harmless, U-Boot boots the kernel directly |
| ssh host keys change every boot | restore `/etc/rc.local` from `/etc/rc.local.orig` |
| X: black screen / no signal | `/dev/fb0` present? `cat /var/log/Xorg.0.log`; xorg.conf must be the fbdev one |
| X: touch mirrored/flipped | `45-pocket-touch.conf` missing, or libinput vs evdev pick — adjust values via `xinput_calibrator`-style probing |
| X: desktop squeezed into the left half of the glass (right half dark) | the kernel's `sun4i-drm` drives the panel with `panel-simple`'s only CHIP-era timing (`olimex,lcd-olinuxino-43-ts`) — wrong for the pocket panel (and no pocket DTS exists in NTC's repo; U-Boot injects the Olimex node). Fix replicating the stock pocket handoff — env `video-mode=sunxi:480x272-16@60,monitor=lcd` + DTB `display-engine` disabled + `DefaultDepth 24`: full procedure in **§7b** |
| `fw_printenv`/`fw_setenv`: "Configuration file wrong or corrupted" with any config | libubootenv 0.3.2 (bullseye) accepts only `MTD_NORFLASH`/`MTD_NANDFLASH`; the CHIP's MLC NAND reports `MTD_MLCNANDFLASH` (`strace` on `MEMGETINFO` shows the type) so the device check always fails — fixed upstream in later libubootenv. Use the direct `flash_erase`+`nandwrite` rewrite (§7b part 1) |
| X: `FBDEV(0): FBIOPUT_VSCREENINFO succeeded but modified mode` / mode init failed | U-Boot's simplefb is fixed-format 32 bpp (`x8r8g8b8`) — the kernel can't re-format it. `DefaultDepth` in `/etc/X11/xorg.conf` must be **24**, not 16 (the old sun4i-drm fb was 16 bpp). §7b part 3 |
| lightdm loops / no i3 session | `ls /usr/share/xsessions/i3.desktop`; `user-session=i3` in the drop-in |
| `dpkg-deb ... lzma error: compressed data is corrupt` / `corrupted package archive` | a power-cut mid-download left a corrupt .deb in the cache (right size, wrong bytes — apt doesn't re-check cached files). Delete that one file from `/var/cache/apt/archives/` and re-run the hop; it re-downloads |
| `apt-get update` prints "Failed to fetch ... Some index files failed to download" but the hop script proceeds and reports 0 upgrades | `apt-get update` exits 0 even when *every* fetch failed — a no-network boot silently "completes" a hop against the stale cached lists (hit live: a hop marked itself done with `EXIT_CODE=0` and zero packages). Guard hops by checking the new suite's lists landed: `ls /var/lib/apt/lists/*dists_<suite>*` before proceeding |
| wifi drops mid-hop / mid-download (board unreachable, hop aborts on the network guard) | the rtl8723bs driver ships with power management at its most aggressive: `rtw_power_mgnt=2` (+`rtw_ips_mode=1`, `rtw_smart_ps=2`). Set all three to 0 live via `/sys/module/8723bs/parameters/*` and persist with `/etc/modprobe.d/8723bs-powersave.conf` (`options 8723bs rtw_power_mgnt=0 rtw_ips_mode=0 rtw_smart_ps=0`). Hit live: a stretch-list download died 60 s in on a healthy link. Also make hop scripts retry `apt-get update` — each attempt keeps completed indexes |
| rootfs full mid-hop | `sudo apt clean`, `journalctl --vacuum-size=50M`, `sudo rm -rf /var/cache/apt/archives/*.deb` |
| white LED off, purple LED on, board dark | CHIP is off-but-charging — 1 s on the button next to U13. No bridge + `1f3a:efe8` in `lsusb` = NAND boot corrupt → reflash |
| board vanishes from USB mid-flash, or goes dark mid-hop (white LED off) | brown-out — even a spec 900 mA laptop USB-A port is marginal without a battery: 5 V ≥1 A into CHG-IN / any 1S LiPo. After a mid-hop cut: power on, `sudo dpkg --configure -a`, then `sudo apt-get -f install` (repairs the old-libc-bin-depends-on-old-libc6 tangle a half-configured libc6 leaves), then re-run the hop (UBIFS journals, cached .debs survive) |
| `E: Command line option 'y' [from -y] is not known` | jessie apt 1.0.9 doesn't know `full-upgrade` — use `apt-get dist-upgrade` |
| `E: There are problems and -y was used without --force-yes` | expired archive signing keys + old apt — add `--force-yes` |
| No sound from the case speaker | sun4i-codec has **no `Master` control** — the amp chain defaults partially off. Set: `amixer sset "Power Amplifier" 90% unmute` + `sset "Power Amplifier DAC" on` + `sset "Left Mixer Left DAC" on` + `sset "Right Mixer Right DAC" on`, then `sudo alsactl store` to persist across reboots |
| flash says "ready to roll" but nothing on USB afterwards | by design: the board idles in U-Boot's `sleep 10` loop. Power-cycle (10 s off, 1 s on) |

## 10. Hop: bullseye → bookworm (2026-11-30, done live)

Bookworm is a **live** suite (regular mirrors — no `archive.debian.org`), and
Debian split `non-free-firmware` out of `non-free` in this release. Neither
matters for the pinned kernel: it needs no firmware debs, and `99archive`
stays installed but is simply inert on live suites.

* New kit file: `files/etc/apt/sources.list.bookworm` (bookworm, -updates,
  -security; components `main contrib non-free non-free-firmware`).
* Board-side script `/root/hop4.sh` — the house hop pattern (ground rule 4):
  `DEBIAN_FRONTEND=noninteractive`, log `/root/hop4.log`, `.done` marker,
  DNS-wait + list-fetch retries, `force-confdef/confold` (keeps OUR
  conffiles). One delta from hop0-3: **`--force-yes` is dropped** — apt
  removed the flag by bookworm's era; plain `-y` suffices.
* Launch (detached, wifi up, board untouched during the hop):
  `sudo screen -dmS hop /root/hop4.sh` — poll `tail /root/hop4.log`.
* Ran clean in ~55 min: ~640 packages downloaded, **677 installed at the
  end**, zero `linux-image-*`/`firmware-*` pulled in, `dpkg --audit` clean,
  the kernel-hold trio survived, disk ended at **809 M used / 5.8 G free**
  (autoremove+clean shrank it below the pre-hop size).

Post-reboot checks (ground-rule pattern): Debian 12, `4.4.13-ntc-mlc`,
holds intact, `/boot` intact, lightdm + Xorg **21** running with the §7b
LCD config (force-confold kept `xorg.conf`; the u-boot env + DTB parts of
§7b are bootloader/kernel-side and were never touched by the hop).

Bookworm nits fixed/known:
* ntpsec's statistics dir doesn't exist after the hop →
  `mkdir -p /var/log/ntpsec && chown ntpsec:ntpsec /var/log/ntpsec` (done).
* ntpd logs a benign `bind(21) AF_INET6 ... failed` on wlan0 (the old
  driver has no working IPv6 link-local) — ignore.

## 11. Hop: bookworm → trixie (2026-12-01, done live)

Same shape as §10: live suite (trixie is current stable), same
`non-free-firmware` components, new kit file
`files/etc/apt/sources.list.trixie`, board-side `/root/hop5.sh` in the house
pattern. `sudo screen -dmS hop /root/hop5.sh` — ran clean in **~40 min**:
697 packages at the end, zero `linux-image-*`/`firmware-*` pulled in,
`dpkg --audit` clean, kernel-hold trio survived, disk ended at
**844 M used / 5.8 G free**.

Post-reboot: Debian 13, `4.4.13-ntc-mlc`, holds + `/boot` intact. systemd
257 taints as expected — `unmerged-bin:cgroupsv1:old-kernel` (its documented
minimum kernel is 3.15; below the 5.4 *recommended* baseline it just sets a
taint flag). lightdm + Xorg 21.1 run with the §7b LCD config.

### Trixie regressions on this board (both fixed in the kit)

1. **lightdm hung after "User chip added", X never started.** Root cause:
   trixie's systemd `71-seat.rules` tags fb devices `master-of-seat` only
   when `nomodeset` is on the kernel cmdline; the ntc kernel has no DRM, so
   logind reported `CanGraphical=no` for seat0 and lightdm waited forever
   for a graphical seat (bookworm's rule was unconditional). Fix: kit file
   `files/etc/udev/rules.d/71-pocket-fb-seat.rules` re-tags
   `KERNEL=="fb[0-9]"` unconditionally — `udevadm control --reload-rules &&
   udevadm trigger --subsystem-match=graphics`, restart logind + lightdm.
   (Now also shipped by `install-files.sh`.)
2. **ntpsec crashes** ~60 s after start: `fetch_timestamp: strange control
   message 0x23` → exit 2 on the 4.4 kernel. Fix: switched to
   `systemd-timesyncd` (Debian's default; not installed by the hop):
   `apt install systemd-timesyncd && systemctl disable --now ntpsec &&
   systemctl enable --now systemd-timesyncd`.

Benign noise to expect in the journal: `proc: unrecognized mount option
"hidepid=invisible"` (trixie's systemd unit hardening — hostnamed, logind,
exim4 use `ProtectProc`-style options the 4.4 kernel rejects; units still
work), deprecated sshd options from our kept sshd_config, bluetoothd
Adv-Monitor and wpa_supplicant bgscan warnings on the old driver.

LightDM note: trixie autoremoved `accountsservice` during the hop —
reinstalled it (`apt install accountsservice`), harmless either way.

### Trixie snapshot (2026-12-01, flash-validated)

Captured to `~/chip-image-capture/` per the standard pipeline: 483 M tar
(scrubbed tree), 669 M UBIFS (340 LEBs), sparse = **178 chip-EBs**, walk
clean. Flashed to the test chip the same day: boots straight to the desktop,
LCD/wifi/timesync fine — the shipped image contains the two §11 fixes, so no
manual post-flash steps beyond wifi setup.

Pipeline note (from this capture): the shipped `rootfs.tar.gz` is now the
**scrubbed** tree, not the raw board capture — the raw tar carries the wifi
PSK, authorized_keys and machine-id, which must never be published. (The
bookworm release initially shipped the raw tar; it was removed and replaced
with a re-scrubbed one on 2026-12-01. If you published/downloaded a snapshot
before that date, rotate any wifi password it carried.)

Known hardware issue on the test chip (unrelated to the image): the
resistive touch reports unstable positions (jitter up to ~200 px during a
held press, taps land 1–2 cm right of target — raw-X biased low at
make/break, which maps right after the §7b axis flip). Header reseating
didn't cure it; the dev board on identical software doesn't exhibit it. If
it ever needs a definitive attribution, swap the dev board into the case
(A/B). Possible future cure: the mainline `sun4i-ts` touch driver in the
planned 7.4 kernel (§12) samples differently than the NTC RTP driver.

## Appendix A — what each config is for

* `xorg.conf` (fbdev): the 4.4.13-ntc kernel has no DRM/KMS for the LCD, so X drives the
  plain framebuffer via `fbdev`. Same as the gist's buster config, minus the
  armsoc/modesetting leftovers.
* `45-pocket-touch.conf`: pocketCHIP resistive panel reports raw coordinates in the wrong
  orientation; the `TransformationMatrix` from the gist flips both axes in the X server,
  regardless of which input driver loads.
* `60-pocket-power.conf`: gist's home-button fix as a systemd drop-in.
* `99archive` + per-suite sources: archive.debian.org reality (see Appendix C).
* `pocket-settings`: yad panel — Wi-Fi (`nmtui`), volume (`alsamixer`), brightness
  (sysfs via the sudo helper), battery info. The bar (`pocket-status`) shows
  wifi/battery/clock always.

## Appendix B — rehearsing in emulation

There is **no emulator for the CHIP itself**: QEMU has no sun5i/R8 machine model
(Allwinner support upstream is H3/D1-era SoCs, not the R8/A13 family), so the ntc kernel,
NAND layout, AXP209, touch and FEL cannot be simulated. The parts that *can* be rehearsed
faithfully are exactly the risky parts: the **apt hop mechanics** and the **package set /
configs**. The kit ships `rehearse.sh`, which automates all of it end-to-end
(`bash /kit/rehearse.sh quick` stops after the mechanics; `full` runs the whole
buster→bullseye hop + package set + config checks):

```sh
docker run --privileged --rm tonistiigi/binfmt --install arm
docker run --rm --platform linux/arm/v7 -v "$PWD:/kit" \
    debian:buster bash /kit/rehearse.sh full
```

Last rehearsal (2026-11-28): **PASS** — buster→bullseye upgraded cleanly to
`glibc 2.31-13+deb11u14`, 379 packages installed incl. `firefox-esr 140.14.0esr`
(rehearsal predates the zram finding — the final board drops firefox-esr, §6),
all config checks OK. One real bug found and fixed by the first rehearsal run: the
bullseye keyring is archived under its point-release filename
(`debian-archive-keyring_2021.1.1+deb11u1_all.deb`), not the bare version.

Scope note: the rehearsal runs in a *buster* container, so it cannot catch jessie-era
apt quirks — §1's jessie hop must be `apt-get dist-upgrade` (+ `--force-yes`), never
`apt full-upgrade`. Found live on a stock server-build-149 flash, 2026-11-28.

or interactively:

```sh
docker run --platform linux/arm/v7 -it -v "$PWD:/kit" debian:buster bash
```

   Inside, run the *actual* runbook §4 commands with this kit's files
   (`cp /kit/files/etc/apt/sources.list.* /etc/apt/`, the `99archive`, `apt update`,
   `apt full-upgrade`). This validates: archive URLs, keyring bootstrap, Valid-Until
   handling, the conffile prompt sequence, the python2 removals, dependency resolution on
   armhf — everything except the kernel-side bits. The same container can then install the
   §6 package set and syntax-check the configs (`i3 -C -c ...`, `sh -n pocket-settings`,
   lightdm/xorg parse; `pocket-status`/`pocket-battery` run anywhere dash runs). To
   rehearse free-space too, build the rootfs on a 4 GB
   ext4 loop file instead of a container and watch `df` during the hops.

2. **Full-system QEMU `virt` + a Debian armhf kernel** (not the ntc one): extra credit for
   testing systemd unit enablement and the lightdm boot path; low value otherwise.

3. **Not emulatable, must be tested on the device**: zram module availability on
   4.4.13-ntc, backlight/battery sysfs paths, touch matrix values, Wi-Fi firmware
   loading, FEL flashing, and the actual free-space/UBIFS behavior.

## Appendix C — drift since the gist was written

* `http://http.debian.net/debian`, `ftp.us.debian.org`, `security.debian.org/<suite>/updates`
  for jessie/stretch/buster: dead; everything is at `archive.debian.org` (stretch moved
  2023-03, buster 2024-03, bullseye 2026-09 — bullseye is the new final destination).
* The `security.debian.org buster/updates` line from the gist: gone; buster security is
  `archive.debian.org/debian-security buster/updates`, and bullseye renamed to
  `bullseye-security` (already correct in this kit's files).
* Stock-jessie `debian-archive-keyring` cannot verify later suites → the manual keyring
  install in §1 (roberttco's gist comment, systematized).
* `chip.jfpossibilities.com` still serves the NTC images/kernel debs — §1 unchanged.
* bullseye kills python2 → the remaining NTC helper scripts die; the desktop replaces the
  rest. The kernel deb keeps working with its repo lines removed.
* §7b (LCD squeeze): the server image in a PocketCHIP case needs the U-Boot
  `video-mode=sunxi:480x272-16@60,monitor=lcd` handoff plus the kernel display master
  disabled in the DTB — bullseye's `fw_setenv` can't edit the env on the CHIP's MLC
  NAND, so the env partition is rewritten directly (verified end-to-end 2026-11-29).
* The 4.4.13-ntc-mlc kernel has **no zram module** → no swap on UBIFS → Firefox ESR is
  out (it OOM-kills); NetSurf is the browser (§6).