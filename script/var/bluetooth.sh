#!/bin/sh

[ -n "${MUOS_BLUETOOTH_LOADED-}" ] && return 0
MUOS_BLUETOOTH_LOADED=1
[ -n "${MUOS_LOG_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/log.sh"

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
		CONNECT_ERROR=$(timeout 15 bluetoothctl connect "$1" 2>&1 | sed -n 's/^.*Failed to connect: *//p')
		WAIT_FOR_DEVICE "$1" && return 0
		LOG_WARN "$0" 0 "BLUETOOTH" "Connection to '$1' failed: ${CONNECT_ERROR:-it did not stay connected}"
		CONNECT_ATTEMPT=$((CONNECT_ATTEMPT + 1))
	done

	return 1
}
