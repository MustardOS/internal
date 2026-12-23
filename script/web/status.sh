#!/bin/sh

# shellcheck disable=SC2016

. /opt/muos/script/var/runtime.sh

JQ_BIN=/usr/bin/jq
STATUS_CR=$(printf '\r')

LANDING_STATE="$MUOS_RUN_DIR/landing/state"
DASHBOARD_ACTIVE="$MUOS_RUN_DIR/landing/active"
STATUS_FILE="$LANDING_STATE/status.json"
ACTIVITY_FILE="$LANDING_STATE/activity.json"
TRACKER_FILE="$LANDING_STATE/tracker.json"
DAILY_FILE="$LANDING_STATE/daily.json"
LANGUAGE_FILE="$LANDING_STATE/lang.json"
LANGUAGE_CACHED=""
BATTERY_DIR="$MUOS_RUN_DIR/battery"
TRACK_DIR="$MUOS_STORE_DIR/info/track"

FAST_SLEEP=5
SLOW_EVERY=12
IDLE_RESET=30
IDLE_WAIT_MS=600000
ACTIVITY_TOP=5

READ_FILE() {
	RF_VALUE=
	[ -r "$1" ] || return 0

	IFS= read -r RF_VALUE <"$1" 2>/dev/null
	printf '%s' "${RF_VALUE%"$STATUS_CR"}"
}

READ_UINT() {
	RU_VALUE=$(READ_FILE "$1")
	case "$RU_VALUE" in
		'' | *[!0-9]*) return 0 ;;
		*) printf '%s' "$RU_VALUE" ;;
	esac
}

UPTIME_SECONDS() {
	IFS=' ' read -r US_VALUE _ </proc/uptime
	printf '%s' "${US_VALUE%%.*}"
}

IS_MOUNTED() {
	[ -n "$1" ] || return 1
	awk -v want="$1" '$2 == want { found = 1 } END { exit !found }' /proc/mounts 2>/dev/null
}

DISK_KIB() {
	df -k "$1" 2>/dev/null | tail -n 1 |
		awk '{ if (NF >= 5) printf "%s %s", $(NF-4), $(NF-3) }'
}

STORAGE_DOC() {
	SD_OUT=
	for SD_ENTRY in "rom:Primary (SD1)" "sdcard:Secondary (SD2)" "usb:External (USB)" "root:System"; do
		SD_TYPE=${SD_ENTRY%%:*}
		SD_LABEL=${SD_ENTRY#*:}

		READ_VAR SD_MOUNT "device" "storage/$SD_TYPE/mount"
		IS_MOUNTED "$SD_MOUNT" || continue

		SD_SIZE=$(DISK_KIB "$SD_MOUNT")
		SD_TOTAL=${SD_SIZE%% *}
		SD_USED=${SD_SIZE##* }

		case "$SD_TOTAL:$SD_USED" in
			*[!0-9:]* | :* | *:) continue ;;
		esac

		[ "$SD_TOTAL" -gt 0 ] || continue

		SD_ITEM=$("$JQ_BIN" -n -c \
			--arg name "$SD_LABEL" \
			--arg mount "$SD_MOUNT" \
			--argjson total "$SD_TOTAL" \
			--argjson used "$SD_USED" \
			'{"label": $name, "mount": $mount, "total": ($total * 1024), "used": ($used * 1024)}' 2>/dev/null) || continue

		SD_OUT="${SD_OUT:+$SD_OUT,}$SD_ITEM"
	done

	printf '[%s]' "$SD_OUT"
}

ACTIVITY_DOC() {
	[ -r "$TRACKER_FILE" ] || {
		printf 'null'
		return 0
	}

	AD_OUT=$("$JQ_BIN" -c --argjson top "$ACTIVITY_TOP" '
		{
			"titles": length,
			"launches": (map(.launches // 0) | add // 0),
			"total_time": (map(.total_time // 0) | add // 0),
			"top": (
				map({
					"name": (if (.name // "") == "" then (.path | split("/") | last) else .name end),
					"time": (.total_time // 0),
					"launches": (.launches // 0)
				})
				| sort_by(-.time)
				| .[0:$top]
			)
		}
	' "$TRACKER_FILE" 2>/dev/null) || AD_OUT=
	[ -n "$AD_OUT" ] || AD_OUT=null

	printf '%s' "$AD_OUT"
}

# The activity tracker is keyed by the full ROM path, and Pickles names each save
# directory after that same ROM without its extension, so the two join exactly on the
# stem. Written beside the status reading and refreshed on the slow tick, since play
# figures do not move while nothing is running.
ACTIVITY_INDEX() {
	[ -r "$TRACKER_FILE" ] || {
		printf '{}'
		return 0
	}

	AI_OUT=$("$JQ_BIN" -c '
		[.[] | {
			"key": (.path | split("/") | last | split(".") | if length > 1 then .[:-1] | join(".") else .[0] end),
			"value": {
				"name": (.name // ""),
				"time": (.total_time // 0),
				"launches": (.launches // 0),
				"average": (if (.launches // 0) > 0 then ((.total_time // 0) / .launches | floor) else 0 end),
				"session": (.last_session // 0),
				"core": (.last_core // ""),
				"device": (.last_device // "")
			}
		}]
		| from_entries
	' "$TRACKER_FILE" 2>/dev/null) || AI_OUT=
	[ -n "$AI_OUT" ] || AI_OUT='{}'

	printf '%s' "$AI_OUT"
}

WRITE_ACTIVITY() {
	WA_TMP=$(mktemp "$LANDING_STATE/.activity.XXXXXX") || return 1

	if ACTIVITY_INDEX >"$WA_TMP" 2>/dev/null; then
		chmod 0644 "$WA_TMP"
		mv -f "$WA_TMP" "$ACTIVITY_FILE" && return 0
	fi

	rm -f "$WA_TMP"
	return 1
}

WRITE_DAILY() {
	[ -s "$TRACK_DIR/daily.json" ] || {
		rm -f "$DAILY_FILE"
		return 0
	}

	WD_TMP=$(mktemp "$LANDING_STATE/.daily.XXXXXX") || return 1

	if cp "$TRACK_DIR/daily.json" "$WD_TMP" && chmod 0644 "$WD_TMP" && mv -f "$WD_TMP" "$DAILY_FILE"; then
		return 0
	fi

	rm -f "$WD_TMP"
	return 1
}

WRITE_TRACKER() {
	if [ -e "$TRACK_DIR/playtime_data.json" ] || [ ! -e "$TRACK_DIR/.runtime_backfill_v1" ] || [ ! -e "$TRACK_DIR/daily.json" ]; then
		"$MUOS_TRACK_BIN" migrate
	fi

	set -- "$TRACK_DIR"/[0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F].json
	[ -e "$1" ] || {
		rm -f "$TRACKER_FILE" "$DAILY_FILE"
		return 0
	}

	[ -s "$TRACKER_FILE" ] && [ -z "$(find "$TRACK_DIR" -prune -newer "$TRACKER_FILE" 2>/dev/null)" ] && return 0

	WT_TMP=$(mktemp "$LANDING_STATE/.tracker.XXXXXX") || return 1

	if cat "$@" 2>/dev/null | "$JQ_BIN" -c -n '
		[inputs | select(type == "object" and (.key // "") != "") | del(.active, .migrated)]
	' >"$WT_TMP" 2>/dev/null; then
		chmod 0644 "$WT_TMP"
		mv -f "$WT_TMP" "$TRACKER_FILE" && WRITE_DAILY && return 0
	fi

	rm -f "$WT_TMP"
	return 1
}

CONTENT_DOC() {
	[ -s "$OVL_GO" ] || {
		printf 'null'
		return 0
	}

	{
		IFS= read -r CD_NAME
		IFS= read -r CD_SYSTEM
		IFS= read -r CD_CORE
	} <"$OVL_GO" 2>/dev/null

	[ -n "${CD_NAME:-}" ] || {
		printf 'null'
		return 0
	}

	CD_OUT=$("$JQ_BIN" -n -c \
		--arg name "$CD_NAME" \
		--arg system "${CD_SYSTEM:-}" \
		--arg core "${CD_CORE:-}" \
		'{"name": $name, "system": $system, "core": $core}' 2>/dev/null) || CD_OUT=
	[ -n "$CD_OUT" ] || CD_OUT=null

	printf '%s' "$CD_OUT"
}

ELAPSED_SINCE() {
	ES_FILE="$MUOS_CONF_SYSTEM/foreground_process"
	[ -s "$OVL_GO" ] && ES_FILE="$OVL_GO"

	ES_MTIME=$(stat -c %Y "$ES_FILE" 2>/dev/null)
	case "$ES_MTIME" in
		'' | *[!0-9]*) return 0 ;;
	esac

	[ "$1" -ge "$ES_MTIME" ] && printf '%s' "$(($1 - ES_MTIME))"
}

DEVICE_ADDRESS() {
	READ_VAR DA_IFACE "device" "network/iface_active"
	[ -n "$DA_IFACE" ] || DA_IFACE=$(GET_VAR "device" "network/iface")
	[ -n "$DA_IFACE" ] || return 0

	ip -4 -o addr show dev "$DA_IFACE" 2>/dev/null |
		awk 'NR == 1 { sub(/\/.*/, "", $4); print $4 }'
}

# The frontend writes the proper board name once it knows the board
DEVICE_TITLE() {
	[ -s /run/muos/board_title ] && IFS= read -r DT_TITLE </run/muos/board_title && [ -n "$DT_TITLE" ] && {
		printf '%s' "$DT_TITLE"
		return 0
	}

	GET_VAR "device" "board/name"
}

# The frontend renames itself after the module it is showing
FRONTEND_MODULE() {
	[ "$1" = "muxfrontend" ] || return 0

	FM_PID=$(pgrep -f "^/opt/muos/frontend/module/muxfrontend" 2>/dev/null | head -n 1)
	[ -n "$FM_PID" ] && [ -r "/proc/$FM_PID/comm" ] || return 0

	IFS= read -r FM_NAME <"/proc/$FM_PID/comm"
	[ "$FM_NAME" = "muxfrontend" ] || printf '%s' "$FM_NAME"
}

WRITE_STATUS() {
	IFS=' ' read -r WS_UPTIME _ </proc/uptime 2>/dev/null || WS_UPTIME=0
	WS_UPTIME=${WS_UPTIME%%.*}
	case "$WS_UPTIME" in '' | *[!0-9]*) WS_UPTIME=0 ;; esac

	WS_NOW=$(date '+%s')
	READ_VAR WS_PROCESS "system" "foreground_process"
	case "$WS_NOW" in '' | *[!0-9]*) WS_NOW=0 ;; esac

	WS_BOOT=
	[ "$WS_NOW" -gt "$WS_UPTIME" ] && WS_BOOT=$(date -d "@$((WS_NOW - WS_UPTIME))" '+%a %d %b, %H:%M' 2>/dev/null)

	WS_ELAPSED=$(ELAPSED_SINCE "$WS_NOW")

	WS_CAPACITY=$(READ_UINT "$BATTERY_DIR/capacity")
	WS_VOLTAGE=$(READ_UINT "$BATTERY_DIR/voltage")
	WS_CHARGING=$(READ_UINT "$BATTERY_DIR/charging")

	READ_VAR WS_WIDTH "device" "screen/width"
	READ_VAR WS_HEIGHT "device" "screen/height"
	WS_SCREEN=
	[ -n "$WS_WIDTH" ] && [ -n "$WS_HEIGHT" ] && WS_SCREEN="${WS_WIDTH}x${WS_HEIGHT}"

	WS_TMP=$(mktemp "$LANDING_STATE/.status.XXXXXX") || return 1

	if "$JQ_BIN" -n \
		--arg clock "$(date '+%H:%M')" \
		--arg day "$(date '+%a %d %b')" \
		--arg zone "$(date '+%Z')" \
		--argjson epoch "$WS_NOW" \
		--argjson uptime "$WS_UPTIME" \
		--arg device "$(DEVICE_TITLE)" \
		--arg version "$(GET_VAR "system" "version")" \
		--arg build "$(GET_VAR "system" "build")" \
		--arg kernel "$(uname -sr 2>/dev/null)" \
		--arg screen "$WS_SCREEN" \
		--argjson capacity "${WS_CAPACITY:-null}" \
		--argjson voltage "${WS_VOLTAGE:-null}" \
		--argjson charging "${WS_CHARGING:-null}" \
		--arg boot "$WS_BOOT" \
		--arg address "$(DEVICE_ADDRESS)" \
		--arg process "$WS_PROCESS" \
		--arg module "$(FRONTEND_MODULE "$WS_PROCESS")" \
		--argjson elapsed "${WS_ELAPSED:-null}" \
		--argjson content "$(CONTENT_DOC)" \
		--argjson storage "$STORAGE_CACHE" \
		--argjson activity "$ACTIVITY_CACHE" \
		'{
			"clock": $clock,
			"day": $day,
			"zone": $zone,
			"epoch": $epoch,
			"uptime": $uptime,
			"boot": $boot,
			"address": $address,
			"device": {
				"name": $device,
				"version": $version,
				"build": $build,
				"kernel": $kernel,
				"screen": $screen
			},
			"battery": {"capacity": $capacity, "voltage": $voltage, "charging": $charging},
			"running": {"process": $process, "module": $module, "elapsed": $elapsed, "content": $content},
			"storage": $storage,
			"activity": $activity
		}' >"$WS_TMP" 2>/dev/null; then
		chmod 0644 "$WS_TMP"
		mv -f "$WS_TMP" "$STATUS_FILE" || {
			rm -f "$WS_TMP"
			return 1
		}
		return 0
	fi

	rm -f "$WS_TMP"
	return 1
}

WRITE_LANGUAGE() {
	READ_VAR WL_NAME "config" "settings/general/language"
	[ -n "$WL_NAME" ] || WL_NAME=English
	[ "$WL_NAME" = "$LANGUAGE_CACHED" ] && [ -e "$LANGUAGE_FILE" ] && return 0

	WL_SOURCE="$MUOS_SHARE_DIR/language/$WL_NAME.json"
	if [ -r "$WL_SOURCE" ]; then
		WL_TMP=$(mktemp "$LANDING_STATE/.lang.XXXXXX") || return 1
		if cp "$WL_SOURCE" "$WL_TMP" && chmod 0644 "$WL_TMP" && mv -f "$WL_TMP" "$LANGUAGE_FILE"; then
			LANGUAGE_CACHED=$WL_NAME
			return 0
		fi
		rm -f "$WL_TMP"
		return 1
	fi

	rm -f "$LANGUAGE_FILE"
	LANGUAGE_CACHED=$WL_NAME
}

REFRESH_SLOW() {
	STORAGE_CACHE=$(STORAGE_DOC)
	WRITE_LANGUAGE || LOG_WARN "$0" 0 "WEB" "Web Dashboard could not write the language strings"
	WRITE_TRACKER || LOG_WARN "$0" 0 "WEB" "Web Dashboard could not write the activity history"
	ACTIVITY_CACHE=$(ACTIVITY_DOC)
	WRITE_ACTIVITY || LOG_WARN "$0" 0 "WEB" "Web Dashboard could not write the activity index"
	DETAIL_REFRESH_STATIC
}

REFRESH_FAST() {
	WRITE_STATUS || return 1
	DETAIL_WRITE || LOG_WARN "$0" 0 "WEB" "Web Dashboard could not write the system information"
}

. /opt/muos/script/web/detail.sh

[ -x "$JQ_BIN" ] || {
	LOG_ERROR "$0" 0 "WEB" "Web Dashboard needs jq, which is unavailable"
	exit 1
}

mkdir -p "$LANDING_STATE" || exit 1

STORAGE_CACHE='[]'
ACTIVITY_CACHE=null

case "${1:-watch}" in
	once)
		REFRESH_SLOW
		REFRESH_FAST || exit 1
		;;
	watch)
		TICK=0
		while :; do
			if [ ! -e "$DASHBOARD_ACTIVE" ]; then
				IDLE_FROM=$(UPTIME_SECONDS)
				WAIT_FOR_PATH "$IDLE_WAIT_MS" "$DASHBOARD_ACTIVE" || {
					TICK=0
					continue
				}
				[ "$(($(UPTIME_SECONDS) - IDLE_FROM))" -lt "$IDLE_RESET" ] || TICK=0
			fi

			rm -f "$DASHBOARD_ACTIVE"

			[ "$((TICK % SLOW_EVERY))" -eq 0 ] && REFRESH_SLOW
			REFRESH_FAST
			TICK=$((TICK + 1))
			sleep "$FAST_SLEEP"
		done
		;;
	*)
		printf 'Usage: %s {once|watch}\n' "$0" >&2
		exit 1
		;;
esac

exit 0
