#!/bin/sh

. /opt/muos/script/var/log.sh

READ_VAR TRAINING_SKIP "device" "board/training_skip"
[ -n "$TRAINING_SKIP" ] || exit 0

read -r LOADER_SECTOR NOTE_REGISTER <<EOF
$TRAINING_SKIP
EOF
[ -n "$NOTE_REGISTER" ] || exit 0

START_TRIED=0x4D555420
START_FAILED=0x4D555421
MISS_LIMIT=3

LOADER_MARK=MUTRAIN1
LOADER_MARK_AT=4856
ALLOW_AT=151
CHECKSUM_AT=15
NUMBER_AT=180

LOADER_COPY="$MUOS_RUN_DIR/loader_sector"

READ_BYTE() {
	hexdump -s "$1" -n 1 -e '1/1 "%u"' "$LOADER_COPY"
}

FLIP_TOP_BIT() {
	printf "\\$(printf '%03o' $((($(READ_BYTE "$1") + 128) % 256)))" |
		dd of="$LOADER_COPY" bs=1 seek="$1" conv=notrunc 2>/dev/null
}

READ_VAR MISSES "config" "boot/training_misses"
case "$MISSES" in '' | *[!0-9]*) MISSES=0 ;; esac
MISSES_BEFORE=$MISSES

NOTE=$(devmem "$NOTE_REGISTER" 32 2>/dev/null)
case "$NOTE" in
	"$START_TRIED") MISSES=0 ;;
	"$START_FAILED") MISSES=$((MISSES + 1)) ;;
esac

[ "$MISSES" = "$MISSES_BEFORE" ] || SET_VAR "config" "boot/training_misses" "$MISSES"
case "$NOTE" in "$START_TRIED" | "$START_FAILED") devmem "$NOTE_REGISTER" 32 0 ;; esac

[ "$MISSES" -lt "$MISS_LIMIT" ] || exit 0

READ_VAR ROOT_DEV "device" "storage/root/dev"
LOADER_DISK="/dev/$ROOT_DEV"
[ -b "$LOADER_DISK" ] || exit 0

[ "$(dd if="$LOADER_DISK" bs=1 skip=$((LOADER_SECTOR * 512 + LOADER_MARK_AT)) count=8 2>/dev/null)" = "$LOADER_MARK" ] || exit 0

trap 'rm -f "$LOADER_COPY"' EXIT
dd if="$LOADER_DISK" of="$LOADER_COPY" bs=512 skip="$LOADER_SECTOR" count=1 2>/dev/null || exit 1

[ "$(READ_BYTE "$ALLOW_AT")" -lt 128 ] || exit 0
[ "$(READ_BYTE "$NUMBER_AT")" -ne 0 ] || exit 0

FLIP_TOP_BIT "$ALLOW_AT"
FLIP_TOP_BIT "$CHECKSUM_AT"
[ "$(wc -c <"$LOADER_COPY")" -eq 512 ] || exit 1

dd if="$LOADER_COPY" of="$LOADER_DISK" bs=512 seek="$LOADER_SECTOR" count=1 conv=notrunc,fsync 2>/dev/null ||
	LOG_WARN "$0" 0 "BOOTING" "Could not save the memory training permission"
