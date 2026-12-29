#!/bin/sh

. /opt/muos/script/var/log.sh

READ_VAR LOGO_RESOURCE "device" "bootlogo/resource"
[ -z "$LOGO_RESOURCE" ] || exec /opt/muos/script/device/bootlogo_resource.sh "$@"

READ_VAR BOOT_MOUNT "device" "storage/boot/mount"
READ_VAR LOGO_FILE "device" "bootlogo/file"
READ_VAR LOGO_MAX "device" "bootlogo/max"
LOGO_PATH="$BOOT_MOUNT/$LOGO_FILE"

WRITE_LOGO() {
	if [ -n "$LOGO_MAX" ]; then
		/opt/muos/frontend/tool/mubootlogo "$1" "$LOGO_PATH" "$SCREEN_W" "$SCREEN_H" "$LOGO_MAX" >/dev/null
	else
		cp -f "$1" "$LOGO_PATH"
	fi
}

APPLY() {
	SRC=$1
	[ -f "$SRC" ] || {
		LOG_ERROR "$0" 0 "BOOTLOGO" "No such image: $SRC"
		return 1
	}
	[ -n "$BOOT_MOUNT" ] || return 1
	# Most boards read bootlogo.bmp directly. Only write a second file
	# when the bootloader requires a different name or format.
	[ -n "$LOGO_FILE" ] || return 0

	READ_VAR SCREEN_W "device" "screen/internal/width"
	READ_VAR SCREEN_H "device" "screen/internal/height"
	[ -n "$SCREEN_W" ] && [ -n "$SCREEN_H" ] || return 1

	if ! WRITE_LOGO "$SRC"; then
		LOG_ERROR "$0" 0 "BOOTLOGO" "Unable to write the boot logo"
		return 1
	fi

	sync
	LOG_INFO "$0" 0 "BOOTLOGO" "Boot logo written to $LOGO_FILE"
	return 0
}

RESTORE() {
	[ -n "$BOOT_MOUNT" ] && [ -n "$LOGO_FILE" ] && [ -n "$LOGO_MAX" ] || return 0
	rm -f "$LOGO_PATH" && sync
}

case "$1" in
	apply) APPLY "$2" ;;
	restore) RESTORE ;;
	*)
		printf 'Usage: %s apply IMAGE | restore\n' "$0" >&2
		exit 1
		;;
esac
