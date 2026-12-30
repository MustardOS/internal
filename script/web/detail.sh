#!/bin/sh

# shellcheck disable=SC2016

DETAIL_FILE="$LANDING_STATE/detail.json"
DETAIL_USAGE_DIR="$MUOS_RUN_DIR/battery_usage"

DETAIL_SERIAL=
DETAIL_STATIC=null

DETAIL_NUMBER() {
	case "$1" in
		'' | - | *[!0-9-]* | ?*-*) printf 'null' ;;
		*) printf '%s' "$1" ;;
	esac
}

DETAIL_FIRST() {
	for DF_PATH in "$@"; do
		DF_VALUE=$(READ_UINT "$DF_PATH")
		[ -n "$DF_VALUE" ] && [ "$DF_VALUE" -gt 0 ] && {
			printf '%s' "$DF_VALUE"
			return 0
		}
	done
}

DETAIL_FIRST_OF() {
	set -f
	set -- $1
	set +f
	DETAIL_FIRST "$@"
}

DETAIL_CPU_EXTREME() {
	DCE_LEAF=$1
	DCE_MODE=$2

	for DCE_PATH in /sys/devices/system/cpu/cpufreq/policy*/"$DCE_LEAF"; do
		DCE_VALUE=$(READ_UINT "$DCE_PATH")
		[ -n "$DCE_VALUE" ] && [ "$DCE_VALUE" -gt 0 ] && printf '%s\n' "$DCE_VALUE"
	done | awk -v mode="$DCE_MODE" '
		NR == 1 { selected = $1 + 0 }
		mode == "min" && $1 + 0 < selected { selected = $1 + 0 }
		mode == "max" && $1 + 0 > selected { selected = $1 + 0 }
		END { if (selected > 0) printf "%d", selected }
	'
}

DETAIL_GLOB() {
	for DG_PATH in $1; do
		[ -e "$DG_PATH" ] && {
			printf '%s' "$DG_PATH"
			return 0
		}
	done
}

DETAIL_RANGE() {
	tr -s ' \t' '\n' <"$1" 2>/dev/null |
		awk '$1 + 0 > 0 { if (!low || $1 + 0 < low) low = $1 + 0; if ($1 + 0 > high) high = $1 + 0 } END { if (low) printf "%d %d", low, high }'
}

DETAIL_GPU_MODEL() {
	READ_VAR DGM_MODEL "device" "gpu/model"
	[ -z "$DGM_MODEL" ] || {
		printf '%s' "$DGM_MODEL"
		return
	}

	DGM_INFO=$(DETAIL_GLOB "/sys/devices/platform/gpu/gpuinfo /sys/devices/platform/*gpu*/gpuinfo")
	if [ -n "$DGM_INFO" ]; then
		DGM_VALUE=$(READ_FILE "$DGM_INFO")
		[ -n "$DGM_VALUE" ] && {
			printf '%s' "${DGM_VALUE%% *}"
			return 0
		}
	fi

	DGM_COMPAT=$(DETAIL_GLOB "/sys/devices/platform/gpu/of_node/compatible /sys/devices/platform/*gpu*/of_node/compatible")
	[ -n "$DGM_COMPAT" ] || return 0

	case "$(tr '\000' ' ' <"$DGM_COMPAT" 2>/dev/null)" in
		*img*) printf 'PowerVR Rogue' ;;
		*mali*) printf 'Mali' ;;
	esac
}

DETAIL_CONNECTED() {
	DC_STATE=$(NET_STATE_FILE)
	[ -n "$DC_STATE" ] && [ "$(READ_FILE "$DC_STATE")" = "up" ] && [ -n "$(DEVICE_ADDRESS)" ]
}

DETAIL_LINK_VALUE() {
	iw dev "$1" link 2>/dev/null | awk -v want="$2" '{ sub(/^[ \t]+/, "") } index($0, want) == 1 { sub(want "[ \t]*", ""); print; exit }'
}

DETAIL_NETWORK_DOC() {
	READ_VAR DEVICE_BOARD_NETWORK "device" "board/network"
	[ "$DEVICE_BOARD_NETWORK" = "1" ] || {
		printf 'null'
		return 0
	}

	DN_IFACE=$(NET_IFACE_NAME)
	DN_MAC=$(READ_FILE "/sys/class/net/$DN_IFACE/address")
	[ -n "$DN_MAC" ] || DN_MAC=$(READ_FILE "/opt/muos/config/network/mac")

	DN_CONNECTED=false
	DN_SSID=
	DN_SIGNAL=
	DN_FREQ=
	DN_GATEWAY=
	DN_DNS=

	if DETAIL_CONNECTED; then
		DN_CONNECTED=true
		DN_SSID=$(DETAIL_LINK_VALUE "$DN_IFACE" "SSID:")
		[ -n "$DN_SSID" ] || DN_SSID=$(wpa_cli -i "$DN_IFACE" status 2>/dev/null | sed -n 's/^ssid=//p')
		DN_SIGNAL=$(DETAIL_LINK_VALUE "$DN_IFACE" "signal:")
		DN_SIGNAL=${DN_SIGNAL%% *}
		DN_FREQ=$(DETAIL_LINK_VALUE "$DN_IFACE" "freq:")
		DN_FREQ=${DN_FREQ%%[!0-9]*}
		[ -n "$DN_FREQ" ] || DN_FREQ=$(wpa_cli -i "$DN_IFACE" status 2>/dev/null | sed -n 's/^freq=//p')
		DN_GATEWAY=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 2; i < NF; i++) if ($i == "via") { print $(i + 1); exit } }')
		DN_DNS=$(awk '$1 == "nameserver" { printf "%s%s", sep, $2; sep = " " }' /etc/resolv.conf 2>/dev/null)
	fi

	"$JQ_BIN" -n -c \
		--arg hostname "$(READ_FILE /etc/hostname)" \
		--arg mac "$DN_MAC" \
		--argjson connected "$DN_CONNECTED" \
		--arg ip "$(DEVICE_ADDRESS)" \
		--arg ssid "$DN_SSID" \
		--argjson signal "$(DETAIL_NUMBER "$DN_SIGNAL")" \
		--argjson frequency "$(DETAIL_NUMBER "$DN_FREQ")" \
		--arg gateway "$DN_GATEWAY" \
		--arg dns "$DN_DNS" \
		'{"hostname": $hostname, "mac": $mac, "connected": $connected, "ip": $ip, "ssid": $ssid,
		  "signal": $signal, "frequency": $frequency, "gateway": $gateway, "dns": $dns}' 2>/dev/null || printf 'null'
}

DETAIL_ARM_CORE() {
	case "$(awk -F': *' '/^CPU implementer/ { maker = $2 } /^CPU part/ { part = $2 } END { print maker ":" part }' /proc/cpuinfo 2>/dev/null)" in
		0x41:0xc05) printf 'Cortex-A5' ;;
		0x41:0xc07) printf 'Cortex-A7' ;;
		0x41:0xc08) printf 'Cortex-A8' ;;
		0x41:0xc09) printf 'Cortex-A9' ;;
		0x41:0xc0d) printf 'Cortex-A12' ;;
		0x41:0xc0e) printf 'Cortex-A17' ;;
		0x41:0xc0f) printf 'Cortex-A15' ;;
		0x41:0xd01) printf 'Cortex-A32' ;;
		0x41:0xd03) printf 'Cortex-A53' ;;
		0x41:0xd04) printf 'Cortex-A35' ;;
		0x41:0xd05) printf 'Cortex-A55' ;;
		0x41:0xd07) printf 'Cortex-A57' ;;
		0x41:0xd08) printf 'Cortex-A72' ;;
		0x41:0xd09) printf 'Cortex-A73' ;;
		0x41:0xd0a) printf 'Cortex-A75' ;;
		0x41:0xd0b) printf 'Cortex-A76' ;;
	esac
}

DETAIL_REFRESH_STATIC() {

	[ -n "$DETAIL_SERIAL" ] || DETAIL_SERIAL=$(/opt/muos/script/system/serial.sh 2>/dev/null)

	DR_CPU=$(awk -F': *' '/^model name/ && !model { model = $2 } /^cpu model/ && !model { model = $2; sub(/ V[0-9].*/, "", model) } /^processor/ { cores++ } END { printf "%s|%d", model, cores }' /proc/cpuinfo 2>/dev/null)
	DR_MODEL=${DR_CPU%|*}
	DR_CORES=${DR_CPU##*|}
	[ -n "$DR_MODEL" ] || DR_MODEL=$(lscpu 2>/dev/null | sed -n 's/^Model name:[ \t]*//p')
	[ "$DR_MODEL" != - ] || DR_MODEL=
	[ -n "$DR_MODEL" ] || DR_MODEL=$(DETAIL_ARM_CORE)

	DR_CPU_MIN=$(DETAIL_CPU_EXTREME cpuinfo_min_freq min)
	[ -n "$DR_CPU_MIN" ] || DR_CPU_MIN=$(DETAIL_FIRST /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq)
	DR_CPU_MAX=$(DETAIL_CPU_EXTREME scaling_max_freq max)
	[ -n "$DR_CPU_MAX" ] || DR_CPU_MAX=$(DETAIL_CPU_EXTREME cpuinfo_max_freq max)
	[ -n "$DR_CPU_MAX" ] || DR_CPU_MAX=$(DETAIL_FIRST /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq \
		/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq)

	DR_GPU_RANGE=
	DR_GPU_LIST=$(DETAIL_GLOB "/sys/class/devfreq/*gpu*/available_frequencies")
	[ -n "$DR_GPU_LIST" ] && DR_GPU_RANGE=$(DETAIL_RANGE "$DR_GPU_LIST")

	READ_VAR DR_WIDTH "device" "screen/width"
	READ_VAR DR_HEIGHT "device" "screen/height"
	DR_ZONE=$(readlink /etc/localtime 2>/dev/null)
	DR_ZONE=${DR_ZONE#*zoneinfo/}

	DETAIL_STATIC=$("$JQ_BIN" -n -c \
		--arg version "$(GET_VAR "system" "version")" \
		--arg build "$(GET_VAR "system" "build")" \
		--arg device "$(GET_VAR "device" "board/name")" \
		--arg serial "$DETAIL_SERIAL" \
		--arg kernel "$(uname -sr 2>/dev/null)" \
		--arg arch "$(uname -m 2>/dev/null)" \
		--arg display "${DR_WIDTH:+${DR_WIDTH}x$DR_HEIGHT}" \
		--arg cpu "$DR_MODEL" \
		--argjson cores "$(DETAIL_NUMBER "$DR_CORES")" \
		--argjson cpu_min "$(DETAIL_NUMBER "$DR_CPU_MIN")" \
		--argjson cpu_max "$(DETAIL_NUMBER "$DR_CPU_MAX")" \
		--arg gpu "$(DETAIL_GPU_MODEL)" \
		--argjson gpu_min "$(DETAIL_NUMBER "${DR_GPU_RANGE%% *}")" \
		--argjson gpu_max "$(DETAIL_NUMBER "${DR_GPU_RANGE##* }")" \
		--argjson design "$(DETAIL_NUMBER "$(GET_VAR "device" "battery/size")")" \
		--argjson network "$(DETAIL_NETWORK_DOC)" \
		--arg theme "$(GET_VAR "config" "theme/active")" \
		--arg language "$(GET_VAR "config" "settings/general/language")" \
		--arg zone "$DR_ZONE" \
		'{
			"system": {"version": $version, "build": $build, "device": $device, "serial": $serial,
			           "kernel": $kernel, "arch": $arch, "display": $display},
			"processor": {"cpu": $cpu, "cores": $cores, "cpu_min": $cpu_min, "cpu_max": $cpu_max,
			              "gpu": $gpu, "gpu_min": $gpu_min, "gpu_max": $gpu_max},
			"battery": {"design": $design},
			"network": $network,
			"frontend": {"theme": $theme, "language": $language, "zone": $zone}
		}' 2>/dev/null) || DETAIL_STATIC=null
	[ -n "$DETAIL_STATIC" ] || DETAIL_STATIC=null
}

DETAIL_WRITE() {
	[ "$DETAIL_STATIC" != null ] || return 0

	read -r DW_LOAD1 DW_LOAD5 DW_LOAD15 DW_TASKS _ </proc/loadavg 2>/dev/null
	DW_TASKS=${DW_TASKS#*/}

	read -r DW_MEM_TOTAL DW_MEM_AVAILABLE DW_SWAP_TOTAL DW_SWAP_FREE <<-EOF
		$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } /^(MemFree|Buffers|Cached):/ { s += $2 }
			/^SwapTotal:/ { st = $2 } /^SwapFree:/ { sf = $2 }
			END { printf "%d %d %d %d", t, a ? a : s, st, sf }' /proc/meminfo 2>/dev/null)
	EOF

	READ_VAR DW_GOVERNOR_FILE "device" "cpu/governor"
	[ -n "$DW_GOVERNOR_FILE" ] || DW_GOVERNOR_FILE=/sys/devices/system/cpu/cpufreq/policy0/scaling_governor

	DW_CPU_SPEED=$(DETAIL_CPU_EXTREME scaling_cur_freq max)
	[ -n "$DW_CPU_SPEED" ] || DW_CPU_SPEED=$(DETAIL_CPU_EXTREME cpuinfo_cur_freq max)
	[ -n "$DW_CPU_SPEED" ] || DW_CPU_SPEED=$(DETAIL_FIRST /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_cur_freq)

	DW_GPU_SPEED=
	DW_GPU_GOVERNOR=
	DW_GPU_DIR=$(DETAIL_GLOB "/sys/class/devfreq/*gpu*")
	if [ -n "$DW_GPU_DIR" ]; then
		DW_GPU_SPEED=$(READ_UINT "$DW_GPU_DIR/cur_freq")
		DW_GPU_GOVERNOR=$(READ_FILE "$DW_GPU_DIR/governor")
	fi
	[ -n "$DW_GPU_SPEED" ] || DW_GPU_SPEED=$(READ_UINT /sys/kernel/debug/clk/pll_gpu/clk_rate)

	READ_VAR DW_BATTERY_PATH "device" "battery/capacity"
	READ_VAR DW_THERMAL_PATHS "device" "cpu/path_thermal"
	DW_IFACE=$(NET_IFACE_NAME)

	DW_TMP=$(mktemp "$LANDING_STATE/.detail.XXXXXX") || return 1

	if "$JQ_BIN" -n \
		--argjson static "$DETAIL_STATIC" \
		--argjson epoch "$WS_NOW" \
		--argjson uptime "$WS_UPTIME" \
		--arg load1 "${DW_LOAD1:-}" --arg load5 "${DW_LOAD5:-}" --arg load15 "${DW_LOAD15:-}" \
		--argjson tasks "$(DETAIL_NUMBER "$DW_TASKS")" \
		--argjson mem_total "$(DETAIL_NUMBER "$DW_MEM_TOTAL")" \
		--argjson mem_available "$(DETAIL_NUMBER "$DW_MEM_AVAILABLE")" \
		--argjson swap_total "$(DETAIL_NUMBER "$DW_SWAP_TOTAL")" \
		--argjson swap_free "$(DETAIL_NUMBER "$DW_SWAP_FREE")" \
		--argjson temperature "$(DETAIL_NUMBER "$(DETAIL_FIRST_OF "$DW_THERMAL_PATHS")")" \
		--argjson cpu_speed "$(DETAIL_NUMBER "$DW_CPU_SPEED")" \
		--arg governor "$(READ_FILE "$DW_GOVERNOR_FILE")" \
		--argjson gpu_speed "$(DETAIL_NUMBER "$DW_GPU_SPEED")" \
		--arg gpu_governor "$DW_GPU_GOVERNOR" \
		--argjson capacity "$(DETAIL_NUMBER "$(READ_UINT "$BATTERY_DIR/capacity")")" \
		--argjson voltage "$(DETAIL_NUMBER "$(READ_UINT "$BATTERY_DIR/voltage")")" \
		--argjson charging "$(DETAIL_NUMBER "$(READ_UINT "$BATTERY_DIR/charging")")" \
		--arg status "$(READ_FILE "${DW_BATTERY_PATH%/*}/status")" \
		--arg health "$(READ_FILE "$(GET_VAR "device" "battery/health")")" \
		--argjson last_charged "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/last_charged")")" \
		--argjson time_on_battery "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/time_on_battery")")" \
		--argjson unplug "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/unplug_capacity")")" \
		--argjson shutdown "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/last_shutdown_capacity")")" \
		--argjson boot "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/last_boot_capacity")")" \
		--argjson off_duration "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/last_off_duration")")" \
		--argjson off_delta "$(DETAIL_NUMBER "$(READ_FILE "$DETAIL_USAGE_DIR/last_off_capacity_delta")")" \
		--argjson rx "$(DETAIL_NUMBER "$(READ_UINT "/sys/class/net/$DW_IFACE/statistics/rx_bytes")")" \
		--argjson tx "$(DETAIL_NUMBER "$(READ_UINT "/sys/class/net/$DW_IFACE/statistics/tx_bytes")")" \
		--argjson storage "$STORAGE_CACHE" \
		'$static * {
			"epoch": $epoch,
			"runtime": {"uptime": $uptime, "load": [$load1, $load5, $load15], "tasks": $tasks,
			            "memory": {"total": $mem_total, "available": $mem_available},
			            "swap": {"total": $swap_total, "free": $swap_free}, "temperature": $temperature},
			"processor": {"speed": $cpu_speed, "governor": $governor, "gpu_speed": $gpu_speed,
			              "gpu_governor": $gpu_governor},
			"battery": {"capacity": $capacity, "voltage": $voltage, "charging": $charging, "status": $status,
			            "health": $health},
			"power": {"last_charged": $last_charged, "time_on_battery": $time_on_battery, "unplug": $unplug,
			          "shutdown": $shutdown, "boot": $boot, "off_duration": $off_duration, "off_delta": $off_delta},
			"traffic": {"rx": $rx, "tx": $tx},
			"storage": $storage
		}' >"$DW_TMP" 2>/dev/null; then
		chmod 0644 "$DW_TMP"
		mv -f "$DW_TMP" "$DETAIL_FILE" && return 0
	fi

	rm -f "$DW_TMP"
	return 1
}
