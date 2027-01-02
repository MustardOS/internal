#!/bin/sh

. /opt/muos/script/var/display.sh
. /opt/muos/script/var/audio.sh
. /opt/muos/script/var/service.sh
. /opt/muos/script/var/runtime.sh

# Lonely, oh so lonely...
RECENT_WAKE="$MUOS_RUN_DIR/recent_wake"
LED_STATE="$MUOS_RUN_DIR/work_led_state"
MUXRETRO_SAVE_READY="$MUOS_RUN_DIR/muxretro_save_ready"
QUIET_HALT="$MUOS_RUN_DIR/quiet_halt"
MUXRETRO_SUSPEND_SIGNAL="USR1"
MUXRETRO_RESUME_SIGNAL="USR2"

RECENT_WAKE_GRACE="${RECENT_WAKE_GRACE:-6}"
RECENT_WAKE_STALE="${RECENT_WAKE_STALE:-60}"
MUXRETRO_SAVE_WAIT_STEPS="${MUXRETRO_SAVE_WAIT_STEPS:-100}"

HAS_NETWORK=$(BOARD_HAS network && echo 1 || echo 0)
READ_VAR NET_NAME "device" "network/name"
READ_VAR CPU_GOV_PATH "device" "cpu/governor"
READ_VAR LED_NORMAL "device" "led/normal"
READ_VAR RUMBLE_DEVICE "device" "board/rumble"
RTC_WAKE_PATH="$(RTC_WAKE)"
READ_VAR MAX_BRIGHT "device" "screen/bright"
READ_VAR CHARGER_PATH "device" "battery/charger"
READ_VAR BATTERY_CAPACITY_PATH "device" "battery/capacity"
READ_VAR BATTERY_VOLTAGE_PATH "device" "battery/voltage"
BATTERY_PATH="${BATTERY_CAPACITY_PATH%/*}"

READ_VAR RUMBLE_SETTING "config" "settings/advanced/rumble"
READ_VAR SUSPEND_STATE "config" "danger/state"
READ_VAR DEFAULT_BRIGHTNESS "config" "settings/general/brightness"
READ_VAR SHUTDOWN_TIME_SETTING "config" "settings/power/shutdown"
READ_VAR CONNECT_ON_WAKE "config" "settings/network/wake"
READ_VAR USE_ACTIVITY "config" "settings/advanced/activity"
READ_VAR USB_FUNCTION "config" "settings/advanced/usb_function"

READ_VAR SUSPEND_MEM_STATE "device" "board/suspend_mem_state"
if [ -n "$SUSPEND_MEM_STATE" ] && [ "$SUSPEND_STATE" = mem ]; then
	SUSPEND_STATE=$SUSPEND_MEM_STATE
fi

SUSPEND_TEST_ACTIVE=0

SUSPEND_HOOK_PREPARE_TEST() { SUSPEND_TEST_ACTIVE=0; }
SUSPEND_HOOK_PREPARE_WAKE() { :; }
SUSPEND_HOOK_RESTORE() { :; }
SUSPEND_HOOK_COMPLETE_TEST() { :; }
SUSPEND_HOOK_LOG() { :; }
SUSPEND_HOOK_DISPLAY() { :; }
SUSPEND_HOOK_USB() { :; }

# shellcheck source=/dev/null
SUSPEND_HOOK_FILE=$(DEVICE_SCRIPT suspend_hook.sh) && . "$SUSPEND_HOOK_FILE"

CHARGER_CONNECTED() {
	[ -n "$CHARGER_PATH" ] && [ -r "$CHARGER_PATH" ] || return 1
	CHARGER_STATE=0
	IFS= read -r CHARGER_STATE <"$CHARGER_PATH" 2>/dev/null || return 1
	[ "$CHARGER_STATE" -eq 1 ] 2>/dev/null
}

DEADLINE_REACHED() {
	[ "${WAKE_EPOCH:-0}" -gt 0 ] 2>/dev/null || return 1
	DEADLINE_NOW=$(cat "$RTC_WAKE_PATH/since_epoch" 2>/dev/null || printf '%s' 0)
	[ "$DEADLINE_NOW" -ge "$WAKE_EPOCH" ] 2>/dev/null
}

DISPLAY_OFF() {
	DISPLAY_WRITE disp0 setbl 0
	echo 4 >/sys/class/graphics/fb0/blank
	echo 4 >/tmp/fb_blank
	touch /tmp/mux_blank
	DISPLAY_WRITE lcd0 disable 0
}

# Woken by the shutdown alarm, so the display and power LED stay dark all the way down
QUIET_HALT_PREPARE() {
	: >"$QUIET_HALT"
	DISPLAY_OFF

	LED_CONTROL_CHANGE off
	[ ! -w "$LED_NORMAL" ] || printf '0' >"$LED_NORMAL"
}

# Kernel sleep never comes back on boards with board/kernel_sleep set to 0
USERSPACE_SLEEP_ONLY() {
	READ_VAR CONFIG_SETTINGS_POWER_SLEEP_MODE "config" "settings/power/sleep_mode"
	[ "$CONFIG_SETTINGS_POWER_SLEEP_MODE" -eq 1 ] 2>/dev/null && return 0

	READ_VAR DEVICE_BOARD_KERNEL_SLEEP "device" "board/kernel_sleep"
	[ "$DEVICE_BOARD_KERNEL_SLEEP" = 0 ]
}

# Recompute REMAINING from the stored wake deadline against the current RTC
CALC_REMAINING() {
	[ "${WAKE_EPOCH:-0}" -gt 0 ] 2>/dev/null || return 0

	REMAINING_NOW=$(cat "$RTC_WAKE_PATH/since_epoch" 2>/dev/null)
	case "$REMAINING_NOW" in
		'' | *[!0-9]*) return 0 ;;
	esac
	REMAINING=$((WAKE_EPOCH - REMAINING_NOW))
	[ "$REMAINING" -le 0 ] && REMAINING=0
}

USERSPACE_SLEEP() {
	CALC_REMAINING
	set -- --state userspace --optimise $QUIESCE
	[ -n "$POWER_DEVICE" ] && set -- "$@" --power-device "$POWER_DEVICE"
	[ "$LID_WAKE" -eq 1 ] && set -- "$@" --lid-wake
	[ -n "$LID_FILE" ] && set -- "$@" --lid "$LID_FILE"
	[ -n "$REMAINING" ] && set -- "$@" --timeout "$REMAINING"
	"$SUSPEND_HELPER" "$@"
}

PREPARE_KERNEL_SLEEP() {
	READ_VAR SUSPEND_LID "device" "board/suspend_lid"
	set -- $SUSPEND_LID
	if [ "$#" -eq 3 ] && [ -w "$1" ]; then
		SUSPEND_LID_VALUE=$3
		[ "$LID_WAKE" -eq 1 ] && SUSPEND_LID_VALUE=$2
		printf '%s' "$SUSPEND_LID_VALUE" >"$1"
	fi

	READ_VAR SUSPEND_SERIAL "device" "board/suspend_serial"
	set -- $SUSPEND_SERIAL
	[ "$#" -eq 4 ] || return 0

	busybox devmem "$1" 32 $(($(busybox devmem "$1" 32) | $2))
	busybox devmem $(($3 + 12)) 32 0x83
	busybox devmem "$3" 32 "$4"
	busybox devmem $(($3 + 4)) 32 0
	busybox devmem $(($3 + 12)) 32 0x03
	busybox devmem $(($3 + 8)) 32 0x07
}

RUN_SUSPEND_BACKEND() {
	SUSPEND_HELPER=/opt/muos/frontend/tool/mususpend
	QUIESCE=
	for NAME in muxfrontend muxretro retroarch muxmedia muhotkey mubattery muaudio haveged usb_gadget.sh pipewire wireplumber; do
		QUIESCE="$QUIESCE --quiesce $NAME"
	done
	if [ ! -x "$SUSPEND_HELPER" ]; then
		SUSPEND_HOOK_LOG suspend-helper-unavailable
		return 1
	fi

	SHUTDOWN_EPOCH=${WAKE_EPOCH:-0}
	case "$SHUTDOWN_EPOCH" in
		'' | *[!0-9]*) SHUTDOWN_EPOCH=0 ;;
	esac

	REMAINING=
	if [ "$SHUTDOWN_EPOCH" -gt 0 ]; then
		CURRENT_EPOCH=$(cat "$RTC_WAKE_PATH/since_epoch" 2>/dev/null || printf '%s' 0)
		REMAINING=$((SHUTDOWN_EPOCH - CURRENT_EPOCH))
		[ "$REMAINING" -lt 0 ] && REMAINING=0
	fi

	READ_VAR POWER_DEVICE "device" "board/power_key"

	LID_WAKE=0
	LID_FILE=
	READ_VAR DEVICE_BOARD_LID "device" "board/lid"
	if [ "$DEVICE_BOARD_LID" -eq 1 ] 2>/dev/null && \
		[ "$(GET_VAR "config" "settings/advanced/lidswitch")" -eq 1 ] 2>/dev/null; then
		LID_WAKE=1
		READ_VAR LID_POLL "device" "board/lid_poll"
		[ "$LID_POLL" != 1 ] || READ_VAR LID_FILE "device" "board/hall"
	fi

	# Plugged in, so stay out of the kernel power state and wait in userspace
	# instead.  The power key, pulling the charger, or the shutdown deadline wakes it.
	if [ "${FAKE_SLEEP:-0}" -eq 1 ]; then
		LOG_INFO "$0" 0 "SUSPEND" "External power connected, entering userspace sleep"

		set -- --state userspace --charger "$CHARGER_PATH" --optimise \
			$QUIESCE
		[ -n "$POWER_DEVICE" ] && set -- "$@" --power-device "$POWER_DEVICE"
		[ "$LID_WAKE" -eq 1 ] && set -- "$@" --lid-wake
		[ -n "$LID_FILE" ] && set -- "$@" --lid "$LID_FILE"
		[ -n "$REMAINING" ] && set -- "$@" --timeout "$REMAINING"

		"$SUSPEND_HELPER" "$@"
		SUSPEND_RESULT=$?

		[ "$SUSPEND_RESULT" -eq 3 ] && LOG_INFO "$0" 0 "SUSPEND" "External power removed, waking from userspace sleep"
	elif USERSPACE_SLEEP_ONLY; then
		SUSPEND_HOOK_LOG userspace-wait
		LOG_INFO "$0" 0 "SUSPEND" "Userspace sleep selected or required on this board"

		USERSPACE_SLEEP
		SUSPEND_RESULT=$?
	else
		SUSPEND_HOOK_USB off
		PREPARE_KERNEL_SLEEP

		KERNEL_SLEEP_TRIES=6
		while :; do
			CALC_REMAINING
			if [ -n "$REMAINING" ] && [ "$REMAINING" -le 0 ]; then
				SUSPEND_RESULT=2
				break
			fi
			if [ -n "$REMAINING" ] && [ "$REMAINING" -lt 5 ]; then
				USERSPACE_SLEEP
				SUSPEND_RESULT=$?
				break
			fi
			set -- --state "$SUSPEND_STATE"
			if [ -n "$REMAINING" ]; then
				set -- "$@" --timeout "$REMAINING"
				[ -n "$RTC_WAKE_PATH" ] && set -- "$@" --rtc-wake "$RTC_WAKE_PATH"
			fi
			SUSPEND_HOOK_LOG kernel-dispatch
			"$SUSPEND_HELPER" "$@"
			SUSPEND_RESULT=$?
			SUSPEND_HOOK_LOG "kernel-return-$SUSPEND_RESULT"

			if [ "$SUSPEND_RESULT" -ne 1 ] || [ "$KERNEL_SLEEP_TRIES" -le 1 ]; then
				break
			fi

			KERNEL_SLEEP_TRIES=$((KERNEL_SLEEP_TRIES - 1))
			LOG_WARN "$0" 0 "SUSPEND" "Kernel sleep ($SUSPEND_STATE) busy, trying again"
		done

		if [ "$SUSPEND_RESULT" -eq 1 ]; then
			LOG_WARN "$0" 0 "SUSPEND" "Kernel sleep ($SUSPEND_STATE) refused, entering userspace sleep"

			USERSPACE_SLEEP
			SUSPEND_RESULT=$?
		fi
	fi
	QUIET_WAKE=0
	if [ "$SUSPEND_RESULT" -eq 2 ] || DEADLINE_REACHED; then
		QUIET_WAKE=1
		QUIET_HALT_PREPARE
	fi

	SUSPEND_HOOK_USB on
	[ "$QUIET_WAKE" -eq 1 ] || SUSPEND_HOOK_DISPLAY on

	case "$SUSPEND_RESULT" in
		0 | 3) SUSPEND_HOOK_LOG power-key-wake ;;
		2) SUSPEND_HOOK_LOG shutdown-deadline ;;
		*)
			SUSPEND_HOOK_LOG suspend-backend-failed
			return 1
			;;
	esac

	return 0
}

UPTIME_SEC() {
	U=$(cut -d ' ' -f 1 /proc/uptime 2>/dev/null || echo 0)
	U=${U%%.*}
	[ -n "$U" ] || U=0
	printf '%s\n' "$U"
}

RECENT_WAKE_SET() {
	[ -f "$RECENT_WAKE" ] || return 1

	T=0
	read -r T <"$RECENT_WAKE" 2>/dev/null || T=0
	T=${T%%.*}
	[ -n "$T" ] || T=0

	NOW="$(UPTIME_SEC)"
	AGE=$((NOW - T))

	# If clock went backwards(?!) or file is stale fuck it off
	if [ "$AGE" -lt 0 ] || [ "$AGE" -ge "$RECENT_WAKE_STALE" ]; then
		rm -f "$RECENT_WAKE" 2>/dev/null || :
		return 1
	fi

	return 0
}

RECENT_WAKE_MARK() {
	UPTIME_SEC >"$RECENT_WAKE"
}

RECENT_WAKE_CLEAR_LATER() {
	READ_VAR RECENT_WAKE_HALL "device" "board/hall"

	# Use nohup so it survives parent exit reliably!
	nohup sh -c '
		sleep "$1"
		rm -f "$2"
		[ -n "$3" ] && [ "$(cat "$3")" = 0 ] && printf "SLEEP_LID\n" 1<>"$4"
	' sh "$RECENT_WAKE_GRACE" "$RECENT_WAKE" "$RECENT_WAKE_HALL" "$MUOS_RUN_DIR/hotkey" >/dev/null 2>&1 &
}

ACTIVITY_TRACKER() {
	[ "${USE_ACTIVITY:-0}" -eq 1 ] || return 0

	TRACK_END=${2-} "$MUOS_TRACK_BIN" "$1"
}

CHECK_RA_AND_SAVE() {
	# This is the safest bet to get RetroArch to save state automatically
	# if the user has configured their settings to do so...

	READ_VAR SYSTEM_FOREGROUND_PROCESS "system" "foreground_process"
	[ "$SYSTEM_FOREGROUND_PROCESS" = "retroarch" ] && /usr/bin/retroarch --command "$1"

	# If you're reading this and thinking "WhAt AbOuT pOrTmAsTeR gAmEs?"
	# My answer is, you find out how to restore save game content and let us know!
}

MARK_RESUME_CONTENT() {
	if pgrep -f '/opt/muos/script/mux/launch.sh' >/dev/null 2>&1; then
		: >"$MUOS_RUN_DIR/resume_content"
	else
		rm -f "$MUOS_RUN_DIR/resume_content"
	fi
}

CHECK_MUXRETRO_AND_SAVE() {
	# muxretro hosts libretro cores in process, it listens for:
	# SIGUSR1 (save state + flush sram + pause + acknowledgement)
	# SIGUSR2 (resume)

	MUXRETRO_PID="$(pidof muxretro)"
	MUXRETRO_PID=${MUXRETRO_PID%% *}
	[ -n "$MUXRETRO_PID" ] || return 0

	if [ "$1" != "$MUXRETRO_SUSPEND_SIGNAL" ]; then
		kill -"$1" "$MUXRETRO_PID" 2>/dev/null || :
		return 0
	fi

	rm -f "$MUXRETRO_SAVE_READY" 2>/dev/null || :
	kill -"$MUXRETRO_SUSPEND_SIGNAL" "$MUXRETRO_PID" 2>/dev/null || return 0

	WAIT_STEP=0
	while [ "$WAIT_STEP" -lt "$MUXRETRO_SAVE_WAIT_STEPS" ]; do
		MUXRETRO_READY_PID=""
		[ -r "$MUXRETRO_SAVE_READY" ] && read -r MUXRETRO_READY_PID <"$MUXRETRO_SAVE_READY"
		if [ "$MUXRETRO_READY_PID" = "$MUXRETRO_PID" ]; then
			rm -f "$MUXRETRO_SAVE_READY" 2>/dev/null || :
			return 0
		fi
		kill -0 "$MUXRETRO_PID" 2>/dev/null || break
		sleep 0.05
		WAIT_STEP=$((WAIT_STEP + 1))
	done

	rm -f "$MUXRETRO_SAVE_READY" 2>/dev/null || :
	LOG_WARN "$0" 0 "SUSPEND" "Pickles save acknowledgement timed out; continuing suspend"
}

QUIET_WAKE_LIST="$MUOS_RUN_DIR/quiet_wake"
SPEAKER_AMP_SWITCH="HpSpeaker Switch"
WAKE_SOURCE_SNAPSHOT="$MUOS_RUN_DIR/wake_sources"
WAKE_IRQ_SNAPSHOT="$MUOS_RUN_DIR/wake_irqs"
WAKE_TRACE="$MUOS_LOG_DIR/wake.trace"
WAKE_IRQ_PATTERN="axp|pek|vbus|battery|rtc|alarm|wake|wlan|bt_|nmi|key|hall"

READ_SUSPEND_METRIC() {
	METRIC_VALUE=unavailable
	[ -r "$1" ] && IFS= read -r METRIC_VALUE <"$1"
	printf '%s\n' "${METRIC_VALUE:-unavailable}"
}

CAPTURE_SUSPEND_METRICS() {
	SUSPEND_START_EPOCH=$(date +%s)
	SUSPEND_START_CAPACITY=$(READ_SUSPEND_METRIC "$BATTERY_CAPACITY_PATH")
	SUSPEND_START_CHARGE=$(READ_SUSPEND_METRIC "$BATTERY_PATH/charge_counter")
	SUSPEND_START_VOLTAGE=$(READ_SUSPEND_METRIC "$BATTERY_VOLTAGE_PATH")
}

REPORT_SUSPEND_METRICS() {
	SUSPEND_END_EPOCH=$(date +%s)
	SUSPEND_END_CAPACITY=$(READ_SUSPEND_METRIC "$BATTERY_CAPACITY_PATH")
	SUSPEND_END_CHARGE=$(READ_SUSPEND_METRIC "$BATTERY_PATH/charge_counter")
	SUSPEND_END_VOLTAGE=$(READ_SUSPEND_METRIC "$BATTERY_VOLTAGE_PATH")
	SUSPEND_ELAPSED=$((SUSPEND_END_EPOCH - SUSPEND_START_EPOCH))
	SUSPEND_CAPACITY_DELTA=unavailable
	SUSPEND_CHARGE_DELTA=unavailable
	SUSPEND_AVERAGE_CURRENT=unavailable

	case "$SUSPEND_START_CAPACITY:$SUSPEND_END_CAPACITY" in
		*[!0-9:-]*) ;;
		*) SUSPEND_CAPACITY_DELTA=$((SUSPEND_END_CAPACITY - SUSPEND_START_CAPACITY)) ;;
	esac
	case "$SUSPEND_START_CHARGE:$SUSPEND_END_CHARGE" in
		*[!0-9:-]*) ;;
		*)
			SUSPEND_CHARGE_DELTA=$((SUSPEND_END_CHARGE - SUSPEND_START_CHARGE))
			[ "$SUSPEND_ELAPSED" -gt 0 ] && \
				SUSPEND_AVERAGE_CURRENT=$(((SUSPEND_START_CHARGE - SUSPEND_END_CHARGE) * 3600 / SUSPEND_ELAPSED))
			;;
	esac

	SUSPEND_RESIDENCY=$(READ_SUSPEND_METRIC /sys/kernel/wakeup_reasons/last_suspend_time)
	SUSPEND_LINE=$(printf 'Suspend metrics: elapsed=%ss capacity=%s->%s(delta=%s) charge=%s->%s(delta=%s) average_current=%suA voltage=%s->%s residency=%s' \
		"$SUSPEND_ELAPSED" "$SUSPEND_START_CAPACITY" "$SUSPEND_END_CAPACITY" "$SUSPEND_CAPACITY_DELTA" \
		"$SUSPEND_START_CHARGE" "$SUSPEND_END_CHARGE" "$SUSPEND_CHARGE_DELTA" "$SUSPEND_AVERAGE_CURRENT" \
		"$SUSPEND_START_VOLTAGE" "$SUSPEND_END_VOLTAGE" "$SUSPEND_RESIDENCY")
	LOG_INFO "$0" 0 "SUSPEND" "$SUSPEND_LINE"
	printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$SUSPEND_LINE" >>"$WAKE_TRACE" 2>/dev/null
}

# Can't sleep, clowns will eat me!
QUIET_WAKE_SOURCES() {
	: >"$QUIET_WAKE_LIST"

	{
		find /sys/devices/platform -maxdepth 4 \( -path "*btlpm*/power/wakeup" -o -path "*wlan*/power/wakeup" \) 2>/dev/null
		for BATTERY_WAKE in /sys/class/power_supply/*battery*/power/wakeup; do
			[ -e "$BATTERY_WAKE" ] && printf '%s\n' "$BATTERY_WAKE"
		done
	} |
		while IFS= read -r WAKE_CONTROL; do
			WAKE_VALUE=
			read -r WAKE_VALUE <"$WAKE_CONTROL" 2>/dev/null
			[ "$WAKE_VALUE" = enabled ] || continue

			printf '%s' disabled >"$WAKE_CONTROL" 2>/dev/null && printf '%s\n' "$WAKE_CONTROL" >>"$QUIET_WAKE_LIST"
		done
}

RESTORE_WAKE_SOURCES() {
	[ -r "$QUIET_WAKE_LIST" ] || return 0

	while IFS= read -r WAKE_CONTROL; do
		[ -w "$WAKE_CONTROL" ] && printf '%s' enabled >"$WAKE_CONTROL"
	done <"$QUIET_WAKE_LIST"

	rm -f "$QUIET_WAKE_LIST"
}

SNAPSHOT_WAKE_SOURCES() {
	awk 'NR > 1 { print $1, $4 }' /sys/kernel/debug/wakeup_sources >"$WAKE_SOURCE_SNAPSHOT" 2>/dev/null
	IRQ_COUNTS >"$WAKE_IRQ_SNAPSHOT"
}

IRQ_COUNTS() {
	awk -v pattern="$WAKE_IRQ_PATTERN" '
		NR == 1 { cpus = NF; next }
		{
			total = 0
			for (i = 2; i <= cpus + 1; i++) total += $i
			name = /hall switch$/ ? "hall-switch" : $NF
			if (tolower(name) ~ pattern) print $1, name, total
		}
	' /proc/interrupts 2>/dev/null
}

REPORT_WAKE_SOURCE() {
	WAKE_IRQ=
	read -r WAKE_IRQ </sys/power/pm_wakeup_irq 2>/dev/null

	WAKE_IRQ_NAME=
	if [ -n "$WAKE_IRQ" ]; then
		WAKE_IRQ_NAME=$(awk -v irq="$WAKE_IRQ:" '$1 == irq { print (/hall switch$/ ? "hall-switch" : $NF); exit }' /proc/interrupts 2>/dev/null)
	fi

	WOKEN_BY=
	if [ -r "$WAKE_SOURCE_SNAPSHOT" ]; then
		WOKEN_BY=$(awk 'NR == FNR { seen[$1] = $2; next } FNR > 1 && $4 > seen[$1] + 0 { printf "%s ", $1 }' \
			"$WAKE_SOURCE_SNAPSHOT" /sys/kernel/debug/wakeup_sources 2>/dev/null)
		rm -f "$WAKE_SOURCE_SNAPSHOT"
	fi

	FIRED_IRQS=
	if [ -r "$WAKE_IRQ_SNAPSHOT" ]; then
		FIRED_IRQS=$(IRQ_COUNTS | awk 'NR == FNR { seen[$1] = $3; next } $3 > seen[$1] + 0 { printf "%s ", $2 }' \
			"$WAKE_IRQ_SNAPSHOT" - 2>/dev/null)
		rm -f "$WAKE_IRQ_SNAPSHOT"
	fi

	WAKE_LINE=$(printf "Woke from sleep: %s(irq %s %s) fired: %s" "${WOKEN_BY:-no counted source }" \
		"${WAKE_IRQ:-unknown}" "${WAKE_IRQ_NAME:-unnamed}" "${FIRED_IRQS:-none}")
	LOG_INFO "$0" 0 "SUSPEND" "$WAKE_LINE"

	# Always kept as a spontaneous wake is rare on most devices... but good for logging!
	printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$WAKE_LINE" >>"$WAKE_TRACE" 2>/dev/null
	if [ "$(wc -l <"$WAKE_TRACE" 2>/dev/null)" -gt 50 ] 2>/dev/null; then
		tail -n 50 "$WAKE_TRACE" >"$WAKE_TRACE.tmp" && mv -f "$WAKE_TRACE.tmp" "$WAKE_TRACE"
	fi
}

SLEEP() {
	RECENT_WAKE_MARK
	SUSPEND_AUDIO_VOLUME=$(GET_ACTIVE_AUDIO_VOLUME)

	LED_CONTROL_CHANGE off
	ACTIVITY_TRACKER suspend

	CHECK_MUXRETRO_AND_SAVE "$MUXRETRO_SUSPEND_SIGNAL"
	CHECK_RA_AND_SAVE "SAVE_STATE"
	CHECK_RA_AND_SAVE "MENU_TOGGLE"

	/opt/muos/script/system/hook.sh sleep

	DISPLAY_OFF
	MIRROR_STOP
	SUSPEND_HOOK_DISPLAY off
	VOLUME_RAMP down
	amixer set "Master" mute >/dev/null 2>&1

	# Stop the pop!
	SPEAKER_AMP_STATE=
	if amixer -c 0 cget name="$SPEAKER_AMP_SWITCH" >/dev/null 2>&1; then
		SPEAKER_AMP_STATE=$(amixer -c 0 cget name="$SPEAKER_AMP_SWITCH" | sed -n 's/.*: values=//p')
		amixer -q -c 0 cset name="$SPEAKER_AMP_SWITCH" off >/dev/null 2>&1
	fi

	[ ! -w "$LED_NORMAL" ] || printf '0' >"$LED_NORMAL"

	case "$RUMBLE_SETTING" in
		3 | 5 | 6) RUMBLE "$RUMBLE_DEVICE" 0.3 ;;
	esac

	if [ "$HAS_NETWORK" -eq 1 ]; then
		/opt/muos/script/init/async/S02network.sh stop
	fi

	if [ "$HAS_NETWORK" -eq 1 ] && [ "$NET_NAME" = "8821cs" ]; then
		/opt/muos/script/init/S75bluetooth.sh stop
	fi

	/opt/muos/script/device/module.sh unload sleep

	if ! SUSPEND_HOOK_PREPARE_TEST; then
		SUSPEND_HOOK_LOG pm-test-unavailable
		return 0
	fi

	SUSPEND_HOOK_PREPARE_WAKE
	SUSPEND_HOOK_LOG entering

	/opt/muos/frontend/tool/muidle sleep

	QUIET_WAKE_SOURCES
	SNAPSHOT_WAKE_SOURCES
	CAPTURE_SUSPEND_METRICS

	if [ "$SUSPEND_TEST_ACTIVE" -eq 1 ]; then
		SUSPEND_HOOK_LOG pm-test-dispatch
		if echo "$SUSPEND_STATE" >"/sys/power/state"; then
			SUSPEND_HOOK_COMPLETE_TEST passed
			SUSPEND_HOOK_LOG pm-test-passed
		else
			SUSPEND_HOOK_COMPLETE_TEST failed
			SUSPEND_HOOK_LOG pm-test-failed
		fi
	elif RUN_SUSPEND_BACKEND; then
		SUSPEND_HOOK_LOG returned
	else
		SUSPEND_HOOK_LOG backend-error
	fi

	REPORT_SUSPEND_METRICS
	REPORT_WAKE_SOURCE
	RESTORE_WAKE_SOURCES

	SUSPEND_HOOK_RESTORE

	sleep 0.5
}

RESUME() {
	/opt/muos/frontend/tool/muidle wake

	# Normally already back on after mususpend, this covers SLEEP returning early
	SUSPEND_HOOK_DISPLAY on

	# Start module loads in the background. The LED, USB, CPU governor,
	# and brightness restore do not depend on it.  Network reconnect does
	# (the module needs to be loaded first), so we'll wait before that.
	/opt/muos/script/device/module.sh load &
	MODULE_PID=$!

	LED_CONTROL_CHANGE restore

	[ "$USB_FUNCTION" -ne 0 ] && /opt/muos/script/system/usb_gadget.sh resume

	if [ -s "$LED_STATE" ] && [ -w "$LED_NORMAL" ]; then
		cat "$LED_STATE" >"$LED_NORMAL"
	fi

	# Some stupid TrimUI GPU shenanigans
	READ_VAR DEVICE_SCREEN_SET_ALPHA "device" "screen/set_alpha"
	if [ "$DEVICE_SCREEN_SET_ALPHA" = "1" ]; then
		setalpha 0
		(
			ALPHA_TRY=0
			while [ "$ALPHA_TRY" -lt 20 ]; do
				sleep 0.2
				setalpha 0
				ALPHA_TRY=$((ALPHA_TRY + 1))
			done
		) &
	fi

	CPU_WAIT=0
	while [ ! -w "$CPU_GOV_PATH" ] && [ "$CPU_WAIT" -lt 30 ]; do
		sleep 0.05
		CPU_WAIT=$((CPU_WAIT + 1))
	done
	REAPPLY_PERFORMANCE

	# Network module must be loaded before attempting reconnect
	wait "$MODULE_PID"
	UPTIME_SEC >"$MUOS_RUN_DIR/input_resume"

	if [ "$HAS_NETWORK" -eq 1 ] && [ "$NET_NAME" = "8821cs" ]; then
		/opt/muos/script/init/S75bluetooth.sh start &
	fi

	if [ "$HAS_NETWORK" -eq 1 ] && [ "$CONNECT_ON_WAKE" -eq 1 ]; then
		/opt/muos/script/init/async/S02network.sh start &
	fi

	ACTIVITY_TRACKER resume &

	# We're going to wait for the predefined grace period to stop sleep suspend from triggering again
	RECENT_WAKE_CLEAR_LATER

	# Restart hotkey just in case something explodes
	HOTKEY restart &

	CHECK_MUXRETRO_AND_SAVE "$MUXRETRO_RESUME_SIGNAL"
	CHECK_RA_AND_SAVE "MENU_TOGGLE"

	MIRROR_START &

	# Settle the codec on silence before the amplifier comes back on, the same as the boot fella
	if [ -n "$SPEAKER_AMP_STATE" ]; then
		/opt/muos/script/init/S80audio.sh prime >/dev/null 2>&1 ||
			LOG_WARN "$0" 0 "SUSPEND" "Audio output priming did not complete"
		amixer -q -c 0 cset name="$SPEAKER_AMP_SWITCH" "$SPEAKER_AMP_STATE" >/dev/null 2>&1
	fi

	[ -z "$(GET_VAR "device" "audio/path_mute")" ] || /opt/muos/script/device/headphone.sh wake
	APPLY_AUDIO_MIXER "$(ALSA_CARD)"

	amixer set "Master" unmute >/dev/null 2>&1
	[ -n "$SPEAKER_AMP_STATE" ] || VOLUME_RAMP up "$SUSPEND_AUDIO_VOLUME"

	SUSPEND_HOOK_LOG display-resume-start
	DISPLAY_WRITE lcd0 enable 0

	E_BRIGHT="$DEFAULT_BRIGHTNESS"

	# Some display panels don't like to resume on lower backlights due
	# to potential voltage lines or some shit... so let's resume on
	# a bit more brightness unfortunately!
	[ "$E_BRIGHT" -le 8 ] && E_BRIGHT=16

	# We're going to do this twice because of how our brightness script
	# works with existing integer values.  It's a precise system!
	_UPTIME=$(cut -d. -f1 /proc/uptime)

	B=0
	while [ $B -lt 2 ]; do
		if [ $((_UPTIME % 2)) -eq 0 ]; then
			E_BRIGHT=$((E_BRIGHT + 1))
		else
			E_BRIGHT=$((E_BRIGHT - 1))
		fi

		_UPTIME=$((_UPTIME + 1))

		[ "$E_BRIGHT" -gt "$MAX_BRIGHT" ] && E_BRIGHT="$((MAX_BRIGHT - 16))"

		# The first nudge only wakes the panel, so it is not saved and nothing
		# watching the brightness setting sees a change that is about to undo itself
		if [ "$B" -eq 0 ]; then
			/opt/muos/script/device/bright.sh "$E_BRIGHT" transient
		else
			/opt/muos/script/device/bright.sh "$E_BRIGHT"
		fi
		B=$((B + 1))
	done

	SUSPEND_HOOK_LOG display-resume-end
	/opt/muos/script/system/hook.sh awake
}

FAKE_SLEEP=0
CHARGER_CONNECTED && FAKE_SLEEP=1

# Plugged in, so the sleep and shutdown timer is ignored and we stay asleep until woken
if [ "$FAKE_SLEEP" -eq 1 ]; then
	case "$SHUTDOWN_TIME_SETTING" in
		-2 | -1 | 2) ;;
		*) SHUTDOWN_TIME_SETTING=-1 ;;
	esac
fi

RECENT_WAKE_SET && exit 0
rm -f "$QUIET_HALT"

case "$SHUTDOWN_TIME_SETTING" in
	-2) ;;
	-1)
		SLEEP && RESUME
		;;
	2)
		MARK_RESUME_CONTENT
		CHECK_RA_AND_SAVE "CLOSE_CONTENT"
		/opt/muos/script/mux/quit.sh poweroff sleep
		;;
	*)
		S_EPOCH="$RTC_WAKE_PATH/since_epoch"
		W_ALARM="$RTC_WAKE_PATH/wakealarm"

		CURRENT_EPOCH=$(cat "$S_EPOCH")
		WAKE_EPOCH=$((CURRENT_EPOCH + SHUTDOWN_TIME_SETTING))

		SLEEP

		if [ -e "$QUIET_HALT" ] || DEADLINE_REACHED; then
			QUIET_HALT_PREPARE
			ACTIVITY_TRACKER stop poweroff
			MARK_RESUME_CONTENT
			CHECK_RA_AND_SAVE "CLOSE_CONTENT"
			# mususpend owns the RTC alarm now; clear any leftover before quitting
			printf '0' 2>/dev/null >"$W_ALARM" || :
			/opt/muos/script/mux/quit.sh poweroff sleep
		else
			RESUME
		fi

		printf '0' 2>/dev/null >"$W_ALARM" || :
		;;
esac
