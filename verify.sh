#!/usr/bin/env bash
#
# Thermal state and ACPI error count. Compare against baseline.txt.
#
WINDOW="${1:-30 min ago}"
TBL=/sys/kernel/config/acpi/table/senfix

echo "=== $(date) ==="
echo

echo "--- SSDT senfix ---"
if [ -d "$TBL" ]; then
    echo "LOADED  ($(cat $TBL/oem_table_id 2>/dev/null), $(cat $TBL/length 2>/dev/null) bytes)"
else
    echo "not loaded"
fi
echo

echo "--- persistence (systemd unit) ---"
if ! systemctl cat acpi-senfix.service >/dev/null 2>&1; then
    echo "unit not installed  -> the fix will NOT survive a reboot"
else
    printf 'enabled: %s   state: %s\n' \
        "$(systemctl is-enabled acpi-senfix.service 2>&1)" \
        "$(systemctl is-active  acpi-senfix.service 2>&1)"
    # The unit has a ConditionPathExists on /etc/acpi/senfix.aml: if the file
    # is missing it does not fail, it is skipped silently. That is the failure
    # mode worth catching.
    [ -f /etc/acpi/senfix.aml ] \
        || echo "  WARNING: /etc/acpi/senfix.aml missing -> the unit is skipped silently"
    systemctl show acpi-senfix.service -p ConditionResult 2>/dev/null \
        | grep -q 'no$' && echo "  WARNING: condition failed, the unit did not run"
fi
echo

echo "--- SEN1 errors since '$WINDOW' ---"
N=$(journalctl -k --since "$WINDOW" 2>/dev/null | grep -c SEN1)
UP=$(cut -d. -f1 /proc/uptime)
echo "$N  (uptime: $((UP/60)) min)"
if [ "$N" -eq 0 ]; then
    echo "  -> no errors in the window"
    # Without the fix the observed rate was ~1/min in the first minutes after
    # boot. Under 10 min of window cannot tell "it works" from "hasn't happened yet".
    [ "$UP" -lt 600 ] && echo "  NOTE: short window, not conclusive yet"
else
    echo "  -> still showing up"
fi
echo

echo "--- thermal zones ---"
for z in /sys/class/thermal/thermal_zone*; do
    printf '%-16s %-18s %s\n' "$(basename "$z")" \
        "$(cat "$z/type" 2>/dev/null)" "$(cat "$z/temp" 2>/dev/null)"
done
echo

echo "--- CPU frequency (first 4 cores) ---"
grep MHz /proc/cpuinfo | head -4
echo

echo "--- thermald ---"
systemctl is-active thermald 2>/dev/null || echo "not active"
