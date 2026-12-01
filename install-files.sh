#!/bin/sh
# install-files.sh — copy the pocket-kit config into a running PocketCHIP.
# Run as root, from this kit directory, on the CHIP (after bullseye is in place):
#     sudo ./install-files.sh
set -e

if [ "$(id -u)" != 0 ]; then
    echo "run as root: sudo $0" >&2
    exit 1
fi

USER=chip
K=$(dirname "$(readlink -f "$0")")
cd "$K"
[ -f files/etc/X11/xorg.conf ] || { echo "run from the kit dir (files/ missing)" >&2; exit 1; }

# --- apt / boot ----------------------------------------------------------
install -D -m 0644 files/etc/apt/apt.conf.d/99archive /etc/apt/apt.conf.d/99archive
# sources.list is handled per-hop by runbook §1-§4 — NOT overwritten here.

# --- X --------------------------------------------------------------------
install -D -m 0644 files/etc/X11/xorg.conf /etc/X11/xorg.conf
install -D -m 0644 files/usr/share/X11/xorg.conf.d/45-pocket-touch.conf \
        /usr/share/X11/xorg.conf.d/45-pocket-touch.conf

# --- display manager -------------------------------------------------------
install -D -m 0644 files/etc/lightdm/lightdm.conf.d/60-pocket-autologin.conf \
        /etc/lightdm/lightdm.conf.d/60-pocket-autologin.conf

# --- power button fix (logind drop-in) -------------------------------------
install -D -m 0644 files/etc/systemd/logind.conf.d/60-pocket-power.conf \
        /etc/systemd/logind.conf.d/60-pocket-power.conf

# --- seat tagging (trixie: fbdev-only boards lost CanGraphical) -------------
install -D -m 0644 files/etc/udev/rules.d/71-pocket-fb-seat.rules \
        /etc/udev/rules.d/71-pocket-fb-seat.rules

systemctl daemon-reload
systemctl kill -s HUP systemd-logind

# --- settings helpers --------------------------------------------------------
install -D -m 0440 files/etc/sudoers.d/pocket-backlight /etc/sudoers.d/pocket-backlight
install -D -m 0755 files/usr/local/bin/pocket-backlight /usr/local/bin/pocket-backlight
install -D -m 0755 files/usr/local/bin/pocket-settings /usr/local/bin/pocket-settings
install -D -m 0755 files/usr/local/bin/pocket-home /usr/local/bin/pocket-home

# --- battery readout (no axp20x battery driver in the ntc kernel) ------------
install -D -m 0440 files/etc/sudoers.d/pocket-battery /etc/sudoers.d/pocket-battery
install -D -m 0755 files/usr/local/bin/pocket-battery /usr/local/bin/pocket-battery
install -D -m 0755 files/usr/local/bin/pocket-status /usr/local/bin/pocket-status

# --- user session config (chip) -----------------------------------------------
install -D -o $USER -g $USER -m 0644 files/home/chip/.config/i3/config \
        /home/$USER/.config/i3/config
install -D -o $USER -g $USER -m 0644 files/home/chip/.Xresources /home/$USER/.Xresources
install -D -o $USER -g $USER -m 0755 files/home/chip/.xsessionrc /home/$USER/.xsessionrc

# sanity checks
visudo -c >/dev/null || { echo "sudoers broken — check /etc/sudoers.d/" >&2; exit 1; }
[ -x /usr/share/xsessions/i3.desktop ] || ls /usr/share/xsessions/

echo "pocket-kit files installed."
echo "next (runbook §6/§7): systemctl enable lightdm NetworkManager && reboot"