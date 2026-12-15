#!/bin/sh

[ -n "$MUOS_LOG_LOADED" ] || . /opt/muos/script/var/log.sh

READ_VAR HDMI_PATH "device" "screen/hdmi"
BOARD_HDMI=$(BOARD_HAS hdmi && echo 1 || echo 0)

READ_VAR INTERNAL_WIDTH "device" "screen/internal/width"
READ_VAR INTERNAL_HEIGHT "device" "screen/internal/height"

READ_VAR BRIGHT_ADV "config" "settings/advanced/brightness"
READ_VAR BRIGHT_DEF "config" "settings/general/brightness"
READ_VAR BRIGHT_MAX "device" "screen/bright"

HANDHELD_START() {
	SET_VAR "config" "boot/device_mode" "0"

	for SCREEN_MODE in screen mux; do
		SET_VAR "device" "$SCREEN_MODE/width" "$INTERNAL_WIDTH"
		SET_VAR "device" "$SCREEN_MODE/height" "$INTERNAL_HEIGHT"
	done

	/opt/muos/script/device/bright.sh R

	case "$BRIGHT_ADV" in
		3) /opt/muos/script/device/bright.sh "$BRIGHT_MAX" ;;
		2) /opt/muos/script/device/bright.sh 90 ;;
		1) /opt/muos/script/device/bright.sh 35 ;;
		*) /opt/muos/script/device/bright.sh "$BRIGHT_DEF" ;;
	esac
}

# This is the only place the display mode is decided, async init runs alongside it and must leave it alone
DO_START() {
	HDMI_VALUE=0

	if [ "${BOARD_HDMI:-0}" -eq 1 ] && [ -n "$HDMI_PATH" ] && [ -f "$HDMI_PATH" ]; then
		IFS= read -r HDMI_VALUE <"$HDMI_PATH"
	fi

	if [ "$HDMI_VALUE" = "1" ]; then
		SET_VAR "config" "boot/device_mode" "1"

		if ! /opt/muos/script/device/hdmi.sh; then
			LOG_WARN "$0" 0 "BOOTING" "HDMI switch failed, staying on the internal display"
			HANDHELD_START
		fi
	else
		HANDHELD_START
	fi

	/opt/muos/script/mux/audio_sink.sh list >/dev/null 2>&1 || :
}

case "$1" in
	start)
		DO_START
		;;
	stop)
		# Display mode and brightness state is managed at runtime by muOS
		;;
	restart)
		DO_START
		;;
	*)
		printf "Usage: %s {start|stop|restart}\n" "$0" >&2
		exit 1
		;;
esac
