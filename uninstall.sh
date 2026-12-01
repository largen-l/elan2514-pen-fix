#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Uninstaller for when your kernel has the upstream ELAN2514 fix:
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/largen-l/elan2514-pen-fix/main/uninstall.sh)
#
# (or ./uninstall.sh in a clone). It:
#   1. checks every installed kernel for the fix, and refuses if the running
#      kernel does not have it;
#   2. removes the ACPI table workaround (and the pen watchdog, unless
#      --keep-watchdog);
#   3. at the next boot, confirms that the kernel forces 100 kHz by itself, and
#      puts the workaround back if it does not.
#
# Options:
#   --keep-watchdog  keep the pen watchdog (it also helps on fixed kernels)
#   --force          remove even if the running kernel lacks the fix (no check
#                    after reboot; the pen will stutter again on such a kernel)
set -euo pipefail

REPO=largen-l/elan2514-pen-fix
DEST=/usr/local/lib/elan2514-pen-fix
UNIT=/etc/systemd/system/elan2514-pen-fix-confirm.service

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

FORCE=0; KEEP_WD=0
for a in "$@"; do
    case "$a" in
        --force) FORCE=1 ;;
        --keep-watchdog) KEEP_WD=1 ;;
        -h|--help)
            echo "usage: bash <(curl -fsSL https://raw.githubusercontent.com/$REPO/main/uninstall.sh) [--keep-watchdog] [--force]"
            echo "Removes the ELAN2514 pen fix once your kernel has the upstream fix."
            echo "  --keep-watchdog  keep the pen watchdog service"
            echo "  --force          remove even if the running kernel lacks the fix"
            exit 0 ;;
        *) die "unknown option: $a (options: --keep-watchdog --force)" ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then SUDO=""
elif command -v sudo >/dev/null; then SUDO="sudo"
else die "needs root: run this as root, or install sudo"; fi

# ---- something to remove?
installed=0
for f in /usr/local/share/elan2514-pen-fix/installed-generator \
         /etc/initcpio/acpi_override/ssdt-elan2514-100khz.aml \
         /etc/dracut.conf.d/90-elan2514-acpi-override.conf \
         /etc/initramfs-tools/hooks/elan2514-acpi-override \
         /etc/systemd/system/elan2514-pen-watchdog.service \
         /etc/systemd/system/pen-prox-watchdog.service; do
    [ -e "$f" ] && installed=1
done
[ $installed = 1 ] || { say "the ELAN2514 pen fix is not installed; nothing to do"; exit 0; }

# ---- a copy of the repository: the kept one, the clone this runs from, or a download
SRC=""
if [ -f "$DEST/install.sh" ] && [ -f "$DEST/lib/kernel-has-fix.py" ]; then SRC="$DEST"
else
    here="$(cd "$(dirname "$0")" 2>/dev/null && pwd || true)"
    if [ -n "$here" ] && [ -f "$here/install.sh" ] && [ -f "$here/lib/kernel-has-fix.py" ]; then SRC="$here"; fi
fi
if [ -z "$SRC" ]; then
    command -v curl >/dev/null && command -v tar >/dev/null || die "curl and tar are required"
    TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
    say "downloading $REPO"
    curl -fsSL "https://codeload.github.com/$REPO/tar.gz/main" | tar xz -C "$TMP" --strip-components=1 \
        || die "download failed"
    SRC="$TMP"
fi

# ---- does the kernel have the fix?
say "checking installed kernels for the upstream fix"
running_ok=0
if command -v python3 >/dev/null; then
    report="$($SUDO python3 "$SRC/lib/kernel-has-fix.py" --all)"
    sed 's/^/    /' <<<"$report"
    grep -q '(running)' <<<"$report" && grep '(running)' <<<"$report" | grep -q 'has the fix' && running_ok=1
    if ! grep -q '(running)' <<<"$report"; then   # running kernel's image not found under its version
        img=""; for c in "/usr/lib/modules/$(uname -r)/vmlinuz" "/boot/vmlinuz-$(uname -r)"; do [ -f "$c" ] && img=$c && break; done
        [ -n "$img" ] && $SUDO python3 "$SRC/lib/kernel-has-fix.py" "$img" && running_ok=1
    fi
    if grep -q 'NO fix' <<<"$report"; then
        warn "kernels marked 'NO fix' above will have a stuttering pen again once the workaround is gone"
    fi
else
    warn "python3 not found, so the kernel cannot be checked"
fi

# testing only (tests/vm): pretend the running kernel has the fix
if [ "${ELAN2514_ASSUME_KERNEL_FIXED:-0}" = 1 ]; then warn "ELAN2514_ASSUME_KERNEL_FIXED=1: testing mode"; running_ok=1; fi

if [ $running_ok = 0 ]; then
    if [ $FORCE = 0 ]; then
        echo
        die "the running kernel ($(uname -r)) does not have the upstream fix (or it could not be checked).
       Removing the workaround now would bring the pen problem back. Update your kernel,
       reboot into it and run this again, or use --force to remove it anyway."
    fi
    warn "removing anyway because of --force"
fi

# ---- remove, keeping a copy for the check at the next boot
if [ "$SRC" != "$DEST" ]; then
    $SUDO rm -rf "$DEST"; $SUDO mkdir -p "$DEST"; $SUDO cp -r "$SRC/." "$DEST/"
fi
flags="--force"
[ -e /etc/systemd/system/elan2514-pen-watchdog.service ] && [ $KEEP_WD = 0 ] && flags="$flags --watchdog"
REMOVE_ARGS=(--remove); [ $KEEP_WD = 1 ] && REMOVE_ARGS+=(--keep-watchdog)
$SUDO bash "$DEST/install.sh" "${REMOVE_ARGS[@]}"

if [ $running_ok = 1 ] && command -v systemctl >/dev/null; then
    echo "$flags" | $SUDO tee "$DEST/.reinstall-flags" >/dev/null
    $SUDO tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=Check that the kernel's own ELAN2514 fix works after removing the workaround (elan2514-pen-fix)
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/bash $DEST/lib/confirm-removal.sh
$( [ "${ELAN2514_ASSUME_KERNEL_FIXED:-0}" = 1 ] && echo "Environment=ELAN2514_ASSUME_DEVICE=1" )

[Install]
WantedBy=multi-user.target
EOF
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable "$(basename "$UNIT")" >/dev/null 2>&1
    say "removed. Reboot now. At the next boot a one-time check confirms that the kernel"
    say "forces 100 kHz by itself, and puts the workaround back if it does not:"
    say "    journalctl -u elan2514-pen-fix-confirm"
else
    [ $KEEP_WD = 1 ] || $SUDO rm -rf "$DEST"
    say "removed. Reboot to go back to the firmware's 400 kHz."
fi
