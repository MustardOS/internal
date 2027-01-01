#!/bin/sh

. /opt/muos/script/var/audio.sh

SWITCH_OUTPUT_VOLUME() {
	WANT=$1
	FIRST=$2

	HAVE=0
	[ -e "$HEADPHONE_FLAG" ] && HAVE=1
	[ "$WANT" -eq "$HAVE" ] && [ "$FIRST" -eq 0 ] && return 0

	BUILTIN_NAME=$(cat "$AUDIO_BUILTIN_FILE" 2>/dev/null)
	ON_BUILTIN=0
	[ -n "$BUILTIN_NAME" ] && [ "$(CURRENT_SINK_NAME)" = "$BUILTIN_NAME" ] && ON_BUILTIN=1

	[ "$ON_BUILTIN" -eq 1 ] && [ "$FIRST" -eq 0 ] && SAVE_SINK_VOLUME

	if [ "$WANT" -eq 1 ]; then
		: >"$HEADPHONE_FLAG"
	else
		rm -f "$HEADPHONE_FLAG"
	fi

	[ "$ON_BUILTIN" -eq 1 ] || return 0

	if LOAD_SINK_VOLUME; then
		AUDIO_SET_VOLUME "$(GET_SAVED_AUDIO_VOLUME)"
	else
		SAVE_SINK_VOLUME
	fi
}

JACK_FIRST=1
READ_VAR JACK_CTL "device" "audio/jack_ctl"
READ_VAR PATH_CTL "device" "audio/path_ctl"
READ_VAR PATH_HP "device" "audio/path_hp"
READ_VAR PATH_SPK "device" "audio/path_spk"
READ_VAR PATH_MUTE "device" "audio/path_mute"

SET_JACK_PATH() {
	JACK_STATE=$(amixer -c 0 cget iface=CARD,name="$JACK_CTL" 2>/dev/null) || return 1

	JACK_ON=1
	JACK_OFF=0
	READ_VAR DEVICE_AUDIO_JACK_INVERTED "device" "audio/jack_inverted"
	if [ "$DEVICE_AUDIO_JACK_INVERTED" = 1 ]; then
		JACK_ON=0
		JACK_OFF=1
	fi

	case "$JACK_STATE" in
		*": values=on"*) HP_IN=$JACK_ON ;;
		*": values=off"*) HP_IN=$JACK_OFF ;;
		*) return 1 ;;
	esac

	OUTPUT=$PATH_SPK
	[ "$HP_IN" -eq 1 ] && OUTPUT=$PATH_HP
	SWITCH_OUTPUT_VOLUME "$HP_IN" "$JACK_FIRST"
	JACK_FIRST=0

	[ -n "$PATH_CTL" ] || return 0
	CURRENT_PATH=$(amixer -c 0 sget "$PATH_CTL" 2>/dev/null) || return 1
	case "$CURRENT_PATH" in
		*"Item0: '$OUTPUT'"*) return 0 ;;
	esac

	amixer -q -c 0 sset "$PATH_CTL" "$OUTPUT" >/dev/null 2>&1 || return 1
}

case "$1" in
	watch)
		[ -n "$JACK_CTL" ] || exit 0

		while true; do
			while ! SET_JACK_PATH; do
				sleep 0.2
			done
			{
				alsactl monitor hw:0 2>/dev/null &
				while :; do
					sleep 5
					echo tick
				done
			} | while IFS= read -r _; do
				SET_JACK_PATH
			done
			sleep 1
		done
		;;
	0 | 1)
		SWITCH_OUTPUT_VOLUME "$1" "${2:-0}"

		read -r JACK_FILE JACK_HP JACK_SPK <<EOF
$(GET_VAR "device" "audio/jack_write")
EOF
		if [ -n "$JACK_FILE" ]; then
			[ "$1" -eq 1 ] || JACK_HP=$JACK_SPK
			printf '%s' "$JACK_HP" >"$JACK_FILE"
		fi

		[ -z "$(GET_VAR "device" "audio/outputs_hp")" ] || ENSURE_AUDIO_OUTPUT "$(cat "$ALSA_CARD_FILE" 2>/dev/null)"

		[ -n "$PATH_CTL" ] && [ -z "$JACK_CTL" ] || exit 0

		if [ "$1" -eq 1 ]; then
			amixer -q -c 0 sset "$PATH_CTL" "$PATH_HP"
		else
			amixer -q -c 0 sset "$PATH_CTL" "$PATH_SPK"
		fi

		[ -n "$PATH_MUTE" ] || exit 0
		amixer -q -c 0 cset "name=$PATH_MUTE" 1
		amixer -q -c 0 cset "name=$PATH_MUTE" 0
		;;
	wake)
		[ -n "$PATH_CTL" ] && [ -n "$PATH_MUTE" ] || exit 0

		PATH_NOW=$PATH_SPK
		PATH_OTHER=$PATH_HP
		if [ -e "$HEADPHONE_FLAG" ]; then
			PATH_NOW=$PATH_HP
			PATH_OTHER=$PATH_SPK
		fi

		amixer -q -c 0 cset "name=$PATH_MUTE" 1
		amixer -q -c 0 sset "$PATH_CTL" "$PATH_OTHER"
		amixer -q -c 0 sset "$PATH_CTL" "$PATH_NOW"
		amixer -q -c 0 cset "name=$PATH_MUTE" 0
		;;
esac
