#!/usr/bin/env bash
# host-fel-prep.sh — make the laptop a reliable FEL-flashing host.
#
# Why: Ubuntu auto-suspends the Allwinner FEL device (1f3a:efe8) after 2 s,
# and ModemManager probes new USB devices. Opening a suspended FEL device
# makes xHCI reset-resume the port, and the FEL ROM dies on the reset — the
# device then re-enumerates in an endless wedge cycle (dmesg: reset ->
# disconnect -> new device number every ~4-6 s). Hit live while flashing the
# captured state image (2026-11-29).
#
# What this does:
#   1. stops ModemManager for the flashing session
#   2. installs a udev rule that keeps the FEL device awake from the moment
#      it enumerates (no 2-second race after replug)
#   3. wakes the device if one is already plugged in
#
# Usage:
#   sudo bash host-fel-prep.sh            # before flashing
#   sudo bash host-fel-prep.sh --done     # after flashing: restart ModemManager
#
# Then: replug the CHIP (FEL jumpered to GND) and run host-flash-image.sh.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then echo "run as root: sudo $0" >&2; exit 1; fi

RULE=/etc/udev/rules.d/99-fel-power.rules

if [ "${1:-}" = "--done" ]; then
    systemctl start ModemManager 2>/dev/null || true
    echo "ModemManager restarted. The FEL power rule stays installed (harmless, helps the next flash)."
    exit 0
fi

# 1. ModemManager out of the way (it probes new USB devices open)
if systemctl is-active --quiet ModemManager; then
    systemctl stop ModemManager
    echo "ModemManager stopped (restore afterwards: sudo bash $0 --done)"
else
    echo "ModemManager not running"
fi

# 2. udev rule: keep the FEL device awake from the moment it enumerates
if [ -f "$RULE" ] && grep -q "1f3a" "$RULE"; then
    echo "FEL power rule already installed"
else
    cat > "$RULE" <<'EOF'
# Keep the Allwinner FEL device awake while flashing (autosuspend wedges it).
ACTION=="add", ATTR{idVendor}=="1f3a", ATTR{idProduct}=="efe8", ATTR{power/control}="on", ATTR{power/autosuspend}="-1"
EOF
    echo "installed $RULE"
fi
udevadm control --reload-rules

# 3. wake any already-plugged FEL device (the rule only fires on future "add")
for d in /sys/bus/usb/devices/*; do
    [ -r "$d/idVendor" ] || continue
    if [ "$(cat "$d/idVendor")" = "1f3a" ] && [ "$(cat "$d/idProduct" 2>/dev/null)" = "efe8" ]; then
        echo on > "$d/power/control"    2>/dev/null || true
        echo -1 > "$d/power/autosuspend" 2>/dev/null || true
        echo "woke already-plugged FEL device at $d (it may still need one replug if it was wedged)"
    fi
done

echo
echo "ready. Now: replug the CHIP (FEL jumper on), then run:"
echo "  sudo bash host-flash-image.sh <flash-dir>"
