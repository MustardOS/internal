#!/bin/sh

[ -n "${MUOS_WPA_LOADED-}" ] && return 0
MUOS_WPA_LOADED=1

# Prints one wpa_supplicant network block. The SSID is written as hex so any name works, and a
# passphrase is turned into its PSK through stdin so it never appears in the process list.
WPA_NETWORK() {
	WPA_SSID=$(printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n')
	[ -n "$WPA_SSID" ] && [ "${#WPA_SSID}" -le 64 ] || return 1

	case "$2" in
		"") WPA_KEY="key_mgmt=NONE" ;;
		*"
"*) return 1 ;;
		*)
			case "$2" in
				*[!0-9A-Fa-f]*) WPA_PSK= ;;
				*) WPA_PSK=$2 ;;
			esac
			[ "${#WPA_PSK}" -eq 64 ] ||
				WPA_PSK=$(printf '%s\n' "$2" | wpa_passphrase "$1" | sed -n 's/^[[:space:]]*psk=\([0-9A-Fa-f]\{64\}\)$/\1/p')
			[ -n "$WPA_PSK" ] || return 1

			WPA_METHODS="WPA-PSK"
			WPA_PMF=0
			READ_VAR CONFIG_SETTINGS_NETWORK_PMF "config" "settings/network/pmf"
			if [ "$CONFIG_SETTINGS_NETWORK_PMF" = 1 ]; then
				WPA_METHODS="WPA-PSK WPA-PSK-SHA256"
				WPA_PMF=1
			fi

			WPA_KEY="key_mgmt=$WPA_METHODS
	ieee80211w=$WPA_PMF
	psk=$WPA_PSK"
			;;
	esac

	printf 'network={\n\tssid=%s\n\tscan_ssid=1\n\t%s\n\tpriority=%s\n}\n' "$WPA_SSID" "$WPA_KEY" "$3"
}

DECODE_SSID() {
	awk '
		BEGIN { hex = "0123456789abcdef" }
		{
			out = ""
			s = $0
			while (s != "") {
				c = substr(s, 1, 1)
				if (c == "\\" && substr(s, 2, 1) == "x" && length(s) >= 4) {
					out = out sprintf("%c", (index(hex, tolower(substr(s, 3, 1))) - 1) * 16 + index(hex, tolower(substr(s, 4, 1))) - 1)
					s = substr(s, 5)
				} else if (c == "\\" && length(s) >= 2) {
					out = out substr(s, 2, 1)
					s = substr(s, 3)
				} else {
					out = out c
					s = substr(s, 2)
				}
			}
			print out
		}'
}

IW_SSIDS() {
	sed -n 's/^[[:space:]]*SSID: //p' | DECODE_SSID
}

PROFILE_VALUE() {
	sed -n -e 's/\r$//' -e "s/^$2=//p" -e "s/^$2[ ]\{1,\}=[ ]*//p" "$1" | head -n 1
}

WIFI_POWER_SAVE() {
	READ_VAR WPS_IFACE "device" "network/iface"
	[ -n "$WPS_IFACE" ] && [ -d "/sys/class/net/$WPS_IFACE" ] || return 0
	[ -L "/sys/class/net/$WPS_IFACE/phy80211" ] || [ -d "/sys/class/net/$WPS_IFACE/wireless" ] || return 0

	if [ -L "/sys/class/net/$WPS_IFACE/phy80211" ] && command -v iw >/dev/null 2>&1; then
		iw dev "$WPS_IFACE" set power_save "$1" 2>/dev/null
	else
		iwconfig "$WPS_IFACE" power "$1" 2>/dev/null
	fi
}

WIFI_POWER_SAVE_SYNC() {
	if [ -e "$IS_IDLE" ]; then
		WIFI_POWER_SAVE on
	else
		WIFI_POWER_SAVE off
	fi
}
