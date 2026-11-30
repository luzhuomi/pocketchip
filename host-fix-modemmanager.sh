#!/usr/bin/env bash
# host-fix-modemmanager.sh — keep ModemManager off the C.H.I.P.'s USB serial port.
#
# Why: the CHIP's boot-time USB gadget (0525:a4aa, CDC composite: Ethernet+ACM)
# looks like a modem to ModemManager, which opens /dev/ttyACM0 EXCLUSIVELY to
# probe it. While probed, every other open fails with EBUSY, and the probe's AT
# garbage can confuse the getty on ttyGS0. Hit live on Ubuntu 24.04 (P52).
#
# What this does:
#   1. installs a udev rule marking the device ID_MM_DEVICE_IGNORE=1 (permanent)
#   2. stops ModemManager now so the port is released immediately
#   3. restarts it afterwards so normal (real) modems still work
#
# Safe to re-run. Run from the laptop:  sudo bash host-fix-modemmanager.sh
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run me as root:  sudo bash $0" >&2
  exit 1
fi

RULE_FILE=/etc/udev/rules.d/99-chip-serial.rules
RULES=(
  'SUBSYSTEM=="tty", ATTRS{idVendor}=="0525", ATTRS{idProduct}=="a4aa", ENV{ID_MM_DEVICE_IGNORE}="1", MODE="0666"'
  'SUBSYSTEM=="net", ATTR{address}=="*", ENV{ID_MM_DEVICE_IGNORE}="1", ATTRS{idVendor}=="0525", ATTRS{idProduct}=="a4aa"'
)

# 1. udev rules: it's our private rule file — write it wholesale so a partial
#    install can't survive a re-run (hit live: an old install left the tty
#    rule without MODE="0666" and the idempotency check never repaired it).
printf '%s\n' "${RULES[@]}" > "$RULE_FILE"
echo "rules written to $RULE_FILE"
udevadm control --reload-rules 2>/dev/null || true
# re-apply rules to already-present devices (so MODE takes effect without replug)
udevadm trigger --name-match=ttyACM0 2>/dev/null || true
udevadm settle --timeout=5 2>/dev/null || true

# 2. release the port now
if systemctl is-active --quiet ModemManager; then
  systemctl stop ModemManager
  echo "ModemManager stopped (port released)"
else
  echo "ModemManager not running"
fi

# 3. bring it back; with the rule in place it will skip the CHIP port
systemctl start ModemManager 2>/dev/null || true
sleep 1

# verify: the tty must now be openable
if [ -e /dev/ttyACM0 ]; then
  if exec 3<>/dev/ttyACM0; then
    exec 3<&- 3>&-
    echo "OK: /dev/ttyACM0 opens cleanly"
  else
    echo "WARNING: /dev/ttyACM0 still busy — replug the cable once and re-run" >&2
    exit 2
  fi
else
  echo "Note: /dev/ttyACM0 not present right now (CHIP unplugged?) — rule is in place for next time"
fi
echo "done."
