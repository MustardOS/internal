#!/bin/sh

. /opt/muos/script/var/audio.sh
. /opt/muos/script/var/storage.sh
. /opt/muos/script/var/theme.sh
. /opt/muos/script/var/manifest.sh

LOG_INFO "$0" 0 "LAUNCH" "Content launch script started (PID: $$)"

READ_VAR ROM_MOUNT "device" "storage/rom/mount"
READ_VAR BOARD_NAME "device" "board/name"
READ_VAR RUMBLE_PATH "device" "board/rumble"
READ_VAR DPAD_SWAP "device" "board/swap"
READ_VAR USE_ACTIVITY "config" "settings/advanced/activity"
READ_VAR DEV_MODE "config" "boot/device_mode"
READ_VAR SCREEN_INT_W "device" "screen/internal/width"
READ_VAR SCREEN_INT_H "device" "screen/internal/height"
READ_VAR SCREEN_EXT_W "device" "screen/external/width"
READ_VAR SCREEN_EXT_H "device" "screen/external/height"
SWITCH_GO="$MUOS_RUN_DIR/content_switch"
SWITCH_PENDING="$MUOS_RUN_DIR/content_switch_pending"
SWITCH_ACTIVE=0
[ -e "$SWITCH_PENDING" ] && SWITCH_ACTIVE=1
[ "$SWITCH_ACTIVE" -eq 1 ] && rm -f "$SWITCH_PENDING"
LAUNCH_RC=1

RUN_DISCORD_PRESENCE() {
	DISCORD_MODE=$1
	BOARD_HAS network && command -v python >/dev/null 2>&1 || return 0
	DISCORD_DIR="$ROM_MOUNT/MUOS/discord"
	PC_IP_FILE="$DISCORD_DIR/pc_ip.txt"

	[ -s "$PC_IP_FILE" ] || return 0

	PC_ADDR=$(READ_FIRST_LINE "$PC_IP_FILE")
	[ -n "$PC_ADDR" ] || return 0

	case "$DISCORD_MODE" in
		start)
			LOG_INFO "$0" 0 "LAUNCH" "Sending Discord presence (start) to $PC_ADDR for '$NAME'"
			python "$DISCORD_DIR/discord_presence_handheld.py" "$PC_ADDR" "On my $BOARD_NAME with MustardOS!" "Playing $NAME"
			;;
		clear)
			LOG_INFO "$0" 0 "LAUNCH" "Clearing Discord presence on $PC_ADDR"
			python "$DISCORD_DIR/discord_presence_handheld.py" "$PC_ADDR" --clear
			;;
	esac
}

RAN_OUT_OF_MEMORY() {
	dmesg 2>/dev/null | awk -v SINCE="$1" '
		/Out of memory|lowmemorykiller: Killing|Killed process/ {
			gsub(/[][]/, " ")
			if ($1 + 0 >= SINCE + 0) FOUND = 1
		}
		END { exit !FOUND }
	'
}

REPORT_OUT_OF_MEMORY() {
	LOG_ERROR "$0" 0 "LAUNCH" "The system ran out of memory and closed '$NAME'"

	REPORT_SAVED=unsaved
	case "$CORE_RUNTIME" in
		pickles)
			REPORT_MODULE=muxretro
			[ -e "$MUOS_RUN_DIR/pickles_memory_saved" ] && REPORT_SAVED=saved
			;;
		*) REPORT_MODULE=$CORE_RUNTIME ;;
	esac

	printf 'module %s\nsignal MEMORY\nreason %s\ncontent %s\ncore %s\n' \
		"$REPORT_MODULE" "$REPORT_SAVED" "$ROM_NAME" "$CORE" >"$CRS_GO"
}

CLEANUP_AFTER_LAUNCH() {
	REMOVE_RUNTIME_FILES

	LOG_DEBUG "$0" 0 "LAUNCH" "Unsetting content environment variables"
	CONTENT_UNSET

	LOG_DEBUG "$0" 0 "LAUNCH" "Disabling rumble via '$RUMBLE_PATH'"
	RUMBLE "$RUMBLE_PATH" "0.0"

	LOG_DEBUG "$0" 0 "LAUNCH" "Triggering filesystem sync"
	sync &

	LOG_DEBUG "$0" 0 "LAUNCH" "Restoring default CPU governor"
	SET_DEFAULT_GOVERNOR

	LOG_DEBUG "$0" 0 "LAUNCH" "Stopping the owned gptokeyb process"
	if ! /opt/muos/script/var/process.sh stop-group gptokeyb 4 >/dev/null 2>&1; then
		LOG_WARN "$0" 0 "LAUNCH" "The owned gptokeyb process did not stop cleanly"
	fi
	STOP_STRAY_GPTOKEYB

	if [ "$LAUNCH_RC" -ne 64 ] || [ ! -s "$SWITCH_GO" ]; then
		RESET_DPAD_MODE "" "$BOARD_NAME" "$DPAD_SWAP"
	fi
	[ -z "${SPLASH_IMAGE:-}" ] || CLEAR_CONSOLE_FRAME
	RESTORE_FRAMEBUFFER_MODE "$DEV_MODE" "$SCREEN_INT_W" "$SCREEN_INT_H" "$SCREEN_EXT_W" "$SCREEN_EXT_H"
	RUN_DISCORD_PRESENCE clear
	nice -n 19 /opt/muos/script/system/optimised.sh >/dev/null 2>&1 &
}

if [ ! -s "$ROM_GO" ]; then
	LOG_WARN "$0" 0 "LAUNCH" "No ROM_GO launch request found"
	REMOVE_RUNTIME_FILES
	exit 0
fi

{
	read -r NAME
	read -r CORE
	read -r ASSIGN
	read -r _
	read -r _
	read -r LAUNCH
	read -r R_DIR1
	read -r R_DIR2
	read -r ROM_NAME
} <"$ROM_GO"

R_DIR="$R_DIR1$R_DIR2"
ROM="$R_DIR/$ROM_NAME"

if [ -z "$NAME" ] || [ -z "$CORE" ] || [ -z "$ASSIGN" ] || [ -z "$LAUNCH" ] || [ -z "$ROM_NAME" ]; then
	LOG_ERROR "$0" 0 "LAUNCH" "Invalid ROM_GO launch request"
	ENSURE_REMOVED_SYNC "$ROM_GO"
	REMOVE_RUNTIME_FILES
	exit 1
fi

if [ ! -e "$ROM" ]; then
	ARCHIVE_MOUNT=${R_DIR1%/}
	ARCHIVE_CACHE="${ARCHIVE_MOUNT%/*}/MUOS/cache/archive"
	if ARCHIVE_ROM=$(/opt/muos/frontend/tool/muarchive resolve "$ROM" "$ARCHIVE_CACHE"); then
		LOG_INFO "$0" 0 "LAUNCH" "Extracted '$ROM_NAME' from its archive to '$ARCHIVE_ROM'"
		ROM=$ARCHIVE_ROM
	else
		LOG_ERROR "$0" 0 "LAUNCH" "Could not extract '$ROM' from its archive"
	fi
fi

LOG_DEBUG "$0" 0 "LAUNCH" "Parsed ROM_GO file:"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tNAME = '%s'" "$NAME")"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tCORE = '%s'" "$CORE")"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tASSIGN = '%s'" "$ASSIGN")"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tLAUNCH = '%s'" "$LAUNCH")"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tR_DIR = '%s'" "$R_DIR")"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tROM_NAME = '%s'" "$ROM_NAME")"
LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "\tROM = '%s'" "$ROM")"

if [ -s "$SPL_GO" ]; then
	SPLASH_IMAGE=
	SPLASH_STILL=0
	SPLASH_SECONDS=0
	{
		read -r SPLASH_IMAGE
		read -r SPLASH_STILL
		read -r SPLASH_SECONDS
	} <"$SPL_GO"

	SPLASH_PLAY=1
	[ "$SPLASH_STILL" = 1 ] && SPLASH_PLAY=0

	LOG_INFO "$0" 0 "LAUNCH" "Showing launch splash '$SPLASH_IMAGE' (duration: $SPLASH_SECONDS)"
	SHOW_SPLASH content "" 0 "$SPLASH_IMAGE" "$SPLASH_PLAY" "$SPLASH_SECONDS" ||
		LOG_WARN "$0" 0 "LAUNCH" "Launch splash could not be shown"
fi

printf "%s\n%s\n%s" "$NAME" "$ASSIGN" "$CORE" >"$OVL_GO"

RUN_DISCORD_PRESENCE start

if [ -s "$GOV_GO" ]; then
	LOG_DEBUG "$0" 0 "LAUNCH" "$(printf "Applying performance '%s'" "$(cat "$GOV_GO")")"
	APPLY_PERFORMANCE "$(cat "$GOV_GO")"
fi

ENSURE_REMOVED_SYNC "$GOV_GO"
ENSURE_REMOVED_SYNC "$SAA_GO"
ENSURE_REMOVED_SYNC "$SAG_GO"
ENSURE_REMOVED_SYNC "$SAR_GO"

# Pickles and RetroArch run the same Libretro cores, so both read the libretro group in the system's
# definition file and the tag on the stored assignment says which runtime drives the fella.
CORE_JSON=$(CORE_MANIFEST_FILE "$ASSIGN") || CORE_JSON="$CORE_MANIFEST_DIR/$ASSIGN.json"

CORE_FIELDS=
CORE_HAS() {
	CORE_FIELDS=$(jq -er --arg g "$CORE_GROUP" --arg c "$1" \
		'.[$g][$c] // empty | [(.launcher // ""), (.prep // ""), (.done // "")] | @tsv' \
		"$CORE_JSON" 2>/dev/null)
}

SET_RUNTIME() {
	CORE_RUNTIME="$1"
	CORE_PREFIX="$2"
	CORE_GROUP="$3"
}

LAUNCH_RUNTIME() {
	case "$LAUNCH" in
		mu-*)
			SET_RUNTIME "pickles" "mu-" "libretro"
			CORE_ID=${LAUNCH#mu-}
			;;
		ext-*)
			SET_RUNTIME "external" "ext-" "external"
			CORE_ID=${LAUNCH#ext-}
			;;
		*)
			if CAPABLE retroarch; then
				SET_RUNTIME "retroarch" "lr-" "libretro"
			else
				SET_RUNTIME "pickles" "mu-" "libretro"
			fi
			CORE_ID=$LAUNCH
			;;
	esac
}

USE_DEFAULT_CORE() {
	DEFAULT_FIELDS=$(jq -er '(.runtime // "pickles") as $r | (if $r == "external" then $r else "libretro" end) as $g
		| .default as $d | .[$g][$d].core // empty | [$r, $g, $d, .] | @tsv' "$CORE_JSON" 2>/dev/null) || return 1

	IFS="$(printf '\t')" read -r DEFAULT_RUNTIME DEFAULT_GROUP DEFAULT_ID DEFAULT_CORE <<-EOF
		$DEFAULT_FIELDS
	EOF
	if [ "$DEFAULT_GROUP" = "external" ]; then
		SET_RUNTIME "external" "ext-" "external"
	elif [ ! -e "$MUOS_SHARE_DIR/core/$DEFAULT_CORE" ]; then
		return 1
	elif [ "$CORE_RUNTIME" = "external" ]; then
		LAUNCH=$DEFAULT_ID
		[ "$DEFAULT_RUNTIME" = "retroarch" ] || LAUNCH="mu-$DEFAULT_ID"
		LAUNCH_RUNTIME
	fi

	CORE_HAS "$DEFAULT_ID" || return 1
	LOG_WARN "$0" 0 "LAUNCH" "Core '$CORE' is no longer installed, using '$DEFAULT_CORE', the default for '$ASSIGN'"
	CORE_ID=$DEFAULT_ID
	CORE=$DEFAULT_CORE
	LAUNCH=$CORE_ID
	[ "$CORE_RUNTIME" = "retroarch" ] || LAUNCH="$CORE_PREFIX$CORE_ID"
	printf "%s\n%s\n%s" "$NAME" "$ASSIGN" "$CORE" >"$OVL_GO"
}

LAUNCH_RUNTIME

# Only swap runtimes when the manifest can be read, otherwise a missing system file would turn every
# External assignment into RetroArch and every Libretro one into an External launcher.
if [ ! -r "$CORE_JSON" ]; then
	LOG_ERROR "$0" 0 "LAUNCH" "Core Assign file '$CORE_JSON' is missing, keeping the $CORE_RUNTIME runtime"
elif ! CORE_HAS "$CORE_ID"; then
	if [ "$CORE_RUNTIME" = "external" ]; then
		SET_RUNTIME "retroarch" "lr-" "libretro"
	else
		SET_RUNTIME "external" "ext-" "external"
	fi

	CORE_HAS "$CORE_ID" || case "$CORE_ID" in
		*" - standalone")
			CORE_ID=${CORE_ID% - standalone}
			SET_RUNTIME "external" "ext-" "external"
			CORE_HAS "$CORE_ID" || USE_DEFAULT_CORE
			;;
		*)
			LAUNCH_RUNTIME
			if { [ "$CORE_GROUP" = "libretro" ] && [ -e "$MUOS_SHARE_DIR/core/$CORE" ]; } || ! USE_DEFAULT_CORE; then
				LOG_WARN "$0" 0 "LAUNCH" "Core '$CORE_ID' is missing from '$CORE_JSON', using the assigned core '$CORE'"
			fi
			;;
	esac
fi

LOG_DEBUG "$0" 0 "LAUNCH" "Resolved core '$CORE_ID' as $CORE_RUNTIME from '$CORE_JSON'"

FIELD_TAB=$(printf '\t')
CORE_LAUNCHER=${CORE_FIELDS%%"$FIELD_TAB"*}
CORE_STEPS=${CORE_FIELDS#*"$FIELD_TAB"}
[ -n "$CORE_LAUNCHER" ] || CORE_LAUNCHER="general.sh"
CORE_LAUNCHER="${CORE_PREFIX}${CORE_LAUNCHER}"

# Resolve launchers from the canonical system script directory
RESOLVE_LAUNCHER() {
	R_PATH="/opt/muos/script/launch/$1"
	[ -f "$R_PATH" ] || return 1
	printf '%s' "$R_PATH"
}

LAUNCH_PREP=${CORE_STEPS%%"$FIELD_TAB"*} # Optional preparation step before content run
[ -n "$LAUNCH_PREP" ] && LOG_DEBUG "$0" 0 "LAUNCH" "Resolved launch prep: '$LAUNCH_PREP'"

# Override launch script priority: ROM -> CORE -> DIR
OVERRIDE_ROOT="$MUOS_SHARE_DIR/info/override"

if [ -f "$OVERRIDE_ROOT/${NAME}.sh" ]; then
	LAUNCH_EXEC="$OVERRIDE_ROOT/${NAME}.sh"
	LOG_INFO "$0" 0 "LAUNCH" "Using ROM override launcher: '$LAUNCH_EXEC'"
elif [ -f "$OVERRIDE_ROOT/${LAUNCH}.sh" ]; then
	LAUNCH_EXEC="$OVERRIDE_ROOT/${LAUNCH}.sh"
	LOG_INFO "$0" 0 "LAUNCH" "Using CORE override launcher: '$LAUNCH_EXEC'"
elif [ -f "$OVERRIDE_ROOT/${R_DIR##*/}.sh" ]; then
	LAUNCH_EXEC="$OVERRIDE_ROOT/${R_DIR##*/}.sh"
	LOG_INFO "$0" 0 "LAUNCH" "Using DIR override launcher: '$LAUNCH_EXEC'"
else
	LAUNCH_EXEC=$(RESOLVE_LAUNCHER "$CORE_LAUNCHER") # REQUIRED main launcher to run the content
	LOG_DEBUG "$0" 0 "LAUNCH" "Using core-defined launcher: '$LAUNCH_EXEC'"
fi

ENSURE_REMOVED_SYNC "$ROM_GO"

LAUNCH_DONE=${CORE_STEPS#*"$FIELD_TAB"} # Optional cleanup script after successful run
[ -n "$LAUNCH_DONE" ] && LOG_DEBUG "$0" 0 "LAUNCH" "Resolved launch done: '$LAUNCH_DONE'"

# Ensure the main launcher was provided, could probably provide some visual feedback
# on the frontend side of things but we'll deal with that later...
if [ -z "$LAUNCH_EXEC" ]; then
	LOG_ERROR "$0" 0 "LAUNCH" "Unresolved launcher '$CORE_LAUNCHER' for core '$CORE_ID' in '$CORE_JSON'"
	printf 'Unresolved launcher %s for core %s\n' "$CORE_LAUNCHER" "$CORE_ID" >&2
else
	if [ -n "$LAUNCH_PREP" ]; then
		LOG_INFO "$0" 0 "LAUNCH" "Running prep script '$LAUNCH_PREP'"
		"$LAUNCH_PREP" "$NAME" "$CORE" "$ROM"
	fi

	if IS_ONE "$USE_ACTIVITY"; then
		LOG_INFO "$0" 0 "LAUNCH" "Activity tracker start for '$NAME'"
		TRACK_SYSTEM="$ASSIGN" TRACK_RUNTIME="$CORE_RUNTIME" "$MUOS_TRACK_BIN" "$NAME" "$CORE" "$ROM" start
	fi

	/opt/muos/script/system/hook.sh content_start "$NAME" "$CORE" "$ROM"

	LOG_INFO "$0" 0 "LAUNCH" "Executing launcher '$LAUNCH_EXEC' for '$NAME'"
	CONTENT_RANK=$CORE_RUNTIME
	read -r LAUNCH_START _ </proc/uptime
	RUN_CONTENT env PICKLES_SYSTEM="$ASSIGN" "$LAUNCH_EXEC" "$NAME" "$CORE" "$ROM"
	LAUNCH_RC=$?

	if [ "$LAUNCH_RC" -eq 137 ] && [ ! -e "$CRS_GO" ] && RAN_OUT_OF_MEMORY "$LAUNCH_START"; then
		REPORT_OUT_OF_MEMORY
	fi

	if [ "$LAUNCH_RC" -eq 0 ]; then
		LOG_SUCCESS "$0" 0 "LAUNCH" "Launcher exited successfully for '$NAME'"
	else
		LOG_WARN "$0" 0 "LAUNCH" "Launcher exited with code $LAUNCH_RC for '$NAME'"
	fi

	if IS_ONE "$USE_ACTIVITY"; then
		LOG_INFO "$0" 0 "LAUNCH" "Activity tracker stop for '$NAME'"
		TRACK_EXIT="$LAUNCH_RC" "$MUOS_TRACK_BIN" "$NAME" "$CORE" "$ROM" stop
	fi

	if [ -n "$LAUNCH_DONE" ]; then
		LOG_INFO "$0" 0 "LAUNCH" "Running done script '$LAUNCH_DONE'"
		"$LAUNCH_DONE" "$NAME" "$CORE" "$ROM"
	fi

	/opt/muos/script/system/hook.sh content_finish "$NAME" "$CORE" "$ROM" "$LAUNCH_RC"
fi

CLEANUP_AFTER_LAUNCH

if [ "$LAUNCH_RC" -eq 64 ] && [ -s "$SWITCH_GO" ]; then
	IFS= read -r SWITCH_PATH <"$SWITCH_GO"
	ENSURE_REMOVED_SYNC "$SWITCH_GO"
	if [ -n "$SWITCH_PATH" ] && /opt/muos/frontend/tool/muswitch "$SWITCH_PATH"; then
		: >"$SWITCH_PENDING"
		LOG_INFO "$0" 0 "LAUNCH" "Content switch prepared"
	else
		LOG_ERROR "$0" 0 "LAUNCH" "Content switch preparation failed"
		: >"$MUOS_RUN_DIR/content_switch_failed"
	fi
else
	ENSURE_REMOVED_SYNC "$SWITCH_GO"
	if [ "$SWITCH_ACTIVE" -eq 1 ] && [ "$LAUNCH_RC" -ne 0 ]; then
		: >"$MUOS_RUN_DIR/content_switch_failed"
	fi
fi

LOG_INFO "$0" 0 "LAUNCH" "Content launch script complete"
