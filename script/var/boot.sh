#!/bin/sh

[ -n "${MUOS_BOOT_LOADED-}" ] && return 0
MUOS_BOOT_LOADED=1
[ -n "${MUOS_SERVICE_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/service.sh"
[ -n "${MUOS_AUDIO_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/audio.sh"
[ -n "${MUOS_LOG_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/log.sh"

MESSAGE_FINISH="/tmp/msg_finish"
BOOT_PROGRESS_TARGET="$MUOS_RUN_DIR/boot/progress_target"
BOOT_PROGRESS_TEXT="Starting up"

LED_QUIET() {
	READ_VAR LED_ANIM_DIR "device" "led/path_sysfs"
	[ -n "$LED_ANIM_DIR" ] && [ -d "$LED_ANIM_DIR" ] || return 0

	for LED_ZONE in l r lr m f1 f2; do
		printf "0" >"$LED_ANIM_DIR/effect_$LED_ZONE" 2>/dev/null
		printf "000000" >"$LED_ANIM_DIR/effect_rgb_hex_$LED_ZONE" 2>/dev/null
	done

	printf "0" >"$LED_ANIM_DIR/max_scale" 2>/dev/null
}

BOOT_PROGRESS_QUIPS="$MUOS_SHARE_DIR/loading.txt"
BOOT_PROGRESS_DONE="$MUOS_RUN_DIR/boot/progress_done"
LOADING_PAINT_FLAG="$MUOS_RUN_DIR/loading_paint"
LOADING_RELEASED_FLAG="$MUOS_RUN_DIR/loading_released"
FIRST_PAINT_FLAG="$MUOS_RUN_DIR/first_paint"

BOOT_PROGRESS_FLOOR=5
BOOT_PROGRESS_INIT_SHARE=60
BOOT_PROGRESS_FRONTEND=75

BOOT_PROGRESS_QUIP() {
	[ -r "$BOOT_PROGRESS_QUIPS" ] || return 1

	read -r QUIP_SEED _ </proc/uptime 2>/dev/null || QUIP_SEED=0

	awk -v seed="${QUIP_SEED#*.}$$" \
		'BEGIN { srand(seed) } { line[NR] = $0 } END { if (NR > 0) print line[int(rand() * NR) + 1] }' \
		"$BOOT_PROGRESS_QUIPS" 2>/dev/null
}

BOOT_PROGRESS() {
	[ -d "${BOOT_PROGRESS_TARGET%/*}" ] || mkdir -p "${BOOT_PROGRESS_TARGET%/*}" 2>/dev/null
	printf '%s\n' "$1" >"$BOOT_PROGRESS_TARGET" 2>/dev/null
}

BOOT_LOGO_DRAW() {
	READ_VAR BOOT_LOGO_REDRAW "device" "screen/boot_splash_redraw"
	[ "$BOOT_LOGO_REDRAW" = 3 ] || return 0

	[ -n "$MUOS_THEME_LOADED" ] || . /opt/muos/script/var/theme.sh
	SHOW_SPLASH content "" 0 "$MUOS_SHARE_DIR/bootlogo/custom.png" 0 0 0 || SHOW_SPLASH bootlogo
	/opt/muos/script/device/bright.sh R transient
}

BOOT_BAR_START() {
	READ_VAR BOOT_BAR "device" "screen/boot_bar"
	[ "$BOOT_BAR" = 1 ] || return 0

	BOOT_BAR_BIN="/opt/muos/frontend/tool/mubootbar"
	[ -x "$BOOT_BAR_BIN" ] || return 0

	BOOT_INIT_TOTAL=0
	for BOOT_BAR_INIT in "$1"/S??* "$1"/async/S??*; do
		[ -e "$BOOT_BAR_INIT" ] && BOOT_INIT_TOTAL=$((BOOT_INIT_TOTAL + 1))
	done
	for BOOT_BAR_INIT in $MUOS_INIT_DEFERRED; do
		[ -e "$1/async/$BOOT_BAR_INIT" ] && BOOT_INIT_TOTAL=$((BOOT_INIT_TOTAL - 1))
	done

	READ_VAR BOOT_BAR_ROTATE "device" "screen/splash_rotate"
	case "$BOOT_BAR_ROTATE" in
		90 | 180 | 270) ;;
		*) BOOT_BAR_ROTATE=0 ;;
	esac

	READ_VAR BOOT_BAR_FB "device" "screen/splash_fb"
	case "$BOOT_BAR_FB" in
		/dev/dri/*) return 0 ;;
	esac

	set -- -r "$BOOT_BAR_ROTATE"
	[ -n "$BOOT_BAR_FB" ] && set -- "$@" -f "$BOOT_BAR_FB"

	if CAPABLE theme; then
		READ_VAR BOOT_BAR_VAL "device" "screen/boot_bar_line"
		set -- "$@" -y top -w 100 -H "${BOOT_BAR_VAL:-8}" -c auto -t none
	else
		for BOOT_BAR_OPT in y:boot_bar_y w:boot_bar_width H:boot_bar_height c:boot_bar_colour t:boot_bar_track; do
			READ_VAR BOOT_BAR_VAL "device" "screen/${BOOT_BAR_OPT#*:}"
			[ -n "$BOOT_BAR_VAL" ] && set -- "$@" "-${BOOT_BAR_OPT%%:*}" "$BOOT_BAR_VAL"
		done
	fi

	BOOT_PROGRESS "$BOOT_PROGRESS_FLOOR"
	(
		BOOT_LOGO_DRAW
		exec nice -n 10 "$BOOT_BAR_BIN" "$@" "$BOOT_PROGRESS_TARGET" "$FIRST_PAINT_FLAG" "$LOADING_PAINT_FLAG"
	) </dev/null >/dev/null 2>&1 &
}

BOOT_INIT_PROGRESS() {
	[ -n "${BOOT_INIT_TOTAL:-}" ] && [ "$BOOT_INIT_TOTAL" -gt 0 ] || return 0
	[ -e "$FIRST_PAINT_FLAG" ] && return 0

	set -- "$MUOS_RUN_DIR/boot"/start_*.status
	[ -e "$1" ] || return 0

	BOOT_INIT_DONE=$#
	[ "$BOOT_INIT_DONE" -gt "$BOOT_INIT_TOTAL" ] && BOOT_INIT_DONE=$BOOT_INIT_TOTAL
	BOOT_PROGRESS $((BOOT_PROGRESS_FLOOR + BOOT_INIT_DONE * BOOT_PROGRESS_INIT_SHARE / BOOT_INIT_TOTAL))
}

WAIT_FOR_FIRST_PAINT() {
	WAIT_FOR_PATH $((${1:-200} * 50)) "$FIRST_PAINT_FLAG"
}

BOOT_PROGRESS_SMOOTH() {
	(
		PROG_CUR=$BOOT_PROGRESS_FLOOR
		PROG_SHOWN=-1
		PROG_TICK=0
		PROG_QUIP=$BOOT_PROGRESS_TEXT
		PROG_LAST_QUIP=

		while [ ! -e "$MESSAGE_FINISH" ] && [ ! -e "$BOOT_PROGRESS_DONE" ]; do
			[ -f "$MESSAGE_TEXT" ] || break

			PROG_TGT=0
			[ -r "$BOOT_PROGRESS_TARGET" ] && read -r PROG_TGT <"$BOOT_PROGRESS_TARGET" 2>/dev/null
			case "$PROG_TGT" in
				'' | *[!0-9]*) PROG_TGT=0 ;;
			esac

			if [ $((PROG_TICK % 20)) -eq 0 ]; then
				PROG_QUIP=$(BOOT_PROGRESS_QUIP)
				[ -n "$PROG_QUIP" ] || PROG_QUIP=$BOOT_PROGRESS_TEXT
			fi
			PROG_TICK=$((PROG_TICK + 1))

			if [ ! -e "$LOADING_PAINT_FLAG" ]; then
				PROG_CUR=$BOOT_PROGRESS_FLOOR
			elif [ "$PROG_CUR" -lt "$PROG_TGT" ]; then
				PROG_STEP=$(((PROG_TGT - PROG_CUR) / 2))
				[ "$PROG_STEP" -lt 2 ] && PROG_STEP=2
				PROG_CUR=$((PROG_CUR + PROG_STEP))
			else
				PROG_CEIL=$((PROG_TGT + 14))
				[ "$PROG_CEIL" -gt 97 ] && PROG_CEIL=97

				if [ "$PROG_CUR" -lt "$PROG_CEIL" ]; then
					PROG_STEP=$(((PROG_CEIL - PROG_CUR) / 5))
					[ "$PROG_STEP" -lt 1 ] && PROG_STEP=1
					PROG_CUR=$((PROG_CUR + PROG_STEP))
				fi
			fi

			if [ "$PROG_CUR" -ne "$PROG_SHOWN" ] || [ "$PROG_QUIP" != "$PROG_LAST_QUIP" ]; then
				PROG_SHOWN=$PROG_CUR
				PROG_LAST_QUIP=$PROG_QUIP

				printf '%s\n' "$PROG_CUR" >"$MESSAGE_PROG" 2>/dev/null
				printf '%s\\n\\n%s%%\n' "$PROG_QUIP" "$PROG_CUR" >"$MESSAGE_TEXT" 2>/dev/null
			fi

			sleep 0.15
		done
	) &
}

GPU_NODE_READY() {
	[ -e /dev/mali0 ] && return 0

	for GPU_NODE in /dev/dri/renderD* /dev/dri/card*; do
		[ -e "$GPU_NODE" ] && return 0
	done

	return 1
}

BOOT_PROGRESS_START() {
	[ -x "$MESSAGE_EXEC" ] || return 0

	READ_VAR CONFIG_BOOT_FACTORY_RESET "config" "boot/factory_reset"
	[ "$CONFIG_BOOT_FACTORY_RESET" = "1" ] && return 0
	READ_VAR CONFIG_BOOT_FIRST_INIT "config" "boot/first_init"
	[ "$CONFIG_BOOT_FIRST_INIT" = "0" ] && return 0

	rm -f "$MESSAGE_FINISH" "$BOOT_PROGRESS_DONE" "$LOADING_RELEASED_FLAG" 2>/dev/null

	(
		PROG_WAIT=0
		while [ "$PROG_WAIT" -lt 100 ]; do
			[ -e "$BOOT_PROGRESS_DONE" ] && exit 0
			[ -e "$FIRST_PAINT_FLAG" ] && exit 0
			GPU_NODE_READY && break
			sleep 0.1
			PROG_WAIT=$((PROG_WAIT + 1))
		done

		if ! GPU_NODE_READY; then
			LOG_WARN "$0" 0 "BOOTING" "No render node appeared, skipping the loading screen"
			exit 0
		fi

		[ -e "$BOOT_PROGRESS_DONE" ] && exit 0
		[ -e "$FIRST_PAINT_FLAG" ] && exit 0

		PROG_QUIP=$(BOOT_PROGRESS_QUIP)
		[ -n "$PROG_QUIP" ] || PROG_QUIP=$BOOT_PROGRESS_TEXT

		printf '%s\n' "$BOOT_PROGRESS_FLOOR" >"$MESSAGE_PROG" 2>/dev/null
		printf '%s\\n\\n%s%%\n' "$PROG_QUIP" "$BOOT_PROGRESS_FLOOR" >"$MESSAGE_TEXT" 2>/dev/null

		PROG_TRY=0
		while [ "$PROG_TRY" -lt 8 ]; do
			[ -e "$BOOT_PROGRESS_DONE" ] && exit 0
			[ -e "$FIRST_PAINT_FLAG" ] && exit 0

			MESSAGE start

			PROG_SETTLE=0
			while [ "$PROG_SETTLE" -lt 15 ]; do
				[ -e "$LOADING_PAINT_FLAG" ] && break
				sleep 0.1
				PROG_SETTLE=$((PROG_SETTLE + 1))
			done

			[ -e "$LOADING_PAINT_FLAG" ] && break

			for PROG_PID in $(pidof muxmessage 2>/dev/null); do
				kill -TERM "$PROG_PID" 2>/dev/null
			done

			sleep 0.25
			PROG_TRY=$((PROG_TRY + 1))
		done

		if [ ! -e "$LOADING_PAINT_FLAG" ]; then
			LOG_WARN "$0" 0 "BOOTING" "Loading screen never painted, carrying on without it"
			exit 0
		fi

		BOOT_PROGRESS_SMOOTH
	) &
}

BOOT_PROGRESS_STOP() {
	: >"$BOOT_PROGRESS_DONE" 2>/dev/null

	if ! pidof muxmessage >/dev/null 2>&1; then
		rm -f "$MESSAGE_TEXT" "$MESSAGE_PROG" "$MESSAGE_FINISH" "$BOOT_PROGRESS_TARGET" 2>/dev/null
		return 0
	fi

	if [ ! -e "$LOADING_PAINT_FLAG" ]; then
		: >"$MESSAGE_FINISH" 2>/dev/null
		for PROG_PID in $(pidof muxmessage 2>/dev/null); do
			kill -TERM "$PROG_PID" 2>/dev/null
		done
		sleep 0.05
		rm -f "$MESSAGE_TEXT" "$MESSAGE_PROG" "$MESSAGE_FINISH" \
			"$BOOT_PROGRESS_TARGET" "$LOADING_RELEASED_FLAG" 2>/dev/null
		return 0
	fi

	printf '%s\n' 100 >"$MESSAGE_PROG" 2>/dev/null
	printf '%s\\n\\n%s%%\n' "Nearly There" 100 >"$MESSAGE_TEXT" 2>/dev/null
	sleep 0.05

	: >"$MESSAGE_FINISH" 2>/dev/null

	PROG_WAIT=0
	while [ "$PROG_WAIT" -lt 40 ]; do
		[ -e "$LOADING_RELEASED_FLAG" ] && break
		sleep 0.05
		PROG_WAIT=$((PROG_WAIT + 1))
	done

	if pidof muxmessage >/dev/null 2>&1; then
		LOG_WARN "$0" 0 "BOOTING" "Progress screen did not exit on its own, terminating"
		for PROG_PID in $(pidof muxmessage 2>/dev/null); do
			kill -TERM "$PROG_PID" 2>/dev/null
		done
		sleep 0.2
	fi

	rm -f "$MESSAGE_TEXT" "$MESSAGE_PROG" "$MESSAGE_FINISH" \
		"$BOOT_PROGRESS_TARGET" "$LOADING_RELEASED_FLAG" 2>/dev/null
}

SHOW_MESSAGE() {
	[ ! -f "$MESSAGE_TEXT" ] && MESSAGE start

	if /opt/muos/script/var/process.sh status message; then
		echo "$1" >"$MESSAGE_PROG"
		echo "$2" >"$MESSAGE_TEXT"
	fi
}

EXEC_MUX() {
	READ_VAR CONFIG_BOOT_DEVICE_MODE "config" "boot/device_mode"
	if [ "$CONFIG_BOOT_DEVICE_MODE" -eq 1 ]; then
		WAIT_FOR_PATH 10000 "$MUOS_RUN_DIR/hdmi_mode" ||
			LOG_WARN "$0" 0 "FRONTEND" "The HDMI switch did not finish, starting anyway"
	fi

	[ -f "$SAFE_QUIT" ] && rm -f "$SAFE_QUIT"

	GOBACK="$1"
	MODULE="$2"
	shift

	[ -n "$GOBACK" ] && echo "$GOBACK" >"$ACT_GO"

	if [ "$MODULE" = "muxfrontend" ]; then
		[ -e "$FIRST_PAINT_FLAG" ] || BOOT_PROGRESS "$BOOT_PROGRESS_FRONTEND"
		RESTORE_AUDIO_VOLUME &
	else
		RESTORE_AUDIO_VOLUME
	fi

	SET_VAR "system" "foreground_process" "$MODULE"
	(
		MEMORY_RANK menu
		exec "/opt/muos/frontend/module/$MODULE" "$@"
	)
	MODULE_RC=$?

	if [ "$MODULE_RC" -ne 0 ] && [ ! -f "$SAFE_QUIT" ]; then
		LOG_ERROR "$0" 0 "FRONTEND" "$MODULE exited with status $MODULE_RC before quitting cleanly"
		return "$MODULE_RC"
	fi

	WAIT_FOR_PATH 1000 "$SAFE_QUIT" ||
		LOG_WARN "$0" 0 "FRONTEND" "$MODULE exited without a clean quit"
}

# Prints current system uptime in hundredths of a second. Unlike date or
# EPOCHREALTIME, this won't decrease if the system clock is set back, so it can
# be used to measure an interval of real time.
UPTIME() {
	cut -d ' ' -f 1 /proc/uptime
}

DELETE_CRUFT() {
	(
		[ "$1" ] || return

		find "$1" -type d \( \
			-name 'System Volume Information' -o \
			-name '.Trashes' -o \
			-name '.Spotlight' -o \
			-name '.fseventsd' \
			\) -exec rm -rf -- {} +

		find "$1" -type f \( \
			-name '._*' -o \
			-name '.DS_Store' -o \
			-name 'desktop.ini' -o \
			-name 'Thumbs.db' -o \
			-name '.DStore' -o \
			-name '.gitkeep' \
			\) -exec rm -f -- {} +
	) &
}
