#!/bin/sh

. /opt/muos/script/var/config.sh
. /opt/muos/script/var/log.sh

CHECK_INTERVAL=20
FAIL_LIMIT=3

PID_FILE="$MUOS_RUN_DIR/keepalive.pid"
NETWORK_SCRIPT=/opt/muos/script/init/async/S02network.sh

READ_VAR IFCE "device" "network/iface_active"
[ -n "$IFCE" ] || IFCE=$(GET_VAR "device" "network/iface")
[ -n "$IFCE" ] || exit 0

LINK_UP() {
	ip -4 -o addr show dev "$IFCE" 2>/dev/null | grep -q ' inet ' || return 1
	[ "$IFCE" = "eth0" ] && return 0

	[ "$(timeout 3 wpa_cli -i "$IFCE" status 2>/dev/null | sed -n 's/^wpa_state=//p')" = "COMPLETED" ]
}

(
	MY_PID=$$
	printf '%s\n' "$MY_PID" >"$PID_FILE"

	READ_VAR PROFILE "config" "network/active"
	FAILS=0

	while :; do
		sleep "$CHECK_INTERVAL"
		[ "$(cat "$PID_FILE" 2>/dev/null)" = "$MY_PID" ] || exit 0

		if LINK_UP; then
			FAILS=0
			READ_VAR ACTIVE "config" "network/active"
			[ -n "$ACTIVE" ] && PROFILE=$ACTIVE
			continue
		fi

		FAILS=$((FAILS + 1))
		[ "$FAILS" -lt "$FAIL_LIMIT" ] && continue
		FAILS=0

		READ_VAR CONFIG_SETTINGS_NETWORK_MONITOR "config" "settings/network/monitor"
		if [ "$CONFIG_SETTINGS_NETWORK_MONITOR" -eq 1 ] && [ -n "$PROFILE" ]; then
			LOG_WARN "$0" 0 "NETWORK" "Network link lost, connecting to '$PROFILE' again"
			# A successful connection starts a new keepalive, which takes over through the pid file
			"$NETWORK_SCRIPT" connect "$PROFILE" && exit 0
			LOG_WARN "$0" 0 "NETWORK" "Reconnecting failed, trying again later"
		else
			LOG_WARN "$0" 0 "NETWORK" "Network link lost, leaving wpa_supplicant to reconnect"
		fi
	done
) </dev/null >/dev/null 2>&1 &
