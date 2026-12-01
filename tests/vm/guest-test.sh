#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Runs as root inside a throwaway test VM (started by tests/vm/run.sh).
# phase1: install the fix and reboot.  phase2: check that the kernel loaded the
# ACPI table from the initramfs, then test --remove, then power off.
# Results go to the serial port as lines starting with "ELANTEST:".
set -u
TTY=/dev/ttyS0
log() { echo "ELANTEST: $*" > "$TTY"; }
run() { "$@" 2>&1 | sed 's/^/ELANLOG: /' > "$TTY"; return "${PIPESTATUS[0]}"; }
images() {
    find /boot /efi /boot/efi -maxdepth 6 -type f \( -name 'initramfs-*.img' -o -name 'initrd.img-*' \
        -o -name 'initrd-*' -o -path '*/EFI/Linux/*.efi' \) ! -name '*fallback*' ! -name '*kdump*' 2>/dev/null
}

# With /root/use-get present, test the published one-liner (get.sh from GitHub)
# instead of the local copy of the repository.
GET_URL=https://raw.githubusercontent.com/largen-l/elan2514-pen-fix/main/get.sh
if [ -e /root/use-get ]; then
    MODE=get
    inst() { run bash -c "bash <(curl -fsSL $GET_URL) $*"; }
    verify() { run bash -c "bash <(curl -fsSL $GET_URL) --status"; }
    remove() { run bash -c "bash <(curl -fsSL $GET_URL) --remove"; }
    STATE_DIRS="/usr/local/share/elan2514-pen-fix /usr/local/lib/elan2514-pen-fix"
else
    MODE=local
    inst() { run bash /root/elan2514-pen-fix/install.sh "$@"; }
    verify() { run bash /root/elan2514-pen-fix/verify.sh; }
    remove() { run bash /root/elan2514-pen-fix/install.sh --remove; }
    STATE_DIRS="/usr/local/share/elan2514-pen-fix"
fi
# With /root/test-uninstall present (content: happy or reinstall), phase 2 tests
# uninstall.sh and phase 3 checks its post-reboot confirmation instead.
UNINSTALL_TEST="$(cat /root/test-uninstall 2>/dev/null || true)"
tablecount() { local n=0 i; for i in $(images); do LC_ALL=C grep -aq 'kernel/firmware/acpi/ssdt-elan2514-100khz.aml' "$i" && n=$((n + 1)); done; echo $n; }
leftovers() { local d; for d in $STATE_DIRS; do [ -e "$d" ] && echo "$d"; done; }

case "${1:-phase1}" in
phase1)
    . /etc/os-release
    log "phase1 distro=$ID-${VERSION_ID:-rolling} kernel=$(uname -r) mode=$MODE"
    tar xzf /root/elan2514-pen-fix.tar.gz -C /root
    # a VM is not an OmniBook: without --force the installer must refuse and change nothing
    if inst; then log "RESULT refuses-other-hardware FAIL"
    elif [ -n "$(leftovers)" ]; then log "RESULT refuses-other-hardware FAIL (left behind: $(leftovers))"
    else log "RESULT refuses-other-hardware PASS"; fi
    if [ -n "$UNINSTALL_TEST" ]; then inst --force --watchdog; else inst --force; fi
    rc=$?
    log "install rc=$rc"
    [ $rc -eq 0 ] || { log "RESULT install FAIL"; log DONE; poweroff -f; }
    n=0; for i in $(images); do LC_ALL=C grep -aq 'kernel/firmware/acpi/ssdt-elan2514-100khz.aml' "$i" && n=$((n + 1)); done
    log "images with table: $n of $(images | wc -l)"
    cat > /etc/systemd/system/elantest-phase2.service <<'EOF'
[Unit]
Description=elan2514-pen-fix VM test, phase 2
After=multi-user.target
[Service]
Type=oneshot
ExecStart=/bin/bash /root/guest-test.sh phase2
[Install]
WantedBy=multi-user.target
EOF
    systemctl enable elantest-phase2.service >/dev/null 2>&1
    log "rebooting"
    sync; systemctl reboot
    ;;
phase2)
    log "phase2 kernel=$(uname -r) lockdown=$(cat /sys/kernel/security/lockdown 2>/dev/null || echo n/a)"
    k=$(journalctl -b -k --no-pager -o cat 2>/dev/null || dmesg)
    echo "$k" | grep -E 'Table Upgrade|ELAN100K|TPLS|TPLT' | head -8 | while IFS= read -r l; do log "kernel: $l"; done
    if echo "$k" | grep -q 'Table Upgrade: install \[SSDT-.*ELAN100K'; then log "RESULT table-loaded PASS"
    else log "RESULT table-loaded FAIL"; fi
    if [ -n "$UNINSTALL_TEST" ]; then
        U=/root/elan2514-pen-fix/uninstall.sh
        python3 /root/elan2514-pen-fix/lib/kernel-has-fix.py --all | while IFS= read -r l; do log "kernel-check: $l"; done
        if python3 /root/elan2514-pen-fix/lib/kernel-has-fix.py --all | grep '(running)' | grep -q 'NO fix'; then
            log "RESULT detector-reads-kernel PASS"; else log "RESULT detector-reads-kernel FAIL"; fi
        # this kernel lacks the fix: uninstall.sh must refuse and change nothing
        if run bash $U; then log "RESULT uninstall-refuses FAIL (it removed the fix)"
        elif [ "$(tablecount)" -eq 0 ] || [ ! -e /usr/local/share/elan2514-pen-fix/installed-generator ]; then log "RESULT uninstall-refuses FAIL (changed something)"
        else log "RESULT uninstall-refuses PASS"; fi
        # testing mode: pretend the kernel has the fix
        run env ELAN2514_ASSUME_KERNEL_FIXED=1 bash $U
        rc=$?
        if [ $rc -eq 0 ] && [ "$(tablecount)" -eq 0 ] && [ -e /etc/systemd/system/elan2514-pen-fix-confirm.service ] \
           && [ ! -e /etc/systemd/system/elan2514-pen-watchdog.service ]; then log "RESULT uninstall-removes PASS"
        else log "RESULT uninstall-removes FAIL (rc=$rc tables=$(tablecount))"; fi
        if [ "$UNINSTALL_TEST" = happy ]; then
            # what a fixed kernel prints at boot, injected before the confirmation runs
            cat > /etc/systemd/system/elantest-inject.service <<'EOF2'
[Unit]
Description=elan2514-pen-fix VM test: fake the fixed kernel's message
Before=elan2514-pen-fix-confirm.service
[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo "<4>i2c_designware i2c_designware.2: [Firmware Bug]: DSDT uses known not-working I2C bus speed 400000, forcing it to 100000" > /dev/kmsg'
[Install]
WantedBy=multi-user.target
EOF2
            systemctl enable elantest-inject.service >/dev/null 2>&1
        fi
        sed -i -e 's/^After=multi-user.target$/After=multi-user.target elan2514-pen-fix-confirm.service/' \
               -e 's#guest-test.sh phase2#guest-test.sh phase3#' /etc/systemd/system/elantest-phase2.service
        systemctl daemon-reload
        log "rebooting for the confirmation check ($UNINSTALL_TEST)"
        sync; systemctl reboot; exit 0
    fi
    verify
    remove
    log "remove rc=$?"
    n=0; for i in $(images); do LC_ALL=C grep -aq 'kernel/firmware/acpi/ssdt-elan2514-100khz.aml' "$i" && n=$((n + 1)); done
    if [ $n -ne 0 ]; then log "RESULT remove FAIL ($n images still have the table)"
    elif [ -n "$(leftovers)" ]; then log "RESULT remove FAIL (left behind: $(leftovers))"
    else log "RESULT remove PASS"; fi
    systemctl disable elantest-phase2.service >/dev/null 2>&1
    log DONE
    sync; systemctl poweroff
    ;;
phase3)
    log "phase3 ($UNINSTALL_TEST) kernel=$(uname -r)"
    journalctl -b -u elan2514-pen-fix-confirm --no-pager -o cat | while IFS= read -r l; do log "confirm: $l"; done
    pending=0; [ -e /etc/systemd/system/elan2514-pen-fix-confirm.service ] && pending=1
    if [ "$UNINSTALL_TEST" = happy ]; then
        if [ $pending = 0 ] && [ "$(tablecount)" -eq 0 ] && [ ! -e /usr/local/lib/elan2514-pen-fix ]; then log "RESULT confirm-happy PASS"
        else log "RESULT confirm-happy FAIL (pending=$pending tables=$(tablecount))"; fi
    else
        if [ $pending = 0 ] && [ "$(tablecount)" -gt 0 ] && [ -e /usr/local/share/elan2514-pen-fix/installed-generator ] \
           && [ -e /etc/systemd/system/elan2514-pen-watchdog.service ]; then log "RESULT confirm-reinstall PASS"
        else log "RESULT confirm-reinstall FAIL (pending=$pending tables=$(tablecount))"; fi
    fi
    systemctl disable elantest-phase2.service elantest-inject.service >/dev/null 2>&1
    log DONE
    sync; systemctl poweroff
    ;;
esac
