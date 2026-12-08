#!/bin/bash
# "Wake-on-LAN from power-off" (wolpoweroff) menu item, an opt-in sub-option of Steam Machine support, on top of
# Wake-on-LAN (lib/wake-on-lan.sh): with the BIOS's "S4/S5 WoL" on and Wake-on-LAN armed, the Steam Machine still did not start
# from a full shutdown. The firmware's SSDT (AMD GpMsSsdt) declares the wake states of GPP5, the PCIe root port of the Realtek
# NIC, only up to S4 (/proc/acpi/wakeup: "GPP5 S4"), so Linux never arms the port for S5. Found by @stefanopepe in
# ValveSoftware/SteamOS#2735; a table that says S5 starts it (tested on a Steam Machine, BIOS F7F0108).
# This makes that table from the firmware's own (patches/steamify-acpi-s5.py: the AML is walked, nothing is a fixed offset) and
# hands it to the kernel as an early ACPI table override, through mkinitcpio's acpi_override hook: the table is part of the
# initramfs, so it works with every boot loader (Limine, GRUB, systemd-boot, a UKI), and nothing of the boot loader is edited.
# The firmware is never touched: off removes the table and the hook setting and rebuilds the initramfs. The kernel only
# applies a table whose OEM revision is higher than the firmware's (tested), which the patch raises by one.
# The firmware's original table, and the BIOS version it came from, are kept in ACPI_S5_STATE: the table in /sys shows the
# patched one once the override is running. A BIOS update could leave a table that no longer fits, so a boot-time guard
# (patches/steamify-acpi-s5-guard.sh) removes the override when the BIOS is not the one it was made for.
# Sourced by steamify.sh; not meant to be run on its own.

ACPI_S5_TABLE=/sys/firmware/acpi/tables/SSDT16
ACPI_S5_AML=/etc/initcpio/acpi_override/steamify-ssdt16-s5.aml
# mkinitcpio reads /etc/mkinitcpio.conf.d/*.conf after mkinitcpio.conf: the hook is added without touching the PC's own file.
ACPI_S5_CONF=/etc/mkinitcpio.conf.d/90-steamify-acpi-override.conf
ACPI_S5_STATE=/var/lib/steamify/acpi-s5
ACPI_S5_GUARD=/usr/local/libexec/steamify-acpi-s5-guard
ACPI_S5_UNIT=steamify-acpi-s5-guard.service

wolpoweroff_bios() { cat /sys/class/dmi/id/bios_version /sys/class/dmi/id/bios_date 2>/dev/null | tr '\n' ' '; }

# Limine (with its hash check) needs limine-mkinitcpio, which builds the initramfs and updates the boot entries; plain
# mkinitcpio leaves them stale. Everywhere else the initramfs keeps its name, so mkinitcpio alone is enough.
wolpoweroff_rebuild() {
    if [[ -f /etc/default/limine ]] && command -v limine-mkinitcpio >/dev/null 2>&1; then sudo limine-mkinitcpio
    else sudo /usr/bin/mkinitcpio -P; fi
}

wolpoweroff_status() { [[ -f "$ACPI_S5_AML" && -f "$ACPI_S5_CONF" ]]; }

wolpoweroff_available() {
    wol_available || return 1
    command -v mkinitcpio >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 || return 1
    # The port the patch is for; a firmware that already declares S5 there needs nothing.
    awk '$1 == "GPP5" { found = 1 } END { exit !found }' /proc/acpi/wakeup 2>/dev/null || return 1
    wolpoweroff_status && return 0
    ! awk '$1 == "GPP5" && $2 == "S5" { found = 1 } END { exit !found }' /proc/acpi/wakeup
}

wolpoweroff_enable() {
    local work src rc
    work="$(mktemp -d)" || return 1
    # The original table, as the firmware has it: the stored copy while our own table is running (/sys shows that one then).
    src="$ACPI_S5_TABLE"
    if sudo test -f "$ACPI_S5_STATE/SSDT16.original.aml" && [[ "$(sudo cat "$ACPI_S5_STATE/bios" 2>/dev/null)" == "$(wolpoweroff_bios)" ]]; then
        src="$ACPI_S5_STATE/SSDT16.original.aml"
    fi
    # shellcheck disable=SC2024  # the file is ours; only the read needs root
    sudo cat "$src" > "$work/original.aml" 2>/dev/null || { err "Reading the firmware's ACPI table failed."; rm -rf "$work"; return 1; }
    patch_file steamify-acpi-s5.py > "$work/steamify-acpi-s5.py"
    python3 -I "$work/steamify-acpi-s5.py" "$work/original.aml" "$work/patched.aml"
    rc=$?
    case "$rc" in
        0) ;;
        10)
            rm -rf "$work"
            wolpoweroff_status && return 0
            ok "The firmware already declares wake from power-off for the network card: nothing to patch."
            return 0 ;;
        11)
            err "This BIOS's ACPI table isn't one this knows how to patch (no GPP5 wake declaration it recognises). Nothing was changed."
            rm -rf "$work"; return 1 ;;
        *)
            err "The firmware's ACPI table couldn't be read as a table. Nothing was changed."
            rm -rf "$work"; return 1 ;;
    esac

    info "Adding the patched ACPI table to the initramfs..."
    sudo install -Dm644 "$work/patched.aml" "$ACPI_S5_AML" &&
        sudo install -Dm644 "$work/original.aml" "$ACPI_S5_STATE/SSDT16.original.aml" &&
        wolpoweroff_bios | sudo tee "$ACPI_S5_STATE/bios" >/dev/null &&
        printf '%s\n' "# Written by Steamify: the ACPI table that lets the Steam Machine wake from power-off (lib/wake-from-poweroff.sh)." \
            "HOOKS+=(acpi_override)" | sudo tee "$ACPI_S5_CONF" >/dev/null || { err "Writing the table failed."; rm -rf "$work"; return 1; }
    patch_file steamify-acpi-s5-guard.sh | fill GUARD="$ACPI_S5_GUARD" STATE="$ACPI_S5_STATE" AML="$ACPI_S5_AML" CONF="$ACPI_S5_CONF" |
        sudo install -Dm755 /dev/stdin "$ACPI_S5_GUARD"
    service_file "$ACPI_S5_UNIT" GUARD="$ACPI_S5_GUARD" | sudo tee "/etc/systemd/system/$ACPI_S5_UNIT" >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable "$ACPI_S5_UNIT" >/dev/null 2>&1
    rm -rf "$work"

    info "Rebuilding the initramfs..."
    wolpoweroff_rebuild || { err "Rebuilding the initramfs failed; removing the table again."; wolpoweroff_disable; return 1; }
    wolpoweroff_verify || warn "Couldn't confirm the table is in the initramfs; check with: lsinitcpio --early /boot/<your initramfs> | grep acpi"
    ok "Wake-on-LAN from power-off is set up: restart once so the kernel reads the table (the BIOS's \"S4/S5 WoL\" must be on)."
}

wolpoweroff_verify() {
    # The table is in the early (uncompressed) part of an initramfs that was just built.
    local img found=1
    command -v lsinitcpio >/dev/null 2>&1 || return 1
    while IFS= read -r img; do
        sudo lsinitcpio --early "$img" 2>/dev/null | grep -q 'kernel/firmware/acpi/steamify-ssdt16-s5.aml' && found=0
    done < <(sudo find /boot /efi -maxdepth 4 -name 'initramfs*' -type f -mmin -10 2>/dev/null)
    return "$found"
}

wolpoweroff_disable() {
    if [[ -f "$ACPI_S5_AML" || -f "$ACPI_S5_CONF" || -f "/etc/systemd/system/$ACPI_S5_UNIT" ]]; then
        sudo systemctl disable "$ACPI_S5_UNIT" >/dev/null 2>&1
        sudo rm -f "$ACPI_S5_AML" "$ACPI_S5_CONF" "/etc/systemd/system/$ACPI_S5_UNIT" "$ACPI_S5_GUARD"
        sudo rm -rf "$ACPI_S5_STATE"
        sudo rmdir /etc/initcpio/acpi_override /etc/initcpio 2>/dev/null
        sudo systemctl daemon-reload
        command -v mkinitcpio >/dev/null 2>&1 && { wolpoweroff_rebuild || warn "Rebuilding the initramfs failed; run: sudo limine-mkinitcpio (Limine) or sudo mkinitcpio -P"; }
    fi
    ok "Wake-on-LAN from power-off off again (after the next restart)."
}
