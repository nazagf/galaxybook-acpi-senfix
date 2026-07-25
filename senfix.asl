/*
 * Workaround for a Samsung 750XFG firmware bug (BIOS P10CFL.031.250901.HQ)
 *
 * The _SB.PC00.LPCB.H_EC._QF1 method calls Notify(SEN1/SEN2/SEN3, 0x90),
 * but the real devices are named SNS1/SNS2/SNS3. Firmware typo.
 * Result: AE_NOT_FOUND every time the EC fires query event 0xF1.
 *
 * This SSDT creates aliases SEN1->SNS1, SEN2->SNS2, SEN3->SNS3 so that
 * runtime name resolution finds the correct devices.
 */
DefinitionBlock ("", "SSDT", 2, "NAZA", "SENFIX", 0x00000001)
{
    External (_SB_.PC00.LPCB.H_EC.SNS1, DeviceObj)
    External (_SB_.PC00.LPCB.H_EC.SNS2, DeviceObj)
    External (_SB_.PC00.LPCB.H_EC.SNS3, DeviceObj)

    Alias (\_SB.PC00.LPCB.H_EC.SNS1, \_SB.PC00.LPCB.H_EC.SEN1)
    Alias (\_SB.PC00.LPCB.H_EC.SNS2, \_SB.PC00.LPCB.H_EC.SEN2)
    Alias (\_SB.PC00.LPCB.H_EC.SNS3, \_SB.PC00.LPCB.H_EC.SEN3)
}
