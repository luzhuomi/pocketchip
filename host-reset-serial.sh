#!/usr/bin/env bash
# host-reset-serial.sh — unwedge the C.H.I.P.'s /dev/ttyACM0 without touching the cable.
#
# Why: after several board re-enumerations (board reboots while plugged in), the
# host's cdc_acm driver can end up in a state where open("/dev/ttyACM0") fails
# with EBUSY even though NO process holds the port (fuser/lsof show nothing).
# Unbinding and rebinding the kernel driver recreates the tty cleanly — no
# replug, so the board neither loses power nor reboots.
#
# Run from the laptop:  sudo bash host-reset-serial.sh
# Safe to re-run. Pairs with host-fix-modemmanager.sh (prevention vs. cure).
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run me as root:  sudo bash $0" >&2
  exit 1
fi

VID=0525   # NTC / Linux-USB CDC composite gadget
PID=a4aa   # Ethernet + ACM (the CHIP's boot-time gadget)

# --- find the CHIP's cdc_acm-bound interfaces -------------------------------
# NB: idVendor/idProduct live on the *parent* device dir, not the interface dir.
ifaces=()
for devpath in /sys/bus/usb/devices/*-*:*; do
  [ -d "$devpath" ] || continue
  iface=$(basename "$devpath")
  real=$(readlink -f "$devpath")
  parent=$(dirname "$real")
  [ -f "$parent/idVendor" ] || continue
  if [ "$(cat "$parent/idVendor")" = "$VID" ] && [ "$(cat "$parent/idProduct")" = "$PID" ]; then
    drv=$(basename "$(readlink -f "$devpath/driver")" 2>/dev/null || true)
    if [ "$drv" = "cdc_acm" ]; then
      ifaces+=("$iface")
    fi
  fi
done

if [ "${#ifaces[@]}" -eq 0 ]; then
  echo "No cdc_acm-bound CHIP interfaces found (is the board plugged in?)" >&2
  exit 1
fi
echo "found CHIP cdc_acm interfaces: ${ifaces[*]}"

# --- unbind (reverse order: control/data pairs clean up best that way) ------
for iface in $(printf '%s\n' "${ifaces[@]}" | tac); do
  if [ -e "/sys/bus/usb/drivers/cdc_acm/$iface" ]; then
    echo "$iface" > /sys/bus/usb/drivers/cdc_acm/unbind
    echo "unbound $iface"
  fi
done
sleep 1

# --- rebind ------------------------------------------------------------------
for iface in "${ifaces[@]}"; do
  echo "$iface" > /sys/bus/usb/drivers/cdc_acm/bind 2>/dev/null \
    || echo "note: bind of $iface skipped (already bound?)" >&2
done
sleep 2

# --- locate the (re)created tty node and verify it opens --------------------
node=""
for tty in /sys/class/tty/ttyACM*; do
  [ -e "$tty" ] || continue
  devdir=$(readlink -f "$tty/device")
  for iface in "${ifaces[@]}"; do
    [ "$devdir" = "$(readlink -f "/sys/bus/usb/devices/$iface")" ] && node="/dev/$(basename "$tty")"
  done
done

if [ -z "$node" ]; then
  echo "ERROR: no ttyACM node appeared after rebind" >&2
  exit 2
fi

# convenience: let non-root sessions open it (matches how this kit works)
chmod o+rw "$node"
if exec 3<>"$node"; then
  exec 3<&- 3>&-
  echo "OK: $node recreated and opens cleanly"
else
  echo "WARNING: $node still busy after rebind — replug the cable as last resort" >&2
  exit 3
fi
echo "done."
