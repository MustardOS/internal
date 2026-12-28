#!/bin/sh
# NEVER_CANCEL: 1

. /opt/muos/script/var/service.sh
. /opt/muos/script/var/theme.sh
. /opt/muos/script/var/ui.sh

TASK_IS_NATIVE || FRONTEND stop

COMMAND=$(basename "$0")

USAGE() {
	TASK_ERROR "bad_arguments" "$(printf "Usage: %s <set|clear> [image] [mode]" "$COMMAND")"
	TASK_IS_NATIVE || FRONTEND start custom
	exit 1
}

ALL_DONE() {
	if [ "$1" -eq 0 ]; then
		TASK_COMPLETE "$2"
	else
		TASK_ERROR "bootlogo_failed" "$2"
	fi
	TASK_IS_NATIVE || FRONTEND start custom
	exit "$1"
}

SET_LOGO() {
	IMAGE="$1"
	MODE="$2"

	[ -f "$IMAGE" ] || {
		ALL_DONE 1 "No such image: $IMAGE"
	}

	TASK_STATUS "Reading Boot Logo"
	TASK_DETAIL "$(basename "$IMAGE")"
	TASK_PROGRESS 10 100

	READ_VAR BOOT_MOUNT "device" "storage/boot/mount"
	mountpoint -q "$BOOT_MOUNT" || ALL_DONE 1 "Boot storage is not mounted"

	READ_VAR DEVICE_W "device" "screen/internal/width"
	READ_VAR DEVICE_H "device" "screen/internal/height"

	[ -n "$DEVICE_W" ] || DEVICE_W=$(GET_VAR "device" "screen/width")
	[ -n "$DEVICE_H" ] || DEVICE_H=$(GET_VAR "device" "screen/height")

	TASK_STATUS "Converting for Device"
	TASK_PROGRESS 40 100

	# Keep the installed logo intact until conversion and any board-specific
	# bootloader write have succeeded.
	STAGED_LOGO="$BOOT_MOUNT/.bootlogo-$$.bmp"
	PREVIEW="/tmp/logo_out_$$.png"
	READ_VAR REDRAW "device" "screen/boot_splash_redraw"
	[ "$REDRAW" = 3 ] && PREVIEW="$MUOS_SHARE_DIR/bootlogo/.custom-$$.png"
	trap 'rm -f "$STAGED_LOGO" "$PREVIEW"' EXIT
	APPLY_LOGO_IMAGE "$IMAGE" "$STAGED_LOGO" "$MODE" "$PREVIEW" ||
		ALL_DONE 1 "Boot logo conversion failed"

	TASK_STATUS "Writing Boot Logo"
	TASK_PROGRESS 70 100

	RUN_DEVICE_SCRIPT bootlogo.sh apply "$STAGED_LOGO" ||
		ALL_DONE 1 "Boot logo could not be written to the bootloader"
	mv -f "$STAGED_LOGO" "$BOOT_MOUNT/bootlogo.bmp" || ALL_DONE 1 "Boot logo could not be installed"

	# Some panels redraw before BOOT is mounted. Keep an upright copy for musplash.
	if [ "$REDRAW" = 3 ]; then
		mv -f "$PREVIEW" "$MUOS_SHARE_DIR/bootlogo/custom.png" ||
			ALL_DONE 1 "Boot logo could not be saved for early startup"
	fi

	# A theme chosen earlier in this session must not overwrite this newer selection on shutdown.
	if [ -f /tmp/btl_go ]; then
		BOOTLOGO_THEME
		UPDATE_CHARGE_LOGO
		rm -f /tmp/btl_go || ALL_DONE 1 "Pending theme logo could not be cleared"
	fi
	sync

	TASK_PROGRESS 100 100

	ALL_DONE 0 "Completed"
}

CLEAR_LOGO() {
	TASK_STATUS "Restoring Theme Boot Logo"
	TASK_PROGRESS 10 100

	TASK_STATUS "Converting for Device"
	TASK_PROGRESS 40 100

	UPDATE_BOOTLOGO || ALL_DONE 1 "Theme boot logo could not be restored"

	TASK_STATUS "Writing Boot Logo"
	TASK_PROGRESS 100 100

	ALL_DONE 0 "Completed"
}

[ "$#" -ge 1 ] || USAGE

case "$1" in
	set)
		[ "$#" -eq 3 ] || USAGE
		SET_LOGO "$2" "$3"
		;;
	clear) CLEAR_LOGO ;;
	*) USAGE ;;
esac
