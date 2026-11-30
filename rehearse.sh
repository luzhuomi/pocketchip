#!/bin/bash
# rehearse.sh — rehearsal for the pocket-kit bullseye upgrade, inside an arm/v7
# container (Appendix B of runbook.md). Validates everything that CAN be
# validated off-device:
#   A  buster archive sources (URLs + Check-Valid-Until handling)
#   B  keyring bootstrap (runbook §1)
#   C  bullseye sources (incl. the bullseye-security suite rename)
#   D  the buster→bullseye full-upgrade itself
#   E  the §6 package set (+ optional firefox-esr)
#   F  kit config checks (script syntax, i3/i3status configs, X module paths)
# NOT validated here (on-device only): ntc kernel bits, sysfs paths, touch
# matrix values, wifi firmware, FEL flashing.
#
# quick mode (stops after C):  bash /kit/rehearse.sh quick
# full:                        bash /kit/rehearse.sh full

MODE="${1:-full}"
export DEBIAN_FRONTEND=noninteractive
say() { echo; echo "### $*"; echo; }
fail=0

say "STAGE 0 — identity"
head -n2 /etc/os-release
dpkg --print-architecture
uname -m
df -h / | tail -n1

say "STAGE A — buster archive sources"
cp /kit/files/etc/apt/sources.list.buster /etc/apt/sources.list
cp /kit/files/etc/apt/apt.conf.d/99archive /etc/apt/apt.conf.d/99archive
apt-get update || { echo "FAIL A: apt-get update on buster archive"; exit 1; }
apt-cache policy | sed -n '3,8p'

say "STAGE B — keyring bootstrap (runbook §1)"
apt-get install -y --no-install-recommends wget ca-certificates \
    || { echo "FAIL B: wget install"; exit 1; }
cd /tmp
BASE=http://archive.debian.org/debian/pool/main/d/debian-archive-keyring
# verified filename first; if the pool ever moves it, fall back to the newest
# *_all.deb listed in the pool index (skip *_udeb)
KR=debian-archive-keyring_2021.1.1+deb11u1_all.deb
if ! wget -q "$BASE/$KR"; then
    echo "-- $KR 404s; picking newest from pool index"
    KR=$(wget -qO- "$BASE/" | grep -oE 'debian-archive-keyring_[0-9][^"/]*_all\.deb' | sort -V | tail -n1)
    [ -n "$KR" ] || { echo "FAIL B: no keyring in pool index"; exit 1; }
    wget -q "$BASE/$KR" || { echo "FAIL B: keyring download ($BASE/$KR)"; exit 1; }
fi
echo "-- keyring: $KR"
dpkg -i "$KR"
dpkg -s debian-archive-keyring | grep -m1 Version
cd /

say "STAGE C — bullseye sources (security-suite rename)"
cp /kit/files/etc/apt/sources.list.bullseye /etc/apt/sources.list
apt-get update || { echo "FAIL C: apt-get update on bullseye archive (NO_PUBKEY here = stage B failed)"; exit 1; }
apt-cache policy | sed -n '3,8p'
if [ "$MODE" = "quick" ]; then
    say "quick mode: stopping after stage C — hop mechanics OK"
    exit 0
fi

say "STAGE D — buster→bullseye full-upgrade"
apt-get -y -o Dpkg::Options::="--force-confold" full-upgrade || echo "WARN D: full-upgrade exit $?"
head -n2 /etc/os-release
df -h / | tail -n1

say "STAGE E — §6 package set"
apt-get -y --no-install-recommends install \
    xserver-xorg-core xserver-xorg-video-fbdev \
    xserver-xorg-input-evdev xserver-xorg-input-libinput \
    lightdm lightdm-gtk-greeter i3 i3status dmenu \
    xterm fonts-dejavu-core alsa-utils network-manager xvfb \
    netsurf-gtk yad zram-tools lxappearance || { echo "FAIL E: package set"; fail=1; }

say "STAGE E2 — optional firefox-esr"
apt-get -y --no-install-recommends install firefox-esr || { echo "FAIL E2: firefox-esr"; fail=1; }

say "STAGE F — kit config checks"
for f in /kit/files/usr/local/bin/pocket-backlight \
         /kit/files/usr/local/bin/pocket-settings \
         /kit/install-files.sh; do
    sh -n "$f" && echo "OK  sh syntax: $f" || { echo "FAIL sh syntax: $f"; fail=1; }
done
echo "-- i3 config validation (inside a real Xvfb, 480x272 like the panel):"
Xvfb :99 -screen 0 480x272x16 >/dev/null 2>&1 &
XV=$!
sleep 2
if DISPLAY=:99 i3 -C -c /kit/files/home/chip/.config/i3/config 2>/tmp/i3c.err; then
    echo "OK  i3 config"
else
    echo "WARN F: i3 -C rc=$?"; head -n 5 /tmp/i3c.err
    fail=1
fi
kill "$XV" 2>/dev/null
timeout 3 i3status -c /kit/files/home/chip/.config/i3status/config >/dev/null 2>&1
rc=$?
# rc 124 = timeout killed it after running the full 3s = the success path for a daemon
if [ "$rc" -eq 0 ] || [ "$rc" -eq 124 ]; then
    echo "OK  i3status (ran 3s under timeout, rc=$rc)"
else
    echo "WARN F: i3status rc=$rc (container has no wifi/battery sysfs — recheck on device)"
fi
echo "-- binaries present (missing ones are silent):"
command -v netsurf-gtk netsurf nmtui alsamixer xterm dmenu i3status i3 yad firefox-esr
echo "-- fbdev driver location (vs the ModulePath lines in xorg.conf):"
dpkg -L xserver-xorg-video-fbdev | grep '\.so$'
ls -d /usr/lib/arm-linux-gnueabihf/xorg/modules /usr/lib/xorg/modules 2>/dev/null
echo "-- package count / disk:"
dpkg -l | grep -c '^ii'
df -h / | tail -n1

say "STAGE G — summary"
if [ "$fail" = 0 ]; then
    echo "rehearsal ($MODE): PASS"
else
    echo "rehearsal ($MODE): FAILURES ABOVE"
fi