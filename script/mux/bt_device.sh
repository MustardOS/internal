#!/bin/sh

. /opt/muos/script/var/log.sh
. /opt/muos/script/var/service.sh

LOG_INFO "$0" 0 "BTDEVICE" "Bluetooth device management starting"

BT_DIR="$MUOS_CONF_GLOBAL/bluetooth"
BT_PAIRED="$BT_DIR/paired"
BT_DEVICE_LOCK="$BT_DIR/device.lock"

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

APPEND_MANAGED_DEVICE() {
	INFO_MAC=$1
	INFO_FALLBACK=${2:-}
	grep -q "^$INFO_MAC " "$TMP_BT_PAIR" 2>/dev/null && return 0

	INFO_RAW=$(timeout 5 bluetoothctl info "$INFO_MAC" 2>/dev/null)
	INFO_PAIRED=$(printf "%s" "$INFO_RAW" | awk -F': ' '/^\tPaired:/ { print $2; exit }')
	INFO_TRUSTED=$(printf "%s" "$INFO_RAW" | awk -F': ' '/^\tTrusted:/ { print $2; exit }')
	[ "$INFO_PAIRED" = "yes" ] || [ "$INFO_TRUSTED" = "yes" ] || return 1

	INFO_ALIAS=$(printf "%s" "$INFO_RAW" | awk -F': ' '/^\tAlias:/ { print $2; exit }')
	INFO_NAME=$(printf "%s" "$INFO_RAW" | awk -F': ' '/^\tName:/ { print $2; exit }')
	INFO_NAME=${INFO_ALIAS:-${INFO_NAME:-${INFO_FALLBACK:-$INFO_MAC}}}
	INFO_MAC_CLEAN=$(printf "%s" "$INFO_MAC" | tr ':' '_')
	if [ -f "$BT_DIR/alias_$INFO_MAC_CLEAN" ]; then
		INFO_OUR_ALIAS=$(cat "$BT_DIR/alias_$INFO_MAC_CLEAN" 2>/dev/null)
		[ -n "$INFO_OUR_ALIAS" ] && INFO_NAME=$INFO_OUR_ALIAS
	fi

	INFO_CONNECTED=$(printf "%s" "$INFO_RAW" | awk -F': ' '/^\tConnected:/ { print $2; exit }')
	[ "$INFO_CONNECTED" = "yes" ] && INFO_CONNECTED=1 || INFO_CONNECTED=0
	printf "%s %d %s\n" "$INFO_MAC" "$INFO_CONNECTED" "$INFO_NAME" >>"$TMP_BT_PAIR"
}

DO_LIST() {
	REQUIRED_MAC=${1:-}
	case "$REQUIRED_MAC" in
		"") ;;
		??:??:??:??:??:??) ;;
		*) LOG_ERROR "$0" 0 "BTDEVICE" "Invalid required device address"; return 1 ;;
	esac

	if [ -f "$BT_DEVICE_LOCK" ]; then
		LOCK_PID=$(cat "$BT_DEVICE_LOCK" 2>/dev/null)
		if [ -n "$LOCK_PID" ] && kill -0 "$LOCK_PID" 2>/dev/null; then
			LOG_INFO "$0" 0 "BTDEVICE" "$(printf "Waiting for device list process %s" "$LOCK_PID")"
			LOCK_WAIT=0
			while [ -f "$BT_DEVICE_LOCK" ] && kill -0 "$LOCK_PID" 2>/dev/null && [ "$LOCK_WAIT" -lt 100 ]; do
				sleep 0.1
				LOCK_WAIT=$((LOCK_WAIT + 1))
			done
			if [ -f "$BT_DEVICE_LOCK" ] && kill -0 "$LOCK_PID" 2>/dev/null; then
				LOG_WARN "$0" 0 "BTDEVICE" "Device list remained busy"
				return 1
			fi
			[ -n "$REQUIRED_MAC" ] || return 0
		fi
		rm -f "$BT_DEVICE_LOCK"
	fi
	printf "%s" "$$" >"$BT_DEVICE_LOCK"
	trap 'rm -f "$BT_DEVICE_LOCK"' EXIT
	LOG_INFO "$0" 0 "BTDEVICE" "Listing paired Bluetooth devices"

	if ! timeout 3 bluetoothctl show >/dev/null 2>&1; then
		LOG_WARN "$0" 0 "BTDEVICE" "bluetoothd not ready - skipping list update"
		return 0
	fi

	CONNECTED_MACS=$(timeout 5 bluetoothctl devices Connected 2>/dev/null | awk '{ print $2 }')

	TMP_BT_PAIR="$BT_DIR/paired.tmp.$$"
	: >"$TMP_BT_PAIR"

	{
		timeout 5 bluetoothctl devices Paired 2>/dev/null
		timeout 5 bluetoothctl devices Trusted 2>/dev/null
	} | awk '!seen[$2]++' | while IFS= read -r LINE; do
		MAC=$(printf "%s" "$LINE" | awk '{ print $2 }')
		NAME=$(printf "%s" "$LINE" | cut -d' ' -f3-)

		[ -z "$MAC" ] && continue

		# Reject the devices own controller MAC address...
		case "$MAC" in
			??:??:??:??:??:??) ;;
			*) continue ;;
		esac

		# Skip "Modalias" companion entries that sometimes get created
		case "$NAME" in Modalias:*) continue ;; esac
		[ -z "$NAME" ] && NAME="$MAC"

		MAC_CLEAN=$(printf "%s" "$MAC" | tr ':' '_')
		ALIAS_FILE="$BT_DIR/alias_$MAC_CLEAN"
		if [ -f "$ALIAS_FILE" ]; then
			OUR_ALIAS=$(cat "$ALIAS_FILE" 2>/dev/null)
			[ -n "$OUR_ALIAS" ] && NAME="$OUR_ALIAS"
		fi

		CONNECTED=0
		if printf "%s\n" "$CONNECTED_MACS" | grep -qxF "$MAC" 2>/dev/null; then
			CONNECTED=1
		fi

		printf "%s %d %s\n" "$MAC" "$CONNECTED" "$NAME" >>"$TMP_BT_PAIR"
	done

	# Device addresses are the identity. Equal display names are valid and must
	# remain as separate pairings (for example, multiple identical controllers).

	if [ ! -s "$TMP_BT_PAIR" ]; then
		for ADAPTER_DIR in /var/lib/bluetooth/??:??:??:??:??:??/; do
			[ -d "$ADAPTER_DIR" ] || continue
			for DEVICE_DIR in "$ADAPTER_DIR"??:??:??:??:??:??/; do
				INFO_FILE="$DEVICE_DIR/info"
				[ -f "$INFO_FILE" ] || continue
				grep -qE '^(Paired|Trusted)=true' "$INFO_FILE" 2>/dev/null || continue
				DEV_MAC=$(basename "$DEVICE_DIR")
				DEV_NAME=$(awk '/^\[/{f=0} /^\[General\]/{f=1} f && /^Name=/{sub(/^[^=]+=/, ""); print; exit}' "$INFO_FILE" 2>/dev/null)
				[ -z "$DEV_NAME" ] && DEV_NAME="$DEV_MAC"
				case "$DEV_NAME" in Modalias:*) continue ;; esac
				MAC_CLEAN=$(printf "%s" "$DEV_MAC" | tr ':' '_')
				if [ -f "$BT_DIR/alias_$MAC_CLEAN" ]; then
					OUR_ALIAS=$(cat "$BT_DIR/alias_$MAC_CLEAN" 2>/dev/null)
					[ -n "$OUR_ALIAS" ] && DEV_NAME="$OUR_ALIAS"
				fi
				CONNECTED=0
				printf "%s\n" "$CONNECTED_MACS" | grep -qxF "$DEV_MAC" 2>/dev/null && CONNECTED=1
				printf "%s %d %s\n" "$DEV_MAC" "$CONNECTED" "$DEV_NAME" >>"$TMP_BT_PAIR"
			done
		done
	fi

	if [ -f "$BT_PAIRED" ]; then
		while IFS=' ' read -r CACHED_MAC _ CACHED_NAME; do
			case "$CACHED_MAC" in
				??:??:??:??:??:??) APPEND_MANAGED_DEVICE "$CACHED_MAC" "$CACHED_NAME" || true ;;
			esac
		done <"$BT_PAIRED"
	fi

	[ -z "$REQUIRED_MAC" ] || APPEND_MANAGED_DEVICE "$REQUIRED_MAC" || true

	COUNT=$(wc -l <"$TMP_BT_PAIR" 2>/dev/null || printf 0)
	mv -f "$TMP_BT_PAIR" "$BT_PAIRED"
	if [ "${COUNT:-0}" -eq 0 ]; then
		LOG_WARN "$0" 0 "BTDEVICE" "No managed devices found"
	else
		LOG_SUCCESS "$0" 0 "BTDEVICE" "$(printf "Found %s managed device(s); list written to '%s'" "$COUNT" "$BT_PAIRED")"
	fi
}

DO_CONNECT() {
	MAC="$1"
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTDEVICE" "No MAC address provided for connect"
		exit 1
	}

	LOG_INFO "$0" 0 "BTDEVICE" "$(printf "Connecting to '%s'" "$MAC")"

	# The adapter is not always powered on after boot so ensure it is awake!
	timeout 5 bluetoothctl power on >/dev/null 2>&1
	timeout 5 bluetoothctl unblock "$MAC" >/dev/null 2>&1

	BT_INFO=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null)
	IS_PAIRED=$(printf "%s" "$BT_INFO" | awk -F': ' '/^\tPaired:/ { print $2; exit }')
	if [ "${IS_PAIRED}" != "yes" ]; then
		timeout 30 bluetoothctl --agent NoInputNoOutput pair "$MAC" >/dev/null 2>&1
		BT_INFO=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null)
		IS_PAIRED=$(printf "%s" "$BT_INFO" | awk -F': ' '/^\tPaired:/ { print $2; exit }')
		if [ "$IS_PAIRED" != "yes" ]; then
			LOG_WARN "$0" 0 "BTDEVICE" "$(printf "Pairing with '%s' failed" "$MAC")"
			DO_LIST
			return 1
		fi
	fi

	timeout 5 bluetoothctl trust "$MAC" >/dev/null 2>&1

	if CONNECT_DEVICE "$MAC"; then
		LOG_SUCCESS "$0" 0 "BTDEVICE" "$(printf "Connected to '%s'" "$MAC")"
		GLYPH_FIRST_CONNECT bluetooth

		MAC_CLEAN=$(printf "%s" "$MAC" | tr ':' '_')
		STORED_TYPE=$(cat "$BT_DIR/type_$MAC_CLEAN" 2>/dev/null)
		IS_AUDIO=0
		if [ -n "$STORED_TYPE" ]; then
			case "$STORED_TYPE" in audio-*) IS_AUDIO=1 ;; esac
		else
			BT_ICON=$(printf "%s" "$BT_INFO" | awk -F': ' '/^\tIcon:/ { print $2; exit }')
			case "$BT_ICON" in audio-*) IS_AUDIO=1 ;; esac
		fi

		if [ "$IS_AUDIO" -eq 1 ]; then
			"$(dirname "$0")/audio_sink.sh" set-bt "$MAC" &
		fi
	else
		LOG_WARN "$0" 0 "BTDEVICE" "$(printf "Connection to '%s' failed readiness verification" "$MAC")"
		DO_LIST
		return 1
	fi

	DO_LIST "$MAC"
}

DO_DISCONNECT() {
	MAC="$1"
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTDEVICE" "No MAC address provided for disconnect"
		exit 1
	}

	LOG_INFO "$0" 0 "BTDEVICE" "$(printf "Disconnecting from '%s'" "$MAC")"

	MAC_CLEAN=$(printf "%s" "$MAC" | tr ':' '_')
	STORED_TYPE=$(cat "$BT_DIR/type_$MAC_CLEAN" 2>/dev/null)

	IS_AUDIO=0

	if [ -n "$STORED_TYPE" ]; then
		case "$STORED_TYPE" in audio-*) IS_AUDIO=1 ;; esac
	else
		BT_ICON=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null | awk -F': ' '/^\tIcon:/ { print $2; exit }')
		case "$BT_ICON" in audio-*) IS_AUDIO=1 ;; esac
	fi

	if timeout 5 bluetoothctl disconnect "$MAC" >/dev/null 2>&1; then
		LOG_SUCCESS "$0" 0 "BTDEVICE" "$(printf "Disconnected from '%s'" "$MAC")"
	else
		LOG_WARN "$0" 0 "BTDEVICE" "$(printf "Disconnect from '%s' timed out or failed; continuing" "$MAC")"
	fi

	# Trusted devices autoreconnect themselves so block until the user reconnects
	# so if we manually disconnect just block the device, it will clear on reboot
	# or a device restart...
	timeout 5 bluetoothctl block "$MAC" >/dev/null 2>&1

	[ "$IS_AUDIO" -eq 1 ] && "$(dirname "$0")/audio_sink.sh" set-builtin &

	DO_LIST
}

DO_FORGET() {
	MAC="$1"
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTDEVICE" "No MAC address provided for forget"
		exit 1
	}

	LOG_INFO "$0" 0 "BTDEVICE" "$(printf "Forgetting device '%s'" "$MAC")"

	MAC_CLEAN=$(printf "%s" "$MAC" | tr ':' '_')

	# Check if this is an audio device BEFORE removing the type file so the
	# audio sink can be reverted regardless of bt_monitor disconnect timing
	IS_AUDIO=0
	STORED_TYPE=$(cat "$BT_DIR/type_$MAC_CLEAN" 2>/dev/null)
	if [ -n "$STORED_TYPE" ]; then
		case "$STORED_TYPE" in audio-*) IS_AUDIO=1 ;; esac
	else
		BT_ICON=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null | awk -F': ' '/^\tIcon:/ { print $2; exit }')
		case "$BT_ICON" in audio-*) IS_AUDIO=1 ;; esac
	fi

	timeout 5 bluetoothctl untrust "$MAC" >/dev/null 2>&1
	if ! timeout 5 bluetoothctl disconnect "$MAC" >/dev/null 2>&1; then
		LOG_WARN "$0" 0 "BTDEVICE" "The Bluetooth device was already disconnected or did not respond"
	fi
	if ! timeout 5 bluetoothctl remove "$MAC" >/dev/null 2>&1; then
		LOG_WARN "$0" 0 "BTDEVICE" "BlueZ did not confirm removal of the Bluetooth device"
	fi

	for ADAPTER_DIR in /var/lib/bluetooth/??:??:??:??:??:??/; do
		[ -d "${ADAPTER_DIR}${MAC}" ] && rm -rf "${ADAPTER_DIR}${MAC}"
	done

	rm -f "$BT_DIR/alias_$MAC_CLEAN" "$BT_DIR/type_$MAC_CLEAN"

	if [ -f "$BT_PAIRED" ]; then
		TMP="$BT_DIR/paired.tmp.$$"
		if ! grep -v "^$MAC " "$BT_PAIRED" >"$TMP" 2>/dev/null; then
			: >"$TMP"
		fi
		mv -f "$TMP" "$BT_PAIRED"
	fi

	# Revert audio routing to the built-in sink — bt_monitor's disconnect
	# handler cannot be relied on here because the type file is deleted above
	[ "$IS_AUDIO" -eq 1 ] && "$(dirname "$0")/audio_sink.sh" set-builtin >/dev/null 2>&1 &

	LOG_SUCCESS "$0" 0 "BTDEVICE" "$(printf "Device '%s' removed" "$MAC")"
}

DO_INFO() {
	MAC="$1"
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTDEVICE" "No MAC address provided for info"
		exit 1
	}

	LOG_INFO "$0" 0 "BTDEVICE" "$(printf "Fetching info for '%s'" "$MAC")"

	BT_INFO_FILE="$BT_DIR/device_info"
	BT_RAW=$(timeout 5 bluetoothctl info "$MAC" 2>/dev/null)

	{
		ALIAS=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tAlias:/ { print $2; exit }')
		NAME=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tName:/ { print $2; exit }')
		MAC_CLEAN_INFO=$(printf "%s" "$MAC" | tr ':' '_')
		OUR_ALIAS=$(cat "$BT_DIR/alias_$MAC_CLEAN_INFO" 2>/dev/null)

		printf "Name: %s\n" "${OUR_ALIAS:-${ALIAS:-${NAME:-$MAC}}}"

		ICON=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tIcon:/ { print $2; exit }')
		CLASS=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tClass:/ { print $2; exit }')
		UUIDS=$(printf "%s" "$BT_RAW" | sed -n 's/^\tUUID:.*(\([0-9a-f-]*\)).*/\1/p' | cut -c1-8 | sort -u | tr '\n' ' ')

		[ -n "$ICON" ] && printf "Icon: %s\n" "$ICON"
		[ -n "$CLASS" ] && printf "Class: %s\n" "$CLASS"
		[ -n "$UUIDS" ] && printf "UUIDs: %s\n" "$UUIDS"

		CONNECTED=$(printf "%s" "$BT_RAW" | awk -F': ' '/^\tConnected:/ { print $2; exit }')
		[ -n "$CONNECTED" ] && printf "Connected: %s\n" "$CONNECTED"

		BATTERY=$(printf "%s" "$BT_RAW" | awk -F'[()]' '/^\tBattery Percentage:/ { print $2 "%"; exit }')

		if [ -z "$BATTERY" ]; then
			MAC_CLEAN=$(printf "%s" "$MAC" | tr -d ':')
			for PS_DIR in /sys/class/power_supply/*; do
				case "$PS_DIR" in
					*"$MAC_CLEAN"* | *"$MAC"*)
						CAP=$(cat "$PS_DIR/capacity" 2>/dev/null)
						[ -n "$CAP" ] && BATTERY="${CAP}%" && break
						;;
				esac
			done
		fi

		[ -n "$BATTERY" ] && printf "Battery: %s\n" "$BATTERY"
	} >"$BT_INFO_FILE"

	LOG_SUCCESS "$0" 0 "BTDEVICE" "$(printf "Device info written to '%s'" "$BT_INFO_FILE")"
}

DO_ALIAS() {
	MAC="$1"
	[ -z "$MAC" ] && {
		LOG_ERROR "$0" 0 "BTDEVICE" "No MAC address provided for alias"
		exit 1
	}

	ALIAS="$2"
	[ -z "$ALIAS" ] && {
		LOG_ERROR "$0" 0 "BTDEVICE" "No alias provided for alias"
		exit 1
	}

	LOG_INFO "$0" 0 "BTDEVICE" "$(printf "Setting alias for '%s' to '%s'" "$MAC" "$ALIAS")"

	MAC_CLEAN=$(printf "%s" "$MAC" | tr ':' '_')
	printf "%s" "$ALIAS" >"$BT_DIR/alias_$MAC_CLEAN"

	HCI_DEV=$(hciconfig 2>/dev/null | awk -F: '/^hci[0-9]/ { print $1; exit }')
	HCI_DEV="${HCI_DEV:-hci0}"

	timeout 2 busctl set-property org.bluez "/org/bluez/$HCI_DEV/dev_$MAC_CLEAN" \
		org.bluez.Device1 Alias s "$ALIAS" 2>/dev/null

	LOG_SUCCESS "$0" 0 "BTDEVICE" "$(printf "Alias saved for '%s'" "$MAC")"
}

case "${1:-}" in
	list) DO_LIST "${2:-}" ;;
	connect) DO_CONNECT "$2" ;;
	disconnect) DO_DISCONNECT "$2" ;;
	forget) DO_FORGET "$2" ;;
	info) DO_INFO "$2" ;;
	alias) DO_ALIAS "$2" "$3" ;;
	*)
		printf "Usage: %s {list|connect <mac>|disconnect <mac>|forget <mac>|info <mac>|alias <mac> <name>}\n" "$0"
		exit 1
		;;
esac
