#!/bin/sh

[ -n "$MUOS_DISPLAY_LOADED" ] || . /opt/muos/script/var/display.sh
[ -n "$MUOS_SERVICE_LOADED" ] || . /opt/muos/script/var/service.sh

READ_VAR FACTORY_RESET "config" "boot/factory_reset"
READ_VAR GOVERNOR "device" "cpu/governor"
READ_VAR DEBUG_FS "device" "board/debugfs"

DO_START() {
	mkdir -p "/tmp/muos"
	rm -rf "$MUOS_LOG_DIR"/*.log "/opt/muxtmp"

	LOG_INFO "$0" 0 "BOOTING" "Creating Required Run Directory"
	mkdir -p "$MUOS_RUN_DIR"

	READ_VAR KERNEL_LOG "config" "danger/kernellog"
	case "$KERNEL_LOG" in
		1) PRINTK=1 ;;
		2) PRINTK=3 ;;
		3) PRINTK=4 ;;
		4) PRINTK=7 ;;
		*) PRINTK=0 ;;
	esac

	LOG_INFO "$0" 0 "BOOTING" "$(printf "Setting kernel log level to %d" "$PRINTK")"
	printf "%d\t7\t1\t%d\n" "$PRINTK" "$PRINTK" >/proc/sys/kernel/printk
	printf "10\n" >/proc/sys/kernel/panic
	printf "1000\n" >/proc/sys/vm/dirty_expire_centisecs

	grep -qE "defaults\.(ctl|pcm)\.card [1-9]" /usr/share/alsa/alsa.conf 2>/dev/null && \
		sed -i -E "s/(defaults\.(ctl|pcm)\.card) [0-9]+/\1 0/g" /usr/share/alsa/alsa.conf

	if [ ! -L /usr/share/soundfonts ]; then
		LOG_INFO "$0" 0 "BOOTING" "Relocating Soundfonts To Share Directory"
		mkdir -p "$MUOS_SHARE_DIR/soundfont"
		[ -d /usr/share/soundfonts ] && mv -n /usr/share/soundfonts/* "$MUOS_SHARE_DIR/soundfont/" 2>/dev/null
		rm -rf /usr/share/soundfonts
		ln -sf "$MUOS_SHARE_DIR/soundfont" /usr/share/soundfonts
	fi

	READ_VAR CONFIG_SETTINGS_POWER_SHUTDOWN "config" "settings/power/shutdown"
	case "$CONFIG_SETTINGS_POWER_SHUTDOWN" in
		3600) SET_VAR "config" "settings/power/shutdown" 1800 ;;
	esac

	SEED_BOARD_DEFAULTS

	LOG_INFO "$0" 0 "BOOTING" "Setting 'performance' Governor"
	printf "performance" >"$GOVERNOR"

	LED_CONTROL_CHANGE off &

	# The HDMI switch can mount this first while running alongside async init
	if [ "$DEBUG_FS" -eq 1 ] && ! grep -q " /sys/kernel/debug debugfs " /proc/mounts; then
		mount -t debugfs debugfs /sys/kernel/debug
	fi

	/opt/muos/script/device/module.sh load
	: >"$MUOS_RUN_DIR/module_ready"

	DEVICE_DISPLAY_START() { :; }
	DEVICE_FACTORY_WARNING_START() { /opt/muos/frontend/module/muwarn & }
	# shellcheck source=/dev/null
	DEVICE_FRONTEND_SCRIPT=$(DEVICE_SCRIPT frontend.sh) && . "$DEVICE_FRONTEND_SCRIPT"
	DEVICE_DISPLAY_START

	if [ "$FACTORY_RESET" -eq 1 ]; then
		DEVICE_FACTORY_WARNING_START
		: >"$MUOS_RUN_DIR/muwarn_started"
	fi

	IFS= read -r MU_UPTIME _ </proc/uptime

	SET_VAR "system" "resume_uptime" "$MU_UPTIME"

	LOG_INFO "$0" 0 "BOOTING" "Setting OS Release"
	/opt/muos/script/system/os_release.sh &

	: >"$MUOS_RUN_DIR/net_start"

	LOG_INFO "$0" 0 "BOOTING" "Starting Battery Watchdog"
	BATTERY start

	LOG_INFO "$0" 0 "BOOTING" "Reset temporary screen rotation and zoom"
	rm -f "/opt/muos/device/config/screen/s_rotate" "/opt/muos/device/config/screen/s_zoom" &
}

DO_STOP() {
	timeout 5 sh -c 'BATTERY stop' 2>/dev/null
	[ "$DEBUG_FS" -eq 1 ] && umount /sys/kernel/debug 2>/dev/null

	if ! timeout 10 /opt/muos/script/device/module.sh unload; then
		LOG_WARN "$0" 0 "SHUTDOWN" "Module unload timed out or failed... continuing!"
	fi
}

case "$1" in
	start)
		DO_START
		;;
	stop)
		DO_STOP
		;;
	restart)
		DO_STOP
		DO_START
		;;
	*)
		printf "Usage: %s {start|stop|restart}\n" "$0" >&2
		exit 1
		;;
esac
