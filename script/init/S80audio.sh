#!/bin/sh

[ -n "$MUOS_AUDIO_LOADED" ] || . /opt/muos/script/var/audio.sh

READ_VAR PF_INTERNAL "device" "audio/pf_internal"
READ_VAR PF_EXTERNAL "device" "audio/pf_external"

READ_VAR SPEAKER_GPIO "device" "audio/speaker_gpio"

SPEAKER_GPIO_PATH="/sys/class/gpio/gpio${SPEAKER_GPIO}"

BOARD_HDMI=$(BOARD_HAS hdmi && echo 1 || echo 0)
if [ "${BOARD_HDMI:-0}" -eq 1 ]; then
	READ_VAR HDMI_PATH "device" "screen/hdmi"
	HDMI_VALUE=0
	[ -n "$HDMI_PATH" ] && [ -f "$HDMI_PATH" ] && IFS= read -r HDMI_VALUE <"$HDMI_PATH"

	case "$HDMI_VALUE" in
		1) BOOT_CONSOLE_MODE=1 ;;
		*) BOOT_CONSOLE_MODE=0 ;;
	esac
else
	READ_VAR BOOT_CONSOLE_MODE "config" "boot/device_mode"
fi

READ_VAR ADV_VOL "config" "settings/advanced/volume"
READ_VAR ADV_OD "config" "settings/advanced/overdrive"
READ_VAR ADV_AR "config" "settings/advanced/audio_ready"

DBUS_SOCKET="/run/dbus/system_bus_socket"

XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run}
PIPEWIRE_RUNTIME_DIR=${PIPEWIRE_RUNTIME_DIR:-$XDG_RUNTIME_DIR}
PW_SOCKET="${PIPEWIRE_RUNTIME_DIR}/pipewire-0"

TIMEOUT=3000
INTERVAL=100

if [ "${BOOT_CONSOLE_MODE:-0}" -eq 1 ]; then
	NODE_TIMEOUT=10000
else
	NODE_TIMEOUT=$TIMEOUT
fi

SOCKET_READY() {
	[ -S "$PW_SOCKET" ] || return 1
	pw-cli info 0 >/dev/null 2>&1
}

PROC_RUNNING() {
	pidof "$1" >/dev/null 2>&1
}

WAIT_UNTIL() {
	COND_FN="$1"
	ARG="$2"
	ELAPSED=0

	while [ "$ELAPSED" -lt "$TIMEOUT" ]; do
		"$COND_FN" "$ARG" && return 0
		sleep 0.1
		ELAPSED=$((ELAPSED + INTERVAL))
	done

	return 1
}

WAIT_PROC_GONE() {
	NAME=$1
	ELAPSED=0

	while PROC_RUNNING "$NAME"; do
		[ "$ELAPSED" -ge "$TIMEOUT" ] && return 1
		sleep 0.02
		ELAPSED=$((ELAPSED + 20))
	done

	return 0
}

RESTORE_CONF() {
	SRC=$1
	DST=$2

	[ -f "$SRC" ] || return 1
	[ -f "$DST" ] && cmp -s "$SRC" "$DST" && return 0

	cp -f "$SRC" "$DST"
}

PRIME_AUDIO_OUTPUT() {
	command -v aplay >/dev/null 2>&1 || return 1
	aplay -q -D "${PRIME_DEVICE:-pipewire}" -t raw -f S16_LE -r "$AUDIO_RATE" -c 2 -s $((AUDIO_RATE * 5)) /dev/zero >/dev/null 2>&1 &
	AUDIO_PRIME_PID=$!
	sleep 0.5
	kill -0 "$AUDIO_PRIME_PID" 2>/dev/null
}

SETUP_SPEAKER_AMP() {
	[ -n "$SPEAKER_GPIO" ] || return 0

	if [ ! -d "$SPEAKER_GPIO_PATH" ]; then
		printf "%s\n" "$SPEAKER_GPIO" >/sys/class/gpio/export 2>/dev/null || return 1

		AMP_WAIT=0
		while [ ! -d "$SPEAKER_GPIO_PATH" ] && [ "$AMP_WAIT" -lt 20 ]; do
			sleep 0.01
			AMP_WAIT=$((AMP_WAIT + 1))
		done
	fi

	[ -w "$SPEAKER_GPIO_PATH/direction" ] || return 1
	printf "low\n" >"$SPEAKER_GPIO_PATH/direction" 2>/dev/null || {
		printf "out\n" >"$SPEAKER_GPIO_PATH/direction" 2>/dev/null || return 1
		printf "0\n" >"$SPEAKER_GPIO_PATH/value" 2>/dev/null || return 1
	}
}

ENABLE_DEVICE_AMP() {
	RUN_DEVICE_SCRIPT amp.sh start || LOG_WARN "$0" 0 "PIPEWIRE" "Unable to initialise the device amplifier"
}

SET_SPEAKER_AMP() {
	[ -n "$SPEAKER_GPIO" ] || return 0
	[ -w "$SPEAKER_GPIO_PATH/value" ] || return 1
	printf "%s\n" "$1" >"$SPEAKER_GPIO_PATH/value"
}

DEFAULT_SINK_IS_INTERNAL() {
	[ -n "$PF_INTERNAL" ] || return 1
	DEFAULT_SINK_NAME=$(wpctl inspect @DEFAULT_AUDIO_SINK@ 2>/dev/null |
		sed -n 's/.*node\.name = "\([^"]*\)".*/\1/p' | head -1)
	[ "$DEFAULT_SINK_NAME" = "$(AUDIO_NODE_NAME "$PF_INTERNAL")" ]
}

GET_TARGET_NODE() {
	if [ "${BOOT_CONSOLE_MODE:-0}" -eq 1 ]; then
		printf "%s\n" "$PF_EXTERNAL"
	else
		printf "%s\n" "$PF_INTERNAL"
	fi
}

GET_NODE_ID() {
	TARGET_NAME=$1

	pw-dump 2>/dev/null |
		jq -r --arg name "$TARGET_NAME" '
			first(
				.[] |
				select(.type == "PipeWire:Interface:Node") |
				select(.info.props["node.name"] == $name) |
				.id
			) // empty
		' 2>/dev/null
}

NODE_VISIBLE() {
	[ -n "$(GET_NODE_ID "$1")" ]
}

USB_CARD_PRESENT() {
	grep -qi "usb" /proc/asound/cards 2>/dev/null
}

GET_SINK_ROW() {
	WANT_USB=$2

	pw-dump 2>/dev/null |
		jq -r --arg want "$1" --arg usb "$WANT_USB" '
			(map(select(.type == "PipeWire:Interface:Device")) |
				map({key: (.id | tostring), value: .info.props}) | from_entries) as $devices |
			(first(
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
				select($want != "" and ($name == $want or $legacy == $want)) |
				$name
			) // $want) as $name |
			(($name | capture("^(?<card>alsa_output\\.[^.]*)\\.") // {card: ""}).card) as $card |
			[
				.[] |
				select(.type == "PipeWire:Interface:Node") |
				select(.info.props["media.class"] == "Audio/Sink") |
				{
					id: (.id | tostring),
					name: (.info.props["node.name"] // ""),
					card: (.info.props["api.alsa.card.name"] // ""),
					path: (.info.props["api.alsa.path"] // ""),
					desc: (.info.props["node.description"] // .info.props["node.name"] // "Unknown")
				} |
				. + { label: (if ((.name + .path + .card) | ascii_downcase | contains("hdmi")) then "HDMI Audio" else .desc end) }
			] as $sink |
			first(
				$sink[] |
				select(
					if $usb == "1"
					then (.name | startswith("alsa_output.usb-")) or (.card | ascii_downcase | contains("usb"))
					elif $usb == "any"
					then (.name | startswith("alsa_output.")) and ((.name | startswith("alsa_output.usb-")) | not) and (.label != "HDMI Audio")
					else .name == $name or ($card != "" and $card != $name and (.name | startswith($card + ".")))
					end
				)
			) // empty |
			[.id, (if .name == $name then "1" else "0" end), .label] | join("\t")
		' 2>/dev/null
}

SAVE_SINK_NODE() {
	/opt/muos/script/mux/audio_sink.sh save-node "$1" ||
		LOG_WARN "$0" 0 "PIPEWIRE" "Unable to save the selected default audio node"
}

WAIT_FOR_SINK() {
	MATCH_NAME=$1
	WANT_USB=$2
	BUDGET=$3

	SINK_ELAPSED=0
	while [ "$SINK_ELAPSED" -lt "$BUDGET" ]; do
		SINK_ROW=$(GET_SINK_ROW "$MATCH_NAME" "$WANT_USB")

		if [ -n "$SINK_ROW" ]; then
			DEF_ID=$(printf "%s" "$SINK_ROW" | cut -f1)
			DEF_EXACT=$(printf "%s" "$SINK_ROW" | cut -f2)
			DEF_LABEL=$(printf "%s" "$SINK_ROW" | cut -f3-)
			return 0
		fi

		sleep 0.1
		SINK_ELAPSED=$((SINK_ELAPSED + INTERVAL))
	done

	return 1
}

DBUS_READY() {
	[ -S "$DBUS_SOCKET" ]
}

GET_BOOT_RUNTIME_PERCENT() {
	if [ "${BOOT_CONSOLE_MODE:-0}" -eq 1 ]; then
		[ "${ADV_OD:-0}" -eq 1 ] && printf "200\n" || printf "100\n"
	else
		GET_BOOT_AUDIO_VOLUME
	fi
}

APPLY_AUDIO_SUSPEND() {
	WP_MIN=$1
	READ_VAR ADV_AS "config" "settings/advanced/audio_suspend"

	WP5_SUSPEND="/usr/share/wireplumber/wireplumber.conf.d/70-muos-audio-suspend.conf"
	WP4_SUSPEND="/usr/share/wireplumber/main.lua.d/70-muos-audio-suspend.lua"

	if [ "${ADV_AS:-1}" -eq 1 ]; then
		if [ "${WP_MIN:-0}" -ge 5 ]; then
			cat >"$WP5_SUSPEND" <<'EOF'
monitor.alsa.rules = [
  {
    matches = [ { media.class = "Audio/Sink" } ]
    actions = {
      update-props = {
        node.pause-on-idle              = true
        node.always-process             = false
        session.suspend-timeout-seconds = 10
        dither.noise                    = 1
      }
    }
  }
]
EOF
			rm -f "$WP4_SUSPEND"
		else
			cat >"$WP4_SUSPEND" <<'EOF'
rules = {
  {
    matches = {
      {
        { "media.class", "matches", "Audio/Sink" },
      },
    },
    apply_properties = {
      ["node.pause-on-idle"] = true,
      ["node.always-process"] = false,
      ["session.suspend-timeout-seconds"] = 10,
      ["dither.noise"] = 1,
    },
  },
}

for _, rule in ipairs(rules) do
  table.insert(alsa_monitor.rules, rule)
end
EOF
			rm -f "$WP5_SUSPEND"
		fi
	else
		rm -f "$WP5_SUSPEND" "$WP4_SUSPEND"
	fi
}

INSTALL_WIREPLUMBER_CONF() {
	WP_MINOR=
	for WP_LIB in /usr/lib/libwireplumber-*.so /usr/lib/libwireplumber-*.so.*; do
		[ -e "$WP_LIB" ] || continue

		WP_SOV=${WP_LIB##*/libwireplumber-}
		WP_SOV=${WP_SOV%%.so*}

		case "$WP_SOV" in
			*.*)
				WP_MINOR=${WP_SOV#*.}
				WP_MINOR=${WP_MINOR%%.*}
				;;
			*) WP_MINOR= ;;
		esac

		case "$WP_MINOR" in
			'' | *[!0-9]*) WP_MINOR= ;;
			*) break ;;
		esac
	done

	[ -n "$WP_MINOR" ] || WP_MINOR=$(wireplumber --version 2>/dev/null |
		awk 'match($0, /[0-9]+\.[0-9]+\.[0-9]+/) { s=substr($0, RSTART, RLENGTH); split(s, a, "."); print a[2]; exit }')

	case "$WP_MINOR" in
		'' | *[!0-9]*) WP_MINOR=0 ;;
	esac

	if [ "${WP_MINOR:-0}" -ge 5 ]; then
		# WirePlumber 5+
		RESTORE_CONF "$DEVICE_CONTROL_DIR/wireplumber.conf" \
			"/usr/share/wireplumber/wireplumber.conf.d/60-muos-wireplumber.conf"
	else
		# WirePlumber 4
		RESTORE_CONF "$DEVICE_CONTROL_DIR/wireplumber.lua" \
			"/usr/share/wireplumber/main.lua.d/60-muos-wireplumber.lua"

		RESTORE_CONF "$MUOS_SHARE_DIR/conf/rootfs/bluetooth.lua" \
			"/usr/share/wireplumber/bluetooth.lua.d/50-bluez-config.lua"
	fi

	APPLY_AUDIO_SUSPEND "${WP_MINOR:-0}"
}

STOP_PROC() {
	NAME=$1

	if PROC_RUNNING "$NAME"; then
		pkill -15 -x "$NAME" 2>/dev/null
		WAIT_PROC_GONE "$NAME" || pkill -9 -x "$NAME" 2>/dev/null
	fi
}

START_PIPEWIRE() {
	INSTALL_WIREPLUMBER_CONF

	if SOCKET_READY; then
		LOG_WARN "$0" 0 "PIPEWIRE" "PipeWire already running and socket is ready"
	else
		if PROC_RUNNING pipewire; then
			LOG_WARN "$0" 0 "PIPEWIRE" "PipeWire process exists but socket is not ready; restarting"
			STOP_PROC pipewire
		fi

		LOG_INFO "$0" 0 "PIPEWIRE" "Starting PipeWire (runtime: $PIPEWIRE_RUNTIME_DIR)"
		PIPEWIRE_RUNTIME_DIR="$PIPEWIRE_RUNTIME_DIR" \
			XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
			chrt -f 88 pipewire -c "$MUOS_SHARE_DIR/conf/pipewire.conf" >/dev/null 2>&1 &
		MEMORY_RANK system "$!"
	fi

	if PROC_RUNNING wireplumber; then
		LOG_WARN "$0" 0 "PIPEWIRE" "WirePlumber already running"
	else
		LOG_INFO "$0" 0 "PIPEWIRE" "Starting WirePlumber..."
		PIPEWIRE_RUNTIME_DIR="$PIPEWIRE_RUNTIME_DIR" \
			XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
			DBUS_SESSION_BUS_ADDRESS="unix:path=/run/dbus/system_bus_socket" \
			wireplumber >/dev/null 2>&1 &
		MEMORY_RANK system "$!"
	fi

	return 0
}

CONFIRM_VOLUME() {
	sleep 2

	STATE=$(AUDIO_VOLUME_STATE)
	WANT=$(GET_SAVED_AUDIO_VOLUME)
	[ -n "$STATE" ] && [ "${STATE% *}" != "$WANT" ] || return 0

	LOG_WARN "$0" 0 "PIPEWIRE" "Volume moved to ${STATE% *}% after start, restoring $WANT%"
	MUOS_VOLUME_RESTORE=1 /opt/muos/script/device/audio.sh "$WANT"
}

FINALISE_AUDIO() {
	USE_SAVED=${1:-0}
	TARGET_NAME=$(GET_TARGET_NODE)
	RUNTIME_PERCENT=$(GET_BOOT_RUNTIME_PERCENT)

	if [ "$USE_SAVED" -eq 1 ]; then
		SAVED_VOL=$(GET_SAVED_AUDIO_VOLUME)
		APPLY_VOL=$SAVED_VOL
	else
		SAVED_VOL=$(GET_BOOT_AUDIO_VOLUME)
		SET_SAVED_AUDIO_VOLUME "$SAVED_VOL"
		APPLY_VOL=${RUNTIME_PERCENT:-$SAVED_VOL}
	fi

	ALLOW_USB=0
	[ "${BOOT_CONSOLE_MODE:-0}" -ne 1 ] && USB_CARD_PRESENT && ALLOW_USB=1

	DEF_ID=
	DEF_LABEL=

	if [ "$ALLOW_USB" -eq 1 ]; then
		WAIT_FOR_SINK "" 1 "$((NODE_TIMEOUT / 2))" ||
			LOG_WARN "$0" 0 "PIPEWIRE" "USB audio card present but no sink appeared, using the configured output"
	fi

	if [ -z "$DEF_ID" ] && WAIT_FOR_SINK "$TARGET_NAME" 0 "$NODE_TIMEOUT" &&
		[ "$DEF_EXACT" = 1 ] && [ "${BOOT_CONSOLE_MODE:-0}" -ne 1 ]; then
		printf "%s\n" "$DEF_LABEL" >"$AUDIO_BUILTIN_FILE"
	fi

	if [ -z "$DEF_ID" ] && WAIT_FOR_SINK "" any 1; then
		LOG_WARN "$0" 0 "PIPEWIRE" "Target node '$TARGET_NAME' did not appear, using built-in output '$DEF_LABEL'"
	fi

	if [ -z "$DEF_ID" ]; then
		LOG_WARN "$0" 0 "PIPEWIRE" "Target node '$TARGET_NAME' not ready after timeout"
		ENABLE_DEVICE_AMP
		SET_VAR "device" "audio/ready" "1"

		if [ "${WP_MINOR:-0}" -ge 5 ]; then
			WPCTL_VOL=$(awk "BEGIN { printf \"%.2f\", ${APPLY_VOL}/100 }")
			wpctl set-volume @DEFAULT_AUDIO_SINK@ "$WPCTL_VOL" >/dev/null 2>&1
		else
			wpctl set-volume @DEFAULT_AUDIO_SINK@ "${APPLY_VOL}%" >/dev/null 2>&1
		fi
		wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 >/dev/null 2>&1

		return 1
	fi

	SINK_CHOSEN=0
	if wpctl set-default "$DEF_ID" >/dev/null 2>&1; then
		SINK_CHOSEN=1
		[ "$USE_SAVED" -eq 0 ] || SAVE_SINK_NODE "$DEF_ID"
	else
		LOG_WARN "$0" 0 "PIPEWIRE" "Unable to set default node '$DEF_ID'"
	fi

	case "$ADV_VOL" in
		1 | 2 | 3) ;;
		*)
			if [ -n "$DEF_LABEL" ] && LOAD_SINK_VOLUME "$DEF_LABEL"; then
				SAVED_VOL=$(GET_SAVED_AUDIO_VOLUME)
			fi
			;;
	esac

	APPLY_VOL=${RUNTIME_PERCENT:-$SAVED_VOL}
	AUDIO_FORCE_VOLUME "$APPLY_VOL"

	ENABLE_DEVICE_AMP
	sleep 0.1
	wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 >/dev/null 2>&1

	SET_VAR "device" "audio/ready" "1"

	if [ "$USE_SAVED" -eq 0 ] && [ "$SINK_CHOSEN" -eq 1 ]; then
		SAVE_SINK_NODE "$DEF_ID" </dev/null >/dev/null 2>&1 &
	fi

	LOG_SUCCESS "$0" 0 "PIPEWIRE" "Audio finalised (node=$DEF_ID, volume=$APPLY_VOL%)"
	[ "${BOOT_CONSOLE_MODE:-0}" -eq 1 ] || CONFIRM_VOLUME >/dev/null 2>&1 &
	return 0
}

DO_START() {
	SET_VAR "device" "audio/ready" "0"
	SET_SAVED_AUDIO_VOLUME "$(GET_BOOT_AUDIO_VOLUME)"

	RUN_DEVICE_SCRIPT amp.sh stop
	SETUP_SPEAKER_AMP || LOG_WARN "$0" 0 "PIPEWIRE" "Unable to initialise the speaker amplifier"

	LOG_INFO "$0" 0 "PIPEWIRE" "Restoring Default Sound System"
	RESTORE_CONF "$MUOS_SHARE_DIR/conf/rootfs/asound.conf" "/etc/asound.conf"

	LOG_INFO "$0" 0 "PIPEWIRE" "Restoring ALSA Config"
	RESTORE_CONF "$MUOS_SHARE_DIR/conf/rootfs/alsa.conf" "/usr/share/alsa/alsa.conf"

	LOG_INFO "$0" 0 "PIPEWIRE" "Restoring Audio State"
	alsactl -U -f "$DEVICE_CONTROL_DIR/asound.state" restore >/dev/null 2>&1
	RECOVER_AUDIO_HARDWARE

	if ! START_PIPEWIRE; then
		LOG_ERROR "$0" 0 "PIPEWIRE" "Failed to start"
		ENABLE_DEVICE_AMP
		SET_VAR "device" "audio/ready" "1"
		exit 1
	fi

	WAIT_UNTIL DBUS_READY || LOG_WARN "$0" 0 "PIPEWIRE" "D-Bus not ready after timeout; proceeding"

	if ! WAIT_UNTIL SOCKET_READY; then
		LOG_WARN "$0" 0 "PIPEWIRE" "PipeWire socket '$PW_SOCKET' not ready after timeout"
		ENABLE_DEVICE_AMP
		SET_VAR "device" "audio/ready" "1"
		exit 1
	fi

	LOG_SUCCESS "$0" 0 "PIPEWIRE" "PipeWire socket is available ($PW_SOCKET)"
	wpctl set-mute @DEFAULT_AUDIO_SINK@ 1 >/dev/null 2>&1

	AUDIO_WARMUP 0
	ENSURE_AUDIO_OUTPUT 0

	wpctl set-volume @DEFAULT_AUDIO_SINK@ "$(GET_SAVED_AUDIO_VOLUME)%" >/dev/null 2>&1
	RESET_MIXER

	if [ "${ADV_AR:-0}" -eq 1 ]; then
		FINALISE_AUDIO || exit 1
	else
		FINALISE_AUDIO >/dev/null 2>&1 &
	fi

	exit 0
}

DO_PRIME() {
	READ_VAR DEVICE_AUDIO_PRIME_MODE "device" "audio/prime_mode"
	case "$DEVICE_AUDIO_PRIME_MODE" in
		route)
			if ! SOCKET_READY; then
				LOG_WARN "$0" 0 "PIPEWIRE" "Audio output priming skipped because PipeWire is unavailable"
				exit 1
			fi

			# Keep the audio route active while the frontend opens its backend.
			# Otherwise these digital amplifiers can discard the one-shot chime
			# while waking, even though later interface sounds work normally.
			PRIME_AUDIO_OUTPUT || {
				LOG_WARN "$0" 0 "PIPEWIRE" "Audio output priming did not complete"
				exit 1
			}
			exit 0
			;;
		full) ;;
		*) exit 0 ;;
	esac

	if ! SOCKET_READY; then
		LOG_WARN "$0" 0 "PIPEWIRE" "Audio output priming skipped because PipeWire is unavailable"
		exit 1
	fi

	if ! DEFAULT_SINK_IS_INTERNAL; then
		SET_SPEAKER_AMP 0 || LOG_WARN "$0" 0 "PIPEWIRE" "Unable to disable the speaker amplifier"
		exit 0
	fi

	wpctl set-mute @DEFAULT_AUDIO_SINK@ 1 >/dev/null 2>&1
	wpctl set-volume @DEFAULT_AUDIO_SINK@ 0 >/dev/null 2>&1
	RESET_MIXER

	if ! PRIME_AUDIO_OUTPUT; then
		LOG_WARN "$0" 0 "PIPEWIRE" "Audio output priming did not complete"
		FINALISE_AUDIO 1 >/dev/null 2>&1
		exit 1
	fi

	SET_SPEAKER_AMP 1 || LOG_WARN "$0" 0 "PIPEWIRE" "Unable to enable the speaker amplifier"

	FINALISE_AUDIO 1 || exit 1
}

DO_SPEAKER_OFF() {
	SETUP_SPEAKER_AMP || exit 1
	SET_SPEAKER_AMP 0
}

RECOVER_AUDIO_HARDWARE() {
	RUN_DEVICE_SCRIPT codec.sh recover
}

STORE_AUDIO_STATE() {
	SOCKET_READY || return 0

	# A muted sink means the shutdown ramp already ran, so the hardware no longer holds the user's levels
	case "$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null)" in
		*MUTED*) return 0 ;;
	esac

	alsactl -U -f "$DEVICE_CONTROL_DIR/asound.state" store >/dev/null 2>&1
}

QUIESCE_AUDIO_HARDWARE() {
	RUN_DEVICE_SCRIPT codec.sh quiesce
}

DO_STOP() {
	LOG_INFO "$0" 0 "PIPEWIRE" "Audio shutdown sequence..."

	STORE_AUDIO_STATE
	SOCKET_READY && wpctl set-mute @DEFAULT_AUDIO_SINK@ 1 >/dev/null 2>&1

	QUIESCE_AUDIO_HARDWARE
	SET_SPEAKER_AMP 0 || LOG_WARN "$0" 0 "PIPEWIRE" "Unable to disable the speaker amplifier"
	sleep 0.1

	STOP_PROC wireplumber
	if [ "${MUOS_HALT:-0}" -eq 1 ]; then
		pkill -15 -x pipewire 2>/dev/null
	else
		STOP_PROC pipewire
	fi

	SET_VAR "device" "audio/ready" "0"
	LOG_SUCCESS "$0" 0 "PIPEWIRE" "Audio shutdown complete"
}

DO_RELOAD() {
	LOG_INFO "$0" 0 "PIPEWIRE" "Reloading audio routing/volume"

	if ! SOCKET_READY; then
		LOG_WARN "$0" 0 "PIPEWIRE" "Reload incomplete (daemon/socket not ready)"
		exit 1
	fi

	if FINALISE_AUDIO 1; then
		LOG_SUCCESS "$0" 0 "PIPEWIRE" "Reload complete"
		exit 0
	fi

	LOG_WARN "$0" 0 "PIPEWIRE" "Reload incomplete"
	exit 1
}

PRINT_STATUS() {
	READ_VAR READY "device" "audio/ready"
	SOCK=0
	SINK=0
	PW_RUNNING=0
	WP_RUNNING=0
	DEF_SINK=
	PW_PID=
	WP_PID=

	PROC_RUNNING pipewire && PW_RUNNING=1
	PROC_RUNNING wireplumber && WP_RUNNING=1
	SOCKET_READY && SOCK=1

	if [ "$SOCK" -eq 1 ]; then
		pw-cli ls Node 2>/dev/null | grep -q "Audio/Sink" && SINK=1
		DEF_SINK=$(wpctl status 2>/dev/null | awk -F': ' '/Default Sink:/ { print $2; exit }')
	fi

	PW_PID=$(pidof -s pipewire 2>/dev/null)
	WP_PID=$(pidof -s wireplumber 2>/dev/null)

	printf "PipeWire:\t\t%s\n" "$([ "$PW_RUNNING" -eq 1 ] && printf "running\t\t%s" "${PW_PID:-unknown}" || printf "stopped")"
	printf "WirePlumber:\t\t%s\n" "$([ "$WP_RUNNING" -eq 1 ] && printf "running\t\t%s" "${WP_PID:-unknown}" || printf "stopped")"
	printf "Socket:\t\t\t%s\n" "$([ "$SOCK" -eq 1 ] && printf "ready\t\t%s" "$PW_SOCKET" || printf "not ready")"
	printf "Audio Sink:\t\t%s%s\n" "$([ "$SINK" -eq 1 ] && printf "available" || printf "missing")" "$([ -n "$DEF_SINK" ] && printf " (default: %s)" "$DEF_SINK" || printf "")"
	printf "MustardOS Ready:\t%s\n" "$([ "$READY" = "1" ] && printf "yes" || printf "no")"

	[ "$PW_RUNNING" -eq 1 ] && [ "$SOCK" -eq 1 ] && [ "$SINK" -eq 1 ] && return 0
	[ "$PW_RUNNING" -eq 0 ] && [ "$WP_RUNNING" -eq 0 ] && return 3

	return 1
}

ALSA_CONF="/etc/asound.conf"

ALSA_FIND_CARD() {
	for AFC_CARD in /sys/class/sound/card[0-9]*; do
		[ -e "$AFC_CARD" ] || continue
		AFC_PATH=$(readlink -f "$AFC_CARD")
		AFC_LEGACY=$(printf '%s' "$AFC_PATH" | sed 's/[^A-Za-z0-9-]/_/g')
		AFC_DEVICE=$(basename "$(dirname "$(dirname "$AFC_PATH")")")
		case "$PF_INTERNAL" in
			*"$AFC_LEGACY"* | *".platform-$AFC_DEVICE."*)
				printf '%s\n' "${AFC_CARD##*card}"
				return 0
				;;
		esac
	done

	printf '0\n'
}

ALSA_WRITE_CONF() {
	if [ -d /proc/sysvipc ]; then
		ALSA_OUT_SLAVE=mustardos_mix
		ALSA_IN_SLAVE=mustardos_snoop
	else
		ALSA_OUT_SLAVE="hw:$1,0"
		ALSA_IN_SLAVE="hw:$1,0"
		LOG_WARN "$0" 0 "AUDIO" "The kernel has no System V IPC, so one program plays at a time without dmix"
	fi

	READ_VAR ALSA_DMIX_PERIOD "device" "audio/dmix_period"
	READ_VAR ALSA_DMIX_BUFFER "device" "audio/dmix_buffer"
	ALSA_DMIX_SIZES=
	[ -n "$ALSA_DMIX_PERIOD" ] && ALSA_DMIX_SIZES="$ALSA_DMIX_SIZES
		period_size $ALSA_DMIX_PERIOD"
	[ -n "$ALSA_DMIX_BUFFER" ] && ALSA_DMIX_SIZES="$ALSA_DMIX_SIZES
		buffer_size $ALSA_DMIX_BUFFER"

	cat >"$ALSA_CONF.tmp" <<ALSA_CONF_EOF || return 1
pcm.!default {
	type asym
	playback.pcm "mustardos_out"
	capture.pcm "mustardos_in"
}

pcm.mustardos_out {
	type plug
	slave.pcm "mustardos_volume"
}

pcm.mustardos_volume {
	type softvol
	slave.pcm "$ALSA_OUT_SLAVE"
	control {
		name "$ALSA_SOFTVOL"
		card $1
	}
	min_dB -60.0
	max_dB 18.0
	resolution 256
}

pcm.mustardos_mix {
	type dmix
	ipc_key 5150
	ipc_perm 0666
	slave {
		pcm "hw:$1,0"
		rate $AUDIO_RATE$ALSA_DMIX_SIZES
	}
}

pcm.mustardos_in {
	type plug
	slave.pcm "$ALSA_IN_SLAVE"
}

pcm.mustardos_snoop {
	type dsnoop
	ipc_key 5151
	ipc_perm 0666
	slave.pcm "hw:$1,0"
}

ctl.!default {
	type hw
	card $1
}
ALSA_CONF_EOF
	mv -f "$ALSA_CONF.tmp" "$ALSA_CONF"
}

ALSA_STORE() {
	[ -e "$ALSA_MUTE_FILE" ] && return 0
	alsactl -U -f "$DEVICE_CONTROL_DIR/asound.state" store >/dev/null 2>&1
}

ALSA_START() {
	SET_VAR "device" "audio/ready" "0"
	SET_SAVED_AUDIO_VOLUME "$(GET_BOOT_AUDIO_VOLUME)"

	RUN_DEVICE_SCRIPT amp.sh stop
	SETUP_SPEAKER_AMP || LOG_WARN "$0" 0 "AUDIO" "Unable to initialise the speaker amplifier"

	ALSA_CARD_NUM=$(ALSA_FIND_CARD)
	printf '%s\n' "$ALSA_CARD_NUM" >"$ALSA_CARD_FILE"
	LOG_INFO "$0" 0 "AUDIO" "Using plain ALSA on card $ALSA_CARD_NUM"

	RESTORE_CONF "$MUOS_SHARE_DIR/conf/rootfs/alsa.conf" "/usr/share/alsa/alsa.conf"
	if ! ALSA_WRITE_CONF "$ALSA_CARD_NUM"; then
		LOG_ERROR "$0" 0 "AUDIO" "Could not write the ALSA configuration"
		SET_VAR "device" "audio/ready" "1"
		exit 1
	fi

	alsactl -U -f "$DEVICE_CONTROL_DIR/asound.state" restore >/dev/null 2>&1
	RECOVER_AUDIO_HARDWARE
	AUDIO_WARMUP "$ALSA_CARD_NUM" alsa
	ENSURE_AUDIO_OUTPUT "$ALSA_CARD_NUM"
	RESET_MIXER

	rm -f "$ALSA_MUTE_FILE"
	aplay -q -D default -t raw -f S16_LE -r "$AUDIO_RATE" -c 2 -s 2205 /dev/zero >/dev/null 2>&1
	AUDIO_SET_VOLUME "$(GET_BOOT_RUNTIME_PERCENT)"

	ENABLE_DEVICE_AMP
	SET_VAR "device" "audio/ready" "1"
	LOG_SUCCESS "$0" 0 "AUDIO" "Plain ALSA audio is ready"
}

ALSA_STOP() {
	ALSA_STORE
	AUDIO_SET_MUTE 1

	QUIESCE_AUDIO_HARDWARE
	SET_SPEAKER_AMP 0 || LOG_WARN "$0" 0 "AUDIO" "Unable to disable the speaker amplifier"

	SET_VAR "device" "audio/ready" "0"
}

ALSA_PRIME() {
	PRIME_DEVICE=default
	READ_VAR DEVICE_AUDIO_PRIME_MODE "device" "audio/prime_mode"
	case "$DEVICE_AUDIO_PRIME_MODE" in
		route)
			PRIME_AUDIO_OUTPUT || {
				LOG_WARN "$0" 0 "AUDIO" "Audio output priming did not complete"
				exit 1
			}
			exit 0
			;;
		full) ;;
		*) exit 0 ;;
	esac

	AUDIO_SET_MUTE 1
	PRIME_AUDIO_OUTPUT || LOG_WARN "$0" 0 "AUDIO" "Audio output priming did not complete"
	SET_SPEAKER_AMP 1 || LOG_WARN "$0" 0 "AUDIO" "Unable to enable the speaker amplifier"
	AUDIO_SET_MUTE 0
}

ALSA_STATUS() {
	READ_VAR READY "device" "audio/ready"
	printf "Audio:\t\t\tplain ALSA (no PipeWire)\n"
	printf "Card:\t\t\t%s\n" "$(ALSA_CARD)"
	printf "Volume Control:\t\t%s\n" "$(AUDIO_OUTPUT_READY && printf "available" || printf "missing")"
	printf "Volume:\t\t\t%s\n" "$(AUDIO_VOLUME_STATE || printf "unknown")"
	printf "MustardOS Ready:\t%s\n" "$([ "$READY" = "1" ] && printf "yes" || printf "no")"

	AUDIO_OUTPUT_READY
}

if ! AUDIO_USES_PIPEWIRE; then
	case "${1:-}" in
		start) ALSA_START ;;
		stop) ALSA_STOP ;;
		restart)
			ALSA_STOP
			ALSA_START
			;;
		reload) AUDIO_SET_VOLUME "$(GET_SAVED_AUDIO_VOLUME)" ;;
		prime) ALSA_PRIME ;;
		speaker-off) DO_SPEAKER_OFF ;;
		store) ALSA_STORE ;;
		status)
			ALSA_STATUS
			exit "$?"
			;;
		*)
			printf "Usage: %s {start|stop|restart|reload|prime|speaker-off|store|status}\n" "$0"
			exit 1
			;;
	esac
	exit 0
fi

case "${1:-}" in
	start) DO_START ;;
	stop) DO_STOP ;;
	restart)
		DO_STOP
		DO_START
		;;
	reload) DO_RELOAD ;;
	prime) DO_PRIME ;;
	speaker-off) DO_SPEAKER_OFF ;;
	store) STORE_AUDIO_STATE ;;
	status)
		PRINT_STATUS
		exit "$?"
		;;
	*)
		printf "Usage: %s {start|stop|restart|reload|prime|speaker-off|store|status}\n" "$0"
		exit 1
		;;
esac
