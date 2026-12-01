/*
 * HP OmniBook X Flip 16 (ELAN2514 touchscreen on \_SB.PC00.I2C4.TPL1):
 * force the touchscreen I2C bus to 100 kHz.
 *
 * The DSDT's TPL1._INI picks the I2C speed from the BIOS NVS byte TPLS
 * (0 = 100 kHz, 1 = 400 kHz, 2 = 1 MHz) when TPLT == 7 (ELAN2514). The BIOS
 * sets 400 kHz, at which Linux gets corrupted pen reports. This table only
 * changes that NVS byte (in RAM, re-initialised by the firmware every boot, so
 * Windows is unaffected). Its module-level code runs when the table is loaded
 * from the initrd, i.e. after all firmware tables are loaded and before any
 * device _INI method runs, so TPL1._INI then selects 100 kHz.
 *
 * It contains no copy of HP's tables, so it stays valid across BIOS updates;
 * if HP renames these fields the table simply fails to load (harmless).
 */
DefinitionBlock ("", "SSDT", 2, "HACK", "ELAN100K", 0x00000001)
{
    External (\TPLS, FieldUnitObj)
    External (\TPLT, FieldUnitObj)

    If ((\TPLT == 0x07))
    {
        \TPLS = Zero
    }
}
