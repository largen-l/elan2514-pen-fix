#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Test install.sh in a distro cloud image with QEMU (no root needed).
#
#   tests/vm/run.sh <name> <cloud-image.qcow2> [timeout-seconds]
#   GET=1 tests/vm/run.sh ...   test the published one-liner (get.sh from GitHub)
#   UNINSTALL=happy|reinstall tests/vm/run.sh ...   test uninstall.sh and its post-reboot check
#
# The image is opened with -snapshot, so it is never modified. The repository
# is passed in through a cloud-init seed disk; results come back on the serial
# port and are written to tests/vm/out/<name>.log.
# Needs: qemu-system-x86_64 (with KVM), OVMF/edk2, mkfs.fat and mcopy (mtools).
set -euo pipefail
NAME=${1:?name}; IMAGE=${2:?image}; TIMEOUT=${3:-900}
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$REPO/tests/vm/out"; mkdir -p "$OUT"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

OVMF_CODE=$(ls /usr/share/edk2/x64/OVMF_CODE.4m.fd /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/ovmf/OVMF_CODE.fd 2>/dev/null | head -1 || true)
OVMF_VARS=$(ls /usr/share/edk2/x64/OVMF_VARS.4m.fd /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/edk2/ovmf/OVMF_VARS.fd 2>/dev/null | head -1 || true)
[ -n "$OVMF_CODE" ] || { echo "OVMF not found"; exit 1; }
cp "$OVMF_VARS" "$WORK/vars.fd"

tar czf "$WORK/fix.tar.gz" -C "$REPO/.." --exclude=tests/vm/out --exclude=.git "$(basename "$REPO")"
# the tarball's top folder must be named elan2514-pen-fix
if [ "$(basename "$REPO")" != elan2514-pen-fix ]; then
    mkdir "$WORK/t" && cp -a "$REPO" "$WORK/t/elan2514-pen-fix" && rm -rf "$WORK/t/elan2514-pen-fix/.git" "$WORK/t/elan2514-pen-fix/tests/vm/out"
    tar czf "$WORK/fix.tar.gz" -C "$WORK/t" elan2514-pen-fix
fi

{
    echo '#cloud-config'
    echo 'write_files:'
    echo '  - path: /root/elan2514-pen-fix.tar.gz'
    echo '    encoding: b64'
    echo "    content: $(base64 -w0 "$WORK/fix.tar.gz")"
    echo '    permissions: "0600"'
    echo '  - path: /root/guest-test.sh'
    echo '    encoding: b64'
    echo "    content: $(base64 -w0 "$REPO/tests/vm/guest-test.sh")"
    echo '    permissions: "0755"'
    if [ "${GET:-0}" = 1 ]; then   # test the published one-liner instead of the local copy
        echo '  - path: /root/use-get'
        echo '    content: "1"'
    fi
    if [ -n "${UNINSTALL:-}" ]; then   # test uninstall.sh: UNINSTALL=happy or UNINSTALL=reinstall
        echo '  - path: /root/test-uninstall'
        echo "    content: \"$UNINSTALL\""
    fi
    echo 'runcmd:'
    echo '  - [ bash, /root/guest-test.sh, phase1 ]'
} > "$WORK/user-data"
printf 'instance-id: elantest-%s\nlocal-hostname: elantest\n' "$NAME" > "$WORK/meta-data"
mkfs.fat -C -n CIDATA "$WORK/seed.img" 4096 >/dev/null
mcopy -i "$WORK/seed.img" "$WORK/user-data" "$WORK/meta-data" ::/

LOG="$OUT/$NAME.log"
echo "[$NAME] booting $(basename "$IMAGE") (timeout ${TIMEOUT}s, log $LOG)"
timeout "$TIMEOUT" qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 2048 \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$WORK/vars.fd" \
    -drive file="$IMAGE",if=virtio,snapshot=on \
    -drive file="$WORK/seed.img",if=virtio,format=raw,readonly=on \
    -nic user,model=virtio-net-pci -display none -serial file:"$LOG" -monitor none \
    || echo "[$NAME] qemu exited with status $? (124 = timeout)"
# test lines can share a serial line with a login prompt, so match anywhere
grep -ao 'ELANTEST: .*' "$LOG" | tr -d '\r' | sed "s/^ELANTEST:/[$NAME]/" || echo "[$NAME] no test output (see $LOG)"
grep -aq 'ELANTEST: DONE' "$LOG" && ! grep -aq 'ELANTEST: RESULT .*FAIL' "$LOG"
