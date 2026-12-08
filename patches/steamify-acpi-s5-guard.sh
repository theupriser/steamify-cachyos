#!/bin/bash
# Steamify CachyOS: installed as @GUARD@ and run at every boot by steamify-acpi-s5-guard.service.
# The ACPI table that lets the Steam Machine wake from a full shutdown (lib/wake-from-poweroff.sh) is a copy of
# the firmware's own table, made for one BIOS. After a BIOS update it could hide the new BIOS's table, so when the
# BIOS version or date is not the one it was made for, the table is taken out again and the initramfs rebuilt.
# Turning the item on again makes a new one from the new BIOS.
state=@STATE@
[[ -r "$state/bios" ]] || exit 0
now="$(cat /sys/class/dmi/id/bios_version /sys/class/dmi/id/bios_date 2>/dev/null | tr '\n' ' ')"
[[ "$(cat "$state/bios")" == "$now" ]] && exit 0

echo "steamify-acpi-s5-guard: the BIOS changed ($(cat "$state/bios") -> $now): removing the wake-from-power-off table."
rm -f @AML@ @CONF@
rm -rf "$state"
if [[ -f /etc/default/limine ]] && command -v limine-mkinitcpio >/dev/null 2>&1; then limine-mkinitcpio; else /usr/bin/mkinitcpio -P; fi ||
    echo "steamify-acpi-s5-guard: rebuilding the initramfs failed; run limine-mkinitcpio (Limine) or mkinitcpio -P." >&2
systemctl disable steamify-acpi-s5-guard.service >/dev/null 2>&1
rm -f /etc/systemd/system/steamify-acpi-s5-guard.service @GUARD@
systemctl daemon-reload
exit 0
