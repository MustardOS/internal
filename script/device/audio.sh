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

NOTIFY_RETROARCH_VOLUME() {
	[ -n "$3" ] && [ "$1" != "$2" ] || return 0
	RA_VOLUME=${STATE% *}
	[ "$RA_VOLUME" = "$1" ] || return 0
	READ_VAR FOREGROUND "system" "foreground_process"
	[ "$FOREGROUND" = retroarch ] || return 0
	[ "$(cat "$MUOS_RUN_DIR/volume.hud" 2>/dev/null)" = "$3" ] || return 0
	sleep 0.08
	[ "$(cat "$MUOS_RUN_DIR/volume.hud" 2>/dev/null)" = "$3" ] || return 0
	READ_VAR RA_SAVED "config" "settings/general/volume"
	[ "$RA_SAVED" = "$1" ] || return 0
	READ_VAR FOREGROUND "system" "foreground_process"
	[ "$FOREGROUND" = retroarch ] || return 0

	RA_PORT=$(awk -F '=' '
		/^[[:space:]]*network_cmd_enable[[:space:]]*=/ { enabled = $2 }
		/^[[:space:]]*network_cmd_port[[:space:]]*=/ { port = $2 }
		END {
			gsub(/[[:space:]\"]/, "", enabled)
			gsub(/[[:space:]\"]/, "", port)
			if (enabled == "true" && port ~ /^[0-9]+$/ && port + 0 > 0 && port + 0 <= 65535) print port
		}
	' "$MUOS_SHARE_DIR/info/config/retroarch.cfg" 2>/dev/null)
	[ -n "$RA_PORT" ] || return 0

	netstat -ulnp 2>/dev/null | awk -v port="$RA_PORT" '
		$1 == "udp" && ($4 == "0.0.0.0:" port || $4 == "127.0.0.1:" port) && $NF ~ /^[0-9]+\/retroarch$/ { found = 1 }
		END { exit !found }
	' || return 0

	case "$RA_VOLUME" in '' | *[!0-9]*) return 0 ;; esac
	READ_VAR RA_SAVED "config" "settings/general/volume"
	[ "$RA_SAVED" = "$RA_VOLUME" ] || return 0
	[ "$(cat "$MUOS_RUN_DIR/volume.hud" 2>/dev/null)" = "$3" ] || return 0
	/usr/bin/bash --noprofile --norc -c 'printf "SHOW_MSG Volume %s%%\n" "$1" >"/dev/udp/127.0.0.1/$2"' _ "$RA_VOLUME" "$RA_PORT" 2>/dev/null || :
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

	NORMALISE_VALUE $((CUR + $1))
	STEP_VALUE=$VALUE
	SET_CURRENT "$STEP_VALUE" 0
	# Publish while holding volume.lock. Equal levels in one burst are distinct steps.
	HUD_STEP=
	if [ "${MUOS_VOLUME_RESTORE:-0}" != 1 ] && [ "$STEP_VALUE" != "$CUR" ]; then
		HUD_STEP="$$ $STEP_VALUE"
		printf '%s\n' "$HUD_STEP" > "$MUOS_RUN_DIR/volume.hud.new" &&
			mv -f "$MUOS_RUN_DIR/volume.hud.new" "$MUOS_RUN_DIR/volume.hud" || HUD_STEP=
	fi
	{
		UNMUTE_IF_NEEDED
		NOTIFY_RETROARCH_VOLUME "$STEP_VALUE" "$CUR" "$HUD_STEP"
	} 9>&- </dev/null >/dev/null 2>&1 &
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
