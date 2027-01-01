#!/bin/sh

[ -n "${MUOS_DISPLAY_LOADED-}" ] && return 0
MUOS_DISPLAY_LOADED=1
[ -n "${MUOS_CONFIG_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/config.sh"
[ -n "${MUOS_GOVERNOR_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/governor.sh"
[ -n "${MUOS_WPA_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/wpa.sh"

RGB_EXTERNAL() {
	READ_VAR CONFIG_SETTINGS_RGB_MODE "config" "settings/rgb/mode"
	[ "$CONFIG_SETTINGS_RGB_MODE" = 10 ]
}

LED_CONTROL_CHANGE() {
	RGB_EXTERNAL && return 0
	READ_VAR DEVICE_LED_RGB "device" "led/rgb"
	[ "$DEVICE_LED_RGB" -eq 1 ] && "$MUOS_RGB_BIN" "$1"
}

APPLY_POWER_LED() {
	READ_VAR POWER_LED_PATH "device" "led/normal"
	[ -w "$POWER_LED_PATH" ] && [ ! -e "$MUOS_RUN_DIR/quiet_halt" ] || return 0

	# Legacy values 0 and 1 mean menus only and always on.
	READ_VAR POWER_LED_MODE "config" "settings/advanced/led"
	case "$POWER_LED_MODE" in 0 | 1 | 2 | 3) ;; *) POWER_LED_MODE=0 ;; esac
	case "$POWER_LED_MODE:$1" in
		0:menu | 1:* | 2:game) POWER_LED_VALUE=1 ;;
		*) POWER_LED_VALUE=0 ;;
	esac

	printf '%s' "$POWER_LED_VALUE" >"$MUOS_RUN_DIR/work_led_state"
	printf '%s' "$POWER_LED_VALUE" >"$POWER_LED_PATH"
}

FBCON_DISABLE() {
	# TODO: Add advanced option for blinkies! (for antiKk)
	for VTCON in /sys/class/vtconsole/vtcon*; do
		[ -e "$VTCON/name" ] || continue

		VT_NAME=
		read -r VT_NAME <"$VTCON/name" 2>/dev/null
		case "$VT_NAME" in
			*frame*buffer* | *fbcon*) [ -w "$VTCON/bind" ] && printf "0\n" >"$VTCON/bind" ;;
		esac
	done

	[ -w /sys/class/graphics/fbcon/cursor_blink ] && printf "0\n" >/sys/class/graphics/fbcon/cursor_blink
	[ -w /sys/module/vt/parameters/default_utf8 ] && printf "1\n" >/sys/module/vt/parameters/default_utf8
}

RUMBLE() {
	READ_VAR DEVICE_BOARD_RUMBLE "device" "board/rumble"
	if [ -n "$DEVICE_BOARD_RUMBLE" ]; then
		read -r RUMBLE_ON RUMBLE_OFF <<EOF
$(GET_VAR "device" "board/rumble_values")
EOF
		echo "${RUMBLE_ON:-1}" >"$1"
		sleep "$2"
		echo "${RUMBLE_OFF:-0}" >"$1"
	fi
}

# Usage: FB_SWITCH WIDTH HEIGHT DEPTH [BUFFERS]
FB_SWITCH() {
	FB_WIDTH="${1}"
	FB_HEIGHT="${2}"
	FB_DEPTH="${3}"
	FB_BUFFERS="${4:-2}"

	READ_VAR HDMI_NODE "device" "screen/hdmi"
	FB_ACTUAL_WIDTH="${FB_WIDTH}"
	FB_ACTUAL_HEIGHT="${FB_HEIGHT}"

	READ_VAR DEVICE_SCREEN_FB_SWAP "device" "screen/fb_swap"
	if [ "$DEVICE_SCREEN_FB_SWAP" = "1" ]; then
		HDMI_NODE_VAL=0
		if [ -r "${HDMI_NODE}" ]; then
			IFS= read -r HDMI_NODE_VAL <"${HDMI_NODE}"
		fi
		if [ "${HDMI_NODE_VAL}" = "0" ]; then
			FB_ACTUAL_WIDTH="${FB_HEIGHT}"
			FB_ACTUAL_HEIGHT="${FB_WIDTH}"
		fi
	fi

	FB_CURRENT_VIRTUAL=
	FB_CURRENT_DEPTH=
	[ -r /sys/class/graphics/fb0/virtual_size ] && IFS= read -r FB_CURRENT_VIRTUAL </sys/class/graphics/fb0/virtual_size
	[ -r /sys/class/graphics/fb0/bits_per_pixel ] && IFS= read -r FB_CURRENT_DEPTH </sys/class/graphics/fb0/bits_per_pixel
	FB_EXPECTED_VIRTUAL="${FB_ACTUAL_WIDTH},$((FB_ACTUAL_HEIGHT * FB_BUFFERS))"

	if [ "$FB_CURRENT_VIRTUAL" != "$FB_EXPECTED_VIRTUAL" ] || [ "$FB_CURRENT_DEPTH" != "$FB_DEPTH" ]; then
		/opt/muos/frontend/tool/mufbset -w "${FB_ACTUAL_WIDTH}" -h "${FB_ACTUAL_HEIGHT}" -d "${FB_DEPTH}" -b "${FB_BUFFERS}" || return 1
		MIRROR_REFRESH
	fi

	for FB_MODE in screen mux; do
		SET_VAR "device" "${FB_MODE}/width" "${FB_WIDTH}"
		SET_VAR "device" "${FB_MODE}/height" "${FB_HEIGHT}"
	done
}

HDMI_SWITCH() {
	READ_VAR HS_RES "config" "settings/hdmi/resolution"
	HD_DEP=32

	case "${HS_RES}" in
		0 | 1)
			HS_WIDTH=720
			HS_HEIGHT=480
			;; # 480i / 576i  (720-stride interlaced)
		2)
			HS_WIDTH=720
			HS_HEIGHT=480
			;; # 480p
		3)
			HS_WIDTH=720
			HS_HEIGHT=576
			;; # 576p
		4 | 5)
			HS_WIDTH=1280
			HS_HEIGHT=720
			;; # 720p (50 or 60 Hz)
		*)
			HS_RES=2
			HS_WIDTH=720
			HS_HEIGHT=480
			SET_VAR "config" "settings/hdmi/resolution" "${HS_RES}"
			;;
	esac

	SET_VAR "device" "screen/external/width" "${HS_WIDTH}"
	SET_VAR "device" "screen/external/height" "${HS_HEIGHT}"

	FB_SWITCH "${HS_WIDTH}" "${HS_HEIGHT}" "${HD_DEP}"
}

# Normal mode is stating that the factory reset routine is complete
# and the device can act as it's supposed to, seems like some users
# are "sleeping" their devices during the factory reset process.
IS_NORMAL_MODE() {
	READ_VAR CONFIG_BOOT_FACTORY_RESET "config" "boot/factory_reset"
	[ "$CONFIG_BOOT_FACTORY_RESET" -eq 0 ]
}

# Handheld mode states stating whether or not the Console Mode (HDMI)
# is preset and active.  We don't want specific hotkeys to run if we
# are in currently in Console Mode.
IS_HANDHELD_MODE() {
	READ_VAR CONFIG_BOOT_DEVICE_MODE "config" "boot/device_mode"
	[ "$CONFIG_BOOT_DEVICE_MODE" -eq 0 ]
}

MIRROR_PID_FILE="$MUOS_RUN_DIR/mirror.pid"

# Starts only the mudisp mirror process, the device display must already be on
MIRROR_DAEMON_START() {
	[ -x /opt/muos/frontend/tool/mudisp ] || return 1

	/opt/muos/frontend/tool/mudisp mirror 1 >/dev/null 2>&1 &
	printf "%s" "$!" >"$MIRROR_PID_FILE"
}

MIRROR_DAEMON_STOP() {
	[ -r "$MIRROR_PID_FILE" ] || return 0

	IFS= read -r MIRROR_PID <"$MIRROR_PID_FILE"
	rm -f "$MIRROR_PID_FILE"
	[ -n "$MIRROR_PID" ] || return 0

	kill "$MIRROR_PID" 2>/dev/null || return 0

	# Give it a moment to take its layer down before the display changes under it
	MIRROR_WAIT=0
	while kill -0 "$MIRROR_PID" 2>/dev/null && [ "$MIRROR_WAIT" -lt 20 ]; do
		sleep 0.05
		MIRROR_WAIT=$((MIRROR_WAIT + 1))
	done
}

# Mirrors the HDMI output onto the device display when it is enabled and HDMI is active
MIRROR_START() {
	READ_VAR HDMI_MIRROR "config" "settings/hdmi/mirror"
	IS_ONE "$HDMI_MIRROR" || return 0
	READ_VAR HDMI_DEVICE_MODE "config" "boot/device_mode"
	IS_ONE "$HDMI_DEVICE_MODE" || return 0

	MIRROR_STOP

	DISPLAY_WRITE disp1 switch "1 0"
	sleep 0.5

	READ_VAR MIRROR_BRIGHT "config" "settings/general/brightness"
	[ "${MIRROR_BRIGHT:-0}" -le 8 ] && MIRROR_BRIGHT=16
	DISPLAY_WRITE disp1 setbl "$MIRROR_BRIGHT"

	MIRROR_DAEMON_START || LOG_WARN "$0" 0 "MIRROR" "Display tool missing, output not mirrored"
}

MIRROR_STOP() {
	MIRROR_WAS_RUNNING=0
	[ -r "$MIRROR_PID_FILE" ] && MIRROR_WAS_RUNNING=1

	MIRROR_DAEMON_STOP
	[ "$MIRROR_WAS_RUNNING" -eq 1 ] && DISPLAY_WRITE disp1 switch "0 0"
	return 0
}

# Framebuffer geometry changed, so the mirror has to pick up the new size
MIRROR_REFRESH() {
	[ -r "$MIRROR_PID_FILE" ] || return 0

	MIRROR_DAEMON_STOP
	MIRROR_DAEMON_START
}

# Sets BL_PATH_CACHE without a subshell so the lookup is only done once
DISPLAY_SYSFS_BACKLIGHT() {
	[ -n "${BL_PATH_CACHE-}" ] && return 0

	READ_VAR BL_PATH_CACHE "device" "screen/backlight"
	[ -n "$BL_PATH_CACHE" ] && return 0

	for B in /sys/class/backlight/*; do
		[ -f "$B/brightness" ] || continue
		BL_PATH_CACHE=$B/brightness
		return 0
	done

	return 1
}

DISPLAY_SYSFS_RANGE() {
	[ -n "${BL_MAX_CACHE-}" ] && return 0

	READ_VAR BL_TOP_CACHE "device" "screen/bright"
	BL_MAX_CACHE=""
	[ -r "${BL_PATH_CACHE%/*}/max_brightness" ] && IFS= read -r BL_MAX_CACHE <"${BL_PATH_CACHE%/*}/max_brightness"

	case "$BL_MAX_CACHE" in
		'' | 0 | *[!0-9]*) BL_MAX_CACHE=$BL_TOP_CACHE ;;
	esac
}

DISPLAY_SCALE() {
	SCALED=$((($1 * $3 + $2 / 2) / $2))
	[ "$1" -gt 0 ] && [ "$SCALED" -eq 0 ] && SCALED=1
	return 0
}

# Writes a setting value to the display driver.
# Typically used for brightness on most devices but has
# HDMI mode support for those who use it, unfortunately
# Usage: DISPLAY_WRITE NAME COMMAND PARAM
BRIGHT_PANEL() {
	READ_VAR DEVICE_SCREEN_BRIGHT_INVERT "device" "screen/bright_invert"
	if [ "$1" = disp0 ] && [ "$DEVICE_SCREEN_BRIGHT_INVERT" = 1 ]; then
		READ_VAR DEVICE_SCREEN_BRIGHT "device" "screen/bright"
		printf "%s" $((DEVICE_SCREEN_BRIGHT - $2))
	else
		printf "%s" "$2"
	fi
}

DISPLAY_WRITE() {
	DW_NAME="${1}"
	DW_CMD="${2}"
	DW_PARAM="${3}"

	[ "$DW_CMD" = "setbl" ] && DW_PARAM=$(BRIGHT_PANEL "$DW_NAME" "$DW_PARAM")

	# Only brightness belongs on a sysfs backlight, output switching must reach the display driver
	if [ "$DW_CMD" = "setbl" ] && DISPLAY_SYSFS_BACKLIGHT; then
		DISPLAY_SYSFS_RANGE
		DISPLAY_SCALE "$DW_PARAM" "$BL_TOP_CACHE" "$BL_MAX_CACHE"
		printf "%s" "$SCALED" >"$BL_PATH_CACHE"
		return
	fi

	# Fallback to dispdbg parameters
	READ_VAR DEVICE_SCREEN_DISPDBG "device" "screen/dispdbg"
	if [ "$DEVICE_SCREEN_DISPDBG" = 1 ]; then
		DW_HOLD=0
		case "$DW_CMD" in
			enable | disable | switch) DW_HOLD=1 ;;
		esac

		[ "$DW_HOLD" -eq 0 ] || /opt/muos/frontend/tool/muidle hold
		printf "%s" "${DW_NAME}" >/sys/kernel/debug/dispdbg/name
		printf "%s" "${DW_CMD}" >/sys/kernel/debug/dispdbg/command
		printf "%s" "${DW_PARAM}" >/sys/kernel/debug/dispdbg/param
		printf "1\n" >/sys/kernel/debug/dispdbg/start
		[ "$DW_HOLD" -eq 0 ] || /opt/muos/frontend/tool/muidle release
	fi
}

# Reads and prints a setting value from the display driver.
# Just like the above function it is mainly for brightness
# but can also be used for HDMI functionality...
# Usage: DISPLAY_READ NAME COMMAND
DISPLAY_READ() {
	DR_NAME="${1}"
	DR_CMD="${2}"

	if [ "$DR_CMD" = "getbl" ] && DISPLAY_SYSFS_BACKLIGHT; then
		IFS= read -r BL_VAL <"$BL_PATH_CACHE" || return
		DISPLAY_SYSFS_RANGE
		DISPLAY_SCALE "$BL_VAL" "$BL_MAX_CACHE" "$BL_TOP_CACHE"
		printf "%s\n" "$(BRIGHT_PANEL "$DR_NAME" "$SCALED")"
		return
	fi

	READ_VAR DEVICE_SCREEN_DISPDBG "device" "screen/dispdbg"
	if [ "$DEVICE_SCREEN_DISPDBG" = 1 ]; then
		printf "%s" "${DR_NAME}" >/sys/kernel/debug/dispdbg/name
		printf "%s" "${DR_CMD}" >/sys/kernel/debug/dispdbg/command
		printf "1\n" >/sys/kernel/debug/dispdbg/start
		if [ "$DR_CMD" = "getbl" ]; then
			DR_VAL=$(cat /sys/kernel/debug/dispdbg/info)
			printf "%s\n" "$(BRIGHT_PANEL "$DR_NAME" "$DR_VAL")"
		else
			cat /sys/kernel/debug/dispdbg/info
		fi
	fi
}

DISPLAY_IDLE() {
	READ_VAR CONFIG_SETTINGS_POWER_IDLE_MUTE "config" "settings/power/idle_mute"
	[ "$CONFIG_SETTINGS_POWER_IDLE_MUTE" -eq 1 ] && amixer set "Master" mute

	[ "$(DISPLAY_READ disp0 getbl)" -gt 10 ] && DISPLAY_WRITE disp0 setbl 10

	LED_CONTROL_CHANGE off

	printf 1 >"$IDLE_STATE"

	: >"$IS_IDLE"

	WIFI_POWER_SAVE on

	# muhotkey has dropped the CPU to the idle governor, so release the clocks a
	# performance session pinned alongside it and remember to pin them again.
	if [ -s "$MUOS_RUN_DIR/dmc_governor" ]; then
		: >"$MUOS_RUN_DIR/idle_devfreq"
		(
			SYNC_GPU_FREQUENCY powersave
			SYNC_CPU_IDLE powersave
			SYNC_DMC_FREQUENCY powersave
		)
	fi
}

DISPLAY_ACTIVE() {
	READ_VAR CONFIG_SETTINGS_POWER_IDLE_MUTE "config" "settings/power/idle_mute"
	[ "$CONFIG_SETTINGS_POWER_IDLE_MUTE" -eq 1 ] && amixer set "Master" unmute

	READ_VAR RESTORE_BRIGHTNESS "config" "settings/general/brightness"
	DISPLAY_WRITE disp0 setbl "$RESTORE_BRIGHTNESS"

	LED_CONTROL_CHANGE restore

	printf 0 >"$IDLE_STATE"

	[ -e "$IS_IDLE" ] && rm -f "$IS_IDLE"

	WIFI_POWER_SAVE off

	if [ -e "$MUOS_RUN_DIR/idle_devfreq" ]; then
		rm -f "$MUOS_RUN_DIR/idle_devfreq"
		(
			SYNC_GPU_FREQUENCY performance
			SYNC_CPU_IDLE performance
			SYNC_DMC_FREQUENCY performance
		)
	fi
}

LCD_DISABLE() {
	READ_VAR CONFIG_SETTINGS_ADVANCED_DISP_SUSPEND "config" "settings/advanced/disp_suspend"
	if [ "$CONFIG_SETTINGS_ADVANCED_DISP_SUSPEND" -eq 1 ]; then
		sleep 0.5
		DISPLAY_WRITE lcd0 disable 0
		sleep 0.5
	fi
}

LCD_ENABLE() {
	READ_VAR CONFIG_SETTINGS_ADVANCED_DISP_SUSPEND "config" "settings/advanced/disp_suspend"
	if [ "$CONFIG_SETTINGS_ADVANCED_DISP_SUSPEND" -eq 1 ]; then
		sleep 0.5
		DISPLAY_WRITE lcd0 enable 0
		sleep 0.5
	fi
}

SETUP_GL4ES() {
	GL4ES_LIB="/usr/lib/gl4es"

	if [ -d "$GL4ES_LIB" ]; then
		case ":${LD_LIBRARY_PATH-}:" in
			*":$GL4ES_LIB:"*) ;;
			*) LD_LIBRARY_PATH="$GL4ES_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
		esac
		export LD_LIBRARY_PATH
	fi
}

# shellcheck disable=SC3013
SETUP_SDL_ENVIRONMENT() {
	REQ_STYLE=""
	SKIP_BLITTER=0

	for A in "$@"; do
		case "$A" in
			retro | modern) REQ_STYLE="$A" ;; # Optional priority override: $1 = retro | modern
			skip_blitter) SKIP_BLITTER=1 ;; # Used primarily for external ScummVM at the moment
		esac
	done

	READ_VAR SDL_LAYOUT "config" "settings/remap/layout"

	GCDB_DEFAULT="/usr/lib/gamecontrollerdb.txt"
	GCDB_COMPAT="/usr/lib32/gamecontrollerdb.txt"
	GCDB_STORE="$MUOS_SHARE_DIR/info/gamecontrollerdb"

	case "$REQ_STYLE" in
		modern) GCDB_FILE="$GCDB_STORE/modern.txt" ;;
		retro) GCDB_FILE="$GCDB_STORE/retro.txt" ;;
		*)
			CON_GO="$MUOS_RUN_DIR/controller"
			if [ -e "$CON_GO" ]; then
				IFS= read -r SEL <"$CON_GO"
				case "$SEL" in
					# honour "system" - otherwise use whatever was selected from content...
					system)
						case "$SDL_LAYOUT" in
							1) GCDB_FILE="$GCDB_STORE/modern.txt" ;;
							*) GCDB_FILE="$GCDB_STORE/retro.txt" ;;
						esac
						;;
					*) GCDB_FILE="$GCDB_STORE/$SEL.txt" ;;
				esac
			else
				case "$SDL_LAYOUT" in
					1) GCDB_FILE="$GCDB_STORE/modern.txt" ;;
					*) GCDB_FILE="$GCDB_STORE/retro.txt" ;;
				esac
			fi
			;;
	esac

	if [ ! -f "$GCDB_FILE" ]; then
		case "$SDL_LAYOUT" in
			1) GCDB_FILE="$GCDB_STORE/modern.txt" ;;
			*) GCDB_FILE="$GCDB_STORE/retro.txt" ;;
		esac
	fi

	# Remove and relink controller DB
	[ "$GCDB_DEFAULT" -ef "$GCDB_FILE" ] || ln -sf "$GCDB_FILE" "$GCDB_DEFAULT"
	if [ -d "${GCDB_COMPAT%/*}" ] && ! [ "$GCDB_COMPAT" -ef "$GCDB_FILE" ]; then
		ln -sf "$GCDB_FILE" "$GCDB_COMPAT"
	fi

	# Set both the SDL controller file and configuration
	SDL_GAMECONTROLLERCONFIG_FILE="$GCDB_FILE"
	SDL_CACHE="/tmp/sdl_gc_${GCDB_FILE##*/}"
	if [ -f "$SDL_CACHE" ]; then
		SDL_GAMECONTROLLERCONFIG=$(cat "$SDL_CACHE")
	else
		READ_VAR SDL_NAME "device" "sdl/name"
		SDL_GAMECONTROLLERCONFIG=$(grep "$SDL_NAME" "$GCDB_FILE")
		printf '%s\n' "$SDL_GAMECONTROLLERCONFIG" >"$SDL_CACHE"
	fi
	[ -n "$SDL_GAMECONTROLLERCONFIG" ] || READ_VAR SDL_GAMECONTROLLERCONFIG "device" "board/sdl_map"

	export SDL_GAMECONTROLLERCONFIG_FILE SDL_GAMECONTROLLERCONFIG

	READ_VAR SDL_DEVICE_MODE "config" "boot/device_mode"
	if [ "$SDL_DEVICE_MODE" -eq 1 ]; then
		SDL_HQ_SCALER=2
		SDL_ROTATION=0
		[ "$SKIP_BLITTER" -eq 0 ] && SDL_BLITTER_DISABLED=1
	else
		READ_VAR SDL_HQ_SCALER "device" "sdl/scaler"
		READ_VAR SDL_ROTATION "device" "sdl/rotation"
		[ "$SKIP_BLITTER" -eq 0 ] && READ_VAR SDL_BLITTER_DISABLED "device" "sdl/blitter_disabled"
	fi

	SDL_ASSERT=always_ignore

	if [ "$SKIP_BLITTER" -eq 0 ]; then
		export SDL_ASSERT SDL_HQ_SCALER SDL_ROTATION SDL_BLITTER_DISABLED
	else
		# Do not retain a value inherited from a previous or nested launcher.
		unset SDL_BLITTER_DISABLED
		export SDL_ASSERT SDL_HQ_SCALER SDL_ROTATION
	fi

	SETUP_GL4ES
}
