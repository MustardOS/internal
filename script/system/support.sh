#!/bin/sh

. /opt/muos/script/var/log.sh

COPY_RATE=8192

READ_VAR ROM_MOUNT "device" "storage/rom/mount"
READ_VAR SDCARD_MOUNT "device" "storage/sdcard/mount"

SUPPORT_FROM="$ROM_MOUNT/MUOS/bios"
SUPPORT_TO="$SDCARD_MOUNT/MUOS/bios"
SUPPORT_ARCHIVE="$MUOS_SHARE_DIR/archive/muos.init"

SUPPORT_NAMES() {
	{
		unzip -Z1 "$SUPPORT_ARCHIVE.zip" "init/MUOS/bios/*" 2>/dev/null | cut -d / -f 4
		sed -n 's#^.*	MUOS/bios/\([^/]*\).*#\1#p' "$SUPPORT_ARCHIVE.list" 2>/dev/null
	} | sort -u | while IFS= read -r NAME; do
		[ -n "$NAME" ] && [ -e "$SUPPORT_FROM/$NAME" ] && printf '%s\n' "$NAME"
	done
}

WAIT_FOR_MENU() {
	while [ "$(GET_VAR "system" "foreground_process")" != "muxfrontend" ]; do sleep 5; done
}

[ -d "$SUPPORT_FROM" ] && [ -d "$SUPPORT_TO" ] || exit 0

CARD=$(findmnt -rn -M "$SDCARD_MOUNT" -o UUID)
[ -n "$CARD" ] || exit 0
READ_VAR SUPPORT_DONE "system" "support_$CARD"
[ "$SUPPORT_DONE" = 1 ] && exit 0

NAMES=$(SUPPORT_NAMES)
[ -n "$NAMES" ] || exit 0

BLOCK=$(stat -f -c %S "$SUPPORT_TO")
NEEDED=$(printf '%s\n' "$NAMES" | (cd "$SUPPORT_FROM" && tr '\n' '\0' | xargs -0 sh -c 'find "$@" -type f -exec ls -ln {} +' sh) |
	awk -v BLOCK="${BLOCK:-4096}" '{ TOTAL += int(($5 + BLOCK - 1) / BLOCK) } END { printf "%d", TOTAL * BLOCK / 1024 }')
SPACE=$(df -k "$SUPPORT_TO" | awk 'NR == 2 { print $4 }')
if [ "${SPACE:-0}" -lt "$((NEEDED + NEEDED / 20))" ]; then
	LOG_WARN "$0" 0 "SUPPORT" "Not enough space on SD2 for the support files, $NEEDED KB needed"
	exit 0
fi

LOG_INFO "$0" 0 "SUPPORT" "Copying missing support files from SD1 to SD2"
printf '%s\n' "$NAMES" | while IFS= read -r NAME; do
	WAIT_FOR_MENU
	ionice -c 3 nice -n 19 rsync --recursive --times --ignore-existing --bwlimit="$COPY_RATE" \
		"$SUPPORT_FROM/$NAME" "$SUPPORT_TO/" </dev/null || exit 1
done || {
	LOG_WARN "$0" 0 "SUPPORT" "The support files could not all be copied, trying again at the next start"
	exit 1
}

sync
SET_VAR "system" "support_$CARD" "1"
LOG_SUCCESS "$0" 0 "SUPPORT" "SD2 has all of the support files"
