#!/bin/sh

[ -n "$MUOS_STORAGE_LOADED" ] || . /opt/muos/script/var/storage.sh
. /opt/muos/script/var/wpa.sh

READ_VAR ADDR "config" "network/address"
READ_VAR SUBN "config" "network/subnet"
READ_VAR SSID "config" "network/ssid"
READ_VAR PASS "config" "network/pass"
READ_VAR GATE "config" "network/gateway"
READ_VAR TYPE "config" "network/type"
READ_VAR DNSA "config" "network/dns"

case "$1" in
	start | restart | connect) DEL_VAR "config" "network/address" ;;
esac

READ_VAR FACTORY_RESET "config" "boot/factory_reset"

HAS_NETWORK=$(BOARD_HAS network && echo 1 || echo 0)
READ_VAR NET_MODULE "device" "network/module"
case "$NET_MODULE" in
	/*) ;;
	*.ko) NET_MODULE="/lib/modules/$(uname -r)/$NET_MODULE" ;;
esac
READ_VAR NET_IFACE "device" "network/iface"
READ_VAR NET_NAME "device" "network/name"

READ_VAR NET_COMPAT "config" "settings/network/compat"
READ_VAR MAX_WAIT "config" "settings/network/wait_timer"
READ_VAR RETRIES "config" "settings/network/con_retry"
READ_VAR MOD_RETRY "config" "settings/network/mod_retry"
RETRY_DELAY="${RETRY_DELAY:-2}"

READ_VAR CONNECT_ON_BOOT "config" "settings/network/boot"
READ_VAR NET_DRIVER_TYPE "device" "network/type"
WPA_SUPPLICANT="/usr/sbin/wpa_supplicant"

CUS_HOST="MUOS/info/hostname"
SD1_HOST="$(GET_VAR "device" "storage/rom/mount")/$CUS_HOST"
SD2_HOST="$(GET_VAR "device" "storage/sdcard/mount")/$CUS_HOST"

SCN_PATH="/sys/class/net"
RESOLV_CONF="/etc/resolv.conf"
DHCP_CONF_SRC="${MUOS_SHARE_DIR}/conf/dhcpcd.conf"
DHCP_CONF_RUN="$MUOS_RUN_DIR/dhcpcd.conf"
LAST_FREQ_FILE="$MUOS_CONF_SYSTEM/network_freq"
NET_CONNECTING="$MUOS_RUN_DIR/network_connecting"
DHCPCD_LOG="$MUOS_RUN_DIR/dhcpcd.log"

# Per profile network states!
NET_STATUS_DIR="$MUOS_RUN_DIR/network"
CURRENT_PROFILE=""

[ -n "$NET_IFACE" ] || NET_IFACE=$(GET_VAR "device" "network/iface_active")
[ -n "$NET_IFACE" ] || NET_IFACE="wlan0"

READ_VAR IFCE "device" "network/iface_active"
[ -n "$IFCE" ] || IFCE="$NET_IFACE"

RC_OK=0
RC_FAIL=1
RC_INVALID_PASSWORD=2
RC_AP_NOT_FOUND=3
RC_AUTH_TIMEOUT=4
RC_DHCP_FAILED=5
RC_LINK_TIMEOUT=6
RC_WPA_START_FAILED=7
RC_ACTIVE_PROFILE=8

# Just in case some weird shit happens and the DNS is being
# cleared for whatever reason: https://dns.kitchen/jingle
if [ -z "$DNSA" ]; then
	DNSA="1.1.1.1"
	SET_VAR "config" "network/dns" "$DNSA"
fi

READ_VAR SYS_DNS "config" "settings/network/system_dns"
DNSA2=""
case "$SYS_DNS" in
	1) DNSA="1.1.1.1"; DNSA2="1.0.0.1" ;;
	2) DNSA="8.8.8.8"; DNSA2="8.8.4.4" ;;
	3) DNSA="9.9.9.9"; DNSA2="149.112.112.112" ;;
	*) SYS_DNS=0 ;;
esac

WRITE_RESOLV() {
	[ -n "$DNSA" ] || return 0
	[ -f "$RESOLV_CONF" ] && cp "$RESOLV_CONF" "$RESOLV_CONF.bak"
	{
		printf "nameserver %s\n" "$DNSA"
		[ -n "$DNSA2" ] && printf "nameserver %s\n" "$DNSA2"
		printf "options single-request-reopen timeout:2 attempts:2\n"
	} >"$RESOLV_CONF"
}

NET_STATUS() {
	[ -n "$CURRENT_PROFILE" ] || return 0
	mkdir -p "$NET_STATUS_DIR" 2>/dev/null
	printf "%s" "$1" >"$NET_STATUS_DIR/$CURRENT_PROFILE.status"
}

NET_STATUS_CLEAR() {
	[ -n "$CURRENT_PROFILE" ] && rm -f "$NET_STATUS_DIR/$CURRENT_PROFILE.status"
}

SET_ACTIVE() {
	SET_VAR "config" "network/active" "$1"
}

CLEAR_ACTIVE() {
	SET_VAR "config" "network/active" ""
}

CURRENT_IP() {
	ip -4 -o addr show dev "$IFCE" 2>/dev/null | awk '{split($4, a, "/"); print a[1]; exit}'
}

LIVE_NETWORK_CONNECTED() {
	LIVE_IP=$(CURRENT_IP)
	[ -n "$LIVE_IP" ] && return 0

	LIVE_WPA_STATE=$(WPA_STATUS_VALUE "wpa_state")
	[ "$LIVE_WPA_STATE" = "COMPLETED" ] && return 0

	return 1
}

BLOCK_PROFILE_SWITCH() {
	BLOCK_TARGET="$1"
	READ_VAR BLOCK_ACTIVE "config" "network/active"

	[ -n "$BLOCK_ACTIVE" ] || return 1
	[ "$BLOCK_ACTIVE" != "$BLOCK_TARGET" ] || return 1

	LIVE_NETWORK_CONNECTED || return 1

	LOG_WARN "$0" 0 "NETWORK" "Refusing network switch from '$BLOCK_ACTIVE' to '$BLOCK_TARGET'; disconnect first"

	return 0
}

FAIL_WITH() {
	NET_STATUS "$1"
	return "${2:-$RC_FAIL}"
}

MODULE_LOADED() {
	[ -n "$1" ] || return 1
	grep -q "^$1 " /proc/modules
}

NETWORK_DAEMONS_RUNNING() {
	ps | awk '
		/[d]hcpcd/ || /[u]dhcpc/ || /[w]pa_supplicant/ {
			FOUND = 1
			exit
		}

		END {
			exit FOUND ? 0 : 1
		}
	'
}

FORCE_SDIO_AWAKE() {
	for P in /sys/bus/sdio/devices/*/power/control; do
		[ -f "$P" ] || continue
		echo on >"$P"
	done
}

WAIT_FOR_SDIO() {
	I=0

	while [ "$I" -lt "${MAX_WAIT:-5}" ]; do
		[ -d "/sys/bus/mmc/devices/mmc2:0001" ] && return 0
		I=$((I + 1))
		sleep 1
	done

	return 1
}

RESCAN_SDIO() {
	RF_CTRL="/sys/devices/virtual/misc/sunxi-wlan/rf-ctrl"
	SDIO_CARD="/sys/bus/mmc/devices/mmc2:0001"

	# Only the H700 boards with the RTL8821CS
	READ_VAR BOARD_NAME "device" "board/name"
	case "$BOARD_NAME" in
		rg34xx-h | rg34xx-sp | rg35xx-h | rg35xx-plus | rg35xx-pro | rg35xx-sp | rg40xx-h | rg40xx-v | rgcubexx-h | rgsp) ;;
		*) return 1 ;;
	esac

	READ_VAR DEVICE_NETWORK_KEEP_MODULE "device" "network/keep_module"
	[ "$DEVICE_NETWORK_KEEP_MODULE" = 1 ] || return 1
	[ -w "$RF_CTRL/power_state" ] && [ -w "$RF_CTRL/scan_device" ] || return 1
	MODULE_LOADED "$NET_NAME" && [ ! -d "$SDIO_CARD" ] || return 1

	# The module is never removed on these boards, so a reload will not probe the chip
	# again if it missed the first probe... power cycle it and ask for a rescan instead.
	# Bluetooth and the network start can both land here, so only one does it at a time.
	exec 8>"$MUOS_RUN_DIR/sdio_rescan.lock"
	flock -x 8

	RESCAN_TRY=0
	while [ ! -d "$SDIO_CARD" ] && [ "$RESCAN_TRY" -lt "${MOD_RETRY:-1}" ]; do
		RESCAN_TRY=$((RESCAN_TRY + 1))
		LOG_WARN "$0" 0 "NETWORK" "SDIO card missing, power cycling the chip ($RESCAN_TRY/${MOD_RETRY:-1})"

		echo 0 >"$RF_CTRL/power_state"
		sleep 2
		echo 1 >"$RF_CTRL/power_state"
		sleep 1
		echo 1 >"$RF_CTRL/scan_device"

		WAIT_FOR_SDIO
	done

	exec 8>&-

	[ -d "$SDIO_CARD" ]
}

NORMALISE_MODULE_NAME() {
	printf "%s" "${1##*/}" | sed 's/\.ko$//' | tr '-' '_'
}

INTERFACE_DRIVER() {
	I_DRIVER=""
	for I_LINK in "$SCN_PATH/$1/device/driver/module" "$SCN_PATH/$1/device/driver"; do
		[ -L "$I_LINK" ] || continue
		I_DRIVER=$(basename "$(readlink -f "$I_LINK" 2>/dev/null)")
		[ -n "$I_DRIVER" ] && break
	done
	NORMALISE_MODULE_NAME "$I_DRIVER"
}

IS_STATION_INTERFACE() {
	I_NAME=$1
	[ -n "$I_NAME" ] && [ -d "$SCN_PATH/$I_NAME" ] || return 1

	case "$I_NAME" in
		p2p* | ap* | mon*) return 1 ;;
	esac

	I_TYPE=$(iw dev "$I_NAME" info 2>/dev/null | awk '$1 == "type" { print $2; exit }')
	case "$I_TYPE" in
		managed | station) return 0 ;;
		"") ;;
		*) return 1 ;;
	esac

	# Older WEXT drivers may not report an nl80211 interface type. Their
	# wireless sysfs directory still distinguishes them from Ethernet.
	[ -d "$SCN_PATH/$I_NAME/wireless" ] || [ -L "$SCN_PATH/$I_NAME/phy80211" ]
}

IS_WIRELESS_INTERFACE() {
	[ -n "$1" ] &&
		{ [ -d "$SCN_PATH/$1/wireless" ] || [ -L "$SCN_PATH/$1/phy80211" ]; }
}

DISCONNECT_WIRELESS() {
	case "$NET_DRIVER_TYPE" in
		wext) iwconfig "$IFCE" ap off ;;
		*) iw dev "$IFCE" disconnect ;;
	esac
}

DISABLE_POWER_SAVE() {
	if [ "$NET_DRIVER_TYPE" != wext ] && command -v iw >/dev/null 2>&1; then
		iw dev "$IFCE" set power_save off
	else
		iwconfig "$IFCE" power off
	fi
}

RELOAD_REGDB() {
	[ -e "$MUOS_RUN_DIR/regdb_reloaded" ] && return 0
	: >"$MUOS_RUN_DIR/regdb_reloaded"
	[ -e /lib/firmware/regulatory.db ] || return 0

	if iw reg reload 2>/dev/null; then
		LOG_INFO "$0" 0 "NETWORK" "Reloaded the wireless regulatory database"
	fi
}

TUNE_WIRELESS_POWER() {
	TUNE_IFACE=$1

	for TUNE_PARAMETER in \
		/sys/module/*/parameters/rtw_power_mgnt \
		/sys/module/*/parameters/rtw_enusbss \
		/sys/module/*/parameters/rtw_ips_mode; do
		[ -w "$TUNE_PARAMETER" ] && printf '0' >"$TUNE_PARAMETER"
	done

	[ -n "$TUNE_IFACE" ] && [ -d "$SCN_PATH/$TUNE_IFACE" ] || return 0
	for TUNE_CONTROL in "$SCN_PATH/$TUNE_IFACE/device/power/control" "$SCN_PATH/$TUNE_IFACE/device/../power/control"; do
		[ -w "$TUNE_CONTROL" ] && printf 'on' >"$TUNE_CONTROL"
	done
	if [ "$NET_DRIVER_TYPE" != wext ] && [ -L "$SCN_PATH/$TUNE_IFACE/phy80211" ] && command -v iw >/dev/null 2>&1; then
		iw dev "$TUNE_IFACE" set power_save off 2>/dev/null
		iw dev "$TUNE_IFACE" set txpower auto 2>/dev/null
	else
		iwconfig "$TUNE_IFACE" power off 2>/dev/null
		iwconfig "$TUNE_IFACE" txpower auto 2>/dev/null
	fi

	APPLY_TX_POWER "$TUNE_IFACE"
}

APPLY_TX_POWER() {
	TX_IFACE=$1
	READ_VAR TX_DBM "device" "network/txpower"
	case "$TX_DBM" in
		'' | *[!0-9]*) return 0 ;;
	esac

	if [ "$NET_DRIVER_TYPE" != wext ] && [ -L "$SCN_PATH/$TX_IFACE/phy80211" ] && command -v iw >/dev/null 2>&1; then
		iw dev "$TX_IFACE" set txpower fixed "$((TX_DBM * 100))" 2>/dev/null && return 0
	fi

	iwconfig "$TX_IFACE" txpower "$TX_DBM" 2>/dev/null
}

INTERFACE_USES_CONFIGURED_DRIVER() {
	[ -n "$NET_NAME" ] || return 0
	I_EXPECTED=$(NORMALISE_MODULE_NAME "$NET_NAME")
	I_ACTUAL=$(INTERFACE_DRIVER "$1")
	[ -n "$I_ACTUAL" ] && [ "$I_ACTUAL" = "$I_EXPECTED" ]
}

SELECT_STATION_INTERFACE() {
	I_REQUESTED=$1

	if IS_STATION_INTERFACE "$I_REQUESTED" && INTERFACE_USES_CONFIGURED_DRIVER "$I_REQUESTED"; then
		printf "%s" "$I_REQUESTED"
		return 0
	fi

	for I_PATH in "$SCN_PATH"/wlan* "$SCN_PATH"/wl*; do
		[ -d "$I_PATH" ] || continue
		I_CANDIDATE=${I_PATH##*/}
		if IS_STATION_INTERFACE "$I_CANDIDATE" && INTERFACE_USES_CONFIGURED_DRIVER "$I_CANDIDATE"; then
			printf "%s" "$I_CANDIDATE"
			return 0
		fi
	done

	if IS_STATION_INTERFACE "$I_REQUESTED"; then
		printf "%s" "$I_REQUESTED"
		return 0
	fi

	for I_PATH in "$SCN_PATH"/wlan* "$SCN_PATH"/wl*; do
		[ -d "$I_PATH" ] || continue
		I_CANDIDATE=${I_PATH##*/}
		if IS_STATION_INTERFACE "$I_CANDIDATE"; then
			printf "%s" "$I_CANDIDATE"
			return 0
		fi
	done

	return 1
}

WAIT_FOR_IFACE_SCAN() {
	W_IFACE=$1
	I=0

	while [ "$I" -lt "$((${MAX_WAIT:-5} * 10))" ]; do
		SELECT_STATION_INTERFACE "$W_IFACE" && return 0
		I=$((I + 1))
		sleep 0.1
	done

	return 1
}

LOAD_MODULE() {
	[ "${HAS_NETWORK:-0}" -eq 0 ] && return 0

	FORCE_SDIO_AWAKE

	SET_OTG_USB_ROLE
	for NET_PRELOAD in $(GET_VAR "device" "network/preload"); do
		modprobe -q "$NET_PRELOAD"
	done

	if [ -n "$NET_NAME" ] && ! MODULE_LOADED "$NET_NAME"; then
		READ_VAR DEVICE_NETWORK_LOAD_METHOD "device" "network/load_method"
		case "$DEVICE_NETWORK_LOAD_METHOD" in
			force) modprobe -qf "$NET_NAME" ;;
			name) modprobe -q "$NET_NAME" ;;
			module) modprobe -q "$NET_MODULE" ;;
			insmod) insmod "$NET_MODULE" ;;
		esac
	fi

	READ_VAR DEVICE_NETWORK_SDIO_WAIT "device" "network/sdio_wait"
	if [ "${NET_COMPAT:-0}" -eq 1 ] && [ "$DEVICE_NETWORK_SDIO_WAIT" = 1 ]; then
		WAIT_FOR_SDIO || RESCAN_SDIO || return 1
	fi

	NET_IFACE_TMP=$(WAIT_FOR_IFACE_SCAN "$NET_IFACE")
	if [ -z "$NET_IFACE_TMP" ] && RESCAN_SDIO; then
		NET_IFACE_TMP=$(WAIT_FOR_IFACE_SCAN "$NET_IFACE")
	fi
	if [ -n "$NET_IFACE_TMP" ]; then
		NET_IFACE="$NET_IFACE_TMP"
		IFCE="$NET_IFACE_TMP"
	elif [ -z "$NET_IFACE" ]; then
		READ_VAR NET_IFACE "device" "network/iface_active"
		[ -n "$NET_IFACE" ] || NET_IFACE="wlan0"
		IFCE="$NET_IFACE"
	fi

	SET_VAR "device" "network/iface_active" "$IFCE"

	ip link set "$IFCE" up
	sleep 1

	TUNE_WIRELESS_POWER "$IFCE"

	WRITE_RESOLV

	return 0
}

UNLOAD_MODULE() {
	[ "${HAS_NETWORK:-0}" -eq 0 ] && return 0

	if [ -n "$IFCE" ] && [ -d "$SCN_PATH/$IFCE" ]; then
		if IS_WIRELESS_INTERFACE "$IFCE"; then
			DISCONNECT_WIRELESS
			DISABLE_POWER_SAVE
		fi
		ip addr flush dev "$IFCE"
		ip route del default dev "$IFCE" 2>/dev/null
		ip link set "$IFCE" down
	fi

	KILL_WPA TERM
	killall -q dhcpcd udhcpc
	sleep 2

	READ_VAR DEVICE_NETWORK_KEEP_MODULE "device" "network/keep_module"
	if [ "$DEVICE_NETWORK_KEEP_MODULE" != 1 ] && MODULE_LOADED "$NET_NAME"; then
		modprobe -qr "$NET_NAME"
		sleep 2
	fi

	[ -f "$RESOLV_CONF.bak" ] && mv -f "$RESOLV_CONF.bak" "$RESOLV_CONF"

	return 0
}

RELOAD_MODULE() {
	UNLOAD_MODULE
	sleep 2
	LOAD_MODULE
}

WAIT_FOR_MODULE() {
	MOD="$1"
	TIMEOUT="${2:-5}"
	I=0
	while [ "$I" -lt "$TIMEOUT" ]; do
		MODULE_LOADED "$MOD" && return 0
		I=$((I + 1))
		sleep 1
	done
	return 1
}

WAIT_FOR_IFACE() {
	IFACE="$1"
	TIMEOUT="${2:-5}"
	I=0
	while [ "$I" -lt "$((TIMEOUT * 10))" ]; do
		[ -d "/sys/class/net/$IFACE" ] && return 0
		I=$((I + 1))
		sleep 0.1
	done
	return 1
}

WAIT_FOR_IFACE_READY() {
	IFACE="$1"
	TIMEOUT="${2:-5}"
	I=0
	while [ "$I" -lt "$((TIMEOUT * 10))" ]; do
		ip link set "$IFACE" up 2>/dev/null && return 0
		I=$((I + 1))
		sleep 0.1
	done
	return 1
}

DESTROY_DHCPCD() {
	if NETWORK_DAEMONS_RUNNING; then
		killall -q dhcpcd udhcpc
		KILL_WPA TERM

		WAIT_NETWORK_DAEMONS_GONE 3

		if NETWORK_DAEMONS_RUNNING; then
			killall -9 dhcpcd udhcpc
			KILL_WPA KILL
			WAIT_NETWORK_DAEMONS_GONE 2
		fi
	fi

	rm -rf /var/run/wpa_supplicant 2>/dev/null
	mkdir -p /var/run/wpa_supplicant 2>/dev/null
}

RESTORE_HOSTNAME() {
	HOSTFILE=""
	[ -e "$SD2_HOST" ] && HOSTFILE="$SD2_HOST"
	[ -z "$HOSTFILE" ] && [ -e "$SD1_HOST" ] && HOSTFILE="$SD1_HOST"
	[ -z "$HOSTFILE" ] && return 0

	IFS= read -r HOSTNAME <"$HOSTFILE"
	hostname "$HOSTNAME"
	printf "%s" "$HOSTNAME" >"/etc/hostname"

	LOG_INFO "$0" 0 "NETWORK" "Hostname restored to $HOSTNAME"
}

PREPARE_DHCPCD_CONF() {
	mkdir -p "$MUOS_RUN_DIR" || return 1

	if [ ! -f "$DHCP_CONF_SRC" ]; then
		LOG_ERROR "$0" 0 "NETWORK" "Missing dhcpcd config: $DHCP_CONF_SRC"
		return 1
	fi

	cp "$DHCP_CONF_SRC" "$DHCP_CONF_RUN" || {
		LOG_ERROR "$0" 0 "NETWORK" "Failed to copy dhcpcd config: $DHCP_CONF_SRC -> $DHCP_CONF_RUN"
		return 1
	}

	return 0
}

CALCULATE_IAID() {
	MAC_FILE="/sys/class/net/$IFCE/address"
	[ -r "$MAC_FILE" ] || return 1

	IFS= read -r MAC <"$MAC_FILE"
	O5=${MAC#*:*:*:*:}
	O5=${O5%%:*}
	O6=${MAC##*:}

	case "$O5$O6" in
		"" | *[!0123456789abcdefABCDEF]*) return 1 ;;
	esac

	IAID=$(((0x$O5 << 8) | 0x$O6))

	PREPARE_DHCPCD_CONF || return 1

	DHCP_CONF_TMP="$DHCP_CONF_RUN.$$"

	{
		awk '$1 != "iaid"' "$DHCP_CONF_RUN"
		printf "iaid %s\n" "$IAID"
	} >"$DHCP_CONF_TMP" || {
		rm -f "$DHCP_CONF_TMP"
		return 1
	}

	mv -f "$DHCP_CONF_TMP" "$DHCP_CONF_RUN" || {
		rm -f "$DHCP_CONF_TMP"
		return 1
	}

	LOG_INFO "$0" 0 "NETWORK" "Using IAID: $IAID"

	return 0
}

LOG_DHCPCD_OUTPUT() {
	[ -s "$DHCPCD_LOG" ] || return 0

	while IFS= read -r LINE || [ -n "$LINE" ]; do
		[ -n "$LINE" ] || continue
		LOG_WARN "$0" 0 "NETWORK" "dhcpcd: $LINE"
	done <"$DHCPCD_LOG"

	return 0
}

MASK_TO_CIDR() {
	MASK="$1"
	case "$MASK" in
		*.*.*.*) ;;
		*)
			printf "%s" "$MASK"
			return
			;;
	esac

	BITS=0
	IFS=.
	for OCTET in $MASK; do
		VAL=$OCTET
		while [ "$VAL" -gt 0 ]; do
			BITS=$((BITS + (VAL & 1)))
			VAL=$((VAL >> 1))
		done
	done
	unset IFS

	printf "%s" "$BITS"
}

WPA_RUNNING() {
	pgrep -f "wpa_supplicant.*$IFCE" >/dev/null 2>&1
}

KILL_WPA() {
	WPA_SIGNAL="${1:-TERM}"

	for WPA_PID in $(pgrep -f "wpa_supplicant.*$IFCE"); do
		kill "-$WPA_SIGNAL" "$WPA_PID" 2>/dev/null
	done
}

WAIT_NETWORK_DAEMONS_GONE() {
	WAIT_LIMIT=$((${1:-5} * 50))
	WAIT_COUNT=0

	while [ "$WAIT_COUNT" -lt "$WAIT_LIMIT" ]; do
		NETWORK_DAEMONS_RUNNING || return 0
		WAIT_COUNT=$((WAIT_COUNT + 1))
		sleep 0.02
	done

	return 1
}

WPA_CONFIG_HEADER() {
	[ "$IFCE" = "eth0" ] && return 0
	[ -n "$WPA_CONFIG" ] || return 1

	mkdir -p /var/run/wpa_supplicant 2>/dev/null

	if [ -f "$WPA_CONFIG" ] && grep -q '^ctrl_interface=' "$WPA_CONFIG"; then
		return 0
	fi

	WPA_CONFIG_TMP="$WPA_CONFIG.$$"

	{
		printf "ctrl_interface=DIR=/var/run/wpa_supplicant GROUP=0\n"
		printf "update_config=1\n"
		[ -f "$WPA_CONFIG" ] && cat "$WPA_CONFIG"
	} >"$WPA_CONFIG_TMP" || {
		rm -f "$WPA_CONFIG_TMP"
		return 1
	}

	mv -f "$WPA_CONFIG_TMP" "$WPA_CONFIG"
	chmod 0600 "$WPA_CONFIG"
}

WPA_STATUS_VALUE() {
	WPA_KEY="$1"
	[ -n "$WPA_KEY" ] || return 1
	command -v wpa_cli >/dev/null 2>&1 || return 1

	wpa_cli -i "$IFCE" status 2>/dev/null | awk -F= -v KEY="$WPA_KEY" '$1 == KEY { print $2; exit }'
}

WAIT_WPA_COMPLETED() {
	[ "$IFCE" = "eth0" ] && return 0
	[ -n "$PASS" ] || return 0
	command -v wpa_cli >/dev/null 2>&1 || return 0

	WAIT=25
	while [ "$WAIT" -gt 0 ]; do
		WPA_STATE=$(WPA_STATUS_VALUE "wpa_state")

		case "$WPA_STATE" in
			COMPLETED)
				LOG_INFO "$0" 0 "NETWORK" "WPA handshake completed"
				return 0
				;;
			DISCONNECTED | INACTIVE)
				if ! WPA_RUNNING; then
					LOG_ERROR "$0" 0 "NETWORK" "WPA Supplicant exited before handshake completed"
					FAIL_WITH "INVALID_PASSWORD" "$RC_INVALID_PASSWORD"
					return $?
				fi
				;;
		esac

		LOG_WARN "$0" 0 "NETWORK" "$(printf "Waiting for WPA completion... (%ds, state: %s)" "$WAIT" "${WPA_STATE:-unknown}")"
		WAIT=$((WAIT - 1))
		sleep 1
	done

	LOG_ERROR "$0" 0 "NETWORK" "WPA authentication timeout"
	FAIL_WITH "AUTH_TIMEOUT" "$RC_AUTH_TIMEOUT"
}

WAIT_CARRIER() {
	[ "$IFCE" = "eth0" ] && return 0

	I=0
	while [ "$I" -lt 25 ]; do
		IFS= read -r CARRIER_VAL <"/sys/class/net/$IFCE/carrier" 2>/dev/null
		[ "${CARRIER_VAL:-}" = "1" ] && return 0
		I=$((I + 1))
		sleep 0.2
	done

	LOG_ERROR "$0" 0 "NETWORK" "Link carrier timeout"
	FAIL_WITH "LINK_TIMEOUT" "$RC_LINK_TIMEOUT"
}

SAVE_LAST_FREQ() {
	[ "$NET_DRIVER_TYPE" = wext ] && return 0
	[ "$IFCE" = "eth0" ] && return 0

	SAVE_FREQ=$(iw dev "$IFCE" link 2>/dev/null | awk '/^[[:space:]]*freq:/ { print int($2); exit }')
	[ -n "$SAVE_FREQ" ] || return 0
	printf '%s\n' "$SAVE_FREQ" >"$LAST_FREQ_FILE"
}

WPA_FREQ_HINT() {
	[ -n "${SCAN_RAW:-}" ] && [ -f "$WPA_CONFIG" ] || return 0

	HINT_FREQS=$(printf '%s\n' "$SCAN_RAW" | awk -v ssid="$1" '
		/^BSS / { freq = "" }
		/^[[:space:]]*freq:/ { freq = int($2) }
		/^[[:space:]]*SSID: / {
			name = $0
			sub(/^[[:space:]]*SSID: /, "", name)
			if (name == ssid && freq != "" && !(freq in seen)) {
				seen[freq] = 1
				list = list (list == "" ? "" : " ") freq
			}
		}
		END { print list }
	')
	[ -n "$HINT_FREQS" ] || return 0

	LOG_INFO "$0" 0 "NETWORK" "Limiting the first association scan to $HINT_FREQS MHz"
	sed -i "s/^\tscan_ssid=1\$/\tscan_ssid=1\n\tscan_freq=$HINT_FREQS/" "$WPA_CONFIG"
}

WAIT_NETWORK_ASSOC() {
	[ "$IFCE" = "eth0" ] && return 0

	[ "$NET_DRIVER_TYPE" = "wext" ] && iwconfig "$IFCE" retry off

	WAIT=100
	while [ "$WAIT" -gt 0 ]; do
		case "$NET_DRIVER_TYPE" in
			wext)
				OUT=$(iwconfig "$IFCE")
				case "$OUT" in
					*'Not-Associated'* | *'Access Point: 00:00:00:00:00:00'* | *'ESSID:""'*) ;;
					*'ESSID:"'*)
						LOG_INFO "$0" 0 "NETWORK" "WiFi Associated!"
						WAIT_WPA_COMPLETED || return $?
						return 0
						;;
				esac
				;;
			nl80211)
				if iw dev "$IFCE" link | grep -q "SSID:"; then
					LOG_INFO "$0" 0 "NETWORK" "WiFi Associated!"
					WAIT_WPA_COMPLETED || return $?
					return 0
				fi
				;;
		esac

		if WPA_RUNNING; then
			:
		else
			if [ -n "$PASS" ]; then
				LOG_ERROR "$0" 0 "NETWORK" "WPA Supplicant exited before association completed"
				FAIL_WITH "AUTH_TIMEOUT" "$RC_AUTH_TIMEOUT"
				return $?
			fi
		fi

		[ "$((WAIT % 5))" -eq 0 ] && LOG_WARN "$0" 0 "NETWORK" "$(printf "Waiting for WiFi Association... (%ds)" "$((WAIT / 5))")"
		WAIT=$((WAIT - 1))
		sleep 0.2
	done

	LOG_ERROR "$0" 0 "NETWORK" "Association timeout"

	if [ -n "$PASS" ]; then
		FAIL_WITH "AUTH_TIMEOUT" "$RC_AUTH_TIMEOUT"
		return $?
	fi

	FAIL_WITH "FAILED" "$RC_FAIL"
}

WIFI_CONFIG() {
	[ "$IFCE" = "eth0" ] && return 0

	LOG_INFO "$0" 0 "NETWORK" "Setting ESSID: $SSID"

	NET_STATUS "AUTHENTICATING"
	/opt/muos/script/web/password.sh || {
		FAIL_WITH "WPA_START_FAILED" "$RC_WPA_START_FAILED"
		return $?
	}
	[ "${RETRY_CURR:-0}" -eq 0 ] && WPA_FREQ_HINT "$SSID"
	WPA_CONFIG_HEADER || {
		LOG_ERROR "$0" 0 "NETWORK" "Failed to prepare WPA control interface"
		FAIL_WITH "WPA_START_FAILED" "$RC_WPA_START_FAILED"
		return $?
	}

	case "$NET_DRIVER_TYPE" in
		wext)
			LOG_INFO "$0" 0 "NETWORK" "Starting WPA Supplicant (wext)"
			if ! "$WPA_SUPPLICANT" -B -i "$IFCE" -c "$WPA_CONFIG" -D wext; then
				LOG_ERROR "$0" 0 "NETWORK" "Failed to start WPA Supplicant (wext)"
				FAIL_WITH "WPA_START_FAILED" "$RC_WPA_START_FAILED"
				return $?
			fi
			;;
		nl80211)
			LOG_INFO "$0" 0 "NETWORK" "Starting WPA Supplicant (nl80211)"
			if ! "$WPA_SUPPLICANT" -B -i "$IFCE" -c "$WPA_CONFIG" -D nl80211; then
				LOG_ERROR "$0" 0 "NETWORK" "Failed to start WPA Supplicant (nl80211)"
				FAIL_WITH "WPA_START_FAILED" "$RC_WPA_START_FAILED"
				return $?
			fi
			;;
	esac

	APPLY_TX_POWER "$IFCE"

	NET_STATUS "ASSOCIATING"
	WAIT_NETWORK_ASSOC || return $?
	WAIT_CARRIER || return $?

	return 0
}

IP_DHCP() {
	NET_STATUS "WAITING_IP"

	DHCPCD_BROADCAST=
	UDHCPC_BROADCAST=
	READ_VAR DEVICE_NETWORK_DHCP_BROADCAST "device" "network/dhcp_broadcast"
	if [ "$DEVICE_NETWORK_DHCP_BROADCAST" = 1 ]; then
		DHCPCD_BROADCAST=-J
		UDHCPC_BROADCAST=-B
	fi

	if command -v dhcpcd >/dev/null 2>&1; then
		LOG_INFO "$0" 0 "NETWORK" "dhcpcd was found!"

		CALCULATE_IAID || {
			LOG_ERROR "$0" 0 "NETWORK" "Failed to prepare dhcpcd config"
			FAIL_WITH "DHCP_FAILED" "$RC_DHCP_FAILED"
			return $?
		}

		rm -f "$DHCPCD_LOG"

		if ! dhcpcd -4 -q $DHCPCD_BROADCAST -f "$DHCP_CONF_RUN" "$IFCE" >"$DHCPCD_LOG" 2>&1; then
			LOG_ERROR "$0" 0 "NETWORK" "dhcpcd failed using $DHCP_CONF_RUN"
			LOG_DHCPCD_OUTPUT
			FAIL_WITH "DHCP_FAILED" "$RC_DHCP_FAILED"
			return $?
		fi
	elif command -v udhcpc >/dev/null 2>&1; then
		LOG_INFO "$0" 0 "NETWORK" "udhcpc was found!"
		DHCP_HOSTNAME=$(hostname 2>/dev/null)
		[ -n "$DHCP_HOSTNAME" ] || DHCP_HOSTNAME="muos"
		if ! timeout 20 udhcpc $UDHCPC_BROADCAST -i "$IFCE" -F "$DHCP_HOSTNAME" -n -q -t 5 -T 3 >/dev/null 2>&1; then
			LOG_ERROR "$0" 0 "NETWORK" "udhcpc failed to acquire a lease"
			FAIL_WITH "DHCP_FAILED" "$RC_DHCP_FAILED"
			return $?
		fi
	else
		LOG_ERROR "$0" 0 "NETWORK" "No DHCP client found (tried dhcpcd, udhcpc)"
		FAIL_WITH "DHCP_FAILED" "$RC_DHCP_FAILED"
		return $?
	fi

	I=0
	while [ "$I" -lt 100 ]; do
		IP=$(ip -4 -o addr show dev "$IFCE" | awk '{split($4, a, "/"); print a[1]; exit}')
		[ -n "$IP" ] && return 0

		if WPA_RUNNING; then
			:
		else
			if [ -n "$PASS" ]; then
				LOG_ERROR "$0" 0 "NETWORK" "Authentication failed during DHCP (WPA Supplicant not running!)"
				FAIL_WITH "INVALID_PASSWORD" "$RC_INVALID_PASSWORD"
				return $?
			fi
		fi

		I=$((I + 1))
		sleep 0.2
	done

	LOG_ERROR "$0" 0 "NETWORK" "DHCP failed"
	LOG_DHCPCD_OUTPUT
	FAIL_WITH "DHCP_FAILED" "$RC_DHCP_FAILED"
}

IP_STATIC() {
	NET_STATUS "WAITING_IP"

	# Convert dotted subnet mask to CIDR prefix length if needed
	# (e.g. 255.255.255.0 -> 24) so it accepts the address correctly
	CIDR=$(MASK_TO_CIDR "$SUBN")
	LOG_INFO "$0" 0 "NETWORK" "Static config: $ADDR/$CIDR via $GATE dns $DNSA"

	ip addr flush dev "$IFCE"
	ip route del default dev "$IFCE" 2>/dev/null

	if ! ip addr add "$ADDR"/"$CIDR" dev "$IFCE"; then
		LOG_ERROR "$0" 0 "NETWORK" "Failed to assign static IP address"
		FAIL_WITH "FAILED" "$RC_FAIL"
		return $?
	fi

	if ! ip route add default via "$GATE" dev "$IFCE"; then
		LOG_ERROR "$0" 0 "NETWORK" "Failed to add default route via gateway"
		FAIL_WITH "FAILED" "$RC_FAIL"
		return $?
	fi

	# Write DNS immediately for static configs so VALIDATE_NETWORK can ping
	WRITE_RESOLV

	IP=$(ip -4 -o addr show dev "$IFCE" | awk '{split($4, a, "/"); print a[1]; exit}')
	if [ -z "$IP" ]; then
		LOG_ERROR "$0" 0 "NETWORK" "Static IP assignment produced no address"
		FAIL_WITH "FAILED" "$RC_FAIL"
		return $?
	fi

	return 0
}

VALIDATE_NETWORK() {
	NET_STATUS "VALIDATING"

	if [ "$SYS_DNS" -ne 0 ]; then
		WRITE_RESOLV
	else
		[ ! -s "$RESOLV_CONF" ] && printf "nameserver %s\n" "$DNSA" >"$RESOLV_CONF"
	fi

	IP=$(ip -4 -o addr show dev "$IFCE" | awk '{split($4, a, "/"); print a[1]; exit}')
	if [ -z "$IP" ]; then
		LOG_ERROR "$0" 0 "NETWORK" "No active network address"
		FAIL_WITH "DHCP_FAILED" "$RC_DHCP_FAILED"
		return $?
	fi

	SET_VAR "config" "network/address" "$IP"

	for TGT in "$DNSA" 1.1.1.1 8.8.8.8; do
		if ping -q -c1 -w2 "$TGT" >/dev/null 2>&1; then
			if arping -c1 -w1 "$GATE" >/dev/null 2>&1; then
				LOG_INFO "$0" 0 "NETWORK" "Gateway reachable via ARP"
			else
				LOG_WARN "$0" 0 "NETWORK" "Gateway did not respond to ARP"
			fi

			LOG_SUCCESS "$0" 0 "NETWORK" "Network is now active ($IP)"
			return 0
		fi
	done

	LOG_WARN "$0" 0 "NETWORK" "Network has local address $IP but external validation failed"
	return 0
}

NORMALISE_PRIORITY() {
	NET_PRIORITY="$1"

	case "${NET_PRIORITY:-5}" in
		"" | *[!0-9]*) NET_PRIORITY=5 ;;
	esac

	[ "$NET_PRIORITY" -lt 1 ] && NET_PRIORITY=1
	[ "$NET_PRIORITY" -gt 9 ] && NET_PRIORITY=9

	printf "%s" "$((10 - NET_PRIORITY))"
}

APPEND_WPA_PROFILE() {
	WPA_NETWORK "$1" "$2" "$3" >>"$WPA_CONFIG"
}

LOAD_PROFILE_BY_SSID() {
	PROFILE_MATCH_SSID="$1"
	PROFILE_DIR="${MUOS_STORE_DIR}/network"

	[ -d "$PROFILE_DIR" ] || return 1

	for NET_PROF in "$PROFILE_DIR"/*.ini; do
		[ -f "$NET_PROF" ] || continue

		NET_PROF_SSID=$(PARSE_INI "$NET_PROF" "network" "ssid")
		[ "$NET_PROF_SSID" = "$PROFILE_MATCH_SSID" ] || continue

		NET_PROF_TYPE=$(PARSE_INI "$NET_PROF" "network" "type")
		NET_PROF_PASS=$(PARSE_INI "$NET_PROF" "network" "pass")
		NET_PROF_ADDR=$(PARSE_INI "$NET_PROF" "network" "address")
		NET_PROF_SUBN=$(PARSE_INI "$NET_PROF" "network" "subnet")
		NET_PROF_GATE=$(PARSE_INI "$NET_PROF" "network" "gateway")
		NET_PROF_DNSA=$(PARSE_INI "$NET_PROF" "network" "dns")

		case "$NET_PROF_TYPE" in
			static) TYPE=1 ;;
			*) TYPE=0 ;;
		esac

		PASS="$NET_PROF_PASS"
		ADDR="$NET_PROF_ADDR"
		SUBN="$NET_PROF_SUBN"
		GATE="$NET_PROF_GATE"
		[ -n "$NET_PROF_DNSA" ] && DNSA="$NET_PROF_DNSA"

		SET_VAR "config" "network/type" "$TYPE"
		SET_VAR "config" "network/ssid" "$NET_PROF_SSID"
		SET_VAR "config" "network/pass" "$PASS"

		if [ "$TYPE" -eq 1 ]; then
			SET_VAR "config" "network/address" "$ADDR"
			SET_VAR "config" "network/subnet" "$SUBN"
			SET_VAR "config" "network/gateway" "$GATE"
			SET_VAR "config" "network/dns" "$DNSA"
		fi

		NET_PROF_BASE="${NET_PROF##*/}"
		CURRENT_PROFILE="${NET_PROF_BASE%.ini}"

		return 0
	done

	return 1
}

# Load a profiles definition by its profile name (the INI) into the connection variables
LOAD_PROFILE_BY_NAME() {
	PROFILE_NAME="$1"
	[ -n "$PROFILE_NAME" ] || return 1

	NET_PROF="${MUOS_STORE_DIR}/network/${PROFILE_NAME}.ini"
	[ -f "$NET_PROF" ] || return 1

	SSID=$(PARSE_INI "$NET_PROF" "network" "ssid")
	[ -n "$SSID" ] || return 1

	NET_PROF_TYPE=$(PARSE_INI "$NET_PROF" "network" "type")
	PASS=$(PARSE_INI "$NET_PROF" "network" "pass")
	ADDR=$(PARSE_INI "$NET_PROF" "network" "address")
	SUBN=$(PARSE_INI "$NET_PROF" "network" "subnet")
	GATE=$(PARSE_INI "$NET_PROF" "network" "gateway")
	NET_PROF_DNSA=$(PARSE_INI "$NET_PROF" "network" "dns")
	[ -n "$NET_PROF_DNSA" ] && DNSA="$NET_PROF_DNSA"

	case "$NET_PROF_TYPE" in
		static) TYPE=1 ;;
		*) TYPE=0 ;;
	esac

	SET_VAR "config" "network/type" "$TYPE"
	SET_VAR "config" "network/ssid" "$SSID"
	SET_VAR "config" "network/pass" "$PASS"
	DEL_VAR "config" "network/ssid_wpa"

	if [ "$TYPE" -eq 1 ]; then
		SET_VAR "config" "network/address" "$ADDR"
		SET_VAR "config" "network/subnet" "$SUBN"
		SET_VAR "config" "network/gateway" "$GATE"
		SET_VAR "config" "network/dns" "$DNSA"
	fi

	CURRENT_PROFILE="$PROFILE_NAME"

	return 0
}

WEXT_SCAN_SSIDS() {
	timeout 10 iwlist "$IFCE" scan 2>/dev/null | sed -n 's/^[[:space:]]*ESSID:"\(.*\)"$/\1/p'
}

SCAN_SETTLE() {
	SCAN_RESULT=

	[ "$IFCE" = "eth0" ] && return 0

	if [ "$NET_DRIVER_TYPE" != wext ] && [ -s "$LAST_FREQ_FILE" ]; then
		IFS= read -r LAST_FREQ <"$LAST_FREQ_FILE"
		case "$LAST_FREQ" in
			"" | *[!0-9\ ]*) ;;
			*)
				# shellcheck disable=SC2086
				if SCAN_RAW=$(iw dev "$IFCE" scan freq $LAST_FREQ 2>/dev/null); then
					SCAN_RESULT=$(printf '%s\n' "$SCAN_RAW" | sed -n 's/^[[:space:]]*SSID: //p')
					SELECT_BEST_PROFILE >/dev/null && return 0
				fi
				;;
		esac
		SCAN_RESULT=
	fi

	I=0
	while [ "$I" -lt "${SCAN_SETTLE_TRIES:-8}" ]; do
		if [ "$NET_DRIVER_TYPE" = wext ]; then
			SCAN_RESULT=$(WEXT_SCAN_SSIDS)
		elif SCAN_RAW=$(iw dev "$IFCE" scan 2>/dev/null); then
			SCAN_RESULT=$(printf '%s\n' "$SCAN_RAW" | sed -n 's/^[[:space:]]*SSID: //p')
			return 0
		else
			SCAN_RAW=$(iw dev "$IFCE" scan dump 2>/dev/null)
			SCAN_RESULT=$(printf '%s\n' "$SCAN_RAW" | sed -n 's/^[[:space:]]*SSID: //p')
		fi
		[ -n "$SCAN_RESULT" ] && return 0
		I=$((I + 1))
		sleep 1
	done

	return 0
}

AUTO_PROFILE_SSID() {
	NET_PROF_AC=$(PARSE_INI "$1" "network" "autoconnect")
	[ "${NET_PROF_AC:-1}" -eq 1 ] || return 1
	PARSE_INI "$1" "network" "ssid"
}

HAS_AUTO_PROFILE() {
	for NET_PROF in "$MUOS_STORE_DIR/network"/*.ini; do
		[ -f "$NET_PROF" ] && [ -n "$(AUTO_PROFILE_SSID "$NET_PROF")" ] && return 0
	done
	return 1
}

# Pick the highest-priority auto-connect profile whose SSID is currently in range, and print its
# profile name. Manual profiles (autoconnect != 1) are ignored.  Strict priority: a lower
# number in our frontend means it takes priority (1 = highest)
SELECT_BEST_PROFILE() {
	PROFILE_DIR="${MUOS_STORE_DIR}/network"
	[ -d "$PROFILE_DIR" ] || return 1

	if [ -n "${SCAN_RESULT:-}" ]; then
		SCAN_OUT=$SCAN_RESULT
	elif [ "$NET_DRIVER_TYPE" = wext ]; then
		SCAN_OUT=$(WEXT_SCAN_SSIDS)
	else
		SCAN_OUT=$(iw dev "$IFCE" scan 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p')
	fi

	[ -n "$SCAN_OUT" ] || return 1

	BEST_NAME=""
	BEST_PRIO=99

	for NET_PROF in "$PROFILE_DIR"/*.ini; do
		[ -f "$NET_PROF" ] || continue

		NET_PROF_SSID=$(AUTO_PROFILE_SSID "$NET_PROF")
		[ -n "$NET_PROF_SSID" ] || continue

		printf '%s\n' "$SCAN_OUT" | grep -Fxq "$NET_PROF_SSID" || continue

		NET_PROF_PR=$(PARSE_INI "$NET_PROF" "network" "priority")
		case "${NET_PROF_PR:-5}" in
			"" | *[!0-9]*) NET_PROF_PR=5 ;;
		esac

		if [ "$NET_PROF_PR" -lt "$BEST_PRIO" ]; then
			BEST_PRIO="$NET_PROF_PR"
			NET_PROF_BASE="${NET_PROF##*/}"
			BEST_NAME="${NET_PROF_BASE%.ini}"
		fi
	done

	[ -n "$BEST_NAME" ] || return 1
	printf "%s" "$BEST_NAME"
}

BUILD_PROFILE_WPA_CONFIG() {
	PROFILE_DIR="${MUOS_STORE_DIR}/network"
	[ -d "$PROFILE_DIR" ] || return 1

	: >"$WPA_CONFIG"
	chmod 0600 "$WPA_CONFIG"
	WPA_CONFIG_HEADER || return 1

	NET_PROFILE_COUNT=0

	for NET_PROF in "$PROFILE_DIR"/*.ini; do
		[ -f "$NET_PROF" ] || continue

		NET_PROF_SSID=$(AUTO_PROFILE_SSID "$NET_PROF")
		[ -n "$NET_PROF_SSID" ] || continue

		NET_PROF_PASS=$(PARSE_INI "$NET_PROF" "network" "pass")
		NET_PROF_PR=$(PARSE_INI "$NET_PROF" "network" "priority")
		NET_PROF_WPA=$(NORMALISE_PRIORITY "$NET_PROF_PR")

		if APPEND_WPA_PROFILE "$NET_PROF_SSID" "$NET_PROF_PASS" "$NET_PROF_WPA"; then
			NET_PROFILE_COUNT=$((NET_PROFILE_COUNT + 1))
		fi
	done

	[ "$NET_PROFILE_COUNT" -gt 0 ] || return 1
	return 0
}

WIFI_CONFIG_PROFILES() {
	[ "$IFCE" = "eth0" ] && return 0

	LOG_INFO "$0" 0 "NETWORK" "Scanning saved auto-connect profiles"

	BUILD_PROFILE_WPA_CONFIG || {
		LOG_INFO "$0" 0 "NETWORK" "No auto-connect profiles available"
		FAIL_WITH "AP_NOT_FOUND" "$RC_AP_NOT_FOUND"
		return $?
	}

	NET_STATUS "AUTHENTICATING"

	case "$NET_DRIVER_TYPE" in
		wext)
			if ! "$WPA_SUPPLICANT" -B -i "$IFCE" -c "$WPA_CONFIG" -D wext; then
				LOG_ERROR "$0" 0 "NETWORK" "Failed to start WPA Supplicant (wext)"
				FAIL_WITH "WPA_START_FAILED" "$RC_WPA_START_FAILED"
				return $?
			fi
			;;
		nl80211)
			if ! "$WPA_SUPPLICANT" -B -i "$IFCE" -c "$WPA_CONFIG" -D nl80211; then
				LOG_ERROR "$0" 0 "NETWORK" "Failed to start WPA Supplicant (nl80211)"
				FAIL_WITH "WPA_START_FAILED" "$RC_WPA_START_FAILED"
				return $?
			fi
			;;
	esac

	APPLY_TX_POWER "$IFCE"

	NET_STATUS "ASSOCIATING"
	WAIT_NETWORK_ASSOC || return $?
	WAIT_CARRIER || return $?

	case "$NET_DRIVER_TYPE" in
		wext) SSID=$(iwconfig "$IFCE" 2>/dev/null | awk -F'"' '/ESSID:/ {print $2; exit}') ;;
		nl80211) SSID=$(iw dev "$IFCE" link 2>/dev/null | awk -F'SSID: ' '/SSID:/ {print $2; exit}') ;;
	esac

	if [ -z "$SSID" ]; then
		LOG_ERROR "$0" 0 "NETWORK" "Associated network did not report an SSID"
		FAIL_WITH "FAILED" "$RC_FAIL"
		return $?
	fi

	SET_VAR "config" "network/ssid" "$SSID"
	LOAD_PROFILE_BY_SSID "$SSID"

	return 0
}

TRY_CONNECT() {
	CONNECT_MODE="${1:-start}"
	MULTI_PROFILE=0

	if [ "$CONNECT_MODE" = "connect" ] || [ "$IFCE" = "eth0" ]; then
		[ -z "$SSID" ] && [ "$IFCE" != "eth0" ] && MULTI_PROFILE=1
	else
		SSID=""
		PASS=""
		TYPE=0
		MULTI_PROFILE=1
	fi

	rfkill unblock all 2>/dev/null

	RESTORE_HOSTNAME
	DESTROY_DHCPCD

	if [ -d "/sys/class/net/$IFCE" ]; then
		IS_WIRELESS_INTERFACE "$IFCE" && DISCONNECT_WIRELESS
		ip addr flush dev "$IFCE"
		ip route del default dev "$IFCE" 2>/dev/null

		ip link set dev "$IFCE" up || {
			FAIL_WITH "FAILED" "$RC_FAIL"
			return $?
		}

		IS_WIRELESS_INTERFACE "$IFCE" && TUNE_WIRELESS_POWER "$IFCE"
		IS_WIRELESS_INTERFACE "$IFCE" && RELOAD_REGDB
	else
		FAIL_WITH "FAILED" "$RC_FAIL"
		return $?
	fi

	sleep 1

	if [ "$MULTI_PROFILE" -eq 1 ]; then
		WIFI_CONFIG_PROFILES || return $?

		if [ "${TYPE:-0}" -eq 0 ]; then
			IP_DHCP || return $?
		else
			IP_STATIC || return $?
		fi
	else
		WIFI_CONFIG || return $?

		if [ "${TYPE:-0}" -eq 0 ]; then
			IP_DHCP || return $?
		else
			IP_STATIC || return $?
		fi
	fi

	IS_WIRELESS_INTERFACE "$IFCE" && WIFI_POWER_SAVE_SYNC

	IP=$(ip -4 -o addr show dev "$IFCE" | awk '{split($4, a, "/"); print a[1]; exit}')
	if [ -n "$IP" ]; then
		SET_VAR "config" "network/address" "$IP"
		[ -n "$CURRENT_PROFILE" ] && SET_ACTIVE "$CURRENT_PROFILE"
		NET_STATUS "CONNECTED"
	fi

	sleep 1

	VALIDATE_NETWORK
}

SETUP_PROXY() {
	READ_VAR PROXY_ENABLED "config" "settings/network/proxy_enabled"

	if [ "${PROXY_ENABLED:-0}" -ne 1 ]; then
		CLEAR_PROXY
		return 0
	fi

	READ_VAR PROXY_TYPE_IDX "config" "settings/network/proxy_type"
	READ_VAR PROXY_SERVER "config" "settings/network/proxy_server"
	READ_VAR PROXY_NOPROXY "config" "settings/network/proxy_noproxy"

	[ -z "$PROXY_SERVER" ] && {
		CLEAR_PROXY
		return 0
	}

	case "${PROXY_TYPE_IDX:-0}" in
		1) PROXY_SCHEME="https://" ;;
		2) PROXY_SCHEME="socks5://" ;;
		*) PROXY_SCHEME="http://" ;;
	esac

	PROXY_URL="${PROXY_SCHEME}${PROXY_SERVER}"

	{
		printf "HTTP_PROXY=%s\n" "$PROXY_URL"
		printf "HTTPS_PROXY=%s\n" "$PROXY_URL"
		printf "ALL_PROXY=%s\n" "$PROXY_URL"
		printf "http_proxy=%s\n" "$PROXY_URL"
		printf "https_proxy=%s\n" "$PROXY_URL"
		printf "all_proxy=%s\n" "$PROXY_URL"
		if [ -n "$PROXY_NOPROXY" ]; then
			printf "NO_PROXY=%s\n" "$PROXY_NOPROXY"
			printf "no_proxy=%s\n" "$PROXY_NOPROXY"
		fi
	} >/etc/environment

	mkdir -p /etc/profile.d
	{
		printf "export HTTP_PROXY=%s\n" "$PROXY_URL"
		printf "export HTTPS_PROXY=%s\n" "$PROXY_URL"
		printf "export ALL_PROXY=%s\n" "$PROXY_URL"
		printf "export http_proxy=%s\n" "$PROXY_URL"
		printf "export https_proxy=%s\n" "$PROXY_URL"
		printf "export all_proxy=%s\n" "$PROXY_URL"
		if [ -n "$PROXY_NOPROXY" ]; then
			printf "export NO_PROXY=%s\n" "$PROXY_NOPROXY"
			printf "export no_proxy=%s\n" "$PROXY_NOPROXY"
		fi
	} >/etc/profile.d/proxy.sh

	export HTTP_PROXY="$PROXY_URL"
	export HTTPS_PROXY="$PROXY_URL"
	export ALL_PROXY="$PROXY_URL"
	export http_proxy="$PROXY_URL"
	export https_proxy="$PROXY_URL"
	export all_proxy="$PROXY_URL"
	if [ -n "$PROXY_NOPROXY" ]; then
		export NO_PROXY="$PROXY_NOPROXY"
		export no_proxy="$PROXY_NOPROXY"
	fi

	LOG_INFO "$0" 0 "NETWORK" "Proxy configured: $PROXY_URL"
}

CLEAR_PROXY() {
	if [ -f /etc/environment ]; then
		PROXY_TMP=$(mktemp)
		if ! grep -iv "^\(http\|https\|all\|no\)_proxy=" /etc/environment >"$PROXY_TMP" 2>/dev/null; then
			: >"$PROXY_TMP"
		fi
		mv -f "$PROXY_TMP" /etc/environment
	fi

	rm -f /etc/profile.d/proxy.sh

	unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy NO_PROXY no_proxy

	LOG_INFO "$0" 0 "NETWORK" "Proxy configuration cleared"
}

ON_CONNECTED() {
	GLYPH_FIRST_CONNECT network
	SETUP_PROXY

	/opt/muos/script/system/hook.sh network_connect

	LOG_INFO "$0" 0 "NETWORK" "Starting Keepalive Script"
	/opt/muos/script/web/keepalive.sh &

	LOG_INFO "$0" 0 "NETWORK" "Starting Enabled Network Services"
	/opt/muos/script/web/service.sh &

	LOG_INFO "$0" 0 "NETWORK" "Ensuring Chrony Service is Running"
	/opt/muos/script/init/async/S03chrony.sh start

	LOG_INFO "$0" 0 "NETWORK" "Running Chrony Time Sync"
	CHRONY_ATTEMPT=0
	while ! /usr/bin/chronyc -a online >/dev/null 2>&1; do
		CHRONY_ATTEMPT=$((CHRONY_ATTEMPT + 1))
		if [ "$CHRONY_ATTEMPT" -ge 5 ]; then
			LOG_WARN "$0" 0 "NETWORK" "Chrony did not become ready after network connection"
			return 0
		fi
		sleep 1
	done

	if /usr/bin/chronyc -a burst 4/4 >/dev/null 2>&1; then
		sleep 2
		/usr/bin/chronyc -a makestep >/dev/null 2>&1 ||
			LOG_WARN "$0" 0 "NETWORK" "Chrony could not step the system clock"
	else
		LOG_WARN "$0" 0 "NETWORK" "Chrony could not start its initial measurement burst"
	fi
}

DO_START() {
	CONNECT_MODE="${1:-start}"
	CONNECT_PROFILE="$2"

	[ "${HAS_NETWORK:-0}" -eq 0 ] && return 0

	LOG_INFO "$0" 0 "NETWORK" "Starting Network Service"

	# Load the shared WiFi/BT module and unblock rfkill regardless of
	# connect-on-boot, since Bluetooth uses the same hardware chip.
	READ_VAR DEVICE_NETWORK_AUTOLOAD "device" "network/autoload"
	[ "$DEVICE_NETWORK_AUTOLOAD" = 1 ] && LOAD_MODULE

	rfkill unblock all 2>/dev/null

	# A fresh boot owns no connection until one is established, so drop any persisted active pointer!
	[ "$CONNECT_MODE" = "connect" ] || CLEAR_ACTIVE

	[ "${CONNECT_ON_BOOT:-0}" -eq 0 ] && [ "$CONNECT_MODE" != "connect" ] && return 0

	if [ "$CONNECT_MODE" != "connect" ] && [ "$IFCE" != "eth0" ] && ! HAS_AUTO_PROFILE; then
		LOG_INFO "$0" 0 "NETWORK" "No saved Wi-Fi profile enables automatic connection"
		return 0
	fi

	: >"$NET_CONNECTING"

	if [ "$CONNECT_MODE" != "connect" ]; then
		WAIT_FOR_IFACE "$IFCE" 5
		WAIT_FOR_IFACE_READY "$IFCE" 5
		SCAN_SETTLE

		BEST_PROFILE=$(SELECT_BEST_PROFILE)
		if [ -n "$BEST_PROFILE" ]; then
			LOG_INFO "$0" 0 "NETWORK" "Auto-connect selecting highest-priority profile in range: $BEST_PROFILE"
			CONNECT_PROFILE="$BEST_PROFILE"
			CONNECT_MODE="connect"
		fi
	fi

	if [ "$CONNECT_MODE" = "connect" ]; then
		if BLOCK_PROFILE_SWITCH "$CONNECT_PROFILE"; then
			return "$RC_ACTIVE_PROFILE"
		fi

		if ! LOAD_PROFILE_BY_NAME "$CONNECT_PROFILE"; then
			LOG_ERROR "$0" 0 "NETWORK" "Connect profile not found: $CONNECT_PROFILE"
			return 1
		fi

		READ_VAR PREV_ACTIVE "config" "network/active"
		if [ -n "$PREV_ACTIVE" ] && [ "$PREV_ACTIVE" != "$CURRENT_PROFILE" ]; then
			rm -f "$NET_STATUS_DIR/$PREV_ACTIVE.status"
		fi
		CLEAR_ACTIVE
	fi

	NET_STATUS "ASSOCIATING"

	RETRY_CURR=0
	RELOAD_DONE=0

	while [ "$RETRY_CURR" -lt "${RETRIES:-3}" ]; do
		READ_VAR NET_NAME "device" "network/name"

		if [ -n "$NET_NAME" ]; then
			WAIT_FOR_MODULE "$NET_NAME" 5
		fi

		if ! WAIT_FOR_IFACE "$IFCE" 5; then
			LOG_WARN "$0" 0 "NETWORK" "Interface not found, attempting reload"
			RELOAD_MODULE
			sleep 2
		fi

		if ! WAIT_FOR_IFACE_READY "$IFCE" 5; then
			LOG_ERROR "$0" 0 "NETWORK" "Interface not ready"
			FAIL_WITH "FAILED" "$RC_FAIL"
			return 1
		fi

		TRY_CONNECT "$CONNECT_MODE"
		RC=$?

		if [ "$RC" -eq "$RC_OK" ]; then
			LOG_SUCCESS "$0" 0 "NETWORK" "Network Connected Successfully"
			[ -n "$CURRENT_PROFILE" ] && SET_ACTIVE "$CURRENT_PROFILE"
			NET_STATUS "CONNECTED"
			SAVE_LAST_FREQ
			ON_CONNECTED
			return 0
		fi

		case "$RC" in
			"$RC_INVALID_PASSWORD")
				LOG_ERROR "$0" 0 "NETWORK" "Invalid WiFi password"
				NET_STATUS "INVALID_PASSWORD"
				CLEAR_ACTIVE
				sleep 2
				NET_STATUS_CLEAR
				return "$RC_INVALID_PASSWORD"
				;;
			"$RC_AP_NOT_FOUND")
				LOG_ERROR "$0" 0 "NETWORK" "Access point not found"
				NET_STATUS "AP_NOT_FOUND"
				CLEAR_ACTIVE
				sleep 2
				NET_STATUS_CLEAR
				return "$RC_AP_NOT_FOUND"
				;;
			"$RC_WPA_START_FAILED")
				LOG_ERROR "$0" 0 "NETWORK" "WPA Supplicant start failed"
				NET_STATUS "WPA_START_FAILED"
				CLEAR_ACTIVE
				sleep 2
				NET_STATUS_CLEAR
				return "$RC_WPA_START_FAILED"
				;;
		esac

		# Interface vanished mid-attempt... spooky, try one module reload at least
		if [ ! -d "/sys/class/net/$IFCE" ] && [ "$RELOAD_DONE" -eq 0 ]; then
			LOG_WARN "$0" 0 "NETWORK" "Interface missing, reloading network driver once"
			RELOAD_MODULE
			RELOAD_DONE=1
			sleep 2
		fi

		RETRY_CURR=$((RETRY_CURR + 1))
		LOG_WARN "$0" 0 "NETWORK" "Retrying Network Connection ($RETRY_CURR/${RETRIES:-3})"
		sleep "$RETRY_DELAY"
	done

	LOG_ERROR "$0" 0 "NETWORK" "All Connection Attempts Failed"
	CLEAR_ACTIVE
	NET_STATUS "FAILED"
	sleep 2
	NET_STATUS_CLEAR
	return "$RC_FAIL"
}

DO_STOP() {
	STOP_MODE="${1:-full}"
	[ "${HAS_NETWORK:-0}" -eq 0 ] && return 0

	LOG_INFO "$0" 0 "NETWORK" "Stopping Network Service"
	/opt/muos/script/system/hook.sh network_disconnect

	/opt/muos/script/var/process.sh signal web-mdns TERM 2>/dev/null || true

	CLEAR_PROXY

	DESTROY_DHCPCD

	# Clear the connected profile status and the active pointer
	READ_VAR CURRENT_PROFILE "config" "network/active"
	NET_STATUS_CLEAR
	CLEAR_ACTIVE

	: >"$WPA_CONFIG"
	chmod 0600 "$WPA_CONFIG"

	LOG_INFO "$0" 0 "NETWORK" "Clearing '$IFCE' network session"
	ip addr flush dev "$IFCE"
	ip route del default dev "$IFCE" 2>/dev/null

	if [ "$STOP_MODE" = "full" ]; then
		IS_WIRELESS_INTERFACE "$IFCE" && DISCONNECT_WIRELESS
		ip link set dev "$IFCE" down
	elif IS_WIRELESS_INTERFACE "$IFCE"; then
		# WiFi and Bluetooth share the same hardware on several devices. A normal
		# disconnect must leave that hardware awake so Bluetooth remains usable.
		ip link set dev "$IFCE" up
		DISABLE_POWER_SAVE
	fi

	LOG_INFO "$0" 0 "NETWORK" "Stopping Network Services"
	[ "${MUOS_HALT:-0}" -eq 1 ] || /opt/muos/script/web/service.sh stopall

	LOG_INFO "$0" 0 "NETWORK" "Stopping Keepalive Script"
	killall -9 keepalive.sh 2>/dev/null

	[ "$STOP_MODE" != "full" ] || [ "${MUOS_HALT:-0}" -eq 1 ] || UNLOAD_MODULE
}

DO_STATUS() {
	READ_VAR ACTIVE_PROFILE "config" "network/active"

	CURRENT_STATUS=""
	[ -n "$ACTIVE_PROFILE" ] && [ -f "$NET_STATUS_DIR/$ACTIVE_PROFILE.status" ] &&
		IFS= read -r CURRENT_STATUS <"$NET_STATUS_DIR/$ACTIVE_PROFILE.status"

	IP=$(ip -4 -o addr show dev "$IFCE" | awk '{split($4, a, "/"); print a[1]; exit}')
	IFACE_UP=0
	[ -d "/sys/class/net/$IFCE" ] && IFACE_UP=1

	MOD_LOADED=0
	MODULE_LOADED "$NET_NAME" && MOD_LOADED=1

	WPA_STATE=0
	WPA_RUNNING && WPA_STATE=1

	printf "Interface:\t%s\t(%s)\n" "$IFCE" "$([ "$IFACE_UP" -eq 1 ] && printf "up" || printf "down")"
	printf "Module:\t\t%s\t(%s)\n" "${NET_NAME:-unknown}" "$([ "$MOD_LOADED" -eq 1 ] && printf "loaded" || printf "not loaded")"
	printf "WPA Supplicant:\t%s\n" "$([ "$WPA_STATE" -eq 1 ] && printf "running" || printf "stopped")"
	printf "Active Profile:\t%s\n" "${ACTIVE_PROFILE:-none}"
	printf "IP Address:\t%s\n" "${IP:-none}"
	printf "Status:\t\t%s\n" "${CURRENT_STATUS:-inactive}"

	[ -n "$IP" ] && return 0
	return 1
}

LOG_INFO "$0" 0 "NETWORK" "Bringing Up 'localhost' Network"
ifconfig lo up &

[ "${FACTORY_RESET:-0}" -eq 1 ] && exit 0

RUN_CONNECT() {
	DO_START "$@"
	CONNECT_RC=$?
	rm -f "$NET_CONNECTING"
	return "$CONNECT_RC"
}

case "$1" in
	start) RUN_CONNECT start ;;
	connect) RUN_CONNECT connect "$2" ;;
	stop)
		rm -f "$NET_CONNECTING"
		DO_STOP full
		;;
	disconnect)
		rm -f "$NET_CONNECTING"
		DO_STOP session
		;;
	restart)
		DO_STOP session
		RUN_CONNECT start
		;;
	load) LOAD_MODULE ;;
	unload) UNLOAD_MODULE ;;
	status) DO_STATUS ;;
	*)
		printf "Usage: %s {start|connect <profile>|stop|disconnect|restart|load|unload|status}\n" "$0" >&2
		exit 1
		;;
esac
