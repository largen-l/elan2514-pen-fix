#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# One-line installer for the ELAN2514 pen fix (HP OmniBook X Flip 16):
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/largen-l/elan2514-pen-fix/main/get.sh)
#
# Add options after the closing parenthesis:
#   --remove      uninstall everything
#   --status      check whether the fix is active
#   --no-watchdog install only the ACPI table, without the pen watchdog
#   --force       install on hardware that does not look like an OmniBook X Flip 16
#
# It downloads the repository to /usr/local/lib/elan2514-pen-fix (kept, so
# verify and remove work offline later) and runs install.sh with sudo.
# Set ELAN2514_REF to install a specific tag or branch instead of main.
set -euo pipefail

REPO=largen-l/elan2514-pen-fix
REF="${ELAN2514_REF:-main}"
DEST=/usr/local/lib/elan2514-pen-fix

say() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

if [ "$(id -u)" -eq 0 ]; then SUDO=""
elif command -v sudo >/dev/null; then SUDO="sudo"
else die "needs root: run this as root, or install sudo"; fi

MODE=install; WATCHDOG=--watchdog; PASS=()
for a in "$@"; do
    case "$a" in
        --remove|--uninstall) MODE=remove ;;
        --status) MODE=status ;;
        --no-watchdog) WATCHDOG="" ;;
        --force) PASS+=(--force) ;;
        -h|--help)
            echo "usage: bash <(curl -fsSL https://raw.githubusercontent.com/$REPO/main/get.sh) [option]"
            echo "  (no option)    install the fix and the pen watchdog"
            echo "  --no-watchdog  install only the ACPI table"
            echo "  --status       check whether the fix is active"
            echo "  --remove       uninstall everything"
            echo "  --force        install on hardware that is not an OmniBook X Flip 16"
            exit 0 ;;
        *) die "unknown option: $a (options: --remove --status --no-watchdog --force)" ;;
    esac
done

case "$MODE" in
remove)
    [ -x "$DEST/install.sh" ] || die "not installed through get.sh ($DEST/install.sh not found)"
    $SUDO bash "$DEST/install.sh" --remove
    $SUDO rm -rf "$DEST"
    say "removed $DEST"
    exit 0 ;;
status)
    [ -x "$DEST/verify.sh" ] || die "not installed through get.sh ($DEST/verify.sh not found)"
    exec $SUDO bash "$DEST/verify.sh" ;;
esac

command -v curl >/dev/null || die "curl is required"
command -v tar >/dev/null || die "tar is required"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
say "downloading $REPO ($REF)"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/$REF" | tar xz -C "$TMP" --strip-components=1 \
    || die "download failed"
[ -f "$TMP/install.sh" ] && [ -f "$TMP/acpi/ssdt-elan2514-100khz.aml" ] || die "downloaded archive is incomplete"

say "installing to $DEST (needs root)"
$SUDO rm -rf "$DEST"
$SUDO mkdir -p "$DEST"
$SUDO cp -r "$TMP/." "$DEST/"
if ! $SUDO bash "$DEST/install.sh" $WATCHDOG ${PASS[@]+"${PASS[@]}"}; then
    # keep the copy only if something got installed (it is the uninstaller)
    [ -e /usr/local/share/elan2514-pen-fix/installed-generator ] || $SUDO rm -rf "$DEST"
    die "installation failed (see above)"
fi

cat <<EOF

Reboot, then check:   bash <(curl -fsSL https://raw.githubusercontent.com/$REPO/main/get.sh) --status
           or:        sudo $DEST/verify.sh
Uninstall:            bash <(curl -fsSL https://raw.githubusercontent.com/$REPO/main/get.sh) --remove
EOF
