#!/bin/sh
# HELP: Copy Nintendo DS save games from DraStic into Pickles. DraStic files are left untouched, and a different Pickles save is only replaced when you choose to, with a backup kept.
# ICON: sdcard
# EXECUTION_MODE: progress
# CAN_CANCEL: 0
# PROTOCOL_VERSION: 1

. /opt/muos/script/var/config.sh
. /opt/muos/script/var/ui.sh
. /opt/muos/script/var/pickles.sh

TASK_BEGIN "import_drastic_saves_to_pickles" "Import DraStic Saves to Pickles"

CORE=dsperate
FOOTER_SIZE=122
FOOTER_MARK="|-DESMUME SAVE-|"

PICKLES_ROOT="${PICKLES_ROOT:-$MUOS_STORE_DIR/pickles}"
CORE_ROOT="${CORE_ROOT:-$MUOS_SHARE_DIR/core}"
ROM_MOUNT=$(GET_VAR "device" "storage/rom/mount" 2>/dev/null)
REPORT_DIR="${REPORT_DIR:-${ROM_MOUNT:-$MUOS_STORE_DIR}/MUOS/log}"
REPORT="$REPORT_DIR/drastic-pickles-import.txt"
LEDGER="$PICKLES_ROOT/drastic-import.txt"

WORK_DIR="/tmp/muos/drastic-pickles-import.$$"
MOUNTS="$WORK_DIR/mounts"
SAVES="$WORK_DIR/saves"
CONTENT="$WORK_DIR/content"
CONFLICTS="$WORK_DIR/conflicts"
RAW="$WORK_DIR/raw"
PARTIAL=
MARKED=

SEP=$(printf '\037')

CLEAN_UP() {
	[ -z "$PARTIAL" ] || rm -f "$PARTIAL"
	[ -z "$MARKED" ] || rm -f "$MARKED"
	rm -rf "$WORK_DIR"
}

trap CLEAN_UP EXIT
trap 'exit 130' HUP INT TERM

mkdir -p "$WORK_DIR" "$REPORT_DIR" "$PICKLES_ROOT" || {
	TASK_ERROR "workspace" "Could not prepare the import workspace"
	TASK_COMPLETE "Nothing was imported"
	exit 1
}

for LIST in "$MOUNTS" "$SAVES" "$CONTENT" "$CONFLICTS"; do
	: >"$LIST"
done

REPORT_LINE() {
	printf '%s\n' "$1" >>"$REPORT"
}

{
	printf 'DraStic to Pickles Import\n'
	printf 'Date: %s\n\n' "$(date '+%Y-%m-%d %H:%M:%S')"
} >"$REPORT"

if [ ! -f "$CORE_ROOT/${CORE}_libretro.so" ]; then
	REPORT_LINE "The DSperate core is not installed: $CORE_ROOT/${CORE}_libretro.so"
	TASK_ERROR "core" "The DSperate core is not installed"
	TASK_DETAIL "$REPORT"
	TASK_COMPLETE "Nothing was imported"
	exit 1
fi

if [ -n "$CONTENT_MOUNTS" ]; then
	printf '%s\n' "$CONTENT_MOUNTS" >"$MOUNTS"
else
	for ROLE in rom sdcard usb; do
		MOUNT=$(GET_VAR "device" "storage/$ROLE/mount" 2>/dev/null)
		[ -n "$MOUNT" ] && [ -d "$MOUNT" ] || continue
		grep -Fqx "$MOUNT" "$MOUNTS" || printf '%s\n' "$MOUNT" >>"$MOUNTS"
	done
fi

TASK_STATUS "Finding DraStic Saves"
while IFS= read -r MOUNT; do
	for FOLDER in drastic drastic-legacy; do
		find "$MOUNT/MUOS/save/$FOLDER/backup" -maxdepth 1 -type f -iname '*.dsv' ! -name '.*' 2>/dev/null
	done
done <"$MOUNTS" | while IFS= read -r SOURCE; do
	printf '%s\n' "$(stat -c '%Y' "$SOURCE")$SEP$SOURCE"
done | sort -rn >"$SAVES"

if [ ! -s "$SAVES" ]; then
	REPORT_LINE "No DraStic saves were found."
	TASK_DETAIL "$REPORT"
	TASK_COMPLETE "No DraStic saves were found"
	exit 0
fi

TASK_STATUS "Indexing Content"
while IFS= read -r MOUNT; do
	find "$MOUNT/ROMS" -name '.?*' -prune -o -type f \
		\( -iname '*.nds' -o -iname '*.dsi' -o -iname '*.srl' -o -iname '*.zip' -o -iname '*.7z' \) -print 2>/dev/null \
		| awk -v OFS="$SEP" -v root="$MOUNT/ROMS/" '
			{
				rel = substr($0, length(root) + 1)
				sub(/\.[^.\/]*$/, "", rel)
				stem = rel
				sub(/^.*\//, "", stem)
				print tolower(stem), rel
			}
		'
done <"$MOUNTS" | sort -u >"$CONTENT"

TOTAL=$(wc -l <"$SAVES")
PROGRESS=0
IMPORTED=0
EXISTING=0
SKIPPED=0
KEPT=0
FAILED=0
PLACED=$SEP

PLACE_SAVE() {
	PARTIAL="${2%/*}/.import.$$"
	if mkdir -p "${2%/*}" && cp "$RAW" "$PARTIAL"; then
		touch -r "$1" "$PARTIAL" 2>/dev/null
		if { [ ! -e "$2" ] || ROTATE_BACKUPS "$2"; } && mv -f "$PARTIAL" "$2"; then
			PARTIAL=
			rm -f "$2.sum"
			printf '%s\n' "$(SOURCE_MARK "$1") ${2#"$PICKLES_ROOT/"}" >>"$LEDGER"
			MARK_IMPORT "$PICKLES_ROOT/state/$CORE/$3" drastic
			IMPORTED=$((IMPORTED + 1))
			REPORT_LINE "COPIED save game: $1 -> $2"
			return 0
		fi
	fi

	rm -f "$PARTIAL"
	PARTIAL=
	FAILED=$((FAILED + 1))
	REPORT_LINE "FAILED save game: $1 -> $2"
}

READ_SAVE() {
	tail -c "$FOOTER_SIZE" "$1" | grep -aFq "$FOOTER_MARK" || return 1
	SIZE=$(stat -c '%s' "$1")
	head -c $((SIZE - FOOTER_SIZE)) "$1" >"$RAW" && ! BLANK_SAVE "$RAW"
}

TASK_STATUS "Importing Save Games"
while IFS=$SEP read -r _ SOURCE; do
	PROGRESS=$((PROGRESS + 1))
	TASK_PROGRESS "$PROGRESS" "$TOTAL"
	TASK_DETAIL "${SOURCE##*/}"

	if ! READ_SAVE "$SOURCE"; then
		SKIPPED=$((SKIPPED + 1))
		REPORT_LINE "SKIPPED $SOURCE: it is empty or not a DraStic save"
		continue
	fi

	NAME=${SOURCE##*/}
	PLACES=$(STEM="${NAME%.*}" awk -F "$SEP" 'BEGIN { stem = tolower(ENVIRON["STEM"]) } $1 == stem { print $2 }' "$CONTENT")
	if [ -z "$PLACES" ]; then
		SKIPPED=$((SKIPPED + 1))
		REPORT_LINE "SKIPPED $SOURCE: no matching content was found"
		continue
	fi

	while IFS= read -r PLACE; do
		TARGET="$PICKLES_ROOT/sram/$CORE/$PLACE.srm"
		case "$PLACED" in
			*"$SEP$PLACE$SEP"*)
				SKIPPED=$((SKIPPED + 1))
				REPORT_LINE "SKIPPED $SOURCE: a newer DraStic save for this game comes first"
				continue
				;;
		esac
		PLACED="$PLACED$PLACE$SEP"

		if IN_LEDGER "$(SOURCE_MARK "$SOURCE")" "${TARGET#"$PICKLES_ROOT/"}" || cmp -s "$RAW" "$TARGET"; then
			EXISTING=$((EXISTING + 1))
			REPORT_LINE "ALREADY IN PICKLES: $SOURCE"
		elif { [ -e "$TARGET" ] && ! BLANK_SAVE "$TARGET"; } || PLAYED_IN_PICKLES "$PICKLES_ROOT/state/$CORE/$PLACE"; then
			printf '%s\n' "$SOURCE$SEP$TARGET$SEP$PLACE" >>"$CONFLICTS"
		else
			PLACE_SAVE "$SOURCE" "$TARGET" "$PLACE"
		fi
	done <<-EOF
		$PLACES
	EOF
done <"$SAVES"

if [ -s "$CONFLICTS" ]; then
	CHOICE=$(TASK_PROMPT \
		"drastic_pickles_conflicts" \
		"choice" \
		"Already Played in Pickles" \
		"$(wc -l <"$CONFLICTS") of these saves belong to games you have already played in Pickles. Choose which to use. Replaced Pickles saves are kept as backups." \
		"Keep Pickles Saves|Use DraStic Saves" \
		"Keep Pickles Saves") || CHOICE="Keep Pickles Saves"

	while IFS=$SEP read -r SOURCE TARGET PLACE; do
		if [ "$CHOICE" = "Use DraStic Saves" ]; then
			TASK_DETAIL "${SOURCE##*/}"
			READ_SAVE "$SOURCE" && PLACE_SAVE "$SOURCE" "$TARGET" "$PLACE"
		else
			KEPT=$((KEPT + 1))
			REPORT_LINE "KEPT Pickles save: $TARGET"
		fi
	done <"$CONFLICTS"
fi

TASK_STATUS "Syncing Filesystem"
sync
TASK_PROGRESS "$TOTAL" "$TOTAL"

{
	printf '\nSummary\n'
	printf 'Save games copied: %s\n' "$IMPORTED"
	printf 'Already in Pickles: %s\n' "$EXISTING"
	printf 'Pickles saves kept: %s\n' "$KEPT"
	printf 'Skipped: %s\n' "$SKIPPED"
	printf 'Failed: %s\n' "$FAILED"
} >>"$REPORT"

TASK_DETAIL "$REPORT"
if [ "$FAILED" -gt 0 ] && STORAGE_FULL; then
	TASK_ERROR "storage" "The storage is full, so some saves were not copied"
fi

RESULT="Copied $IMPORTED save game(s)"
LEFT=$((SKIPPED + FAILED))
[ "$LEFT" -eq 0 ] || RESULT="$RESULT, $LEFT not copied"
TASK_COMPLETE "$RESULT"

[ "$FAILED" -eq 0 ]
