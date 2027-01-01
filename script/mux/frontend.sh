#!/bin/sh

. /opt/muos/script/var/boot.sh
. /opt/muos/script/var/retro.sh
. /opt/muos/script/var/theme.sh
. /opt/muos/script/var/storage.sh

MEMORY_RANK system

READ_VAR ROM_MOUNT "device" "storage/rom/mount"
READ_VAR BOARD_NAME "device" "board/name"
READ_VAR DPAD_SWAP "device" "board/swap"

READ_VAR STARTUP "config" "settings/general/startup"
READ_VAR AUDIO_READY "config" "settings/advanced/audio_ready"
READ_VAR BOARD_STICK "device" "board/stick"
case "$BOARD_STICK" in
	'' | 0) STICK_POLL=off ;;
	*) STICK_POLL=on ;;
esac

AUDIO_WAIT_MAX=100

RUN_CONTENT_LOADER() {
	[ -s "$ROM_GO" ] || return 0

	APPLY_POWER_LED game
	/opt/muos/frontend/tool/muidle game

	while [ -s "$ROM_GO" ]; do
		LOG_INFO "$0" 0 "FRONTEND" "Content loader triggered"
		/opt/muos/script/mux/launch.sh
		SET_DEFAULT_GOVERNOR
	done

	APPLY_POWER_LED menu
	/opt/muos/frontend/tool/muidle menu

	[ -s "$ACT_GO" ] || SAFE_WRITE "launcher" "$ACT_GO"
}

DEVICE_FRONTEND_START() { :; }
DEVICE_FRONTEND_EXEC() { EXEC_MUX "$@"; }
# shellcheck source=/dev/null
DEVICE_FRONTEND_SCRIPT=$(DEVICE_SCRIPT frontend.sh) && . "$DEVICE_FRONTEND_SCRIPT"

SKIP=0

if [ -n "$1" ]; then
	ACT="$1"
	SKIP=1
else
	ACT="$STARTUP"
fi

SAFE_WRITE "$ACT" "$ACT_GO"
SAFE_WRITE "root" "$EX_CARD"

LOG_INFO "$0" 0 "FRONTEND" "Setting default CPU governor"
(
	WAIT_FOR_AUDIO_READY "$AUDIO_WAIT_MAX"
	WAIT_FOR_FIRST_PAINT 200
	SET_DEFAULT_GOVERNOR
	APPLY_PENDING_READ_AHEAD
) &
BOOT_GOVERNOR_PID=$!

READ_VAR DEVICE_AUDIO_PRIME_MODE "device" "audio/prime_mode"
if [ -n "$DEVICE_AUDIO_PRIME_MODE" ]; then
	IS_ONE "$AUDIO_READY" && WAIT_FOR_AUDIO_READY "$AUDIO_WAIT_MAX"
	/opt/muos/script/init/S80audio.sh prime ||
		LOG_WARN "$0" 0 "FRONTEND" "Audio output priming did not complete"
fi

APPLY_POWER_LED menu
LED_CONTROL_CHANGE restore &

if [ "$SKIP" = "0" ] && ! IN_SAFE_MODE; then
	LOG_INFO "$0" 0 "FRONTEND" "Checking for last/resume startup"
	case "$STARTUP" in
		last | resume) /opt/muos/script/mux/resume.sh ;;
	esac
elif IN_SAFE_MODE; then
	LOG_WARN "$0" 0 "FRONTEND" "Safe mode, skipping last/resume startup"
	SAFE_WRITE "launcher" "$ACT_GO"
fi

if [ "$(GET_DEBUG)" -gt 0 ]; then
	BL_PATH="$ROM_MOUNT/MUOS/log/boot"
	mkdir -p "$BL_PATH"
	cp "$MUOS_LOG_DIR"/*.log "$BL_PATH"/. 2>/dev/null
fi

if [ -e "$MUOS_STORE_DIR/info/track/playtime_data.json" ] || [ ! -e "$MUOS_STORE_DIR/info/track/.runtime_backfill_v1" ] ||
	[ ! -e "$MUOS_STORE_DIR/info/track/daily.json" ]; then
	LOG_INFO "$0" 0 "FRONTEND" "Migrating legacy activity data"
	ionice -c 3 "$MUOS_TRACK_BIN" migrate &
fi

LOG_INFO "$0" 0 "FRONTEND" "Starting Frontend Launcher"

DEVICE_FRONTEND_START

BOOT_GUARD_CONFIRM_LATER
WATCHDOG_START

CRASH_LOOP_LIMIT=5
CRASH_LOOP_FAST=10
CRASH_LOOP_COUNT=0
STRAY_CHECK=1

while :; do
	read -r LOOP_STARTED _ </proc/uptime || LOOP_STARTED=0
	LOOP_STARTED=${LOOP_STARTED%.*}

	# Unset SDL controller env vars exported by SETUP_APP so muX modules start fresh
	unset SDL_GAMECONTROLLERCONFIG_FILE SDL_GAMECONTROLLERCONFIG

	# Reset audio control status
	LOG_INFO "$0" 0 "FRONTEND" "Audio Mixer Reset"
	READ_VAR DEVICE_AUDIO_READY "device" "audio/ready"
	[ "$DEVICE_AUDIO_READY" = 1 ] && RESET_MIXER

	if ! /opt/muos/script/var/process.sh stop-group gptokeyb 4 >/dev/null 2>&1; then
		LOG_WARN "$0" 0 "FRONTEND" "The owned gptokeyb process did not stop cleanly"
	fi
	if [ "$STRAY_CHECK" -eq 1 ]; then
		STOP_STRAY_GPTOKEYB
		STRAY_CHECK=0
	fi

	# Reset ANALOGUE<>DIGITAL switch for the DPAD
	RESET_DPAD_MODE "$BOARD_STICK" "$BOARD_NAME" "$DPAD_SWAP"
	/opt/muos/frontend/tool/mustick "$STICK_POLL" >/dev/null 2>&1
	RUN_CONTENT_LOADER

	# The shutdown alarm is powering the device off, so the menu never comes back up
	while [ -e "$MUOS_RUN_DIR/quiet_halt" ]; do
		sleep 1
	done

	[ -s "$ACT_GO" ] || {
		WAIT_FOR_PATH -s 1000 "$ACT_GO"
		continue
	}

	IFS= read -r ACTION <"$ACT_GO"
	[ -n "$ACTION" ] || ACTION="launcher"

	LOG_INFO "$0" 0 "FRONTEND" "Loading '$ACTION' action"

	case "$ACTION" in
		launcher)
			LOG_INFO "$0" 0 "FRONTEND" "Clearing content and auto-assign flags"
			RESET_LAUNCHER_FLAGS

			if [ -n "$BOOT_GOVERNOR_PID" ] && kill -0 "$BOOT_GOVERNOR_PID" 2>/dev/null; then
				BOOT_GOVERNOR_PID=
			else
				LOG_INFO "$0" 0 "FRONTEND" "Resetting governor to default"
				SET_DEFAULT_GOVERNOR
			fi

			touch "/tmp/pdi_go"
			DEVICE_FRONTEND_EXEC "launcher" "muxfrontend"
			;;

		explore)
			DEVICE_FRONTEND_EXEC "explore" "muxfrontend"
			;;

		app)
			if [ -s "$APP_GO" ]; then
				IFS= read -r RUN_APP <"$APP_GO"
				ENSURE_REMOVED_SYNC "$APP_GO"

				if [ -n "$RUN_APP" ] && [ -x "$RUN_APP/mux_launch.sh" ]; then
					SETUP_APP
					APP_NAME=${RUN_APP%/}
					APP_NAME=${APP_NAME##*/}
					TRACK_APP=0
					IS_ONE "$(GET_VAR "config" "settings/advanced/activity")" && TRACK_APP=1
					[ "$TRACK_APP" -eq 1 ] && TRACK_RUNTIME=app "$MUOS_TRACK_BIN" "$APP_NAME" "app" "application/$APP_NAME" start
					APPLY_POWER_LED game
					/opt/muos/frontend/tool/muidle game
					RUN_CONTENT "$RUN_APP"/mux_launch.sh "$RUN_APP"
					APP_RC=$?
					STRAY_CHECK=1
					APPLY_POWER_LED menu
					/opt/muos/frontend/tool/muidle menu
					[ "$TRACK_APP" -eq 1 ] && TRACK_EXIT="$APP_RC" "$MUOS_TRACK_BIN" "$APP_NAME" "app" "application/$APP_NAME" stop
					CONTENT_UNSET
				else
					LOG_WARN "$0" 0 "FRONTEND" "Invalid app launcher: $RUN_APP"
					CONTENT_UNSET
				fi

				LOG_INFO "$0" 0 "FRONTEND" "Clearing governor and control flags"
				RESET_APP_FLAGS

				LOG_INFO "$0" 0 "FRONTEND" "Resetting governor to default"
				SET_DEFAULT_GOVERNOR

				SAFE_WRITE "appmenu" "$ACT_GO"
			else
				LOG_WARN "$0" 0 "FRONTEND" "app action fired with no APP_GO; falling back to appmenu"
				SAFE_WRITE "appmenu" "$ACT_GO"
			fi
			;;

		appmenu)
			LOG_INFO "$0" 0 "FRONTEND" "Clearing governor and control flags"
			RESET_APP_FLAGS

			LOG_INFO "$0" 0 "FRONTEND" "Resetting governor to default"
			SET_DEFAULT_GOVERNOR

			DEVICE_FRONTEND_EXEC "app" "muxfrontend"
			;;

		collection) DEVICE_FRONTEND_EXEC "collection" "muxfrontend" ;;
		history) DEVICE_FRONTEND_EXEC "history" "muxfrontend" ;;
		info) DEVICE_FRONTEND_EXEC "info" "muxfrontend" ;;

		credits) /opt/muos/frontend/module/mucredits ;;
		terminal)
			(
				MEMORY_RANK content
				exec /opt/muos/frontend/module/muxterm
			)
			SAFE_WRITE "appmenu" "$ACT_GO"
			;;
		reboot) exec /opt/muos/script/mux/quit.sh reboot frontend ;;
		shutdown) exec /opt/muos/script/mux/quit.sh poweroff frontend ;;

		*)
			LOG_WARN "$0" 0 "FRONTEND" "Unknown action: $ACTION"
			printf 'Unknown module: %s\n' "$ACTION" >&2
			DEVICE_FRONTEND_EXEC "$ACTION" "muxfrontend"
			;;
	esac

	read -r LOOP_ENDED _ </proc/uptime || LOOP_ENDED=0
	LOOP_ENDED=${LOOP_ENDED%.*}

	if BOOT_CONFIRMED; then
		CRASH_LOOP_COUNT=0
		continue
	fi

	LOOP_ELAPSED=$((LOOP_ENDED - LOOP_STARTED))
	if [ "$LOOP_ELAPSED" -lt "$CRASH_LOOP_FAST" ]; then
		CRASH_LOOP_COUNT=$((CRASH_LOOP_COUNT + 1))
	else
		CRASH_LOOP_COUNT=0
	fi

	if [ "$CRASH_LOOP_COUNT" -ge "$CRASH_LOOP_LIMIT" ]; then
		LOG_ERROR "$0" 0 "FRONTEND" "Frontend returned $CRASH_LOOP_COUNT times in a row without settling, rebooting to recover"
		/opt/muos/script/mux/quit.sh reboot frontend
		exit 1
	fi
done
