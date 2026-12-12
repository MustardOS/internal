#!/bin/sh

[ -n "$MUOS_RUNTIME_LOADED" ] || . /opt/muos/script/var/runtime.sh

BT_STATE="$MUOS_RUN_DIR/bluetooth_state"
BT_CONF="$MUOS_SHARE_DIR/conf/bluetooth.conf"

SET_STATE() {
	printf '%s\n' "$1" >"$BT_STATE.tmp" && mv -f "$BT_STATE.tmp" "$BT_STATE"
}

case "${1:-start}" in
	start | restart)
		if IN_SAFE_MODE || ! CAPABLE bluetooth; then
			SET_STATE unavailable
			exit 0
		fi
		;;
esac

BOARD_NAME=$(GET_VAR "device" "board/name")
BT_ATTACH=$(GET_VAR "device" "bluetooth/attach")
BT_MODULE=$(GET_VAR "device" "bluetooth/module")
BT_WAKE=$(GET_VAR "device" "bluetooth/wake")
BT_BUILTIN=$(GET_VAR "device" "bluetooth/builtin")
BT_SHARED_WIFI=$(GET_VAR "device" "bluetooth/shared_wifi")
BT_XR_MAC=$(GET_VAR "device" "bluetooth/xr_mac")
HCI_NAME=rtk_hciattach
[ -z "$BT_ATTACH" ] || HCI_NAME=$(basename "${BT_ATTACH%% *}")

BT_DAEMON="/usr/libexec/bluetooth/bluetoothd"

HCI_PID="$MUOS_RUN_DIR/hciattach.pid"
BT_PID="$MUOS_RUN_DIR/bluetoothd.pid"

TIMEOUT=7000
INTERVAL=100
HCI_ATTEMPTS=3

PROC_RUNNING() {
	pidof "$1" >/dev/null 2>&1
}

HCI_READY() {
	[ -d "/sys/class/bluetooth/hci0" ] || return 1
	timeout 2 hciconfig hci0 >/dev/null 2>&1
}

BLUETOOTHD_READY() {
	timeout 2 bluetoothctl show >/dev/null 2>&1
}

WAIT_UNTIL() {
	COND_FN="$1"
	ELAPSED=0

	while [ "$ELAPSED" -lt "$TIMEOUT" ]; do
		"$COND_FN" && return 0
		sleep 0.1
		ELAPSED=$((ELAPSED + INTERVAL))
	done

	return 1
}

STOP_PROC() {
	NAME="$1"
	PIDFILE="$2"

	if [ -r "$PIDFILE" ]; then
		PID=$(cat "$PIDFILE" 2>/dev/null)
		if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
			LOG_DEBUG "$0" 0 "BLUETOOTH" "$(printf "Stopping '%s' (PID: %s)" "$NAME" "$PID")"
			kill -15 "$PID" 2>/dev/null
			STOP_WAIT=0
			while kill -0 "$PID" 2>/dev/null && [ "$STOP_WAIT" -lt 10 ]; do
				sleep 0.05
				STOP_WAIT=$((STOP_WAIT + 1))
			done
			kill -0 "$PID" 2>/dev/null && kill -9 "$PID" 2>/dev/null
		fi
		rm -f "$PIDFILE"
	elif PROC_RUNNING "$NAME"; then
		LOG_DEBUG "$0" 0 "BLUETOOTH" "$(printf "Stopping '%s' by name" "$NAME")"
		pkill -15 "$NAME" 2>/dev/null
	fi
}

ATTACH_HCI() {
	STOP_PROC "$HCI_NAME" "$HCI_PID"
	rfkill unblock bluetooth 2>/dev/null

	[ -n "$BT_ATTACH" ] || return 1

	[ -z "$BT_MODULE" ] || modprobe -q "$BT_MODULE" 2>/dev/null
	[ -z "$BT_WAKE" ] || printf "1" >"$BT_WAKE" 2>/dev/null
	$BT_ATTACH >/dev/null 2>&1 &
	printf "%s" "$!" >"$HCI_PID"
}

DO_START() {
	SET_STATE starting

	if [ -z "$BT_ATTACH" ] && [ "$BT_BUILTIN" != 1 ]; then
		LOG_INFO "$0" 0 "BLUETOOTH" "$(printf "No Bluetooth HCI attachment needed for board '%s'" "$BOARD_NAME")"
		SET_STATE unavailable
		return 0
	fi

	if [ "$BT_SHARED_WIFI" = 1 ]; then
		NET_NAME=$(GET_VAR "device" "network/name")
		HAS_NETWORK=$(BOARD_HAS network && echo 1 || echo 0)
		if [ "${HAS_NETWORK:-0}" -ne 0 ] && [ -n "$NET_NAME" ]; then
			LOG_INFO "$0" 0 "BLUETOOTH" "Preparing shared wireless hardware..."
			if ! /opt/muos/script/init/async/S02network.sh load; then
				LOG_WARN "$0" 0 "BLUETOOTH" "Shared wireless hardware did not initialise"
			fi
		fi
	fi

	if [ -n "$BT_XR_MAC" ]; then
		LOG_INFO "$0" 0 "BLUETOOTH" "Unblocking Bluetooth hardware (xradio variant)"
		rfkill unblock all 2>/dev/null
		sleep 1
		if [ ! -f "$BT_XR_MAC" ]; then
			WIFI_IFACE=$(GET_VAR "device" "network/iface_active")
			[ -n "$WIFI_IFACE" ] || WIFI_IFACE=$(GET_VAR "device" "network/iface")
			WIFI_MAC=$(cat "/sys/class/net/$WIFI_IFACE/address" 2>/dev/null)
			if [ -n "$WIFI_MAC" ]; then
				FIRST_HEX=$(printf "%s" "$WIFI_MAC" | cut -d: -f1)
				REST=$(printf "%s" "$WIFI_MAC" | cut -d: -f2-)
				LOCAL_FIRST=$(printf "%02x" "$((0x$FIRST_HEX | 0x02))")
				BT_MAC_SPACE=$(printf "%s %s" "$LOCAL_FIRST" "$(printf "%s" "$REST" | tr ':' ' ')")
				mkdir -p "$(dirname "$BT_XR_MAC")"
				printf "%s\n" "$BT_MAC_SPACE" >"$BT_XR_MAC"
				LOG_INFO "$0" 0 "BLUETOOTH" "$(printf "Created XR829 BT MAC config: %s" "$BT_MAC_SPACE")"
			else
				LOG_WARN "$0" 0 "BLUETOOTH" "$(printf "Cannot derive BT MAC: %s address not available" "${WIFI_IFACE:-wireless interface}")"
			fi
		fi
	fi

	if [ -n "$BT_ATTACH" ]; then
		HCI_ATTEMPT=0
		while ! HCI_READY && [ "$HCI_ATTEMPT" -lt "$HCI_ATTEMPTS" ]; do
			HCI_ATTEMPT=$((HCI_ATTEMPT + 1))
			LOG_INFO "$0" 0 "BLUETOOTH" "$(printf "Attaching HCI device with '%s' (attempt %s/%s)" "$BT_ATTACH" "$HCI_ATTEMPT" "$HCI_ATTEMPTS")"
			ATTACH_HCI || break
			WAIT_UNTIL HCI_READY && break
			sleep 0.5
		done
	else
		WAIT_UNTIL HCI_READY || true
	fi

	if ! HCI_READY; then
		LOG_WARN "$0" 0 "BLUETOOTH" "HCI device did not initialise after retries"
		STOP_PROC "$HCI_NAME" "$HCI_PID"
		SET_STATE unavailable
		return 1
	fi
	LOG_SUCCESS "$0" 0 "BLUETOOTH" "HCI device ready"

	if [ ! -x "$BT_DAEMON" ]; then
		LOG_WARN "$0" 0 "BLUETOOTH" "$(printf "bluetoothd not found at '%s' - skipping" "$BT_DAEMON")"
		SET_STATE unavailable
		return 0
	fi

	if PROC_RUNNING bluetoothd && ! BLUETOOTHD_READY; then
		STOP_PROC "bluetoothd" "$BT_PID"
	fi

	if PROC_RUNNING bluetoothd; then
		LOG_INFO "$0" 0 "BLUETOOTH" "bluetoothd already running"
	else
		mkdir -p /var/lib/bluetooth

		LOG_INFO "$0" 0 "BLUETOOTH" "Starting bluetoothd"
		if [ -r "$BT_CONF" ]; then
			"$BT_DAEMON" -n -d -f "$BT_CONF" >/dev/null 2>&1 &
		else
			"$BT_DAEMON" -n -d >/dev/null 2>&1 &
		fi
		printf "%s" "$!" >"$BT_PID"
	fi

	LOG_SUCCESS "$0" 0 "BLUETOOTH" "Bluetooth stack started"

	(
		if ! WAIT_UNTIL BLUETOOTHD_READY; then
			LOG_WARN "$0" 0 "BLUETOOTH" "bluetoothd did not respond within timeout"
			SET_STATE unavailable
			exit 0
		fi

		POWER_ATTEMPT=0
		while [ "$POWER_ATTEMPT" -lt 3 ]; do
			POWER_ATTEMPT=$((POWER_ATTEMPT + 1))
			timeout 5 bluetoothctl power on >/dev/null 2>&1 && break
			sleep 0.5
		done
		if [ "$POWER_ATTEMPT" -ge 3 ] && ! timeout 5 bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
			LOG_WARN "$0" 0 "BLUETOOTH" "HCI device could not be powered"
			SET_STATE unavailable
			exit 0
		fi
		/opt/muos/script/mux/bt_device.sh list
		/opt/muos/script/mux/bt_monitor.sh start
		SET_STATE ready
		LOG_SUCCESS "$0" 0 "BLUETOOTH" "Bluetooth is ready"
	) &
}

DO_STOP() {
	LOG_INFO "$0" 0 "BLUETOOTH" "Stopping Bluetooth stack"
	rm -f "$BT_STATE"

	/opt/muos/script/mux/bt_monitor.sh stop

	if [ "${MUOS_HALT:-0}" -eq 1 ]; then
		STOP_PROC "bluetoothd" "$BT_PID" &
		STOP_PROC "$HCI_NAME" "$HCI_PID" &
		wait
	else
		STOP_PROC "bluetoothd" "$BT_PID"
		STOP_PROC "$HCI_NAME" "$HCI_PID"
	fi
	rfkill block bluetooth 2>/dev/null
	[ -z "$BT_MODULE" ] || modprobe -qr "$(basename "${BT_MODULE%.ko}")" 2>/dev/null
	sleep 0.1

	LOG_SUCCESS "$0" 0 "BLUETOOTH" "Bluetooth stack stopped"
}

case "${1:-}" in
	start) DO_START ;;
	stop) DO_STOP ;;
	restart)
		DO_STOP
		DO_START
		;;
	*)
		printf "Usage: %s {start|stop|restart}\n" "$0" >&2
		exit 1
		;;
esac
