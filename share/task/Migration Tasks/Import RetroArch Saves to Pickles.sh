#!/bin/sh
# HELP: Copy RetroArch save games and optional save states into Pickles. RetroArch files are left untouched, and a different Pickles save is only replaced when you choose to, with a backup kept.
# ICON: retroarch
# EXECUTION_MODE: progress
# CAN_CANCEL: 0
# PROTOCOL_VERSION: 1

. /opt/muos/script/var/config.sh
. /opt/muos/script/var/ui.sh

TASK_BEGIN "import_retroarch_saves_to_pickles" "Import RetroArch Saves to Pickles"

MODE=$(TASK_PROMPT \
	"retroarch_pickles_mode" \
	"choice" \
	"Import RetroArch Saves" \
	"RetroArch files are left untouched. Save states only load in the core that made them." \
	"Save Games and States|Save Games Only" \
	"Save Games and States") || {
	TASK_COMPLETE "Import cancelled"
	exit 0
}

IMPORT_STATES=1
[ "$MODE" = "Save Games Only" ] && IMPORT_STATES=0

RA_SAVE_ROOT="${RA_SAVE_ROOT:-$MUOS_STORE_DIR/save/file}"
RA_STATE_ROOT="${RA_STATE_ROOT:-$MUOS_STORE_DIR/save/state}"
RA_CONFIG="${RA_CONFIG:-$MUOS_SHARE_DIR/info/config/retroarch.cfg}"
PICKLES_ROOT="${PICKLES_ROOT:-$MUOS_STORE_DIR/pickles}"
ASSIGN_ROOT="${ASSIGN_ROOT:-$MUOS_SHARE_DIR/info/content}"
CORE_ROOT="${CORE_ROOT:-$MUOS_SHARE_DIR/core}"
CORE_INFO_ROOT="${CORE_INFO_ROOT:-$MUOS_SHARE_DIR/emulator/retroarch/info}"
STATE_TOOL="${STATE_TOOL:-/opt/muos/frontend/tool/mustate}"

ROM_MOUNT=$(GET_VAR "device" "storage/rom/mount" 2>/dev/null)
REPORT_DIR="${REPORT_DIR:-${ROM_MOUNT:-$MUOS_STORE_DIR}/MUOS/log}"
REPORT="$REPORT_DIR/retroarch-pickles-import.txt"
LEDGER="$PICKLES_ROOT/retroarch-import.txt"

WORK_DIR="/tmp/muos/retroarch-pickles-import.$$"
MOUNTS="$WORK_DIR/mounts"
SAVE_ROOTS="$WORK_DIR/save.roots"
STATE_ROOTS="$WORK_DIR/state.roots"
SOURCES="$WORK_DIR/sources"
CONTENT="$WORK_DIR/content"
ASSIGNED="$WORK_DIR/assigned"
CORES="$WORK_DIR/cores"
FOLDERS="$WORK_DIR/folders"
PLAN="$WORK_DIR/plan"
CONFLICTS="$WORK_DIR/conflicts"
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

for LIST in "$MOUNTS" "$SAVE_ROOTS" "$STATE_ROOTS" "$SOURCES" "$CONTENT" "$ASSIGNED" "$CORES" "$FOLDERS" "$PLAN" "$CONFLICTS"; do
	: >"$LIST"
done

REPORT_LINE() {
	printf '%s\n' "$1" >>"$REPORT"
}

NORMALISE() {
	printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '[:punct:][:space:]'
}

RA_SETTING() {
	sed -n "s/^$1[[:space:]]*=[[:space:]]*\"\(.*\)\"[[:space:]]*$/\1/p" "$RA_CONFIG" 2>/dev/null | head -n 1
}

CORE_INFO_VALUE() {
	sed -n "s/^$2[[:space:]]*=[[:space:]]*\"\(.*\)\"[[:space:]]*$/\1/p" \
		"$CORE_INFO_ROOT/$1_libretro.info" 2>/dev/null | head -n 1
}

LEARN_CORE() {
	grep -q "^$1$SEP" "$CORES" && return 0
	LC_FILE="$CORE_ROOT/$1_libretro.so"
	[ -f "$LC_FILE" ] || return 1

	LC_INFO=$("$STATE_TOOL" name "$LC_FILE" 2>/dev/null)
	LC_NAME=$(printf '%s\n' "$LC_INFO" | sed -n 's/^name=//p' | tail -n 1)
	LC_TYPES=$(printf '%s\n' "$LC_INFO" | sed -n 's/^extensions=//p' | tail -n 1)
	LC_OWN=$(printf '%s\n' "$LC_INFO" | sed -n 's/^saves=//p' | tail -n 1)
	LC_TITLE=$(CORE_INFO_VALUE "$1" corename)
	[ -n "$LC_TYPES" ] || LC_TYPES=$(CORE_INFO_VALUE "$1" supported_extensions)

	printf '%s\n' "$1$SEP$LC_NAME$SEP$(NORMALISE "$LC_NAME")$SEP$(NORMALISE "$LC_TITLE")$SEP$(NORMALISE "$1")$SEP$LC_TYPES$SEP$LC_OWN" >>"$CORES"
}

CORE_OWN_NAME() {
	awk -F "$SEP" -v id="$1" '$1 == id { print $2; exit }' "$CORES"
}

MATCH_FOLDERS() {
	awk -F "$SEP" -v OFS="$SEP" '
		FILENAME == ARGV[1] {
			if ($5 != "") used[$5] = 1
			next
		}
		FILENAME == ARGV[2] {
			id[++cores] = $1; name[cores] = $2; key[cores] = $3; title[cores] = $4; short[cores] = $5
			next
		}
		$2 != "" && !seen[$2]++ {
			folder = $2
			plain = tolower(folder)
			gsub(/[[:punct:][:space:]]/, "", plain)
			for (rank = 1; rank <= 8; rank++)
				for (i = 1; i <= cores; i++) {
					how = name[i] == folder ? 1 : plain == key[i] ? 2 : plain == short[i] ? 3 : plain == title[i] ? 4 : 0
					if (!how) continue
					if (!(id[i] in used)) how += 4
					if (how == rank) print folder, id[i]
				}
		}
	' "$ASSIGNED" "$CORES" "$SOURCES" >"$FOLDERS"
}

UNKNOWN_FOLDERS() {
	awk -F "$SEP" 'NR == FNR && FILENAME == ARGV[1] { known[$1] = 1; next } $2 != "" && !($2 in known) { print; exit }' \
		"$FOLDERS" "$SOURCES"
}

ASSIGNED_CORE() {
	AC_BASE="$ASSIGN_ROOT/${1:+$1/}"
	AC_CORE=$(sed -n '2{s/\r$//;p;q;}' "$AC_BASE$2.cfg" 2>/dev/null)
	case "$AC_CORE" in *_libretro.so) printf '%s' "${AC_CORE%_libretro.so}" && return ;; esac

	AC_CORE=$(sed -n '1{s/\r$//;p;q;}' "${AC_BASE}core.cfg" 2>/dev/null)
	AC_DIR=$1
	while [ -z "$AC_CORE" ]; do
		AC_CORE=$(sed -n '1{s/\r$//;p;q;}' "$ASSIGN_ROOT/${AC_DIR:+$AC_DIR/}core_recursive.cfg" 2>/dev/null)
		[ -n "$AC_DIR" ] || break
		case "$AC_DIR" in
			*/*) AC_DIR=${AC_DIR%/*} ;;
			*) AC_DIR= ;;
		esac
	done
	case "$AC_CORE" in *_libretro.so) printf '%s' "${AC_CORE%_libretro.so}" ;; esac
}

ADD_ROOT() {
	[ -d "$2" ] || return 0
	AR_ID=$(stat -c '%d:%i' "$2" 2>/dev/null)
	[ -z "$AR_ID" ] || ! grep -Fq "$AR_ID$SEP" "$1" || return 0
	printf '%s\n' "$AR_ID$SEP${2%/}" >>"$1"
}

LIST_SAVES() {
	while IFS=$SEP read -r LS_ID LS_ROOT; do
		[ -n "$LS_ID$LS_ROOT" ] || continue
		find "$LS_ROOT" -name '.?*' -prune -o -type f -size +0 -print 2>/dev/null | sort \
			| awk -v OFS="$SEP" -v root="$LS_ROOT/" -v content="$1" -v core="$2" -v kind="$3" '
			{
				rel = substr($0, length(root) + 1)
				n = split(rel, part, "/")
				file = part[n]
				at = 1; dir = ""; folder = ""
				if (content == "true" && at < n) dir = part[at++]
				if (core != "false" && at < n) folder = part[at++]
				if (folder ~ /-Ext$/) next

				if (kind == "state") {
					if (at != n || !match(file, /\.state(\.auto|[0-9]+)?$/)) next
					stem = substr(file, 1, RSTART - 1)
					tag = substr(file, RSTART + 6)
					type = "state"
				} else {
					rest = part[at]
					for (i = at + 1; i <= n; i++) rest = rest "/" part[i]
					tag = rest
					stem = file
					type = "file"
					if (at == n && match(tolower(file), /\.(srm|rtc)$/)) {
						stem = substr(file, 1, RSTART - 1)
						tag = tolower(substr(file, RSTART + 1))
						type = "save"
					} else if (folder == "") next
				}

				key = tolower(stem)
				gsub(/[[:punct:][:space:]]/, "", key)
				if (key == "") key = tolower(stem)
				print type, folder, dir, key, stem, tag, $0
			}' >>"$SOURCES"
	done <"$4"
}

BLANK_SAVE() {
	[ ! -s "$1" ] && return 0
	[ "$(tr -d '\000' <"$1" | head -c 1 | wc -c)" -eq 0 ] && return 0
	[ "$(tr -d '\377' <"$1" | head -c 1 | wc -c)" -eq 0 ]
}

RZIP_COMPRESSED() {
	[ "$(head -c 6 "$1" 2>/dev/null)" = "#RZIPv" ]
}

PLAYED_IN_PICKLES() {
	[ -f "$1/states.ini" ] || return 1
	awk '
		function close_group() { if (group && !imported) played = 1; group = 0 }
		/^\[/ {
			close_group()
			if ($0 ~ /^\[import\]/) pending = 1
			if ($0 ~ /^\[(autosave|quicksave|timeline_|slot_)/) { group = 1; imported = 0 }
		}
		/^imported *= *1/ { imported = 1 }
		END { close_group(); exit !(played && !pending) }
	' "$1/states.ini"
}

OWN_SAVE() {
	OS_SAVE="sram/${1#state/}.srm"
	[ -s "$PICKLES_ROOT/$OS_SAVE" ] || return 1
	grep -Fq " $OS_SAVE" "$LEDGER" 2>/dev/null && return 1
	! BLANK_SAVE "$PICKLES_ROOT/$OS_SAVE"
}

MARK_IMPORT() {
	[ -f "$1/states.ini" ] || return 0
	grep -q '^\[import\]' "$1/states.ini" && return 0
	MARKED="$1/.states.$$"
	if { printf '[import]\nsource=retroarch\n\n' && cat "$1/states.ini"; } >"$MARKED"; then
		mv -f "$MARKED" "$1/states.ini"
	else
		rm -f "$MARKED"
	fi
	MARKED=
}

ROTATE_BACKUPS() {
	if BLANK_SAVE "$1"; then
		rm -f "$1" "$1.sum"
		return
	fi

	RB_INDEX=9
	rm -f "$1.bk$RB_INDEX" "$1.bk$RB_INDEX.sum"
	while [ "$RB_INDEX" -gt 0 ]; do
		RB_FROM=$((RB_INDEX - 1))
		[ ! -e "$1.bk$RB_FROM" ] || mv -f "$1.bk$RB_FROM" "$1.bk$RB_INDEX" || return 1
		[ ! -e "$1.bk$RB_FROM.sum" ] || mv -f "$1.bk$RB_FROM.sum" "$1.bk$RB_INDEX.sum" || return 1
		RB_INDEX=$RB_FROM
	done
	[ ! -e "$1.sum" ] || mv -f "$1.sum" "$1.bk0.sum"
	mv -f "$1" "$1.bk0"
}

SOURCE_MARK() {
	cksum <"$1" | tr -d '\n'
}

IN_LEDGER() {
	[ -f "$LEDGER" ] && grep -Fqx "$1 $2" "$LEDGER"
}

STORAGE_FULL() {
	SF_FREE=$(df -Pk "$PICKLES_ROOT" 2>/dev/null | awk 'NR == 2 { print $4 }')
	[ -n "$SF_FREE" ] && [ "$SF_FREE" -lt 1024 ]
}

COPY_FILE() {
	CF_DIR=${3%/*}
	PARTIAL="$CF_DIR/.import.$$"
	if mkdir -p "$CF_DIR" && if [ "$1" = "file" ]; then cp "$2" "$PARTIAL"; else "$STATE_TOOL" extract "$2" "$PARTIAL" 2>/dev/null; fi; then
		touch -r "$2" "$PARTIAL" 2>/dev/null
		if { [ ! -e "$3" ] || ROTATE_BACKUPS "$3"; } && mv -f "$PARTIAL" "$3"; then
			rm -f "$3.sum"
			PARTIAL=
			return 0
		fi
	fi
	rm -f "$PARTIAL"
	PARTIAL=
	return 1
}

PLACE_SAVE() {
	PS_TYPE=$1
	PS_FORCE=$2
	PS_SOURCE=$3
	PS_TARGET="$PICKLES_ROOT/$4"
	PS_STATES="${5:+$PICKLES_ROOT/$5}"
	PS_NOTE=$6
	PS_MARK=$(SOURCE_MARK "$PS_SOURCE")

	if IN_LEDGER "$PS_MARK" "$4"; then
		EXISTING=$((EXISTING + 1))
		REPORT_LINE "ALREADY IMPORTED: $PS_SOURCE"
		return
	fi

	if [ "$PS_FORCE" -eq 0 ]; then
		PS_RAW=$PS_SOURCE
		if [ "$PS_TYPE" = "save" ] && RZIP_COMPRESSED "$PS_SOURCE"; then
			PS_RAW="$WORK_DIR/raw"
			rm -f "$PS_RAW"
			"$STATE_TOOL" extract "$PS_SOURCE" "$PS_RAW" 2>/dev/null
		fi
		if [ -e "$PS_TARGET" ] && cmp -s "$PS_RAW" "$PS_TARGET"; then
			EXISTING=$((EXISTING + 1))
			REPORT_LINE "ALREADY IN PICKLES: $PS_SOURCE"
			printf '%s\n' "$PS_MARK $4" >>"$LEDGER"
			return
		fi
		if { [ -e "$PS_TARGET" ] && ! BLANK_SAVE "$PS_TARGET"; } || { [ -n "$PS_STATES" ] && PLAYED_IN_PICKLES "$PS_STATES"; }; then
			if [ "$PS_NOTE" = "other" ]; then
				REPORT_LINE "KEPT Pickles save for another core: $PS_TARGET"
			else
				printf '%s\n' "$PS_TYPE$SEP$PS_SOURCE$SEP$4$SEP$5" >>"$CONFLICTS"
			fi
			return
		fi
	fi

	if COPY_FILE "$PS_TYPE" "$PS_SOURCE" "$PS_TARGET"; then
		printf '%s\n' "$PS_MARK $4" >>"$LEDGER"
		[ -z "$PS_STATES" ] || MARK_IMPORT "$PS_STATES"
		if [ "$PS_NOTE" = "other" ]; then
			OTHER_CORE=$((OTHER_CORE + 1))
			REPORT_LINE "COPIED for the core this game now uses, which may not read it: $PS_SOURCE -> $PS_TARGET"
		else
			SAVE_IMPORTED=$((SAVE_IMPORTED + 1))
			REPORT_LINE "COPIED save game: $PS_SOURCE -> $PS_TARGET"
		fi
	else
		FAILED=$((FAILED + 1))
		REPORT_LINE "FAILED save game: $PS_SOURCE -> $PS_TARGET"
	fi
}

STATE_SLOT() {
	awk -v wanted="$2" '
		/^\[slot_[0-9]+\]/ { n = $0; gsub(/[^0-9]/, "", n); taken[n + 0] = 1; count++ }
		END {
			if (count >= 64) exit 1
			if (wanted != "" && wanted + 0 < 64 && !((wanted + 0) in taken)) { print wanted + 0; exit }
			for (i = 0; i < 64; i++) if (!(i in taken)) { print i; exit }
			exit 1
		}
	' "$1/states.ini" 2>/dev/null
}

PLACE_STATE() {
	PT_SOURCE=$1
	PT_DIR="$PICKLES_ROOT/$2"
	PT_TAG=$3
	PT_CORE=$4
	PT_MARK=$(SOURCE_MARK "$PT_SOURCE")

	if IN_LEDGER "$PT_MARK" "$2"; then
		EXISTING=$((EXISTING + 1))
		REPORT_LINE "ALREADY IMPORTED: $PT_SOURCE"
		return
	fi

	PARTIAL="$PT_DIR/.import.$$"
	if ! mkdir -p "$PT_DIR" || ! "$STATE_TOOL" convert "$PT_SOURCE" "$PARTIAL" 2>/dev/null; then
		rm -f "$PARTIAL"
		PARTIAL=
		rmdir "$PT_DIR" 2>/dev/null
		FAILED=$((FAILED + 1))
		REPORT_LINE "FAILED save state: $PT_SOURCE"
		return
	fi

	for PT_SLOT in "$PT_DIR"/slot_*.state; do
		[ -f "$PT_SLOT" ] && cmp -s "$PARTIAL" "$PT_SLOT" || continue
		rm -f "$PARTIAL"
		PARTIAL=
		EXISTING=$((EXISTING + 1))
		REPORT_LINE "ALREADY IN PICKLES: $PT_SOURCE"
		printf '%s\n' "$PT_MARK $2" >>"$LEDGER"
		return
	done

	[ -f "$PT_DIR/states.ini" ] || : >"$PT_DIR/states.ini"
	PLAYED_IN_PICKLES "$PT_DIR" || OWN_SAVE "$2" || MARK_IMPORT "$PT_DIR"

	case "$PT_TAG" in
		.auto)
			PT_WANTED=
			PT_NAME="Imported RetroArch Auto State"
			;;
		*)
			PT_WANTED=${PT_TAG:-0}
			PT_NAME="Imported RetroArch State $PT_WANTED"
			;;
	esac

	if ! PT_SLOT=$(STATE_SLOT "$PT_DIR" "$PT_WANTED"); then
		rm -f "$PARTIAL"
		PARTIAL=
		FULL=$((FULL + 1))
		REPORT_LINE "SKIPPED all 64 Pickles state slots are in use: $PT_SOURCE"
		return
	fi

	PT_CREATED=$(stat -c '%Y' "$PT_SOURCE" 2>/dev/null)
	touch -r "$PT_SOURCE" "$PARTIAL" 2>/dev/null

	if mv -f "$PARTIAL" "$PT_DIR/slot_$PT_SLOT.state" && {
		printf '\n[slot_%s]\nname=%s\ncreated=%s\n' "$PT_SLOT" "$PT_NAME" "${PT_CREATED:-$(date '+%s')}"
		printf 'crc=\ncore=%s\ncore_version=\n' "$(CORE_OWN_NAME "$PT_CORE")"
		printf 'disc_index=-1\ndisc_ejected=0\ndisc_path=\nimported=1\n'
	} >>"$PT_DIR/states.ini"; then
		PARTIAL=
		rm -f "$PT_DIR/slot_$PT_SLOT.png"
		[ ! -f "$PT_SOURCE.png" ] || cp "$PT_SOURCE.png" "$PT_DIR/slot_$PT_SLOT.png" 2>/dev/null
		printf '%s\n' "$PT_MARK $2" >>"$LEDGER"
		STATE_IMPORTED=$((STATE_IMPORTED + 1))
		REPORT_LINE "COPIED save state: $PT_SOURCE -> $PT_DIR/slot_$PT_SLOT.state"
	else
		rm -f "$PARTIAL" "$PT_DIR/slot_$PT_SLOT.state"
		PARTIAL=
		FAILED=$((FAILED + 1))
		REPORT_LINE "FAILED save state: $PT_SOURCE"
	fi
}

{
	printf 'RetroArch to Pickles Import\n'
	printf 'Date: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
	printf 'Mode: %s\n\n' "$MODE"
} >"$REPORT"

if [ ! -x "$STATE_TOOL" ]; then
	REPORT_LINE "The save conversion tool is not available: $STATE_TOOL"
	TASK_ERROR "converter" "The save conversion tool is not installed"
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

TASK_STATUS "Finding RetroArch Saves"
ADD_ROOT "$SAVE_ROOTS" "$RA_SAVE_ROOT"
ADD_ROOT "$SAVE_ROOTS" "$(RA_SETTING savefile_directory)"
ADD_ROOT "$STATE_ROOTS" "$RA_STATE_ROOT"
ADD_ROOT "$STATE_ROOTS" "$(RA_SETTING savestate_directory)"
while IFS= read -r MOUNT; do
	ADD_ROOT "$SAVE_ROOTS" "$MOUNT/MUOS/save/file"
	ADD_ROOT "$STATE_ROOTS" "$MOUNT/MUOS/save/state"
done <"$MOUNTS"

LIST_SAVES "$(RA_SETTING sort_savefiles_by_content_enable)" "$(RA_SETTING sort_savefiles_enable)" save "$SAVE_ROOTS"
[ "$IMPORT_STATES" -eq 0 ] \
	|| LIST_SAVES "$(RA_SETTING sort_savestates_by_content_enable)" "$(RA_SETTING sort_savestates_enable)" state "$STATE_ROOTS"

if [ ! -s "$SOURCES" ]; then
	REPORT_LINE "No RetroArch saves were found."
	TASK_DETAIL "$REPORT"
	TASK_COMPLETE "No RetroArch saves were found"
	exit 0
fi

TASK_STATUS "Indexing Content"
while IFS= read -r MOUNT; do
	find "$MOUNT/ROMS" -name '.?*' -prune -o -type f -print 2>/dev/null \
		| awk -F "$SEP" -v OFS="$SEP" -v root="$MOUNT/ROMS/" '
			FILENAME != "-" { if ($1 != "file") wanted[$4] = 1; next }
			{
				rel = substr($0, length(root) + 1)
				n = split(rel, part, "/")
				file = part[n]
				dir = n > 1 ? substr(rel, 1, length(rel) - length(file) - 1) : ""
				type = ""
				stem = file
				if (match(file, /\.[^.]*$/)) {
					stem = substr(file, 1, RSTART - 1)
					type = tolower(substr(file, RSTART + 1))
				}
				key = tolower(stem)
				gsub(/[[:punct:][:space:]]/, "", key)
				if (key == "") key = tolower(stem)
				if (key in wanted) print key, dir, stem, type
			}
		' "$SOURCES" -
done <"$MOUNTS" | sort -u >"$CONTENT"

LAST_PLACE=
LAST_CORE=
while IFS=$SEP read -r KEY DIR STEM TYPE; do
	[ -n "$KEY" ] || continue
	if [ "$DIR$SEP$STEM" != "$LAST_PLACE" ]; then
		LAST_PLACE="$DIR$SEP$STEM"
		LAST_CORE=$(ASSIGNED_CORE "$DIR" "$STEM")
		if [ -n "$LAST_CORE" ] && ! LEARN_CORE "$LAST_CORE"; then LAST_CORE=; fi
	fi
	printf '%s\n' "$KEY$SEP$DIR$SEP$STEM$SEP$TYPE$SEP$LAST_CORE" >>"$ASSIGNED"
done <"$CONTENT"

MATCH_FOLDERS
if [ -n "$(UNKNOWN_FOLDERS)" ]; then
	TASK_STATUS "Reading Cores"
	CORE_TOTAL=$(find "$CORE_ROOT" -maxdepth 1 -name '*_libretro.so' | wc -l)
	CORE_COUNT=0
	for CORE_FILE in "$CORE_ROOT"/*_libretro.so; do
		[ -f "$CORE_FILE" ] || continue
		CORE_COUNT=$((CORE_COUNT + 1))
		TASK_PROGRESS "$CORE_COUNT" "$CORE_TOTAL"
		CORE_FILE=${CORE_FILE##*/}
		LEARN_CORE "${CORE_FILE%_libretro.so}" &
		[ $((CORE_COUNT % 4)) -ne 0 ] || wait
	done
	wait
	MATCH_FOLDERS
fi

awk -F "$SEP" -v OFS="$SEP" '
	function place(core, dir, stem) { return core (dir != "" ? "/" dir : "") "/" stem }
	function skip(why) { print "skip", why, $7 }
	function plays(core, type) { return types[core] == "" || index(types[core], "|" type "|") }
	FILENAME == ARGV[1] { types[$1] = $6 == "" ? "" : "|" tolower($6) "|zip|7z|"; own[$1] = $7; next }
	FILENAME == ARGV[2] { cores[$1] = cores[$1] (cores[$1] == "" ? "" : "/") $2; next }
	FILENAME == ARGV[3] {
		at = ++count[$1]
		cdir[$1, at] = $2; cstem[$1, at] = $3; ctype[$1, at] = $4; ccore[$1, at] = $5
		next
	}
	{
		kind = $1; folder = $2; parent = $3; key = $4; stem = $5; tag = $6; source = $7
		ids = folder == "" ? 0 : split(cores[folder], id, "/")

		if (kind == "file") {
			if (!ids) { skip("its core is not installed"); next }
			print "file", source, "sram/" id[1] "/" tag, "", ""
			next
		}

		if (kind == "save" && ids && own[id[1]] == "core") {
			print "file", source, "sram/" id[1] "/" stem "." tag, "", ""
			next
		}

		split("", mine); split("", loose); split("", seen)
		near = strong = weak = 0
		for (pass = 1; pass <= 2 && !near; pass++)
			for (i = 1; i <= count[key]; i++) {
				if (pass == 1 && cstem[key, i] != stem) continue
				leaf = cdir[key, i]
				sub(/^.*\//, "", leaf)
				if (parent != "" && leaf != parent) continue

				assigned = ccore[key, i]
				own_core = 0
				for (j = 1; j <= ids; j++) if (id[j] == assigned) own_core = 1
				if (!own_core && !ids && assigned == "") continue
				if (!plays(own_core || !ids ? assigned : id[1], ctype[key, i])) continue

				spot = cdir[key, i] SUBSEP cstem[key, i]
				if (spot in seen) continue
				seen[spot] = 1
				near++
				fuzzy = pass == 2
				if (own_core) mine[++strong] = i; else loose[++weak] = i
			}

		if (!strong && !weak) {
			if (folder != "" && !ids && !count[key]) skip("its core is not installed")
			else skip("no matching content was found")
			next
		}
		if ((fuzzy && strong > 1) || (!strong && weak > 1)) { skip("more than one piece of content matches"); next }

		for (n = 1; n <= (strong ? strong : 1); n++) {
			i = strong ? mine[n] : loose[1]
			assigned = ccore[key, i]
			core = strong || !ids ? assigned : id[1]
			spot = place(core, cdir[key, i], cstem[key, i])

			if (kind == "state") {
				if (!ids) { skip("the core that made this state is not installed"); break }
				line = "state" OFS source OFS "state/" spot OFS tag OFS core
				if (tag == ".auto") late[++lates] = line; else print line
				continue
			}

			print "save", source, "sram/" spot "." tag, "state/" spot, ids ? "" : "other"
			if (!strong && ids && assigned != "" && assigned != core) {
				spot = place(assigned, cdir[key, i], cstem[key, i])
				print "save", source, "sram/" spot "." tag, "state/" spot, "other"
			}
		}
	}
	END { for (n = 1; n <= lates; n++) print late[n] }
' "$CORES" "$FOLDERS" "$ASSIGNED" "$SOURCES" >"$PLAN"

TOTAL=$(wc -l <"$PLAN")
PROGRESS=0
SAVE_IMPORTED=0
STATE_IMPORTED=0
OTHER_CORE=0
EXISTING=0
SKIPPED=0
KEPT=0
FULL=0
FAILED=0
NO_ROOM=0

RUN_PLAN() {
	while IFS=$SEP read -r KIND SOURCE TARGET EXTRA NOTE; do
		case "$KIND" in
			"$1" | "$2" | "$3") ;;
			*) continue ;;
		esac
		PROGRESS=$((PROGRESS + 1))
		TASK_PROGRESS "$PROGRESS" "$TOTAL"

		if [ "$KIND" = "skip" ]; then
			SKIPPED=$((SKIPPED + 1))
			REPORT_LINE "SKIPPED $SOURCE: $TARGET"
			continue
		fi

		TASK_DETAIL "${SOURCE##*/}"
		RP_FAILED=$FAILED
		if [ "$KIND" = "state" ]; then
			PLACE_STATE "$SOURCE" "$TARGET" "$EXTRA" "$NOTE"
		else
			PLACE_SAVE "$KIND" 0 "$SOURCE" "$TARGET" "$EXTRA" "$NOTE"
		fi
		if [ "$FAILED" -gt "$RP_FAILED" ] && STORAGE_FULL; then
			NO_ROOM=1
			return
		fi
	done <"$PLAN"
}

TASK_STATUS "Importing Save Games"
RUN_PLAN save file skip

if [ -s "$CONFLICTS" ] && [ "$NO_ROOM" -eq 0 ]; then
	GAMES=$(awk -F "$SEP" '{ spot = $4 != "" ? $4 : $3; if (!seen[spot]++) n++ } END { print n }' "$CONFLICTS")
	CHOICE=$(TASK_PROMPT \
		"retroarch_pickles_conflicts" \
		"choice" \
		"Already Played in Pickles" \
		"$GAMES of these saves belong to games you have already played in Pickles. Choose which to use. Replaced Pickles saves are kept as backups." \
		"Keep Pickles Saves|Use RetroArch Saves" \
		"Keep Pickles Saves") || CHOICE="Keep Pickles Saves"

	while IFS=$SEP read -r KIND SOURCE TARGET EXTRA; do
		[ -n "$KIND" ] || continue
		if [ "$CHOICE" = "Use RetroArch Saves" ]; then
			TASK_DETAIL "${SOURCE##*/}"
			PLACE_SAVE "$KIND" 1 "$SOURCE" "$TARGET" "$EXTRA" ""
		else
			KEPT=$((KEPT + 1))
			REPORT_LINE "KEPT Pickles save: $PICKLES_ROOT/$TARGET"
		fi
	done <"$CONFLICTS"
fi

if [ "$IMPORT_STATES" -eq 1 ] && [ "$NO_ROOM" -eq 0 ]; then
	TASK_STATUS "Importing Save States"
	RUN_PLAN state state state
fi

TASK_STATUS "Syncing Filesystem"
sync
TASK_PROGRESS "$TOTAL" "$TOTAL"

{
	printf '\nSummary\n'
	printf 'Save games copied: %s\n' "$SAVE_IMPORTED"
	printf 'Save games also copied for another core: %s\n' "$OTHER_CORE"
	printf 'Save states copied: %s\n' "$STATE_IMPORTED"
	printf 'Already in Pickles: %s\n' "$EXISTING"
	printf 'Pickles saves kept: %s\n' "$KEPT"
	printf 'Skipped: %s\n' "$SKIPPED"
	printf 'Skipped because state slots are full: %s\n' "$FULL"
	printf 'Failed: %s\n' "$FAILED"
} >>"$REPORT"

TASK_DETAIL "$REPORT"
[ "$NO_ROOM" -eq 0 ] || TASK_ERROR "storage" "The storage is full, so some saves were not copied"

RESULT="Copied $SAVE_IMPORTED save game(s) and $STATE_IMPORTED save state(s)"
LEFT=$((SKIPPED + FULL + FAILED))
[ "$LEFT" -eq 0 ] || RESULT="$RESULT, $LEFT not copied"
TASK_COMPLETE "$RESULT"

[ "$FAILED" -eq 0 ]
