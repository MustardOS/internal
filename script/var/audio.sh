#!/bin/sh

[ -n "${MUOS_AUDIO_LOADED-}" ] && return 0
MUOS_AUDIO_LOADED=1
[ -n "${MUOS_CONFIG_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/config.sh"
[ -n "${MUOS_LOG_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/log.sh"

READ_VAR AUDIO_RATE "device" "audio/rate"
case "$AUDIO_RATE" in
	'' | *[!0-9]*) AUDIO_RATE=44100 ;;
esac

MIXER_INIT=
MIXER_CONTROL=
MIXER_DVOL=

AUDIO_NODE_NAME() {
	[ -n "$1" ] || return 0

	AUDIO_NODE_FOUND=$(pw-dump 2>/dev/null | jq -r --arg want "$1" '
		(map(select(.type == "PipeWire:Interface:Device")) |
			map({key: (.id | tostring), value: .info.props}) | from_entries) as $devices |
		first(
			.[] |
			select(.type == "PipeWire:Interface:Node") |
			(.info.props["node.name"] // "") as $name |
			($devices[(.info.props["device.id"] // -1) | tostring] // {}) as $device |
			(($device["device.name"] // "") | ltrimstr("alsa_card.")) as $card |
			($device["device.sysfs.path"] // "") as $sysfs |
			($name | capture("^(?<kind>alsa_(output|input))\\.") // {kind: ""}).kind as $kind |
			(if $kind != "" and $card != "" and $sysfs != "" and ($name | startswith($kind + "." + $card + "."))
				then $kind + "." + (("/sys" + $sysfs) | gsub("[^A-Za-z0-9-]"; "_")) + ($name | ltrimstr($kind + "." + $card))
				else "" end) as $legacy |
			select($name == $want or $legacy == $want) |
			$name
		) // empty
	' 2>/dev/null)

	printf "%s\n" "${AUDIO_NODE_FOUND:-$1}"
}

ALSA_CARD_FILE="$MUOS_RUN_DIR/alsa_card"
ALSA_VOLUME_FILE="$MUOS_RUN_DIR/alsa_volume"
ALSA_MUTE_FILE="$MUOS_RUN_DIR/alsa_muted"
ALSA_SOFTVOL="MustardOS"

AUDIO_USES_PIPEWIRE() {
	CAPABLE pipewire || return 1
	READ_VAR AUDIO_PIPEWIRE_NODE "device" "audio/pf_internal"
	[ -n "$AUDIO_PIPEWIRE_NODE" ]
}

ALSA_CARD() {
	ALSA_CARD_NUM=
	[ -r "$ALSA_CARD_FILE" ] && IFS= read -r ALSA_CARD_NUM <"$ALSA_CARD_FILE"
	printf "%s\n" "${ALSA_CARD_NUM:-0}"
}

AUDIO_OUTPUT_READY() {
	if AUDIO_USES_PIPEWIRE; then
		wpctl inspect @DEFAULT_AUDIO_SINK@ >/dev/null 2>&1
	else
		amixer -c "$(ALSA_CARD)" sget "$ALSA_SOFTVOL" >/dev/null 2>&1
	fi
}

ALSA_APPLY_VOLUME() {
	if [ "${1:-0}" -le 0 ]; then
		amixer -q -c "$(ALSA_CARD)" sset "$ALSA_SOFTVOL" 0 >/dev/null 2>&1
		return
	fi

	ALSA_DB=$(awk -v p="$1" 'BEGIN { printf "%.2f", 60 * log(p / 100) / log(10) }')
	amixer -q -c "$(ALSA_CARD)" sset "$ALSA_SOFTVOL" -- "${ALSA_DB}dB" >/dev/null 2>&1
}

AUDIO_SET_VOLUME() {
	if AUDIO_USES_PIPEWIRE; then
		wpctl set-volume @DEFAULT_AUDIO_SINK@ "${1}%" >/dev/null 2>&1
		return
	fi

	printf "%s\n" "$1" >"$ALSA_VOLUME_FILE"
	[ -e "$ALSA_MUTE_FILE" ] || ALSA_APPLY_VOLUME "$1"
}

AUDIO_FORCE_VOLUME() {
	if [ "$1" -gt 0 ]; then
		AUDIO_SET_VOLUME "$(($1 - 1))"
	else
		AUDIO_SET_VOLUME 1
	fi

	AUDIO_SET_VOLUME "$1"
}

AUDIO_VOLUME_STATE() {
	if AUDIO_USES_PIPEWIRE; then
		wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null |
			awk '
				{
					for (i = 1; i <= NF; i++) {
						if (v == "" && $i ~ /^[0-9.]+$/) v = int(($i * 100) + 0.5)
					}
					m = /MUTED/ ? 1 : 0
				}
				END { if (v != "") print v, m }
			'
		return
	fi

	[ -r "$ALSA_VOLUME_FILE" ] || return 1
	ALSA_LEVEL=
	IFS= read -r ALSA_LEVEL <"$ALSA_VOLUME_FILE"
	[ -n "$ALSA_LEVEL" ] || return 1
	printf "%s %s\n" "$ALSA_LEVEL" "$([ -e "$ALSA_MUTE_FILE" ] && echo 1 || echo 0)"
}

AUDIO_SET_MUTE() {
	if AUDIO_USES_PIPEWIRE; then
		wpctl set-mute @DEFAULT_AUDIO_SINK@ "$1" >/dev/null 2>&1
		return
	fi

	if [ "$1" = 1 ]; then
		: >"$ALSA_MUTE_FILE"
		ALSA_APPLY_VOLUME 0
	else
		rm -f "$ALSA_MUTE_FILE"
		ALSA_LEVEL=$(AUDIO_VOLUME_STATE | cut -d ' ' -f 1)
		ALSA_APPLY_VOLUME "${ALSA_LEVEL:-$(GET_SAVED_AUDIO_VOLUME)}"
	fi
}

APPLY_AUDIO_MIXER() {
	[ -r "$MUOS_CONF_DEVICE/audio/mixer" ] || return 0

	while IFS= read -r AUDIO_MIXER_LINE || [ -n "$AUDIO_MIXER_LINE" ]; do
		[ -n "$AUDIO_MIXER_LINE" ] || continue
		amixer -q -c "${1:-0}" cset -- "name=${AUDIO_MIXER_LINE%=*}" "${AUDIO_MIXER_LINE##*=}" >/dev/null 2>&1
	done <"$MUOS_CONF_DEVICE/audio/mixer"
}

ENSURE_AUDIO_OUTPUT() {
	AUDIO_CARD="${1:-0}"
	APPLY_AUDIO_MIXER "$AUDIO_CARD"
	READ_VAR AUDIO_PATH "device" "audio/path"

	if [ -n "$AUDIO_PATH" ] && [ -e "$HEADPHONE_FLAG" ]; then
		READ_VAR AUDIO_PATH_HP "device" "audio/path_hp"
		AUDIO_PATH=${AUDIO_PATH_HP:-$AUDIO_PATH}
	fi

	if [ -n "$AUDIO_PATH" ]; then
		amixer -q -c "$AUDIO_CARD" sset "Playback Path" "$AUDIO_PATH" 2>/dev/null
		amixer -q -c "$AUDIO_CARD" sset "Resume Path" ON 2>/dev/null
		amixer -q -c "$AUDIO_CARD" sset Speaker on 2>/dev/null
	fi

	READ_VAR AUDIO_OUTPUTS "device" "audio/outputs"
	READ_VAR AUDIO_OUTPUTS_HP "device" "audio/outputs_hp"
	AUDIO_OUTPUTS_OFF=

	if [ -n "$AUDIO_OUTPUTS_HP" ]; then
		if [ -e "$HEADPHONE_FLAG" ]; then
			AUDIO_OUTPUTS_OFF=$AUDIO_OUTPUTS
			AUDIO_OUTPUTS=$AUDIO_OUTPUTS_HP
		else
			AUDIO_OUTPUTS_OFF=$AUDIO_OUTPUTS_HP
		fi
	fi

	for AUDIO_SWITCH in $AUDIO_OUTPUTS_OFF; do
		amixer -q -c "$AUDIO_CARD" sset "$AUDIO_SWITCH" off 2>/dev/null
	done

	[ -n "$AUDIO_OUTPUTS" ] || return 0

	for AUDIO_SWITCH in $AUDIO_OUTPUTS; do
		AUDIO_STATE=$(amixer -c "$AUDIO_CARD" sget "$AUDIO_SWITCH" 2>/dev/null) || continue
		[ -n "$AUDIO_STATE" ] || continue

		case "$AUDIO_STATE" in
			*"[off]"*)
				LOG_WARN "$0" 0 "PIPEWIRE" "Audio output '$AUDIO_SWITCH' was off, switching it back on"
				amixer -q -c "$AUDIO_CARD" sset "$AUDIO_SWITCH" on 2>/dev/null
				;;
		esac
	done
}

AUDIO_WARMUP() {
	WARMUP_CARD="${1:-0}"
	READ_VAR WARMUP_MS "device" "audio/warmup"
	case "$WARMUP_MS" in
		'' | 0 | *[!0-9]*) return 0 ;;
	esac

	for WARMUP_SWITCH in $(GET_VAR "device" "audio/warmup_off"); do
		amixer -q -c "$WARMUP_CARD" sset "$WARMUP_SWITCH" off 2>/dev/null
	done

	WARMUP_SAMPLES=$((AUDIO_RATE * WARMUP_MS / 1000))
	if [ "${2:-}" = alsa ]; then
		timeout 5 aplay -q -D default -t raw -f S16_LE -r "$AUDIO_RATE" -c 2 -s "$WARMUP_SAMPLES" /dev/zero >/dev/null 2>&1
	else
		timeout 5 pw-play --raw --format s16 --rate "$AUDIO_RATE" --channels 2 -n "$WARMUP_SAMPLES" /dev/zero >/dev/null 2>&1
	fi
}

RESET_MIXER() {
	if [ -z "$MIXER_INIT" ]; then
		MIXER_INIT=1
		READ_VAR MIXER_CONTROL "device" "audio/control"
		READ_VAR MIXER_DVOL "device" "audio/reset_level"
		if [ -z "$MIXER_DVOL" ]; then
			READ_VAR MIXER_DVOL "device" "audio/max"
			[ -n "$MIXER_DVOL" ] || MIXER_DVOL=100
		fi
	fi

	[ -n "$MIXER_CONTROL" ] || return 1
	[ "$MIXER_DVOL" = "skip" ] && return 0

	amixer -c 0 sset "$MIXER_CONTROL" "${MIXER_DVOL}%" unmute >/dev/null 2>&1
	amixer set "Master" unmute >/dev/null 2>&1

	return 0
}

GET_SAVED_AUDIO_VOLUME() {
	READ_VAR SAVED_VOL "config" "settings/general/volume"
	READ_VAR MIN_VOL "device" "audio/min"
	READ_VAR MAX_VOL "device" "audio/max"

	[ -n "$MIN_VOL" ] || MIN_VOL=0
	[ -n "$MAX_VOL" ] || MAX_VOL=100
	[ -n "$SAVED_VOL" ] || SAVED_VOL=$MIN_VOL

	[ "$SAVED_VOL" -lt "$MIN_VOL" ] && SAVED_VOL=$MIN_VOL
	[ "$SAVED_VOL" -gt "$MAX_VOL" ] && SAVED_VOL=$MAX_VOL

	printf "%s\n" "$SAVED_VOL"
}

SET_SAVED_AUDIO_VOLUME() {
	VALUE=$1

	READ_VAR MIN_VOL "device" "audio/min"
	READ_VAR MAX_VOL "device" "audio/max"

	[ -n "$MIN_VOL" ] || MIN_VOL=0
	[ -n "$MAX_VOL" ] || MAX_VOL=100
	[ -n "$VALUE" ] || VALUE=$MIN_VOL

	[ "$VALUE" -lt "$MIN_VOL" ] && VALUE=$MIN_VOL
	[ "$VALUE" -gt "$MAX_VOL" ] && VALUE=$MAX_VOL

	SET_VAR "config" "settings/general/volume" "$VALUE"

	return 0
}

GET_BOOT_AUDIO_VOLUME() {
	READ_VAR CONFIG_SETTINGS_ADVANCED_VOLUME "config" "settings/advanced/volume"
	case "$CONFIG_SETTINGS_ADVANCED_VOLUME" in
		1) printf "0\n" ;;
		2) printf "35\n" ;;
		3)
			READ_VAR BOOT_AUDIO_MAX "device" "audio/max"
			printf "%s\n" "${BOOT_AUDIO_MAX:-100}"
			;;
		*) GET_SAVED_AUDIO_VOLUME ;;
	esac
}

GET_ACTIVE_AUDIO_VOLUME() {
	ACTIVE_AUDIO_VOLUME=$(AUDIO_VOLUME_STATE | cut -d ' ' -f 1)
	[ -n "$ACTIVE_AUDIO_VOLUME" ] || ACTIVE_AUDIO_VOLUME=$(GET_SAVED_AUDIO_VOLUME)
	printf "%s\n" "$ACTIVE_AUDIO_VOLUME"
}

AUDIO_VOLUME_DIR="/opt/muos/share/volume"
AUDIO_BUILTIN_FILE="$MUOS_RUN_DIR/audio_builtin"
HEADPHONE_FLAG="$MUOS_RUN_DIR/headphones"

AUDIO_SINK_SLOT() {
	[ -e "$1" ] && return 1
	/usr/bin/fnv1a "$1"
}

OUTPUT_VOLUME_NAME() {
	OUT_NAME=$1

	if [ -e "$HEADPHONE_FLAG" ] && [ -r "$AUDIO_BUILTIN_FILE" ]; then
		BUILTIN_NAME=
		read -r BUILTIN_NAME <"$AUDIO_BUILTIN_FILE"
		[ -n "$OUT_NAME" ] && [ "$OUT_NAME" = "$BUILTIN_NAME" ] && OUT_NAME="$OUT_NAME (Headphones)"
	fi

	printf "%s\n" "$OUT_NAME"
}

STOP_STRAY_GPTOKEYB() {
	pgrep '^gptokeyb2?$' >/dev/null 2>&1 || return 0

	for GPTK_NAME in gptokeyb gptokeyb2; do
		pgrep "^$GPTK_NAME\$" >/dev/null 2>&1 || continue

		pkill "^$GPTK_NAME\$" 2>/dev/null
		sleep 0.2
		pgrep "^$GPTK_NAME\$" >/dev/null 2>&1 && pkill -9 "^$GPTK_NAME\$" 2>/dev/null

		LOG_WARN "$0" 0 "INPUT" "Stopped $GPTK_NAME left running by the last content"
	done
}

CURRENT_SINK_NAME() {
	READ_VAR IDX "config" "settings/general/audiosink"
	[ -n "$IDX" ] || return 1

	sed -n "$((IDX + 1))p" "$MUOS_RUN_DIR/audio_sinks" 2>/dev/null
}

SAVE_SINK_VOLUME() {
	NAME=$(OUTPUT_VOLUME_NAME "$(CURRENT_SINK_NAME)")
	[ -n "$NAME" ] || return 1

	SLOT=$(AUDIO_SINK_SLOT "$NAME")
	[ -n "$SLOT" ] || return 1

	mkdir -p "$AUDIO_VOLUME_DIR"
	GET_SAVED_AUDIO_VOLUME >"$AUDIO_VOLUME_DIR/$SLOT"

	LOG_INFO "$0" 0 "AUDIOSINK" "Saved volume for '$NAME'"
}

LOAD_SINK_VOLUME() {
	NAME=$1
	[ -n "$NAME" ] || NAME=$(CURRENT_SINK_NAME)
	NAME=$(OUTPUT_VOLUME_NAME "$NAME")
	[ -n "$NAME" ] || return 1

	SLOT=$(AUDIO_SINK_SLOT "$NAME")
	[ -f "$AUDIO_VOLUME_DIR/$SLOT" ] || return 1

	LEVEL=$(cat "$AUDIO_VOLUME_DIR/$SLOT" 2>/dev/null)
	[ -n "$LEVEL" ] || return 1

	SET_SAVED_AUDIO_VOLUME "$LEVEL"

	LOG_INFO "$0" 0 "AUDIOSINK" "Restored volume for '$NAME'"
}

RESTORE_AUDIO_VOLUME() {
	RESET_MIXER
	SAVED_VOL=$(GET_SAVED_AUDIO_VOLUME)

	for _ in 1 2 3 4 5 6 7 8 9 10; do
		AUDIO_OUTPUT_READY && break
		sleep 0.5
	done

	AUDIO_SET_MUTE 0
	MUOS_VOLUME_RESTORE=1 /opt/muos/script/device/audio.sh "$SAVED_VOL"
}

VOLUME_RAMP() {
	DIR="${1:-}"
	TARGET="${2:-}"
	STEP="${3:-5}"
	DELAY="${4:-0.01}"

	READ_VAR POWER_POP "config" "settings/advanced/power_pop"
	[ -n "$POWER_POP" ] || POWER_POP=0

	[ "$POWER_POP" -eq 1 ] && return 0

	case "$DIR" in
		up | down) ;;
		*)
			printf "Usage: VOLUME_RAMP up|down [target%%] [step] [delay]\n" >&2
			return 1
			;;
	esac

	for _ in 1 2 3 4 5 6 7 8 9 10; do
		AUDIO_OUTPUT_READY && break
		sleep 0.5
	done

	CUR_PCT=$(GET_ACTIVE_AUDIO_VOLUME)

	case "$DIR" in
		up)
			[ -z "$TARGET" ] && TARGET=$(GET_SAVED_AUDIO_VOLUME)
			[ "$CUR_PCT" -gt "$TARGET" ] && CUR_PCT="$TARGET"
			AUDIO_SET_MUTE 0

			while [ "$CUR_PCT" -lt "$TARGET" ]; do
				CUR_PCT=$((CUR_PCT + STEP))
				[ "$CUR_PCT" -gt "$TARGET" ] && CUR_PCT="$TARGET"

				AUDIO_SET_VOLUME "$CUR_PCT"
				sleep "$DELAY"
			done
			;;
		down)
			[ -n "$TARGET" ] || TARGET=0

			while [ "$CUR_PCT" -gt "$TARGET" ]; do
				CUR_PCT=$((CUR_PCT - STEP))
				[ "$CUR_PCT" -lt "$TARGET" ] && CUR_PCT="$TARGET"

				AUDIO_SET_VOLUME "$CUR_PCT"
				sleep "$DELAY"
			done

			[ "$TARGET" -eq 0 ] && AUDIO_SET_MUTE 1
			;;
	esac

	return 0
}
