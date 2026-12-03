#!/bin/sh

. /opt/muos/script/var/log.sh

LOG_INFO "$0" 0 "BTSCAN" "Bluetooth scan manager starting"

BT_DIR="$MUOS_CONF_GLOBAL/bluetooth"
BT_SCAN="$BT_DIR/scan"
BT_PAIRED="$BT_DIR/paired"
BT_SCAN_LOCK="$BT_DIR/scan.lock"
BT_SCAN_INFO_DIR="$MUOS_RUN_DIR/bt_scan_info"
BT_SCAN_TIMEOUT=$(GET_VAR "config" "settings/advanced/bt_scan_timeout")
SCAN_TIMEOUT=${BT_SCAN_TIMEOUT:-20}
SHOW_RAW=$(GET_VAR "config" "settings/advanced/bt_raw")
LOCAL_MACS=

mkdir -p "$BT_DIR"

DEVICE_READY() {
	READY_INFO=$(timeout 5 bluetoothctl info "$1" 2>/dev/null)
	READY_CONNECTED=$(printf "%s" "$READY_INFO" | awk -F': ' '/^\tConnected:/ { print $2; exit }')
	READY_PAIRED=$(printf "%s" "$READY_INFO" | awk -F': ' '/^\tPaired:/ { print $2; exit }')
	READY_TRUSTED=$(printf "%s" "$READY_INFO" | awk -F': ' '/^\tTrusted:/ { print $2; exit }')
	READY_SERVICES=$(printf "%s" "$READY_INFO" | awk -F': ' '/^\tServicesResolved:/ { print $2; exit }')

	[ "$READY_CONNECTED" = "yes" ] &&
		[ "$READY_PAIRED" = "yes" ] &&
		[ "$READY_TRUSTED" = "yes" ] &&
		[ "$READY_SERVICES" != "no" ]
}

WAIT_FOR_DEVICE() {
	WAIT_COUNT=0
	READY_COUNT=0
	while [ "$WAIT_COUNT" -lt 20 ]; do
		if DEVICE_READY "$1"; then
			READY_COUNT=$((READY_COUNT + 1))
			[ "$READY_COUNT" -ge 6 ] && return 0
		else
			[ "$READY_COUNT" -gt 0 ] && return 1
			READY_COUNT=0
		fi
		sleep 0.5
		WAIT_COUNT=$((WAIT_COUNT + 1))
	done

	return 1
}

CONNECT_DEVICE() {
	CONNECT_ATTEMPT=0
	while [ "$CONNECT_ATTEMPT" -lt 2 ]; do
		timeout 15 bluetoothctl connect "$1" >/dev/null 2>&1
		WAIT_FOR_DEVICE "$1" && return 0
		CONNECT_ATTEMPT=$((CONNECT_ATTEMPT + 1))
	done

	return 1
}

# Oui oui monsieur
# https://www.linuxnet.ca/ieee/oui.html
OUI_LOOKUP() {
	OUI=$(printf "%s" "$1" | tr '[:lower:]' '[:upper:]' | tr -d ':' | cut -c1-6)
	OUI_FMT=$(printf "%s:%s:%s" \
		"$(printf "%s" "$OUI" | cut -c1-2)" \
		"$(printf "%s" "$OUI" | cut -c3-4)" \
		"$(printf "%s" "$OUI" | cut -c5-6)")

	DB="/opt/muos/share/conf/oui.txt"
	[ -f "$DB" ] || return 1

	VENDOR=$(grep -im1 "^$OUI_FMT" "$DB" | awk '/\(hex\)/{sub(/.*\(hex\)[[:space:]]*/,""); print}')
	[ -n "$VENDOR" ] && printf "%s" "$VENDOR" && return 0

	return 1
}

BT_SCAN_STOP="$BT_DIR/scan.stop"

LOAD_LOCAL_MACS() {
	LOCAL_MACS=$(
		for ADAPTER_ADDRESS in /sys/class/bluetooth/hci*/address; do
			[ -f "$ADAPTER_ADDRESS" ] || continue
			cat "$ADAPTER_ADDRESS" 2>/dev/null
		done
		for ADAPTER_DIR in /var/lib/bluetooth/??:??:??:??:??:??; do
			[ -d "$ADAPTER_DIR" ] && basename "$ADAPTER_DIR"
		done
		timeout 5 bluetoothctl list 2>/dev/null | awk '$1 == "Controller" { print $2 }'
	)
	LOCAL_MACS=$(printf "%s\n" "$LOCAL_MACS" | tr '[:lower:]' '[:upper:]' | sort -u)
}

WRITE_SCAN_RESULTS() {
	TMP_NAMES_FILE="${1:-}"

	TMP_SPECIAL="$BT_DIR/scan_special.tmp.$$"
	TMP_NAMED="$BT_DIR/scan_named.tmp.$$"
	TMP_UNKNOWN="$BT_DIR/scan_unknown.tmp.$$"

	: >"$TMP_SPECIAL"
	: >"$TMP_NAMED"
	: >"$TMP_UNKNOWN"

	CONNECTED_MACS=$(awk '$2 == 1 { print $1 }' "$BT_PAIRED" 2>/dev/null)
	TRUSTED_MACS=$(
		for ADAPTER_DIR in /var/lib/bluetooth/??:??:??:??:??:??/; do
			[ -d "$ADAPTER_DIR" ] || continue
			for DEVICE_DIR in "$ADAPTER_DIR"??:??:??:??:??:??/; do
				INFO="$DEVICE_DIR/info"
				[ -f "$INFO" ] || continue
				grep -q '^Trusted=true' "$INFO" 2>/dev/null || continue
				printf "%s\n" "$(basename "$DEVICE_DIR")"
			done
		done
	)

	awk -F '\t' '
		NF >= 2 {
			name = $0
			sub(/^[^\t]*\t/, "", name)
			latest[$1] = name
		}
		END {
			for (mac in latest) print mac " " latest[mac]
		}
	' "$TMP_NAMES_FILE" 2>/dev/null | while IFS= read -r LINE; do
		MAC=${LINE%% *}
		NAME=${LINE#* }
		[ -z "$MAC" ] && continue
		MAC_UPPER=$(printf "%s" "$MAC" | tr '[:lower:]' '[:upper:]')
		printf "%s\n" "$LOCAL_MACS" | grep -qxF "$MAC_UPPER" 2>/dev/null && continue

		# Skip paired, trusted, and connected devices
		grep -q "^$MAC " "$BT_PAIRED" 2>/dev/null && continue
		printf "%s\n" "$TRUSTED_MACS" | grep -qxF "$MAC" 2>/dev/null && continue
		printf "%s\n" "$CONNECTED_MACS" | grep -qxF "$MAC" 2>/dev/null && continue

		case "$NAME" in
			"" | "$MAC" | \
				[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F] | \
				[0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F])
				[ "${SHOW_RAW:-0}" -eq 1 ] || continue
				VENDOR=$(OUI_LOOKUP "$MAC")
				printf "%s %s\n" "$MAC" "${VENDOR:-$MAC}" >>"$TMP_UNKNOWN"
				;;
			[A-Za-z0-9]*)
				printf "%s %s\n" "$MAC" "$NAME" >>"$TMP_NAMED"
				;;
			*)
				printf "%s %s\n" "$MAC" "$NAME" >>"$TMP_SPECIAL"
				;;
		esac
	done

	TMP_BT_SCAN="$BT_DIR/scan.tmp.$$"
	{
		sort -k2 -f "$TMP_SPECIAL"
		sort -k2 -f "$TMP_NAMED"
		sort -k2 -f "$TMP_UNKNOWN"
	} >"$TMP_BT_SCAN"

	rm -f "$TMP_SPECIAL" "$TMP_NAMED" "$TMP_UNKNOWN"
	mv -f "$TMP_BT_SCAN" "$BT_SCAN"

	COUNT=$(wc -l <"$BT_SCAN" 2>/dev/null)
	LOG_SUCCESS "$0" 0 "BTSCAN" "$(printf "Found %s device(s)" "${COUNT:-0}")"
}

DO_LIST() {
	if [ -f "$BT_SCAN_LOCK" ]; then
		LOCK_PID=$(cat "$BT_SCAN_LOCK" 2>/dev/null)
		if [ -n "$LOCK_PID" ] && kill -0 "$LOCK_PID" 2>/dev/null; then
			LOG_INFO "$0" 0 "BTSCAN" "$(printf "Scan already in progress (PID %s) - signalling stop and waiting" "$LOCK_PID")"
			touch "$BT_SCAN_STOP"

			WAIT_ELAPSED=0
			while [ -f "$BT_SCAN_LOCK" ] && [ "$WAIT_ELAPSED" -lt 8000 ]; do
				sleep 0.2
				WAIT_ELAPSED=$((WAIT_ELAPSED + 200))
			done

			if [ -f "$BT_SCAN_LOCK" ]; then
				LOG_WARN "$0" 0 "BTSCAN" "$(printf "Previous scan (PID %s) did not stop in time - aborting" "$LOCK_PID")"
				exit 1
			fi
		else
			rm -f "$BT_SCAN_LOCK"
		fi
	fi
	printf "%s" "$$" >"$BT_SCAN_LOCK"
	rm -f "$BT_SCAN_STOP"
	mkdir -p "$BT_SCAN_INFO_DIR"
	trap 'rm -f "$BT_SCAN_LOCK" "$BT_SCAN_STOP"' EXIT
	: >"$BT_SCAN"

	LOG_INFO "$0" 0 "BTSCAN" "$(printf "Scan starting (%ss)" "$SCAN_TIMEOUT")"
	timeout 5 bluetoothctl power on >/dev/null 2>&1
	LOAD_LOCAL_MACS

	TMP_NAMES="$BT_DIR/scan_names.tmp.$$"
	: >"$TMP_NAMES"

	# Seed the scan with BlueZ's current cache. Newly observed devices and name
	# changes are merged into this file by the live discovery client below.
	timeout 5 bluetoothctl devices 2>/dev/null | while IFS= read -r LINE; do
		MAC=$(printf "%s" "$LINE" | awk '{ print $2 }')
		NAME=$(printf "%s" "$LINE" | cut -d' ' -f3-)
		[ -n "$MAC" ] && [ -n "$NAME" ] && printf "%s\t%s\n" "$MAC" "$NAME"
	done >>"$TMP_NAMES"

	(
		printf "agent off\nscan on\n"
		while [ ! -f "$BT_SCAN_STOP" ]; do sleep 0.25; done
		printf "scan off\n"
		sleep 0.2
		printf "quit\n"
	) | timeout $((SCAN_TIMEOUT + 8)) bluetoothctl 2>/dev/null |
		awk '{ gsub(/\033\[[0-9;]*m/, ""); gsub(/[\001\002\r]/, ""); print; fflush() }' |
		while IFS= read -r LINE; do
		MAC=""
		NAME=""
		case "$LINE" in
			*"[NEW] Device "*)
				DEVICE_INFO=${LINE#*"[NEW] Device "}
				MAC=${DEVICE_INFO%% *}
				NAME=${DEVICE_INFO#* }
				;;
			*"[CHG] Device "*"Name: "*)
				DEVICE_INFO=${LINE#*"[CHG] Device "}
				MAC=${DEVICE_INFO%% *}
				NAME=${DEVICE_INFO#*"Name: "}
				;;
		esac
		[ -n "$MAC" ] && [ -n "$NAME" ] && [ "$NAME" != "$MAC" ] &&
			printf "%s\t%s\n" "$MAC" "$NAME" >>"$TMP_NAMES"
	done &

	ELAPSED=0
	while [ "$ELAPSED" -lt "$SCAN_TIMEOUT" ] && [ ! -f "$BT_SCAN_STOP" ]; do
		sleep 2
		ELAPSED=$((ELAPSED + 2))
		WRITE_SCAN_RESULTS "$TMP_NAMES"
	done

	touch "$BT_SCAN_STOP"
	wait
	WRITE_SCAN_RESULTS "$TMP_NAMES"
	rm -f "$TMP_NAMES"
	LOG_INFO "$0" 0 "BTSCAN" "Scan finished"
}

DO_STOP() {
	LOG_INFO "$0" 0 "BTSCAN" "Stopping scan"
	touch "$BT_SCAN_STOP"
	STOP_WAIT=0
	while [ -f "$BT_SCAN_LOCK" ] && [ "$STOP_WAIT" -lt 50 ]; do
		sleep 0.1
		STOP_WAIT=$((STOP_WAIT + 1))
	done
	[ ! -f "$BT_SCAN_LOCK" ]
}

DO_CONNECT() {
	MAC="$1"
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTSCAN" "No MAC address provided for connect"
		exit 1
	}

	LOG_INFO "$0" 0 "BTSCAN" "$(printf "Pairing and connecting to '%s'" "$MAC")"

	timeout 5 bluetoothctl power on >/dev/null 2>&1
	timeout 5 bluetoothctl unblock "$MAC" >/dev/null 2>&1
	timeout 30 bluetoothctl --agent NoInputNoOutput pair "$MAC" >/dev/null 2>&1
	BT_RAW=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null)
	IS_PAIRED=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tPaired:/ { print $2; exit }')
	if [ "$IS_PAIRED" != "yes" ]; then
		LOG_WARN "$0" 0 "BTSCAN" "$(printf "Pairing with '%s' failed" "$MAC")"
		"$(dirname "$0")/bt_device.sh" list
		return 1
	fi

	timeout 5 bluetoothctl trust "$MAC" >/dev/null 2>&1

	if CONNECT_DEVICE "$MAC"; then
		LOG_SUCCESS "$0" 0 "BTSCAN" "$(printf "Connected to '%s'" "$MAC")"
		GLYPH_FIRST_CONNECT bluetooth

		BT_ICON=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null | awk -F': ' '/^\tIcon:/ { print $2; exit }')
		case "$BT_ICON" in
			audio-*) "$(dirname "$0")/audio_sink.sh" set-bt "$MAC" & ;;
		esac
	else
		LOG_WARN "$0" 0 "BTSCAN" "$(printf "Connection to '%s' failed readiness verification" "$MAC")"
		"$(dirname "$0")/bt_device.sh" list
		return 1
	fi

	"$(dirname "$0")/bt_device.sh" list "$MAC"
}

DO_INFO() {
	MAC="$1"
	DISPLAY_NAME=${2:-}
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTSCAN" "No MAC address provided for info"
		exit 1
	}

	LOG_INFO "$0" 0 "BTSCAN" "$(printf "Fetching info for '%s'" "$MAC")"

	BT_INFO="$MUOS_RUN_DIR/bt_info"
	MAC_CLEAN=$(printf "%s" "$MAC" | tr ':' '_')
	BT_INFO_CACHE="$BT_SCAN_INFO_DIR/$MAC_CLEAN"
	mkdir -p "$BT_SCAN_INFO_DIR"

	BT_RAW=
	INFO_ATTEMPT=0
	while [ "$INFO_ATTEMPT" -lt 3 ] && [ -z "$BT_RAW" ]; do
		BT_RAW=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null)
		INFO_ATTEMPT=$((INFO_ATTEMPT + 1))
		[ -n "$BT_RAW" ] || sleep 0.2
	done

	if [ -z "$BT_RAW" ]; then
		if [ -s "$BT_INFO_CACHE" ]; then
			cp -f "$BT_INFO_CACHE" "$BT_INFO"
		else
			{
				[ -z "$DISPLAY_NAME" ] || printf "Name: %s\n" "$DISPLAY_NAME"
				printf "Address: %s\nNo additional information available.\n" "$MAC"
			} >"$BT_INFO"
		fi
		return 0
	fi

	BT_INFO_TMP="$BT_INFO.tmp.$$"
	{
		printf "Address: %s\n" "$MAC"

		ICON=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tIcon:/ { print $2; exit }')
		[ -n "$ICON" ] && printf "Type:    %s\n" "$ICON"

		RSSI=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tRSSI:/ { print $2; exit }')
		[ -n "$RSSI" ] && printf "Signal:  %s dBm\n" "$RSSI"

		PAIRED=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tPaired:/ { print $2; exit }')
		[ -n "$PAIRED" ] && printf "Paired:  %s\n" "$PAIRED"

		TRUSTED=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tTrusted:/ { print $2; exit }')
		[ -n "$TRUSTED" ] && printf "Trusted: %s\n" "$TRUSTED"

		CONNECTED=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tConnected:/ { print $2; exit }')
		[ -n "$CONNECTED" ] && printf "Connected: %s\n" "$CONNECTED"
	} >"$BT_INFO_TMP"

	if grep -qE '^(Type|Signal):' "$BT_INFO_TMP" 2>/dev/null; then
		mv -f "$BT_INFO_TMP" "$BT_INFO"
		cp -f "$BT_INFO" "$BT_INFO_CACHE"
	elif [ -s "$BT_INFO_CACHE" ]; then
		rm -f "$BT_INFO_TMP"
		cp -f "$BT_INFO_CACHE" "$BT_INFO"
	else
		mv -f "$BT_INFO_TMP" "$BT_INFO"
		if grep -qE '^(Paired|Trusted|Connected):' "$BT_INFO" 2>/dev/null; then
			cp -f "$BT_INFO" "$BT_INFO_CACHE"
		fi
	fi

	LOG_SUCCESS "$0" 0 "BTSCAN" "$(printf "Device info written to '%s'" "$BT_INFO")"
}

case "${1:-}" in
	list) DO_LIST ;;
	stop) DO_STOP ;;
	connect) DO_CONNECT "$2" ;;
	info) DO_INFO "$2" "${3:-}" ;;
	*)
		printf "Usage: %s {list|stop|connect <mac>|info <mac> [name]}\n" "$0"
		exit 1
		;;
esac
