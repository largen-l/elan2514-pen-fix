#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Check that the ELAN2514 pen fix is active.      sudo ./verify.sh [--rebind]
#   --rebind  re-probe the touchscreen's I2C controller to print the exact bus
#             speed (touch and pen pause for about 2 seconds)
set -u
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo $0 $*"; exit 1; }
ok=1
bad() { echo "   !! $*"; ok=0; }
klog() { journalctl -b -k --no-pager -o cat 2>/dev/null || dmesg; }

echo "== Kernel: $(uname -r)"

echo "== Kernel lockdown"
lock="$(cat /sys/kernel/security/lockdown 2>/dev/null || echo 'none (not supported)')"
echo "   $lock"
grep -qE '\[(integrity|confidentiality)\]' <<<"$lock" && bad "lockdown is on (Secure Boot?): ACPI tables from the initramfs are ignored"

echo "== Bus speed fix"
UNINSTALL='bash <(curl -fsSL https://raw.githubusercontent.com/largen-l/elan2514-pen-fix/main/uninstall.sh)'
if klog | grep -q 'DSDT uses known not-working I2C bus speed .* forcing it to 100000'; then
    echo "   the kernel itself forces 100 kHz (the upstream fix is in this kernel)"
    if [ -e /usr/local/share/elan2514-pen-fix/installed-generator ]; then
        echo "   -> the workaround is no longer needed. Remove it with:"
        echo "      $UNINSTALL"
    fi
elif klog | grep -q 'Table Upgrade: install \[SSDT-.*ELAN100K'; then
    echo "   ACPI table loaded:"; klog | grep -E 'Table Upgrade.*ELAN100K' | sed 's/^/   /'
    # with the table loaded, the kernel's own fix stays silent, so look inside the kernel
    img=""; for c in "/usr/lib/modules/$(uname -r)/vmlinuz" "/boot/vmlinuz-$(uname -r)"; do [ -f "$c" ] && img=$c && break; done
    if [ -n "$img" ] && command -v python3 >/dev/null && [ -f "$(dirname "$0")/lib/kernel-has-fix.py" ] \
       && python3 "$(dirname "$0")/lib/kernel-has-fix.py" "$img"; then
        echo "   this kernel already has the upstream fix, so the workaround is no longer needed:"
        echo "      $UNINSTALL"
    fi
else
    bad "the ACPI table was not loaded this boot (run sudo ./install.sh, then reboot)"
fi

echo "== Corrupted touchscreen reads this boot"
n=$(klog | grep -c 'ELAN2514.*incomplete report' || true)
echo "   $n x 'incomplete report' (a few per hour is normal at 100 kHz; hundreds = not fixed)"

echo "== Pen watchdog"
if systemctl is-enabled elan2514-pen-watchdog.service >/dev/null 2>&1; then
    echo "   $(systemctl is-active elan2514-pen-watchdog.service), $(journalctl -b -u elan2514-pen-watchdog --no-pager -o cat 2>/dev/null | grep -c 'released it') stuck pen(s) released this boot"
else
    echo "   not installed (optional: sudo ./install.sh --watchdog)"
fi

if [ "${1:-}" = --rebind ]; then
    echo "== Exact bus speed (re-probing the I2C controller)"
    ctl=$(readlink -f /sys/bus/i2c/devices/i2c-ELAN2514:00 2>/dev/null | grep -o 'i2c_designware\.[0-9]*' | head -1)
    dbg=/sys/kernel/debug/dynamic_debug/control
    if [ -n "$ctl" ] && [ -w "$dbg" ]; then
        echo 'func i2c_dw_set_timings_master +p' > "$dbg"
        echo "$ctl" > /sys/bus/platform/drivers/i2c_designware/unbind
        sleep 1
        echo "$ctl" > /sys/bus/platform/drivers/i2c_designware/bind
        sleep 2
        echo 'func i2c_dw_set_timings_master -p' > "$dbg"
        speed=$(dmesg | grep "$ctl: Bus speed" | tail -1 | sed 's/.*Bus speed: //')
        echo "   $speed"
        case "$speed" in *"100 kHz"*) ;; *) bad "expected Standard Mode (100 kHz)" ;; esac
    else
        echo "   cannot re-probe (controller or debugfs/dynamic debug not available)"
    fi
fi

echo
if [ $ok = 1 ]; then echo "RESULT: fix is active (touchscreen I2C bus at 100 kHz)"
else echo "RESULT: fix is NOT active - see the lines marked !! above"; exit 1; fi
