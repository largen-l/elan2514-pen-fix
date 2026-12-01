# ELAN2514 pen fix for the HP OmniBook X Flip 16 (Linux)

On the **HP OmniBook X Flip 16** (Intel Core Ultra 200V "Lunar Lake"), the pen on
the ELAN2514 touchscreen is close to unusable on Linux: lines stutter, jump
across the screen and break up, and the kernel log fills with

```
i2c_hid_acpi i2c-ELAN2514:00: i2c_hid_get_input: incomplete report (67/7167)
```

The firmware runs the touchscreen's I2C bus at 400 kHz, and at that speed Linux
reads corrupted data from it. At 100 kHz the problem goes away. This repository
makes the kernel use 100 kHz on any mainstream distro, until the
[upstream kernel fix](#upstream-status) reaches your kernel.

| 45 s of continuous drawing | pen reports/s | gaps > 50 ms | position jumps | read errors |
|---|---|---|---|---|
| 400 kHz (firmware default) | 22 | 258 | 273 | 102 |
| 100 kHz (this fix) | 146–150 | 11–34 | 0 | 0–2 |

Finger touch works at both speeds.

## Install

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/largen-l/elan2514-pen-fix/main/get.sh)
```

Then reboot. It asks for your sudo password, installs the fix and the
[pen watchdog](#pen-watchdog), and keeps a copy in
`/usr/local/lib/elan2514-pen-fix`. To check it after the reboot:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/largen-l/elan2514-pen-fix/main/get.sh) --status
```

It should end with `RESULT: fix is active`. To uninstall, use the same line with
`--remove`, then reboot. `--no-watchdog` installs only the ACPI table.
[`get.sh`](get.sh) is short, so read it first if you prefer.

### Or from a clone

```bash
git clone https://github.com/largen-l/elan2514-pen-fix.git
cd elan2514-pen-fix
sudo ./install.sh --watchdog
sudo reboot
```

After the reboot, `sudo ./verify.sh`. To remove everything:
`sudo ./install.sh --remove`, then reboot.

The installer:

- refuses to run unless the firmware has the touchscreen fields the fix changes
  (`--force` overrides this, for testing only);
- detects your initramfs generator, installs the ACPI table and rebuilds the
  initramfs images;
- checks that every image now contains the table;
- warns if Secure Boot lockdown would stop the fix from working.

## Supported distributions

The fix needs the kernel to load an ACPI table from the initramfs
(`CONFIG_ACPI_TABLE_UPGRADE`, enabled in all of the distros below).

| Initramfs generator | Distros | How the table gets into the initramfs |
|---|---|---|
| mkinitcpio | Arch, CachyOS, Manjaro, EndeavourOS, Garuda | `acpi_override` hook |
| dracut | Fedora, openSUSE, RHEL / Alma / Rocky, Void, Gentoo with dracut | `acpi_override="yes"` |
| initramfs-tools | Debian, Ubuntu, Linux Mint, Pop!_OS, elementary, Zorin | hook that prepends an early cpio, like the CPU microcode packages |
| NixOS | NixOS | [configuration snippet](#nixos) (manual) |

Tested:

| Where | Distro | Result |
|---|---|---|
| Real hardware (BIOS F.20) | CachyOS, kernel 7.3.6 | table loaded, bus at 100 kHz, pen fixed |
| VM | Arch Linux (cloud image 2026-11-15), kernel 7.3.4, mkinitcpio | pass |
| VM | Debian 13, kernel 6.12.118, initramfs-tools | pass |
| VM | Ubuntu 24.04 LTS, kernel 6.8.0-147, initramfs-tools | pass |
| VM | Fedora 45, kernel 7.2.11, dracut | pass |
| VM | openSUSE Tumbleweed 20261128, kernel 7.3.5, dracut | pass |

The VM tests (`tests/vm/run.sh`, run 2026-12-01 with the official cloud images)
ran on each distro twice: once with the one-line installer exactly as published
(`GET=1`) and once from a local copy. Each run checks three things: the installer refuses to run on hardware that
is not an OmniBook X Flip 16; with `--force`, the kernel loads the table from the
initramfs after a reboot (`ACPI: Table Upgrade: install [SSDT- HACK-ELAN100K]`);
and `--remove` takes it out of every initramfs image again. In a VM the table
has nothing to change, because there is no HP firmware, so the kernel also logs
`Could not resolve symbol [\TPLT]`. That error is expected there and harmless.

## Secure Boot

When Secure Boot is on, many distro kernels enable **kernel lockdown**, and a
locked-down kernel ignores ACPI tables from the initramfs. That includes Fedora,
Ubuntu, Debian and openSUSE. Arch-based kernels, including CachyOS, usually do
not enable lockdown, even with Secure Boot set up through `sbctl`.

`sudo ./verify.sh` shows whether lockdown is on. If it is, the options are to
turn Secure Boot off in the firmware setup (F10), or to wait for the
[upstream fix](#upstream-status), which works with Secure Boot because it is
part of the kernel itself.

## Pen watchdog

Even at 100 kHz an I2C read is occasionally corrupted (a few times an hour). If
the lost report is the one that says "the pen left the screen", the system still
thinks the pen is near the screen. KDE and GNOME then ignore finger touch (palm
rejection), while the pen keeps working.

The watchdog is a small Python service (`elan2514-pen-watchdog`). The pen
reports about 150 times a second while it is in range. If it goes silent for
0.3 s but is still marked as in range, the watchdog releases it, so finger
touch works again. To see how often it stepped in:
`journalctl -u elan2514-pen-watchdog`.

## How it works

The firmware's ACPI code picks the touchscreen's bus speed from a firmware
setting called `TPLS` (0 = 100 kHz, 1 = 400 kHz, 2 = 1 MHz) when the panel type
`TPLT` is 7 (ELAN2514). The BIOS sets 400 kHz. The fix is a 72-byte ACPI table
([source](acpi/ssdt-elan2514-100khz.asl)), loaded from the initramfs, that sets
`TPLS` to 0 before the touchscreen is set up:

```asl
If ((\TPLT == 0x07))
{
    \TPLS = Zero
}
```

It contains no copy of HP's tables, so it keeps working across BIOS updates, and
it does not affect Windows: the firmware resets that setting on every boot.

## Upstream status

A kernel patch, `i2c: acpi: Force ELAN2514 touchscreens to 100 kHz`, was sent to
the I2C maintainers on 2026-12-01
([linux-i2c archive](https://lore.kernel.org/linux-i2c/?q=ELAN2514)). It adds
the ELAN2514 to the kernel's list of devices forced to 100 kHz, so no ACPI table
is needed, and it also works with Secure Boot.

When your kernel includes it, `sudo ./verify.sh` says
`the kernel itself forces 100 kHz`. You can then remove this fix with
`sudo ./install.sh --remove`. Keep the watchdog if `journalctl -u
elan2514-pen-watchdog` still shows it releasing a stuck pen.

## NixOS

Untested. Add to `configuration.nix`, with this repository next to it:

```nix
boot.initrd.prepend = [
  "${pkgs.runCommand "elan2514-acpi-override" { nativeBuildInputs = [ pkgs.cpio ]; } ''
    mkdir -p kernel/firmware/acpi
    cp ${./elan2514-pen-fix/acpi/ssdt-elan2514-100khz.aml} kernel/firmware/acpi/
    find kernel | cpio -H newc -o > $out
  ''}"
];
```

## Files

| Path | What it is |
|---|---|
| `get.sh` | One-line installer: downloads this repository and runs `install.sh` |
| `install.sh` | Installer and uninstaller |
| `verify.sh` | Checks that the fix is active (`--rebind` prints the exact bus speed) |
| `acpi/` | The ACPI table: source (`.asl`) and compiled (`.aml`) |
| `watchdog/` | Pen watchdog service |
| `tools/touch-diag.py` | Shows whether the pen is stuck "in range" and records touch events |
| `tools/pen-measure.py` | Measures pen reports/s, gaps and jumps (the numbers above) |
| `tests/vm/` | Runs the installer in distro cloud images with QEMU |

To rebuild the table: `iasl -tc acpi/ssdt-elan2514-100khz.asl`.

## AI disclosure

This project is entirely AI-generated. The AI coding assistant Claude Code
(model Claude Opus 5.5, by Anthropic) diagnosed the problem, wrote the ACPI
table, the installer, the watchdog, the tools, the tests and this README, and
ran the VM tests. The repository owner did not write any of the code or text:
they prompted the assistant, ran the commands that needed root, and did the pen
and touch testing on their own laptop.

## License

GPL-2.0-only. See [LICENSE](LICENSE).
