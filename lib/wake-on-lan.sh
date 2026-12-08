#!/bin/bash
# "Wake-on-LAN" (wol) and "Wake-on-WLAN" (wowlan) menu items, opt-in sub-options of Steam Machine support: the Steam
# Machine wakes from sleep on a magic packet, over the cable or over Wi-Fi. Not from a power-off without lib/wake-from-poweroff.sh: tried on a Steam Machine
# with the BIOS's "S4/S5 WoL" and "S4 WoWiFi" on, a packet for the wired adapter did not start it. Linux doesn't keep either setting by
# itself (ethtool and `iw ... wowlan` are gone after a restart). Wired: NetworkManager sets it, as the default for every
# connection that doesn't set its own (ethernet.wake-on-lan), in a drop-in of ours; nothing of NetworkManager's own
# files is edited. Wireless: NetworkManager can't (with the iwd backend, the Steam Machine's, it ignores
# wifi.wake-on-wlan even set on the profile), so a NetworkManager dispatcher script enables it as soon as the Wi-Fi connects (enabled only
# right before the first suspend of a boot it was too late: that suspend didn't wake on a packet), and a systemd sleep hook enables it
# again right before every suspend. Off removes the drop-in, the script and the hook. Wake-on-WLAN only works with the SteamOS Wi-Fi firmware (lib/fremont-wifi.sh): with CachyOS's
# the machine wakes up again at once (#108).
# Sourced by steamify.sh; not meant to be run on its own.

WOL_CONF=/etc/NetworkManager/conf.d/90-steamify-wake-on-lan.conf
# systemd (262) only reads sleep hooks from /usr/lib/systemd/system-sleep: a new file of ours, nothing of a package.
WOWLAN_HOOK=/usr/lib/systemd/system-sleep/steamify-wowlan
# NetworkManager runs the scripts in dispatcher.d (root-owned, not writable by others) at every connection event.
WOWLAN_DISPATCHER=/etc/NetworkManager/dispatcher.d/90-steamify-wowlan
# Written by a development build of 2.14.0 to /etc, where systemd doesn't look.
WOWLAN_OLD_HOOK=/etc/systemd/system-sleep/steamify-wowlan
# Written by 2.14.0 while it was in development (NetworkManager ignores it with iwd): removed when found.
WOWLAN_OLD_CONF=/etc/NetworkManager/conf.d/90-steamify-wake-on-wlan.conf
# NetworkManager's flag value NM_SETTING_WIRED_WAKE_ON_LAN_MAGIC.
WOL_MAGIC=64

wake_nm_available() { command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager; }

wol_available() {
    detect_valve_fremont || return 1
    local d
    for d in /sys/class/net/en*; do
        [[ -e "$d/device" ]] && return 0
    done
    return 1
}
wowlan_available() { wifi_available; }

wake_conf_write() {
    # wake_conf_write <file> <section> <key> <value> <what>
    local file="$1" section="$2" key="$3" value="$4" what="$5"
    sudo mkdir -p "$(dirname "$file")"
    printf '%s\n' "# Written by Steamify: $what, as the default for connections that don't set it themselves." \
        "[$section]" "$key=$value" | sudo tee "$file" >/dev/null
}

wake_conf_apply() {
    # New defaults are read on reload; a wired connection that is up gets them re-applied without dropping it.
    sudo nmcli general reload conf >/dev/null 2>&1
    local dev
    nmcli -t -f DEVICE,TYPE device status 2>/dev/null | awk -F: -v t="$1" '$2 == t { print $1 }' | while read -r dev; do
        sudo nmcli device reapply "$dev" >/dev/null 2>&1 </dev/null
    done
}

wol_status() { [[ -f "$WOL_CONF" ]]; }
wol_enable() {
    wake_nm_available || { err "NetworkManager isn't running; Wake-on-LAN can't be set up."; return 1; }
    wake_conf_write "$WOL_CONF" connection-steamify-wake-on-lan ethernet.wake-on-lan "$WOL_MAGIC" "Wake-on-LAN (magic packet) on the cable" || return 1
    wake_conf_apply ethernet
    ok "Wake-on-LAN on: the Steam Machine wakes from sleep on a magic packet over the cable (not from power-off)."
}
wol_disable() {
    [[ -e "$WOL_CONF" ]] || return 0
    sudo rm -f "$WOL_CONF"
    wake_nm_available && wake_conf_apply ethernet
    ok "Wake-on-LAN off again (after the next restart or reconnect)."
}

wowlan_status() { [[ -x "$WOWLAN_HOOK" ]]; }
wowlan_enable() {
    # `iw` sets it: when a Wi-Fi connection comes up (the dispatcher script, so it's on before the first suspend of a boot), and
    # again right before each suspend (the sleep hook, a fallback: see patches/steamify-wowlan-sleep.sh and the dispatcher's header).
    if ! command -v iw >/dev/null 2>&1; then
        sudo pacman -S --needed --noconfirm iw || { err "Installing iw failed."; return 1; }
    fi
    # With CachyOS's Wi-Fi firmware the machine wakes up again at once when it sleeps with this on (#108): the firmware item is
    # ticked along with this one in the menu; this only warns when it wasn't applied.
    [[ "$(wifi_build)" == valve ]] || warn "The Wi-Fi firmware isn't SteamOS's: with it the Steam Machine may wake up again right after going to sleep."
    local tmp
    tmp="$(mktemp)"
    patch_file steamify-wowlan-sleep.sh > "$tmp"
    sudo install -D -m 755 "$tmp" "$WOWLAN_HOOK" || { rm -f "$tmp"; err "Installing the sleep hook failed."; return 1; }
    patch_file steamify-wowlan-dispatcher.sh > "$tmp"
    sudo install -D -m 755 "$tmp" "$WOWLAN_DISPATCHER" || { rm -f "$tmp"; err "Installing the NetworkManager dispatcher script failed."; return 1; }
    rm -f "$tmp"
    # On now, for the Wi-Fi that is already connected: no restart or reconnect needed.
    local ifc
    for ifc in /sys/class/net/*/wireless; do
        [[ -d "$ifc" ]] && sudo "$WOWLAN_DISPATCHER" "$(basename "$(dirname "$ifc")")" up
    done
    # What development builds wrote: a setting for NetworkManager, which does nothing here, and the hook in /etc, which systemd
    # doesn't run.
    sudo rm -f "$WOWLAN_OLD_HOOK"
    if [[ -e "$WOWLAN_OLD_CONF" ]]; then
        sudo rm -f "$WOWLAN_OLD_CONF"
        wake_nm_available && sudo nmcli general reload conf >/dev/null 2>&1
    fi
    ok "Wake-on-WLAN on: the Steam Machine wakes from sleep on a magic packet over Wi-Fi (not from power-off)."
}
wowlan_disable() {
    local phy
    sudo rm -f "$WOWLAN_HOOK" "$WOWLAN_DISPATCHER" "$WOWLAN_OLD_HOOK" "$WOWLAN_OLD_CONF"
    # It stays set until the next restart otherwise.
    command -v iw >/dev/null 2>&1 && for phy in /sys/class/ieee80211/*; do
        [[ -e "$phy" ]] && sudo iw phy "${phy##*/}" wowlan disable >/dev/null 2>&1
    done
    ok "Wake-on-WLAN off again."
}
