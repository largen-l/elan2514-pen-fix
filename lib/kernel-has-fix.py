#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Does a kernel contain the upstream ELAN2514 100 kHz fix?

    kernel-has-fix.py <vmlinuz>     exit 0 = has the fix, 1 = does not, 2 = cannot tell
    kernel-has-fix.py --all         check every installed kernel, one line each

The upstream patch adds { .id = "ELAN2514" } to the acpi_device_id table
i2c_acpi_force_100khz_device_ids in drivers/i2c/i2c-core-acpi.c (built into the
kernel). Entries of that table are 16-byte fields, so the compiled kernel holds
"ELAN2514" followed by 8 zero bytes. The only other mention of ELAN2514 in
mainline, in i2c-hid-acpi, is a plain string (one terminating zero byte) in a
module. The kernel image is compressed, so this unpacks it first, like the
kernel's own scripts/extract-vmlinux.
"""
import bz2, glob, gzip, hashlib, lzma, os, shutil, subprocess, sys, zlib

NEEDLE = b"ELAN2514" + b"\0" * 8
MAGICS = [  # (magic, method)
    (b"\x28\xb5\x2f\xfd", "zstd"),
    (b"\x1f\x8b\x08", "gzip"),
    (b"\xfd7zXZ\x00", "xz"),
    (b"BZh", "bzip2"),
    (b"\x02\x21\x4c\x18", "lz4"),
    (b"\x5d\x00\x00", "lzma"),
]


def decompress(data, method):
    try:
        if method == "gzip":
            return zlib.decompressobj(16 + zlib.MAX_WBITS).decompress(data)
        if method == "xz":
            return lzma.LZMADecompressor(lzma.FORMAT_XZ).decompress(data)
        if method == "lzma":
            return lzma.LZMADecompressor(lzma.FORMAT_ALONE).decompress(data)
        if method == "bzip2":
            return bz2.BZ2Decompressor().decompress(data)
        tool = {"zstd": ["zstd", "-dcq"], "lz4": ["lz4", "-dcq"]}[method]
        if shutil.which(tool[0]) is None:
            try:  # Python 3.14+ has zstd built in
                from compression import zstd  # type: ignore
                if method == "zstd":
                    return zstd.ZstdDecompressor().decompress(data)
            except ImportError:
                pass
            return None
        # the image has padding after the compressed data; the tool complains
        # about it but still writes everything it decoded
        return subprocess.run(tool, input=data, capture_output=True).stdout
    except Exception:
        return None


def check(path):
    """True = has the fix, False = does not, None = cannot tell."""
    try:
        data = open(path, "rb").read()
    except OSError:
        return None
    if data[:4] == b"\x7fELF":  # already uncompressed
        return NEEDLE in data
    for magic, method in MAGICS:
        start = 0
        while (pos := data.find(magic, start)) != -1:
            out = decompress(data[pos:], method)
            if out and out[:4] == b"\x7fELF":
                return NEEDLE in out
            start = pos + 1
    return None


def installed_kernels():
    seen = {}
    for d in sorted(glob.glob("/usr/lib/modules/*/") + glob.glob("/lib/modules/*/")):
        ver = os.path.basename(d.rstrip("/"))
        if ver in seen:
            continue
        for img in (os.path.join(d, "vmlinuz"), f"/boot/vmlinuz-{ver}"):
            if os.path.isfile(img):
                seen[ver] = img
                break
    # Arch-style names (/boot/vmlinuz-linux, -linux-lts, ...) are not per version;
    # list them only if they are not a copy of an image already listed
    def digest(p):
        try:
            return hashlib.sha256(open(p, "rb").read()).hexdigest()
        except OSError:
            return p
    known = {digest(p) for p in seen.values()}
    for img in sorted(glob.glob("/boot/vmlinuz-*")):
        if img not in seen.values() and digest(img) not in known:
            seen[os.path.basename(img)[len("vmlinuz-"):]] = img
            known.add(digest(img))
    return seen


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "--all":
        running = os.uname().release
        for ver, img in installed_kernels().items():
            r = check(img)
            word = {True: "has the fix", False: "NO fix", None: "unknown"}[r]
            print(f"{ver}\t{word}\t{img}{'  (running)' if ver == running else ''}")
        sys.exit(0)
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        sys.exit(2)
    r = check(sys.argv[1])
    sys.exit({True: 0, False: 1, None: 2}[r])
