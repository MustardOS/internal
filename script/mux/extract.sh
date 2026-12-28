#!/bin/sh
# NEVER_CANCEL: 1

. /opt/muos/script/var/log.sh
. /opt/muos/script/var/service.sh
. /opt/muos/script/var/theme.sh
. /opt/muos/script/var/zip.sh
. /opt/muos/script/var/ui.sh

LOCK_RUN storage-write "$@" || {
	[ "$LOCK_STATUS" -eq 75 ] && TASK_ERROR "storage_busy" "Storage is busy with another catalogue or migration operation."
	exit "$LOCK_STATUS"
}

LOG_INFO "$0" 0 "EXTRACT" "Archive extraction started"

TASK_IS_NATIVE || { [ -z "${THEME_INSTALLING:-}" ] && FRONTEND stop; }

ALL_DONE() {
	ARCHIVE_CACHE_CLEANUP
	RUN_LOG_FINISH "${1:-0}"
	[ -e "/tmp/no_fe" ] && exit 0

	LOG_INFO "$0" 0 "EXTRACT" "Cleanup and exit (code: ${1:-0})"
	TASK_STATUS "Sync Filesystem"
	sync

	# A failure has already reported itself, saying it completed would overwrite that
	[ "${1:-0}" -eq 0 ] && TASK_COMPLETE "Extraction complete"
	TASK_IS_NATIVE || sleep 2

	TASK_IS_NATIVE || { [ -z "${THEME_INSTALLING:-}" ] && FRONTEND start "${FRONTEND_START_PROGRAM:-archive}"; }

	exit "${1:-0}"
}

UPDATE_SPARE_BYTES=16777216

REJECT_UNSAFE_ARCHIVE() {
	"$MUOS_LOG_BIN" error "$0" 0 "EXTRACT" "$(printf "Rejected archive with unsafe paths: '%s'" "${1##*/}")"
	TASK_ERROR "archive_unsafe" "$(printf "Archive blocked: '%s' contains unsafe file paths" "${1##*/}")"
	ALL_DONE 1
}

VERIFY_UPDATE() {
	UPDATE_STAGE="$(mktemp -d /tmp/muos-update.XXXXXX)" || return 2
	chmod 700 "$UPDATE_STAGE" || return 2

	unzip -p "$ARCHIVE" manifest.sha256 >"$UPDATE_STAGE/manifest.sha256" 2>/dev/null || return 1
	[ -s "$UPDATE_STAGE/manifest.sha256" ] || return 1

	awk '
		length($1) != 64 || $1 !~ /^[0-9a-fA-F]+$/ { exit 1 }
		{
			line = $0
			sub(/^[0-9a-fA-F]+ [ *]/, "", line)
			if (line == "" || line == "manifest.sha256" || line ~ /^\// || line ~ /^[A-Za-z]:/ || line ~ /(^|\/)\.\.(\/|$)/ || line ~ /\\/) exit 1
		}
		END { if (NR == 0) exit 1 }
	' "$UPDATE_STAGE/manifest.sha256" || return 1

	unzip -Z1 "$ARCHIVE" >"$UPDATE_STAGE/archive-entries" || return 2
	sed '/\/$/d; /^manifest\.sha256$/d' "$UPDATE_STAGE/archive-entries" | sort >"$UPDATE_STAGE/archive-files" || return 2
	sed -n 's/^[0-9a-fA-F]\{64\} [ *]//p' "$UPDATE_STAGE/manifest.sha256" | sort >"$UPDATE_STAGE/manifest-files"
	cmp -s "$UPDATE_STAGE/archive-files" "$UPDATE_STAGE/manifest-files" || return 1

	UPDATE_BYTES="$(GET_ARCHIVE_BYTES "$ARCHIVE")"
	UPDATE_STAGE_NEED="$(REQUIRED_WITH_BUFFER "${UPDATE_BYTES:-0}")"
	UPDATE_STAGE_HAVE="$(BYTES_FREE /tmp)"
	# Large payloads must not be expanded into RAM-backed /tmp before installation.
	UPDATE_STAGE_MAX_BYTES="${UPDATE_STAGE_MAX_BYTES:-268435456}"

	case "$UPDATE_BYTES:$UPDATE_STAGE_NEED:$UPDATE_STAGE_HAVE:$UPDATE_STAGE_MAX_BYTES" in
		*[!0-9:]*) return 2 ;;
	esac

	if [ "$UPDATE_BYTES" -le "$UPDATE_STAGE_MAX_BYTES" ] &&
		[ "$UPDATE_STAGE_HAVE" -ge "$UPDATE_STAGE_NEED" ]; then
		mkdir -p "$UPDATE_STAGE/payload" || return 2
		unzip -o "$ARCHIVE" -d "$UPDATE_STAGE/payload" >/dev/null || return 2
		(
			cd "$UPDATE_STAGE/payload" || exit 1
			sha256sum -c manifest.sha256 >/dev/null 2>&1
		) || return 1
		UPDATE_INSTALL_MODE=staged
		return 0
	fi

	LOG_INFO "$0" 0 "EXTRACT" "Using streaming verification for $UPDATE_BYTES bytes (/tmp has $UPDATE_STAGE_HAVE bytes free)"
	TASK_DETAIL "Streaming verification for large update"
	UPDATE_HASH_PIPE="$UPDATE_STAGE/hash-input"
	UPDATE_HASH_RESULT="$UPDATE_STAGE/hash-result"
	mkfifo "$UPDATE_HASH_PIPE" || return 2

	UPDATE_FILE_COUNT="$(wc -l <"$UPDATE_STAGE/manifest.sha256")"
	UPDATE_FILE_INDEX=0

	while IFS= read -r MANIFEST_LINE || [ -n "$MANIFEST_LINE" ]; do
		EXPECTED_HASH="${MANIFEST_LINE%% *}"
		UPDATE_FILE="${MANIFEST_LINE#"$EXPECTED_HASH"}"
		UPDATE_FILE="${UPDATE_FILE#??}"

		sha256sum <"$UPDATE_HASH_PIPE" >"$UPDATE_HASH_RESULT" &
		HASH_PID=$!

		unzip -p "$ARCHIVE" "$UPDATE_FILE" >"$UPDATE_HASH_PIPE" 2>/dev/null
		UNZIP_RESULT=$?
		wait "$HASH_PID"
		HASH_RESULT=$?

		if [ "$UNZIP_RESULT" -ne 0 ] || [ "$HASH_RESULT" -ne 0 ]; then
			rm -f "$UPDATE_HASH_PIPE" "$UPDATE_HASH_RESULT"
			return 2
		fi

		ACTUAL_HASH="$(awk 'NR == 1 { print $1; exit }' "$UPDATE_HASH_RESULT")"
		EXPECTED_HASH="$(printf '%s' "$EXPECTED_HASH" | tr 'A-F' 'a-f')"
		if [ "$ACTUAL_HASH" != "$EXPECTED_HASH" ]; then
			rm -f "$UPDATE_HASH_PIPE" "$UPDATE_HASH_RESULT"
			return 1
		fi

		UPDATE_FILE_INDEX=$((UPDATE_FILE_INDEX + 1))
		TASK_PROGRESS "$UPDATE_FILE_INDEX" "$UPDATE_FILE_COUNT"
	done <"$UPDATE_STAGE/manifest.sha256"

	rm -f "$UPDATE_HASH_PIPE" "$UPDATE_HASH_RESULT"
	UPDATE_INSTALL_MODE=direct

	return 0
}

STAGE_UPDATE_WITHOUT_MANIFEST() {
	[ -n "${UPDATE_STAGE:-}" ] && rm -rf "$UPDATE_STAGE"

	UPDATE_STAGE="$(mktemp -d /tmp/muos-update.XXXXXX)" || return 1
	chmod 700 "$UPDATE_STAGE" || return 1
	unzip -Z1 "$ARCHIVE" >"$UPDATE_STAGE/archive-entries" || return 1
	sed '/\/$/d; /^manifest\.sha256$/d' "$UPDATE_STAGE/archive-entries" | sort >"$UPDATE_STAGE/manifest-files" || return 1
	[ -s "$UPDATE_STAGE/manifest-files" ] || return 1
	UPDATE_INSTALL_MODE=direct
}

UPDATE_FITS() {
	CACHE_ARCHIVE_LIST "$ARCHIVE" || return 0
	UPDATE_NEW="$(awk 'NR > 3 && NF > 3 && $1 ~ /^[0-9]+$/ && $4 !~ /^mnt\// { n += $1 } END { printf "%.0f", n }' "$ARCHIVE_LIST_CACHE_FILE")"
	UPDATE_OLD="$(cd / && grep -v '^mnt/' "$UPDATE_STAGE/manifest-files" | tr '\n' '\0' | xargs -0 stat -c %s 2>/dev/null | awk '{ n += $1 } END { printf "%.0f", n }')"
	[ "$(BYTES_FREE /)" -ge "$((${UPDATE_NEW:-0} - ${UPDATE_OLD:-0} + UPDATE_SPARE_BYTES))" ]
}

UPDATE_PLACE() {
	case "$2" in
		/mnt/*) /opt/muos/script/system/replace.sh "$1" "$2" ;;
		*) mv -f "$1" "$2" ;;
	esac
}

INSTALL_UPDATE() {
	if [ "${UPDATE_INSTALL_MODE:-staged}" = "direct" ]; then
		if grep -qx 'manifest\.sha256' "$UPDATE_STAGE/archive-entries"; then
			unzip -o "$ARCHIVE" -x manifest.sha256 -d / >/dev/null
		else
			unzip -o "$ARCHIVE" -d / >/dev/null
		fi
		return $?
	fi

	(
		cd "$UPDATE_STAGE/payload" || exit 1
		find . -type d ! -path . | while IFS= read -r UPDATE_DIR; do
			mkdir -p "/${UPDATE_DIR#./}" || exit 1
		done || exit 1

		while IFS= read -r UPDATE_FILE; do
			UPDATE_SOURCE="$UPDATE_STAGE/payload/$UPDATE_FILE"
			UPDATE_DEST="/$UPDATE_FILE"
			UPDATE_PARENT="${UPDATE_DEST%/*}"
			[ -n "$UPDATE_PARENT" ] || UPDATE_PARENT=/
			[ -d "$UPDATE_PARENT" ] || mkdir -p "$UPDATE_PARENT" || exit 1
			if ! cp -p "$UPDATE_SOURCE" "$UPDATE_DEST.update" || ! UPDATE_PLACE "$UPDATE_DEST.update" "$UPDATE_DEST"; then
				rm -f "$UPDATE_DEST.update"
				exit 1
			fi
		done <"$UPDATE_STAGE/manifest-files"
	)
}

EXTRACT_SECTIONS() {
	EXTRACT_FAILED=""
	EXTRACT_DONE=0
	EXTRACT_TOTAL=0

	TASK_STATUS "Scanning Archive Directories..."
	if ! TOP_LEVEL="$(GET_TOP_LEVEL_DIRS "$ARCHIVE")"; then
		LOG_ERROR "$0" 0 "EXTRACT" "Failed to scan archive directories"
		TASK_ERROR "scan_failed" "The archive contents could not be read."
		ALL_DONE 1
	fi
	LOG_DEBUG "$0" 0 "EXTRACT" "Top-level entries: $TOP_LEVEL"

	for TOP in $TOP_LEVEL; do
		EXTRACT_TOTAL=$((EXTRACT_TOTAL + 1))
		DEST=""
		LABEL=""
		PATTERN="${TOP}/*"

		LOG_DEBUG "$0" 0 "EXTRACT" "Processing section: '$TOP'"

		ARC_UNSET

		EXTRACTOR="/opt/muos/script/archive/$TOP.sh"
		if [ ! -r "$EXTRACTOR" ]; then
			LOG_WARN "$0" 0 "EXTRACT" "Skipping unsupported section: '$TOP'"
			TASK_DETAIL "$(printf "Skipping unsupported section: %s" "$TOP")"
			continue
		fi

		# shellcheck disable=SC1090
		. "$EXTRACTOR" || {
			TASK_DETAIL "$(printf "Invalid extractor for %s, cannot be sourced" "$TOP")"
			continue
		}

		if ! command -v ARC_EXTRACT >/dev/null 2>&1; then
			TASK_DETAIL "$(printf "Invalid extractor for %s, missing 'ARC_EXTRACT'" "$TOP")"
			ARC_UNSET
			continue
		fi

		ARC_EXTRACT || {
			TASK_DETAIL "$(printf "Invalid extractor for %s, 'ARC_EXTRACT' failed" "$TOP")"
			ARC_UNSET
			continue
		}

		if command -v ARC_EXTRACT_PRE >/dev/null 2>&1; then
			if ! ARC_EXTRACT_PRE; then
				TASK_DETAIL "$(printf "Pre-extract hook failed for %s, skipping" "$TOP")"
				ARC_UNSET
				continue
			fi
		fi

		if [ -z "${DEST:-}" ] || [ -z "${LABEL:-}" ]; then
			TASK_DETAIL "$(printf "Invalid extractor for %s, missing 'DEST' or 'LABEL'" "$TOP")"
			ARC_UNSET
			continue
		fi

		# Sections that stage outside the bound storage (settings, retroarch...) have no bind map
		# entry, so their free space is checked where they are extracted
		SPACE_TARGET="${ARC_SPACE:-}"
		[ -z "$SPACE_TARGET" ] && [ -z "$(RESOLVE_ARCHIVE_BIND_PATH "$TOP")" ] && SPACE_TARGET="$DEST"

		REQ="$(GET_ARCHIVE_BYTES "$ARCHIVE" "$TOP/")"
		if ! CHECK_SPACE_FOR_DEST "$REQ" "$TOP" "$SPACE_TARGET"; then
			LOG_ERROR "$0" 0 "EXTRACT" "Not enough free space to restore '$TOP'"
			TASK_ERROR "no_space" "$(printf "There is not enough free space to restore %s." "$LABEL")"
			ALL_DONE 1
		fi

		if command -v ARC_EXTRACT_STAGE >/dev/null 2>&1 && ! ARC_EXTRACT_STAGE; then
			TASK_DETAIL "$(printf "Failed to prepare extraction for %s" "$TOP")"
			EXTRACT_FAILED="$EXTRACT_FAILED $TOP"
			ARC_UNSET
			continue
		fi

		TASK_STATUS "$(printf "Extracting '%s'" "$LABEL")"
		TASK_DETAIL "$(printf "Destination '%s'" "$DEST")"
		if EXTRACT_ARCHIVE "$LABEL" "$ARCHIVE" "$DEST" "$PATTERN"; then
			LOG_SUCCESS "$0" 0 "EXTRACT" "Extracted '$LABEL' to '$DEST'"
			TASK_DETAIL "$(printf "Extracted '%s' successfully" "$LABEL")"
			ARC_STATUS=0
			EXTRACT_DONE=$((EXTRACT_DONE + 1))
		else
			LOG_ERROR "$0" 0 "EXTRACT" "Failed to extract '$LABEL'"
			TASK_DETAIL "$(printf "Failed to extract '%s'" "$LABEL")"
			ARC_STATUS=1
			EXTRACT_FAILED="$EXTRACT_FAILED $TOP"
		fi

		if command -v ARC_EXTRACT_POST >/dev/null 2>&1; then
			if ! ARC_EXTRACT_POST "$ARC_STATUS"; then
				LOG_WARN "$0" 0 "EXTRACT" "Post-extract hook failed"
				if [ "$ARC_STATUS" -eq 0 ]; then
					EXTRACT_FAILED="$EXTRACT_FAILED $TOP"
					EXTRACT_DONE=$((EXTRACT_DONE - 1))
				fi
			fi
		fi

		ARC_UNSET
	done

	TASK_DETAIL "$(printf "%s %s of %s %s" "${1:-Restored}" "$EXTRACT_DONE" "$EXTRACT_TOTAL" "${2:-Sections}")"

	if [ -n "$EXTRACT_FAILED" ]; then
		LOG_ERROR "$0" 0 "EXTRACT" "Sections not restored:$EXTRACT_FAILED"
		TASK_ERROR "extract_failed" "$(printf "These sections could not be restored:%s" "$EXTRACT_FAILED")"
		ALL_DONE 1
	fi
}

# Backups hold far more files than add-on archives, and mostly empty saves compress well past the
# add-on ratio limit, so backups get their own limits.  Unsafe paths and file types are still refused
# shellcheck disable=SC2034
BACKUP_LIMITS() {
	ARCHIVE_MAX_ENTRIES=1000000
	ARCHIVE_MAX_ENTRY_BYTES=17179869184
	ARCHIVE_MAX_TOTAL_BYTES=1099511627776
	ARCHIVE_MAX_RATIO=1000000
}

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
	LOG_ERROR "$0" 0 "EXTRACT" "Invalid argument count: $#"
	TASK_ERROR "bad_arguments" "$(printf "Usage: %s <archive> [mux module]" "$0")"
	ALL_DONE 1
fi

ARCHIVE="$1"
RUN_LOG_BEGIN archive "${ARCHIVE##*/}"
if [ ! -e "$ARCHIVE" ]; then
	LOG_ERROR "$0" 0 "EXTRACT" "Archive not found: '$ARCHIVE'"
	TASK_ERROR "archive_missing" "$(printf "Archive '%s' was not found" "$ARCHIVE")"
	ALL_DONE 1
fi

ARCHIVE_NAME="${ARCHIVE##*/}"
BASENAME="${ARCHIVE_NAME%.*}"
FRONTEND_START_PROGRAM="${2:-archive}"

LOG_INFO "$0" 0 "EXTRACT" "Inspecting archive: '$ARCHIVE_NAME'"
TASK_STATUS "Inspecting Archive..."

ARCHIVE_CAPABILITY=
case "$ARCHIVE_NAME" in
	*.muxthm | *.muxalt) ARCHIVE_CAPABILITY=theme ;;
	*.muxapp | *.muxzip) ARCHIVE_CAPABILITY=application ;;
	pico-8_*) ARCHIVE_CAPABILITY=external ;;
esac
if [ -n "$ARCHIVE_CAPABILITY" ] && ! CAPABLE "$ARCHIVE_CAPABILITY"; then
	LOG_ERROR "$0" 0 "EXTRACT" "Archive '$ARCHIVE_NAME' needs '$ARCHIVE_CAPABILITY', which this system does not support"
	TASK_ERROR "archive_unsupported" "$(printf "Archive '%s' cannot be installed on this system" "$ARCHIVE_NAME")"
	ALL_DONE 1
fi

case "$ARCHIVE_NAME" in
	pico-8_*)
		LOG_INFO "$0" 0 "EXTRACT" "Detected PICO-8 archive"
		if unzip -l "$ARCHIVE" | awk '
			$NF ~ /^pico-8\// {FOLDERS[$NF]=1}
			$NF ~ /^pico-8\/(pico8_64|pico8\.dat)$/ {FILES[$NF]=1}
			END {
				if ("pico-8/" in FOLDERS && "pico-8/pico8_64" in FILES && "pico-8/pico8.dat" in FILES) exit 0; else exit 1
			}'; then
			TASK_STATUS "Archive contains a valid PICO-8 folder with required files!"
			BIOS_DIR="$MUOS_STORE_DIR/bios"

			P8_REQ="$(GET_ARCHIVE_BYTES "$ARCHIVE" "pico-8/")"
			! CHECK_SPACE_FOR_DEST "$P8_REQ" "bios" && ALL_DONE 1

			if unzip -o -j "$ARCHIVE" "pico-8/*" -d "${BIOS_DIR}/pico-8/" &&
				mkdir -p "$MUOS_SHARE_DIR/application/Splore" &&
				cp "$MUOS_SHARE_DIR/emulator/pico8/splore.txt" "$MUOS_SHARE_DIR/application/Splore/mux_launch.sh" &&
				chmod +x "$MUOS_SHARE_DIR/application/Splore/mux_launch.sh"; then
				LOG_SUCCESS "$0" 0 "EXTRACT" "Extracted PICO-8 to '$BIOS_DIR'"
				TASK_DETAIL "$(printf "Extracted 'pico-8' folder to '%s'" "$BIOS_DIR")"
			else
				LOG_ERROR "$0" 0 "EXTRACT" "Failed to extract PICO-8 folder"
				TASK_ERROR "extract_failed" "The 'pico-8' folder could not be extracted."
				ALL_DONE 1
			fi
		fi
		;;
	*.muxthm)
		LOG_INFO "$0" 0 "EXTRACT" "Detected theme archive (.muxthm)"
		SAFE_ARCHIVE "$ARCHIVE" || REJECT_UNSAFE_ARCHIVE "$ARCHIVE"
		if ! EXTRACT_ARCHIVE "Theme" "$ARCHIVE" "$MUOS_STORE_DIR/theme/$BASENAME"; then
			LOG_ERROR "$0" 0 "EXTRACT" "Theme extraction failed"
			TASK_ERROR "extract_failed" "The archive could not be extracted."
			ALL_DONE 1
		fi
		;;
	*.muxcat)
		LOG_INFO "$0" 0 "EXTRACT" "Detected catalogue package - moving to staging"
		TASK_STATUS "Detected Catalogue Package"
		TASK_DETAIL "Moving archive to 'MUOS/package/catalogue'"
		if ! mkdir -p "$MUOS_STORE_DIR/package/catalogue" || ! /opt/muos/script/system/replace.sh "$ARCHIVE" "$MUOS_STORE_DIR/package/catalogue/${ARCHIVE##*/}"; then
			LOG_ERROR "$0" 0 "EXTRACT" "Failed to move catalogue package to staging"
			TASK_ERROR "move_failed" "The catalogue package could not be moved into place."
			ALL_DONE 1
		fi
		;;
	*.muxcfg)
		LOG_INFO "$0" 0 "EXTRACT" "Detected RetroArch config package - moving to staging"
		TASK_STATUS "Detected RetroArch Configuration Package"
		TASK_DETAIL "Moving archive to 'MUOS/package/config'"
		if ! mkdir -p "$MUOS_STORE_DIR/package/config" || ! /opt/muos/script/system/replace.sh "$ARCHIVE" "$MUOS_STORE_DIR/package/config/${ARCHIVE##*/}"; then
			LOG_ERROR "$0" 0 "EXTRACT" "Failed to move RetroArch configuration package to staging"
			TASK_ERROR "move_failed" "The configuration package could not be moved into place."
			ALL_DONE 1
		fi
		;;
	*.muxalt)
		LOG_INFO "$0" 0 "EXTRACT" "Detected theme alternative archive (.muxalt)"
		SAFE_ARCHIVE "$ARCHIVE" || REJECT_UNSAFE_ARCHIVE "$ARCHIVE"

		READ_VAR ACTIVE "config" "theme/active"
		if ! EXTRACT_ARCHIVE "Theme Alternative" "$ARCHIVE" "$MUOS_STORE_DIR/theme/$ACTIVE"; then
			LOG_ERROR "$0" 0 "EXTRACT" "Theme alternative extraction failed"
			TASK_ERROR "extract_failed" "The archive could not be extracted."
			ALL_DONE 1
		fi

		if ! UPDATE_BOOTLOGO; then
			LOG_WARN "$0" 0 "EXTRACT" "Failed to update bootlogo after theme alternative extraction"
		fi
		;;
	*.muxapp)
		LOG_INFO "$0" 0 "EXTRACT" "Detected application archive (.muxapp)"
		SAFE_ARCHIVE "$ARCHIVE" || REJECT_UNSAFE_ARCHIVE "$ARCHIVE"

		if ! EXTRACT_ARCHIVE "Application" "$ARCHIVE" "$MUOS_STORE_DIR/application"; then
			LOG_ERROR "$0" 0 "EXTRACT" "Application extraction failed"
			TASK_ERROR "extract_failed" "The archive could not be extracted."
			ALL_DONE 1
		fi
		;;
	*.muxupd)
		LOG_INFO "$0" 0 "EXTRACT" "Detected system update archive (.muxupd)"
		SAFE_ARCHIVE "$ARCHIVE" || REJECT_UNSAFE_ARCHIVE "$ARCHIVE"

		TASK_STATUS "Verifying Update..."
		VERIFY_UPDATE
		VERIFY_RESULT=$?

		if [ "$VERIFY_RESULT" -ne 0 ]; then
			INSTALL_WITHOUT_MANIFEST=0

			if [ "$VERIFY_RESULT" -eq 1 ] && TASK_IS_NATIVE && [ "$FRONTEND_START_PROGRAM" = "archive" ]; then
				if UPDATE_CHOICE="$(TASK_PROMPT update_manifest update_manifest "" "" "install|cancel" cancel)" &&
					[ "$UPDATE_CHOICE" = "install" ]; then
					if STAGE_UPDATE_WITHOUT_MANIFEST; then
						INSTALL_WITHOUT_MANIFEST=1
					else
						LOG_ERROR "$0" 0 "EXTRACT" "Could not stage update without a manifest"
						TASK_ERROR "update_stage_failed" "The update could not be prepared."
						[ -n "${UPDATE_STAGE:-}" ] && rm -rf "$UPDATE_STAGE"
						ALL_DONE 1
					fi
				else
					LOG_INFO "$0" 0 "EXTRACT" "Update installation cancelled after invalid manifest warning"
					TASK_ERROR "update_cancelled" "Update installation cancelled."
					[ -n "${UPDATE_STAGE:-}" ] && rm -rf "$UPDATE_STAGE"
					ALL_DONE 1
				fi
			fi

			if [ "$INSTALL_WITHOUT_MANIFEST" -ne 1 ]; then
				LOG_ERROR "$0" 0 "EXTRACT" "System update integrity verification failed"
				TASK_ERROR "update_invalid" "The update is incomplete or damaged."
				[ -n "${UPDATE_STAGE:-}" ] && rm -rf "$UPDATE_STAGE"
				ALL_DONE 1
			fi
		fi

		if ! UPDATE_FITS; then
			LOG_ERROR "$0" 0 "EXTRACT" "Not enough free space on the system partition for the update"
			TASK_ERROR "no_space" "There is not enough free space to install the update."
			rm -rf "$UPDATE_STAGE"
			ALL_DONE 1
		fi

		TASK_PROGRESS 0 0
		TASK_STATUS "Installing Update..."
		if ! INSTALL_UPDATE; then
			LOG_ERROR "$0" 0 "EXTRACT" "Validated system update installation failed"
			TASK_ERROR "extract_failed" "The validated update could not be installed."
			rm -rf "$UPDATE_STAGE"
			ALL_DONE 1
		fi
		rm -rf "$UPDATE_STAGE"
		UPDATE_STAGE=""
		;;
	*.muxbak)
		LOG_INFO "$0" 0 "EXTRACT" "Detected MustardOS backup (.muxbak)"
		BACKUP_LIMITS
		SAFE_ARCHIVE "$ARCHIVE" || REJECT_UNSAFE_ARCHIVE "$ARCHIVE"

		TASK_STATUS "Verifying Backup..."
		VERIFY_BACKUP "$ARCHIVE"
		case $? in
			0) LOG_SUCCESS "$0" 0 "EXTRACT" "Backup matches its manifest" ;;
			1)
				LOG_ERROR "$0" 0 "EXTRACT" "Backup has no valid manifest"
				TASK_ERROR "backup_invalid" "This backup has no valid manifest, so it cannot be checked and nothing was restored."
				ALL_DONE 1
				;;
			*)
				LOG_ERROR "$0" 0 "EXTRACT" "Backup does not match its manifest"
				TASK_ERROR "backup_damaged" "This backup is damaged or incomplete, so nothing was restored."
				ALL_DONE 1
				;;
		esac

		TASK_PROGRESS 0 0
		EXTRACT_SECTIONS
		;;
	*.muxzip)
		LOG_INFO "$0" 0 "EXTRACT" "Detected multi-section archive (.muxzip)"
		SAFE_ARCHIVE "$ARCHIVE" || REJECT_UNSAFE_ARCHIVE "$ARCHIVE"

		# Special case for core downloads - we run the control script
		# to initialise any control based changes for emulators
		if [ "$FRONTEND_START_PROGRAM" = "core" ]; then
			EXTRACT_SECTIONS "Installed" "Core"
			/opt/muos/script/device/control.sh || {
				LOG_ERROR "$0" 0 "EXTRACT" "Failed to initialise control script after core download"
				TASK_ERROR "control_failed" "Control initialisation failed after the core download."
				ALL_DONE 1
			}
			rm -f "$ARCHIVE" || LOG_WARN "$0" 0 "EXTRACT" "Could not remove core archive: '$ARCHIVE_NAME'"
		else
			EXTRACT_SECTIONS
		fi
		;;
	*)
		LOG_WARN "$0" 0 "EXTRACT" "No extraction method for: '$ARCHIVE_NAME'"
		TASK_ERROR "no_method" "$(printf "There is no extraction method for '%s'" "$ARCHIVE_NAME")"
		;;
esac

# Only allow update archives to run the update script!
case "$ARCHIVE_NAME" in
	*.muxupd)
		UPDATE_SCRIPT=/opt/update.sh
		if [ -s "$UPDATE_SCRIPT" ]; then
			LOG_INFO "$0" 0 "EXTRACT" "Running update script: '$UPDATE_SCRIPT'"
			TASK_STATUS "Running Update Script..."
			chmod 755 "$UPDATE_SCRIPT"
			"$UPDATE_SCRIPT"
			UPDATE_RESULT=$?
			rm -f "$UPDATE_SCRIPT"
			if [ "$UPDATE_RESULT" -eq 3 ]; then
				LOG_WARN "$0" 0 "EXTRACT" "Update is for another version or device"
				ALL_DONE 1
			elif [ "$UPDATE_RESULT" -ne 0 ]; then
				LOG_ERROR "$0" 0 "EXTRACT" "Update script failed"
				TASK_ERROR "update_failed" "The update script did not complete."
				ALL_DONE 1
			fi
		fi
		;;
esac

if ! mkdir -p "/opt/muos/update/installed" || ! : >"/opt/muos/update/installed/$ARCHIVE_NAME.done"; then
	LOG_ERROR "$0" 0 "EXTRACT" "Failed to mark archive as installed"
	TASK_ERROR "install_mark_failed" "The archive could not be marked as installed."
	ALL_DONE 1
fi

LOG_SUCCESS "$0" 0 "EXTRACT" "Marked '$ARCHIVE_NAME' as installed"
ALL_DONE 0
