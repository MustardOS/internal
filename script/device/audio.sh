#!/bin/sh

. /opt/muos/script/var/audio.sh

[ -z "$1" ] && exit 0

mkdir -p "$MUOS_RUN_DIR"
exec 9>"$MUOS_RUN_DIR/volume.lock"
flock -x 9

READ_VAR MIN "device" "audio/min"
READ_VAR MAX "device" "audio/max"

[ -n "$MIN" ] || MIN=0
[ -n "$MAX" ] || MAX=100

READ_VAR INC "config" "settings/advanced/incvolume"
READ_VAR OVD "config" "settings/advanced/overdrive"

[ -n "$INC" ] || INC=1
[ "$OVD" = "1" ] && MAX=200

CUR=

GET_STATE() {
	AUDIO_VOLUME_STATE
}

NORMALISE_VALUE() {
	VALUE=$1

	[ -n "$VALUE" ] || VALUE=$MIN
	[ "$VALUE" -lt "$MIN" ] && VALUE=$MIN
	[ "$VALUE" -gt "$MAX" ] && VALUE=$MAX
}

SET_CURRENT() {
	NORMALISE_VALUE "$1"

	if [ "$VALUE" = "$CUR" ] || [ "${MUOS_VOLUME_RESTORE:-0}" = "1" ]; then
		AUDIO_FORCE_VOLUME "$VALUE"
	else
		AUDIO_SET_VOLUME "$VALUE"
	fi
	[ "${2:-1}" = "0" ] || AUDIO_SET_MUTE 0

	SET_SAVED_AUDIO_VOLUME "$VALUE"
	[ "${MUOS_VOLUME_RESTORE:-0}" = "1" ] || SAVE_SINK_VOLUME
}

ON_BUILTIN_SINK() {
	BUILTIN_NAME=
	[ -r "$AUDIO_BUILTIN_FILE" ] && read -r BUILTIN_NAME <"$AUDIO_BUILTIN_FILE"
	[ -n "$BUILTIN_NAME" ] && [ "$(CURRENT_SINK_NAME)" = "$BUILTIN_NAME" ]
}

UNMUTE_IF_NEEDED() {
	STATE=$(GET_STATE)
	[ "${STATE#* }" = 0 ] || AUDIO_SET_MUTE 0
}

STEP_CURRENT() {
	STATE=
	ON_BUILTIN_SINK || STATE=$(GET_STATE)

	if [ -n "$STATE" ]; then
		CUR=${STATE% *}
	else
		GET_SAVED_AUDIO_VOLUME >/dev/null
		CUR=$SAVED_VOL
	fi

	SET_CURRENT $((CUR + $1)) 0
	UNMUTE_IF_NEEDED 9>&- </dev/null >/dev/null 2>&1 &
}

VOL_INFO() {
	STATE=$(GET_STATE)
	V=${STATE% *}
	[ -n "$V" ] || V=0
	printf "%s%%\n" "$V"
}

case "$1" in
	U) STEP_CURRENT "$INC" ;;
	D) STEP_CURRENT "-$INC" ;;
	I) VOL_INFO ;;
	[0-9]*) [ "$1" -eq "$1" ] 2>/dev/null && SET_CURRENT "$1" ;;
	*) ;;
esac
