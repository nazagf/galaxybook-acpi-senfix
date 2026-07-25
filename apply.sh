#!/usr/bin/env bash
#
# Loads senfix.aml into the ACPI namespace via acpi_configfs.
# The table lives in RAM: a reboot reverts everything.
#
set -euo pipefail

AML="$(dirname "$(readlink -f "$0")")/senfix.aml"
CFG=/sys/kernel/config
TBL=$CFG/acpi/table/senfix

die() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$AML" ] || die "cannot find senfix.aml"

echo "==> Checking lockdown"
LD=$(cat /sys/kernel/security/lockdown 2>/dev/null || echo "")
case "$LD" in
    *'[none]'*) echo "    lockdown inactive, OK" ;;
    "")         echo "    not exposed, assuming inactive" ;;
    *)          die "kernel lockdown is active ($LD) - the load will be rejected" ;;
esac

echo "==> Mounting configfs"
mountpoint -q $CFG || sudo mount -t configfs none $CFG
echo "    OK"

echo "==> Loading acpi_configfs module"
sudo modprobe acpi_configfs
[ -d $CFG/acpi/table ] || die "$CFG/acpi/table missing after loading the module"
echo "    OK"

if [ -d "$TBL" ]; then
    echo "==> Table already loaded, nothing to do"
    exit 0
fi

echo "==> Syncing disks before touching the ACPI namespace"
sync

echo "==> Loading the table"
sudo mkdir -p "$TBL"
sudo cp "$AML" "$TBL/aml"

echo "==> Installed:"
echo "    signature:    $(cat $TBL/signature)"
echo "    oem_table_id: $(cat $TBL/oem_table_id)"
echo "    length:       $(cat $TBL/length) bytes"

echo
echo "Done. Wait ~30 min and run ./verify.sh"
echo "If the SEN1 error count stays at 0, it worked."
echo "To revert: sudo reboot"
