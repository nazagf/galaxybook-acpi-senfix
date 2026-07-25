# ACPI SEN/SNS Fix — Samsung Galaxy Book 750XFG

Workaround for a Samsung firmware bug that floods the kernel log with ACPI errors
and breaks thermal notifications from the Embedded Controller.

*Versión en español: [README.es.md](README.es.md)*

## The problem

```
ACPI BIOS Error (bug): Could not resolve symbol [\_SB.PC00.LPCB.H_EC._QF1.SEN1], AE_NOT_FOUND
ACPI Error: Aborting method \_SB.PC00.LPCB.H_EC._QF1 due to previous error (AE_NOT_FOUND)
```

Roughly 60 times a day. Affected machine:

| | |
|---|---|
| Model | SAMSUNG 750XFG |
| BIOS | `P10CFL.031.250901.HQ` (2025-09-01) |
| Kernel | 7.1.3-arch2-2 (also verified on 7.1.4-arch1-1) |

## Root cause

The Embedded Controller's `_QF1` method — the handler for EC query 0xF1 — does this:

```asl
Method (_QF1, 0, NotSerialized)
{
    Notify (SEN1, 0x90)    // <-- SEN1 does not exist
    Stall (0x0A)
    Notify (SEN2, 0x90)
    Stall (0x0A)
    Notify (SEN3, 0x90)
    Stall (0x0A)
}
```

But the devices that actually exist in that same scope are named **SNS**, not **SEN**:

```
\_SB.PC00.LPCB.H_EC.SNS1    INTC1046:00    thermal_zone0
\_SB.PC00.LPCB.H_EC.SNS2    INTC1046:01    thermal_zone1
\_SB.PC00.LPCB.H_EC.SNS3    INTC1046:02    thermal_zone3
```

**This is a typo in Samsung's firmware.** The sensors exist and work fine; the
firmware just calls them by the wrong name. `0x90` is `INT3403_THERMAL_EVENT`,
DPTF's temperature-change notification.

## Actual impact

All three zones have `policy = user_space` and `polling_delay = 0`, which means they
**rely on notifications exclusively**. There is a real consumer (`thermald --adaptive`
is running), so every thermal event from the EC gets dropped and the 90 °C passive
trip point never fires by event.

The nuance: thermald does its own polling over sysfs, so what's lost is
responsiveness, not visibility. Critical protection — hardware PROCHOT, EC-driven fan
control — is independent of the OS. There is no thermal risk here.

Unrelated note: `SNS3` reports 0.05 °C, so it's either unpopulated or dead. That one
is on Samsung, and this workaround doesn't address it.

## Why the other approaches don't work

| Approach | Status |
|---|---|
| Update the BIOS | No update exists. `fwupdmgr` reports nothing; Samsung doesn't publish to LVFS. |
| Flash from a KVM guest | Impossible. The guest can't see the real SPI chip or the host's DMI. |
| DSDT override via initrd | Blocked: `acpi_table_upgrade` is disabled while Secure Boot is on. |
| Mask the EC's GPE | Would break the battery, function keys and lid events. |
| **SSDT via acpi_configfs** | **Viable** — see below. |

## The fix

Arch doesn't enable kernel lockdown under Secure Boot
(`/sys/kernel/security/lockdown` reads `[none]`), so `acpi_configfs` can still load
ACPI tables at runtime even though the initrd override path is closed.

`senfix.asl` creates three aliases — `SEN1→SNS1`, `SEN2→SNS2`, `SEN3→SNS3`. Because
ACPI resolves names at runtime — which is precisely why the error repeats instead of
appearing once at boot — every subsequent `Notify` finds the correct device.

## Risk

The table is loaded **into RAM**. It never touches firmware, initramfs, the
bootloader or the disk. A reboot reverts everything, always. There is no way to end
up permanently worse off.

The SSDT declares no `Method`, no `OperationRegion`, no handlers and no new devices —
only three `Alias` entries pointing at objects that already exist. It is about as
inert as anything you can inject into an ACPI namespace. On top of that,
`acpi_load_table()` validates checksum, signature, length and AML parsing before
installing anything: the default failure mode is a clean rejection, not a crash.

An oops is possible but very unlikely. The realistic worst case is "it didn't work".

## Usage

```bash
sync                  # flush everything first
./apply.sh            # loads the table (will ask for sudo)
./verify.sh           # current state + error count
```

Wait about 30 minutes, then run `./verify.sh` again. If the `SEN1` error count is 0,
it worked.

To revert: `sudo reboot`. Don't trust `rmdir` on configfs — it does not reliably
unload the table from the namespace.

### Persistence

Only after you've confirmed it works **and** rebooted at least once without trouble:

```bash
sudo install -Dm644 senfix.aml /etc/acpi/senfix.aml   # the unit reads from here
sudo cp acpi-senfix.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now acpi-senfix.service
```

The `.aml` has to live in `/etc/acpi/`, no exceptions: the unit carries a
`ConditionPathExists` on that path, and if the file is missing it **doesn't fail —
it's skipped silently**. Confirm with `systemctl status acpi-senfix` that it reads
`active (exited)` and not `condition failed`.

## Result

Confirmed on 2026-07-24, kernel 7.1.4-arch1-1, first boot with the systemd unit
enabled.

The table loads on its own at boot:

```
[ 8.997653] ACPI: Host-directed Dynamic ACPI Table Load:
[ 8.997676] ACPI: SSDT ... 000103 (v02 NAZA SENFIX 00000001 INTL 20251212)
```

`SEN1` error count per boot:

| Boot | Duration | Errors | Fix |
|---|---|---|---|
| −2 | 5617 min | 180 | no |
| −1 | 4 min | 4 | no |
| 0 | 57 min | **0** | **yes** |

Boot −1 is the useful control: without the fix, errors landed at 40 s, 55 s, 97 s and
178 s. With the fix, zero across 57 minutes. Projecting that rate forward would
predict roughly 57 errors; even at boot −2's far more conservative rate
(0.032/min) it would be about 2.

Because ACPI resolves names at runtime, the absence of errors **is** the proof that
the aliases are live in the namespace: if `SEN1` still didn't exist, every `_QF1`
would keep aborting. Dumping the namespace isn't necessary — and wouldn't be possible
anyway, since Arch doesn't build `CONFIG_ACPI_DEBUGGER`.

### Exposure window

The EC initializes at 4.26 s and the SSDT loads at 8.99 s, leaving a ~4.7 s gap in
which a `_QF1` would still fail. In practice it doesn't matter: the earliest error
recorded on any boot was at 40 s. Pulling the unit forward to `sysinit.target` isn't
worth the trouble.

### What could break this later

None of it is urgent, but if the unit ever turns up `failed`, it's one of these three:

- **A BIOS update that fixes the typo.** If Samsung ever ships one, `SEN1` will exist
  for real and the `Alias` will collide (`AE_ALREADY_EXISTS`). The load gets rejected
  and the unit goes to `failed`. At that point the workaround is obsolete anyway:
  `systemctl disable --now acpi-senfix`.
- **Arch enabling kernel lockdown.** `acpi_configfs` would lose the ability to load
  tables. Check `/sys/kernel/security/lockdown`.
- **`/etc/acpi/senfix.aml` getting deleted.** This one doesn't fail — it's skipped
  silently, which is exactly why `verify.sh` checks for it explicitly.

Kernel updates are **not** a risk: the SSDT is AML, not a module. Nothing gets
recompiled or signed, and `acpi_configfs` is a stable interface.

## Remaining ACPI errors, unrelated to this bug

The log still shows the following after the fix. These are separate bugs, all of them
at boot, none recurring at runtime. Documented here so nobody investigates them twice:

| Message | What it is |
|---|---|
| `\_SB.UBTC.RUCC` AE_NOT_FOUND | `_PLD`/`_UPC` for the USB-C ports. Cosmetic. |
| `\_TZ.ETMD` AE_NOT_FOUND in `\_SB.IETM._OSC` | DPTF/INT3400. Once per boot. |
| `SAM0429:00: failed to execute CSFI (0xff)` | See below. |

Both `CSFI` errors come from the `samsung_galaxybook` driver probing for features
this model doesn't have: keyboard backlight and USB charging. The firmware answers
"I don't have that" and the driver skips them correctly. The noise exists only
because `galaxybook_acpi_method()` uses `dev_err` for what is really a capability
probe.

Not to be confused with the `Samsung Galaxy Book Camera Lens Cover` input device —
that one **works**. It's `block_recording` (the software kill switch for camera and
microphone), which the driver reports by reusing the `SW_CAMERA_LENS_COVER` event. It
has nothing to do with a physical shutter.

## Files

| File | What it is |
|---|---|
| `senfix.asl` | SSDT source (3 aliases + comments) |
| `senfix.aml` | Compiled with `iasl` — 259 bytes |
| `apply.sh` | Loads the table step by step, with checks |
| `verify.sh` | Thermal state and error count |
| `acpi-senfix.service` | systemd unit for persistence |
| `baseline.txt` | Thermal state **before** the change. Leave it alone: it's the "before" record. |
| `post-fix-state.txt` | State **after**, with the fix active and persistent. |

Recompile after editing the `.asl`: `iasl senfix.asl`

## References

- The typo sits in the DSDT, around offset 112116 of the disassembly (`iasl -d`)
- `int3403_thermal.c`: `#define INT3403_THERMAL_EVENT 0x90`
- The `samsung_galaxybook` driver is unrelated to this bug

## License

MIT — see [LICENSE](LICENSE).

Independent project, not affiliated with or endorsed by Samsung Electronics.
"Samsung" and "Galaxy Book" are used solely to identify the affected hardware. The
`_QF1` excerpt is quoted for documentation and interoperability purposes.
