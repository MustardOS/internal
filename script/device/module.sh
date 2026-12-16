#!/bin/sh

. /opt/muos/script/var/log.sh

HAS_NETWORK=$(BOARD_HAS network && echo 1 || echo 0)
READ_VAR NET_NAME "device" "network/name"

RUMBLE_GPIO_LOW() {
	READ_VAR DEVICE_BOARD_RUMBLE_GPIO_DIR "device" "board/rumble_gpio_dir"
	[ "$DEVICE_BOARD_RUMBLE_GPIO_DIR" = low ] || return 0

	READ_VAR RUMBLE_GPIO "device" "board/rumble"
	case "$RUMBLE_GPIO" in
		/sys/class/gpio/gpio*/value) RUMBLE_GPIO=${RUMBLE_GPIO%/value} ;;
		*) return 0 ;;
	esac

	[ -d "$RUMBLE_GPIO" ] || printf '%s' "${RUMBLE_GPIO#/sys/class/gpio/gpio}" >/sys/class/gpio/export 2>/dev/null || return 1
	[ -d "$RUMBLE_GPIO" ] || return 1

	printf "%s" low >"$RUMBLE_GPIO/direction"
}

# Out-of-tree modules are only valid for the exact kernel build in board/module_build.
# If the kernel is rebuilt, they are skipped (no crash) until the module is rebuilt.
LOAD_EXTRA_MODULE() {
	READ_VAR MODULE_EXTRA "device" "board/module_extra"
	[ -n "$MODULE_EXTRA" ] || return 0

	EXTRA_NAME=${MODULE_EXTRA%%:*}
	EXTRA_KO="/opt/muos/device/module/${MODULE_EXTRA#*:}"
	[ -e "/dev/$EXTRA_NAME" ] && return 0
	grep -q "^$EXTRA_NAME " /proc/modules && return 0

	if [ "$(uname -v)" = "$(GET_VAR "device" "board/module_build")" ] && [ -f "$EXTRA_KO" ]; then
		insmod "$EXTRA_KO"
	else
		LOG_WARN "$0" 0 "MODULE" "$EXTRA_NAME skipped: kernel build does not match"
	fi
}

GPU_MAX_FREQ() {
	READ_VAR GPU_PATH "device" "gpu/max_path"
	[ -n "$GPU_PATH" ] || return 0
	READ_VAR CONFIG_SETTINGS_ADVANCED_MAXGPU "config" "settings/advanced/maxgpu"
	[ "$CONFIG_SETTINGS_ADVANCED_MAXGPU" -eq 1 ] || return 0

	READ_VAR GPU_FREQ "config" "danger/gpu_max"
	case "$GPU_FREQ" in
		'' | 0 | *[!0-9]*)
			GPU_FREQ=$(tr ' ' '\n' <"$GPU_PATH/devfreq/gpu/available_frequencies" 2>/dev/null | grep -v '^$' | sort -n | tail -1)
			;;
	esac
	[ -n "$GPU_FREQ" ] || GPU_FREQ=$(GET_VAR "device" "gpu/max_default")
	[ -n "$GPU_FREQ" ] || return 0

	# The maximum goes first so a raised minimum is never refused for sitting above it
	printf "always_on" >"$GPU_PATH/power_policy"
	printf "%s" "$GPU_FREQ" >"$GPU_PATH/devfreq/gpu/max_freq"
	printf "%s" "$GPU_FREQ" >"$GPU_PATH/devfreq/gpu/min_freq"
}

# Once muinput owns the source device, the raw key driver is unbound so only one copy reaches userspace
ISOLATE_INPUT() {
	read -r ISOLATE_SOURCE ISOLATE_DRIVER <<EOF
$(GET_VAR "device" "board/input_isolate")
EOF
	[ -n "$ISOLATE_DRIVER" ] || return 0

	(
		DRIVER_PATH="/sys/bus/platform/drivers/$ISOLATE_DRIVER"
		ISOLATION_ATTEMPT=0
		while [ "$ISOLATION_ATTEMPT" -lt 50 ]; do
			if [ -c "/dev/muinput/$ISOLATE_SOURCE" ]; then
				rm -f "/dev/input/by-path/platform-$ISOLATE_DRIVER-event"
				if [ -e "$DRIVER_PATH/$ISOLATE_DRIVER" ]; then
					printf '%s' "$ISOLATE_DRIVER" >"$DRIVER_PATH/unbind"
					exit 0
				fi
			fi
			ISOLATION_ATTEMPT=$((ISOLATION_ATTEMPT + 1))
			sleep 0.1
		done
	) &
}

MODULES_DIR="/lib/modules/$(uname -r)"
DEPMOD_STAMP="$MODULES_DIR/depmod.stamp"
if [ ! -f "$DEPMOD_STAMP" ] || [ -n "$(find "$MODULES_DIR" -newer "$DEPMOD_STAMP" -maxdepth 0)" ]; then
	depmod -a 2>/dev/null && touch "$DEPMOD_STAMP"
fi

READ_VAR GPU_MODULE "device" "board/gpu_module"

case "$1" in
	load)
		[ -z "$GPU_MODULE" ] || modprobe -q "$GPU_MODULE" || LOG_ERROR "$0" 0 "MODULE" "Could not load $GPU_MODULE"

		for LOAD_MODULE in $(GET_VAR "device" "board/modules_load"); do
			modprobe -q "$LOAD_MODULE"
		done

		RUN_DEVICE_SCRIPT module_hook.sh load
		RUMBLE_GPIO_LOW
		LOAD_EXTRA_MODULE
		GPU_MAX_FREQ

		READ_VAR DEVICE_STORAGE_EMMC_MODULE "device" "storage/emmc_module"
		[ -z "$DEVICE_STORAGE_EMMC_MODULE" ] || /opt/muos/script/device/emmc.sh load

		READ_VAR DEVICE_BOARD_MUINPUT "device" "board/muinput"
		if [ "$DEVICE_BOARD_MUINPUT" = 1 ] && ! pidof muinput >/dev/null 2>&1; then
			/opt/muos/frontend/daemon/muinput &
		fi

		ISOLATE_INPUT
		;;
	unload)
		READ_VAR NET_KEEP_ON_SLEEP "device" "network/keep_on_sleep"
		if [ "$HAS_NETWORK" -eq 1 ] && { [ "${2:-}" != sleep ] || [ "$NET_KEEP_ON_SLEEP" != 1 ]; }; then
			modprobe -qr "$NET_NAME"
		fi
		[ -z "$GPU_MODULE" ] || modprobe -qr "$GPU_MODULE"

		for UNLOAD_MODULE in $(GET_VAR "device" "board/modules_rmmod"); do
			rmmod "$UNLOAD_MODULE" 2>/dev/null
		done
		for UNLOAD_MODULE in $(GET_VAR "device" "board/modules_unload"); do
			modprobe -qr "$UNLOAD_MODULE"
		done
		;;
	*)
		printf "Usage: %s {load|unload [sleep]}\n" "$0" >&2
		exit 1
		;;
esac
