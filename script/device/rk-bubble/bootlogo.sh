#!/bin/sh

. /opt/muos/script/var/log.sh

READ_VAR BOOT_MOUNT "device" "storage/boot/mount"
READ_VAR LOGO_FILE "device" "bootlogo/file"
READ_VAR LOGO_MAX "device" "bootlogo/max"
STAGED="$BOOT_MOUNT/$LOGO_FILE"

APPLY() {
	SRC=$1
	[ -f "$SRC" ] || {
		LOG_ERROR "$0" 0 "BOOTLOGO" "No such image: $SRC"
		return 1
	}
	[ -n "$BOOT_MOUNT" ] && [ -n "$LOGO_FILE" ] && [ -n "$LOGO_MAX" ] || return 1

	READ_VAR SCREEN_W "device" "screen/internal/width"
	READ_VAR SCREEN_H "device" "screen/internal/height"
	[ -n "$SCREEN_W" ] && [ -n "$SCREEN_H" ] || return 1

	if ! /opt/muos/frontend/tool/mubootlogo "$SRC" "$STAGED" "$SCREEN_W" "$SCREEN_H" "$LOGO_MAX" >/dev/null; then
		LOG_ERROR "$0" 0 "BOOTLOGO" "Unable to stage the boot logo"
		return 1
	fi

	sync
	LOG_INFO "$0" 0 "BOOTLOGO" "Boot logo staged, U-Boot writes it to SPI flash on the next boot"
	return 0
}

RESTORE() {
	[ -n "$BOOT_MOUNT" ] && [ -n "$LOGO_FILE" ] || return 0
	rm -f "$STAGED" && sync
}

case "$1" in
	apply) APPLY "$2" ;;
	restore) RESTORE ;;
	*)
		printf 'Usage: %s apply IMAGE | restore\n' "$0" >&2
		exit 1
		;;
esac
