#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Runs once, at the first boot after uninstall.sh removed the ACPI table
# (systemd unit elan2514-pen-fix-confirm.service). It checks that the kernel
# now forces the touchscreen bus to 100 kHz by itself. If it does not, it puts
# the workaround back, so the pen does not stay broken.
#   journalctl -u elan2514-pen-fix-confirm     shows what it did
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"   # the kept copy of the repository
UNIT=elan2514-pen-fix-confirm.service
FLAGS=/usr/local/lib/elan2514-pen-fix/.reinstall-flags

done_with_unit() {
    systemctl disable "$UNIT" >/dev/null 2>&1 || true
    rm -f "/etc/systemd/system/$UNIT"
    systemctl daemon-reload || true
}

# give the touchscreen's I2C controller time to probe on a slow boot
for _ in $(seq 1 30); do
    [ -e /sys/bus/i2c/devices/i2c-ELAN2514:00 ] && break
    sleep 1
done

if journalctl -b -k --no-pager -o cat | grep -q 'DSDT uses known not-working I2C bus speed .* forcing it to 100000'; then
    echo "kernel $(uname -r) forces the ELAN2514 bus to 100 kHz by itself: the workaround is no longer needed"
    done_with_unit
    # the repository copy is only kept for this check, unless the watchdog still uses it
    [ -e /etc/systemd/system/elan2514-pen-watchdog.service ] || rm -rf /usr/local/lib/elan2514-pen-fix
    exit 0
fi

# ELAN2514_ASSUME_DEVICE=1 is set only by uninstall.sh's testing mode (VMs have no touchscreen)
if ! [ -e /sys/bus/acpi/devices/ELAN2514:00 ] && [ "${ELAN2514_ASSUME_DEVICE:-0}" != 1 ]; then
    echo "no ELAN2514 touchscreen found; nothing to check"
    done_with_unit
    exit 0
fi

echo "WARNING: kernel $(uname -r) does NOT force 100 kHz, so the pen fix is not in this kernel."
echo "Putting the workaround back. Reboot once more for it to take effect."
# shellcheck disable=SC2046
bash "$DIR/install.sh" $(cat "$FLAGS" 2>/dev/null)
done_with_unit
command -v wall >/dev/null && wall "elan2514-pen-fix: this kernel lacks the pen fix, so the workaround was reinstalled. Reboot to restore the pen." 2>/dev/null || true
exit 0
