#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# ELAN2514 pen fix for the HP OmniBook X Flip 16: run the touchscreen's I2C bus
# at 100 kHz by loading a small ACPI table from the initramfs.
#
#   sudo ./install.sh                  install the ACPI table
#   sudo ./install.sh --watchdog       ...and the pen watchdog service
#   sudo ./install.sh --remove         remove everything this script installed
#   sudo ./install.sh --status         show what is installed and active
#
# Options: --force (skip the hardware check), --keep-watchdog (with --remove),
#          --generator=mkinitcpio|dracut|initramfs-tools
# Once your kernel has the upstream fix, prefer ./uninstall.sh: it checks first.
set -euo pipefail

VERSION=1.0.0
HERE="$(cd "$(dirname "$0")" && pwd)"
AML_NAME=ssdt-elan2514-100khz.aml
SHARE=/usr/local/share/elan2514-pen-fix
STATE="$SHARE/installed-generator"
LIBEXEC=/usr/local/libexec/elan2514-pen-fix

MK_DIR=/etc/initcpio/acpi_override
MK_CONF=/etc/mkinitcpio.conf
DRACUT_CONF=/etc/dracut.conf.d/90-elan2514-acpi-override.conf
ITOOLS_HOOK=/etc/initramfs-tools/hooks/elan2514-acpi-override
UNIT=/etc/systemd/system/elan2514-pen-watchdog.service
OLD_UNIT=/etc/systemd/system/pen-prox-watchdog.service   # name used by early versions

CONFIRM_UNIT=/etc/systemd/system/elan2514-pen-fix-confirm.service   # set up by uninstall.sh

MODE=install; WATCHDOG=0; FORCE=0; KEEP_WD=0; GEN=""
for a in "$@"; do
    case "$a" in
        --remove|--uninstall) MODE=remove ;;
        --status) MODE=status ;;
        --watchdog) WATCHDOG=1 ;;
        --force) FORCE=1 ;;
        --keep-watchdog) KEEP_WD=1 ;;
        --generator=*) GEN="${a#*=}" ;;
        -h|--help) sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        --version) echo "$VERSION"; exit 0 ;;
        *) echo "unknown option: $a (see --help)" >&2; exit 2 ;;
    esac
done

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root (sudo $0 $*)"

# ---------------------------------------------------------------- detection
detect_generator() {
    [ -n "$GEN" ] && { echo "$GEN"; return; }
    [ -f "$STATE" ] && [ "$MODE" != install ] && { cat "$STATE"; return; }
    local have_mk=0 have_dr=0 have_it=0
    command -v mkinitcpio >/dev/null && [ -f "$MK_CONF" ] && have_mk=1
    command -v dracut >/dev/null && have_dr=1
    command -v update-initramfs >/dev/null && [ -d /etc/initramfs-tools ] && have_it=1
    case "$have_mk$have_dr$have_it" in
        100) echo mkinitcpio ;;
        010) echo dracut ;;
        001) echo initramfs-tools ;;
        000) die "no supported initramfs generator found (mkinitcpio, dracut, initramfs-tools)" ;;
        *)
            # several installed: prefer the one the distro's kernel hooks use
            if [ $have_it = 1 ] && [ -e /etc/kernel/postinst.d/initramfs-tools ]; then echo initramfs-tools
            elif [ $have_dr = 1 ] && { [ -e /usr/lib/kernel/install.d/50-dracut.install ] || ls /etc/dracut.conf.d/*.conf >/dev/null 2>&1; }; then echo dracut
            elif [ $have_mk = 1 ]; then echo mkinitcpio
            else echo dracut; fi ;;
    esac
}

kernel_config() {   # print the running kernel's config, if available
    local r; r="$(uname -r)"
    if [ -r /proc/config.gz ]; then zcat /proc/config.gz
    elif [ -r "/boot/config-$r" ]; then cat "/boot/config-$r"
    elif [ -r "/lib/modules/$r/config" ]; then cat "/lib/modules/$r/config"
    elif [ -r "/usr/lib/modules/$r/config" ]; then cat "/usr/lib/modules/$r/config"
    fi
}

hardware_check() {
    local ok=1 product
    product="$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown)"
    say "machine: $(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || true) $product, BIOS $(cat /sys/class/dmi/id/bios_version 2>/dev/null || true)"
    if ! grep -qs 'ELAN2514' /sys/bus/acpi/devices/*/hid; then
        warn "no ELAN2514 touchscreen in the ACPI tables"; ok=0
    fi
    # The table changes the DSDT fields TPLS (bus speed) and TPLT (panel type).
    # Without them it would do nothing, so refuse.
    if [ -r /sys/firmware/acpi/tables/DSDT ]; then
        if ! grep -aq 'TPLS' /sys/firmware/acpi/tables/DSDT || ! grep -aq 'TPLT' /sys/firmware/acpi/tables/DSDT; then
            warn "the firmware has no TPLS/TPLT fields: this fix is written for the HP OmniBook X Flip 16 firmware"; ok=0
        fi
    fi
    if [ $ok = 0 ]; then
        [ $FORCE = 1 ] || die "this machine does not look like an HP OmniBook X Flip 16 (use --force to install anyway)"
        warn "continuing because of --force"
    fi
}

lockdown_check() {
    local lock; lock="$(cat /sys/kernel/security/lockdown 2>/dev/null || echo unknown)"
    say "kernel lockdown: $lock"
    if grep -qE '\[(integrity|confidentiality)\]' <<<"$lock"; then
        warn "kernel lockdown is on (usually because of Secure Boot). The kernel IGNORES ACPI"
        warn "tables from the initramfs in this mode, so the fix will not take effect until"
        warn "Secure Boot is disabled. See README.md, 'Secure Boot'."
    fi
}

# ---------------------------------------------------------------- images
list_images() {
    find /boot /efi /boot/efi -maxdepth 6 -type f \
        \( -name 'initramfs-*.img' -o -name 'initrd.img-*' -o -name 'initrd-*' -o -name 'initrd' \
           -o -path '*/EFI/Linux/*.efi' \) \
        ! -name '*fallback*' ! -name '*kdump*' 2>/dev/null | sort -u
}

check_images() {
    local found=0 missing=0 img
    while IFS= read -r img; do
        # the early cpio is uncompressed, so the path is plain text in the image
        if LC_ALL=C grep -aq "kernel/firmware/acpi/$AML_NAME" "$img"; then
            echo "    OK   $img"; found=$((found + 1))
        else
            echo "    --   $img (no ACPI table)"; missing=$((missing + 1))
        fi
    done < <(list_images)
    [ $found -gt 0 ] || { warn "no initramfs contains the table; your boot setup may keep images elsewhere"; return 1; }
    [ $missing -eq 0 ] || warn "$missing image(s) above lack the table; they are probably for other kernels or rescue entries"
    return 0
}

# ---------------------------------------------------------------- mkinitcpio
mk_conf_files() {   # mkinitcpio.conf plus drop-ins that set HOOKS
    echo "$MK_CONF"
    grep -lE '^\s*HOOKS=' /etc/mkinitcpio.conf.d/*.conf 2>/dev/null || true
}

mk_install() {
    [ -f /usr/lib/initcpio/install/acpi_override ] || die "this mkinitcpio has no acpi_override hook (needs mkinitcpio 33 or newer)"
    install -Dm644 "$HERE/acpi/$AML_NAME" "$MK_DIR/$AML_NAME"
    local f
    while IFS= read -r f; do
        if ! grep -qE '^\s*HOOKS=.*\bacpi_override\b' "$f"; then
            cp -a "$f" "$f.bak-elan2514"
            # add the hook right after the first hook (normally 'base')
            sed -i -E '/^\s*HOOKS=\(/ s/^(\s*HOOKS=\(\s*[^ )]*)/\1 acpi_override/' "$f"
            grep -qE '^\s*HOOKS=.*\bacpi_override\b' "$f" || die "could not add acpi_override to HOOKS in $f"
            say "added acpi_override to HOOKS in $f"
        fi
    done < <(mk_conf_files)
}

mk_remove() {
    rm -f "$MK_DIR/$AML_NAME"
    rmdir "$MK_DIR" 2>/dev/null || true
    if [ ! -d "$MK_DIR" ]; then   # only drop the hook if no other override files remain
        local f
        while IFS= read -r f; do sed -i -E '/^\s*HOOKS=/ s/ acpi_override\b//' "$f"; done < <(mk_conf_files)
    fi
}

mk_regen() {
    if command -v limine-mkinitcpio >/dev/null; then limine-mkinitcpio; else mkinitcpio -P; fi
}

# ---------------------------------------------------------------- dracut
dr_install() {
    install -Dm644 "$HERE/acpi/$AML_NAME" "$SHARE/acpi/$AML_NAME"
    install -d /etc/dracut.conf.d
    printf '# installed by elan2514-pen-fix\nacpi_override="yes"\nacpi_table_dir="%s"\n' "$SHARE/acpi" > "$DRACUT_CONF"
}
dr_remove() { rm -f "$DRACUT_CONF"; }
dr_regen() {
    if command -v dracut-rebuild >/dev/null; then dracut-rebuild
    elif command -v reinstall-kernels >/dev/null; then reinstall-kernels
    else dracut --regenerate-all --force; fi
}

# ---------------------------------------------------------------- initramfs-tools
it_install() {
    command -v cpio >/dev/null || die "cpio is required (apt install cpio)"
    install -Dm644 "$HERE/acpi/$AML_NAME" "$SHARE/acpi/$AML_NAME"
    install -d "$(dirname "$ITOOLS_HOOK")"
    cat > "$ITOOLS_HOOK" <<EOF
#!/bin/sh
# installed by elan2514-pen-fix: prepend the ELAN2514 ACPI table as an early
# (uncompressed) cpio, the same way the CPU microcode hooks do.
PREREQ=""
prereqs() { echo "\$PREREQ"; }
case "\$1" in prereqs) prereqs; exit 0 ;; esac
. /usr/share/initramfs-tools/hook-functions
AML="$SHARE/acpi/$AML_NAME"
[ -f "\$AML" ] || exit 0
tmp=\$(mktemp -d)
mkdir -p "\$tmp/kernel/firmware/acpi"
cp "\$AML" "\$tmp/kernel/firmware/acpi/"
(cd "\$tmp" && find kernel | cpio -o -H newc --quiet) > "\$tmp.cpio"
prepend_earlyinitramfs "\$tmp.cpio"
rm -rf "\$tmp" "\$tmp.cpio"
EOF
    chmod 755 "$ITOOLS_HOOK"
}
it_remove() { rm -f "$ITOOLS_HOOK"; }
it_regen() { update-initramfs -u -k all; }

# ---------------------------------------------------------------- watchdog
wd_install() {
    command -v systemctl >/dev/null || { warn "skipping the pen watchdog: it needs systemd"; return 0; }
    command -v python3 >/dev/null || { warn "skipping the pen watchdog: it needs python3 (install it, then rerun with --watchdog)"; return 0; }
    if [ -f "$OLD_UNIT" ]; then   # migrate from the early version's unit name
        systemctl disable --now "$(basename "$OLD_UNIT")" 2>/dev/null || true
        rm -f "$OLD_UNIT" /usr/local/bin/pen-prox-watchdog
    fi
    install -Dm755 "$HERE/watchdog/pen-prox-watchdog.py" "$LIBEXEC/pen-prox-watchdog"
    cat > "$UNIT" <<EOF
[Unit]
Description=Release a stuck ELAN2514 pen so finger touch keeps working (elan2514-pen-fix)

[Service]
ExecStart=/usr/bin/env python3 $LIBEXEC/pen-prox-watchdog
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now "$(basename "$UNIT")"
    say "pen watchdog installed and running"
}
wd_remove() {
    local u
    for u in "$UNIT" "$OLD_UNIT"; do
        [ -f "$u" ] || continue
        systemctl disable --now "$(basename "$u")" 2>/dev/null || true
        rm -f "$u"
    done
    rm -f "$LIBEXEC/pen-prox-watchdog" /usr/local/bin/pen-prox-watchdog
    rmdir "$LIBEXEC" 2>/dev/null || true
    command -v systemctl >/dev/null && systemctl daemon-reload || true
}

# ---------------------------------------------------------------- main
case "$MODE" in
status)
    exec bash "$HERE/verify.sh"
    ;;
remove)
    GEN="$(detect_generator)"
    say "removing (initramfs generator: $GEN)"
    case "$GEN" in
        mkinitcpio) mk_remove ;; dracut) dr_remove ;; initramfs-tools) it_remove ;;
        *) die "unknown generator $GEN" ;;
    esac
    if [ $KEEP_WD = 1 ]; then say "keeping the pen watchdog"; else wd_remove; fi
    rm -rf "$SHARE"
    case "$GEN" in mkinitcpio) mk_regen ;; dracut) dr_regen ;; initramfs-tools) it_regen ;; esac
    say "removed. Reboot to go back to the firmware's 400 kHz."
    ;;
install)
    [ -f "$HERE/acpi/$AML_NAME" ] || die "acpi/$AML_NAME not found next to this script"
    hardware_check
    lockdown_check
    if kernel_config | grep -q '^# CONFIG_ACPI_TABLE_UPGRADE is not set'; then
        die "this kernel was built without CONFIG_ACPI_TABLE_UPGRADE, so it cannot load the table"
    fi
    GEN="$(detect_generator)"
    say "initramfs generator: $GEN"
    case "$GEN" in
        mkinitcpio) mk_install ;; dracut) dr_install ;; initramfs-tools) it_install ;;
        *) die "unknown generator $GEN (use mkinitcpio, dracut or initramfs-tools)" ;;
    esac
    if [ -f "$CONFIRM_UNIT" ]; then   # reinstalling cancels a pending uninstall check
        systemctl disable "$(basename "$CONFIRM_UNIT")" >/dev/null 2>&1 || true
        rm -f "$CONFIRM_UNIT"
    fi
    install -d "$SHARE"; echo "$GEN" > "$STATE"
    say "rebuilding initramfs images"
    case "$GEN" in mkinitcpio) mk_regen ;; dracut) dr_regen ;; initramfs-tools) it_regen ;; esac
    say "checking initramfs images"
    check_images || true
    [ $WATCHDOG = 1 ] && wd_install
    echo
    say "done. Reboot, then run:  sudo $HERE/verify.sh"
    ;;
esac
