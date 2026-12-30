#!/bin/sh

[ -n "$MUOS_LOG_LOADED" ] || . /opt/muos/script/var/log.sh

READ_VAR FAN_STATE "device" "fan/state"
READ_VAR FAN_MAX "device" "fan/max"
READ_VAR FAN_ZONES "device" "fan/zones"
READ_VAR FAN_OFF "device" "fan/temp_off"
READ_VAR FAN_LOW "device" "fan/temp_min"
READ_VAR FAN_HIGH "device" "fan/temp_max"
READ_VAR FAN_POLL "device" "fan/poll"
FAN_PID_FILE="$MUOS_RUN_DIR/fan.pid"

HOTTEST() {
	HOT=0
	for ZONE in /sys/class/thermal/thermal_zone*; do
		IFS= read -r ZONE_TYPE <"$ZONE/type" 2>/dev/null || continue
		case " $FAN_ZONES " in
			*" $ZONE_TYPE "*) ;;
			*) continue ;;
		esac
		IFS= read -r ZONE_TEMP <"$ZONE/temp" 2>/dev/null || continue
		case "$ZONE_TEMP" in
			'' | *[!0-9]*) continue ;;
		esac
		[ "$ZONE_TEMP" -gt "$HOT" ] && HOT=$ZONE_TEMP
	done
	printf "%s" "$((HOT / 1000))"
}

FAN_LEVEL() {
	TEMP=$1
	[ "$TEMP" -lt "$FAN_OFF" ] && {
		printf "0"
		return
	}
	[ "$TEMP" -lt "$FAN_LOW" ] && TEMP=$FAN_LOW
	[ "$TEMP" -gt "$FAN_HIGH" ] && TEMP=$FAN_HIGH
	SPAN=$((FAN_HIGH - FAN_LOW))
	[ "$SPAN" -gt 0 ] || SPAN=1
	LEVEL=$((1 + (TEMP - FAN_LOW) * (FAN_MAX - 1) / SPAN))
	FLOOR=$(((FAN_MAX + 9) / 10))
	[ "$LEVEL" -lt "$FLOOR" ] && LEVEL=$FLOOR
	[ "$LEVEL" -gt "$FAN_MAX" ] && LEVEL=$FAN_MAX
	printf "%s" "$LEVEL"
}

FAN_LOOP() {
	LAST=
	OFF_COUNT=0
	while :; do
		READ_VAR FAN_SPEED "config" "settings/advanced/fan_speed"
		case "$FAN_SPEED" in
			'' | *[!0-9]*)
				TARGET=$(FAN_LEVEL "$(HOTTEST)")
				if [ "$TARGET" -eq 0 ]; then
					OFF_COUNT=$((OFF_COUNT + 1))
					[ "$OFF_COUNT" -lt 3 ] && [ -n "$LAST" ] && TARGET=$LAST
				else
					OFF_COUNT=0
				fi
				;;
			*)
				OFF_COUNT=0
				TARGET=$(((FAN_SPEED * FAN_MAX + 99) / 100))
				[ "$TARGET" -gt "$FAN_MAX" ] && TARGET=$FAN_MAX
				;;
		esac
		if [ "$TARGET" != "$LAST" ]; then
			printf "%s" "$TARGET" >"$FAN_STATE" 2>/dev/null
			LAST=$TARGET
		fi
		sleep "$FAN_POLL"
	done
}

DO_START() {
	[ -n "$FAN_STATE" ] && [ -w "$FAN_STATE" ] || exit 0
	for VALUE in "$FAN_MAX" "$FAN_OFF" "$FAN_LOW" "$FAN_HIGH" "$FAN_POLL"; do
		case "$VALUE" in
			'' | *[!0-9]*)
				LOG_WARN "$0" 0 "FAN" "Fan settings are incomplete, leaving the fan alone"
				exit 0
				;;
		esac
	done

	DO_STOP
	LOG_INFO "$0" 0 "FAN" "Starting fan control"
	(FAN_LOOP) </dev/null >/dev/null 2>&1 &
	printf "%s" "$!" >"$FAN_PID_FILE"
}

DO_STOP() {
	if [ -f "$FAN_PID_FILE" ]; then
		kill "$(cat "$FAN_PID_FILE")" 2>/dev/null
		rm -f "$FAN_PID_FILE"
	fi
}

case "$1" in
	start)
		DO_START
		;;
	stop)
		DO_STOP
		;;
	restart)
		DO_STOP
		DO_START
		;;
	*)
		printf "Usage: %s {start|stop|restart}\n" "$0" >&2
		exit 1
		;;
esac
