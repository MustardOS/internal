#!/bin/sh

[ -n "$MUOS_LOG_LOADED" ] || . /opt/muos/script/var/log.sh
[ -n "$MUOS_THEME_LOADED" ] || . /opt/muos/script/var/theme.sh

READ_VAR FACTORY_RESET "config" "boot/factory_reset"
[ "$FACTORY_RESET" -eq 1 ] && exit 0

READ_VAR ROM_MOUNT "device" "storage/rom/mount"

READ_VAR BOOT_DEV "device" "storage/boot/dev"
READ_VAR BOOT_SEP "device" "storage/boot/sep"
READ_VAR BOOT_NUM "device" "storage/boot/num"
READ_VAR BOOT_TYPE "device" "storage/boot/type"
READ_VAR BOOT_MOUNT "device" "storage/boot/mount"
READ_VAR SPLASH_REDRAW "device" "screen/boot_splash_redraw"

MOUNT_BOOT() {
	DEVICE="${BOOT_DEV}${BOOT_SEP}${BOOT_NUM}"

	[ "$BOOT_TYPE" = vfat ] && fsck.fat -a -w "/dev/$DEVICE" >/dev/null 2>&1

	if mount -t "$BOOT_TYPE" -o rw,utf8,noatime,nofail "/dev/$DEVICE" "$BOOT_MOUNT"; then
		if [ ! -f "$BOOT_MOUNT/bootlogo.bmp" ]; then
			READ_VAR BOOT_W "device" "screen/internal/width"
			READ_VAR BOOT_H "device" "screen/internal/height"
			[ -n "$BOOT_W" ] || BOOT_W=$(GET_VAR "device" "screen/width")
			[ -n "$BOOT_H" ] || BOOT_H=$(GET_VAR "device" "screen/height")
			BOOT_LOGO="$MUOS_SHARE_DIR/bootlogo/${BOOT_W}x${BOOT_H}/bootlogo.bmp"
			[ -f "$BOOT_LOGO" ] && cp -f "$BOOT_LOGO" "$BOOT_MOUNT/bootlogo.bmp" &&
				DEVICE_THEME_FIX "bootlogo" "$BOOT_MOUNT/bootlogo.bmp" >/dev/null
		fi
		SET_VAR "device" "storage/boot/active" "1"
		SET_VAR "device" "storage/boot/label" "$(blkid -o value -s LABEL "/dev/$DEVICE")"

		# U-Boot's Vita Pro logo still comes from its resource partition.
		# Once Linux has mounted BOOT, redraw the themed copy as a single
		# frame before the frontend claims the display.
		case "$SPLASH_REDRAW" in
			1 | 2)
				if CAPABLE theme && [ -f "$BOOT_MOUNT/bootlogo.bmp" ]; then
					SHOW_SPLASH content "" 0 "$BOOT_MOUNT/bootlogo.bmp" 0 0 0 ||
						LOG_WARN "$0" 0 "BOOTING" "BOOT partition logo splash could not be shown"
				fi
				;;
		esac
	fi
}

DO_START() {
	[ "$SPLASH_REDRAW" = 2 ] && MOUNT_BOOT &

	mount -t configfs none /sys/kernel/config
	/opt/muos/script/device/emmc.sh load

	# Boards that load a filesystem module by hand wait up to 10 seconds for it
	READ_VAR WAIT_MODULE "device" "storage/wait_module"
	if [ -n "$WAIT_MODULE" ]; then
		ELAPSED=0
		while [ ! -d "/sys/module/$WAIT_MODULE" ] && [ "$ELAPSED" -lt 100 ]; do
			sleep 0.1
			ELAPSED=$((ELAPSED + 1))
		done
	fi

	# These scripts return as soon as the necessary mounts are available, but also
	# leave background jobs running that respond to future media add/remove events.
	/opt/muos/script/device/storage.sh "rom" "mount" 1 &
	ROM_PID=$!

	/opt/muos/script/device/storage.sh "sdcard" "mount" 1 &
	SD_PID=$!

	# Going to comment this out for now, it seems not everyone is interested in
	# USB mounting and perhaps we could add this functionality somewhere else?
	# /opt/muos/script/device/storage.sh "usb" "mount" 1 &

	# Wait only for the mounts required by the boot process to become available
	wait $ROM_PID $SD_PID

	# Set up bind mounts under /run/muos/storage. Creates /run/muos/storage/mounted
	# upon completion to unblock the rest of the boot process.
	/opt/muos/script/device/bind.sh &
	BIND_PID=$!

	# Mount boot partition and start watching for USB storage. These aren't needed
	# by the rest of the boot process, so handle them after bind mounts are set up.
	[ "$SPLASH_REDRAW" = 2 ] || MOUNT_BOOT &

	LOG_INFO "$0" 0 "BOOTING" "Checking for Safety Script"
	OOPS="$ROM_MOUNT/oops.sh"
	[ -x "$OOPS" ] && "$OOPS" && rm -f "$OOPS"

	wait "$BIND_PID"
}

DO_STOP() {
	STOP_STATUS=0

	# Bind mounts keep the backing filesystem active even after a lazy detach.
	# Remove every bind view before unmounting either physical storage device.
	if ! /opt/muos/script/device/bind.sh down; then
		LOG_ERROR "$0" 0 "BOOTING" "Storage bind mounts could not be cleanly removed"
		STOP_STATUS=1
	fi

	/opt/muos/script/device/storage.sh "sdcard" "down" || STOP_STATUS=1
	/opt/muos/script/device/storage.sh "rom" "down" || STOP_STATUS=1

	DEVICE="${BOOT_DEV}${BOOT_SEP}${BOOT_NUM}"
	umount "$BOOT_MOUNT" 2>/dev/null || umount -l "$BOOT_MOUNT" 2>/dev/null

	umount /sys/kernel/config 2>/dev/null
	return "$STOP_STATUS"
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
	status)
		/opt/muos/script/device/storage.sh "rom" "status"
		/opt/muos/script/device/storage.sh "sdcard" "status"
		;;
	*)
		printf "Usage: %s {start|stop|restart|status}\n" "$0" >&2
		exit 1
		;;
esac
