#!/bin/sh
# HELP: Records Wi-Fi events for 90 seconds while you retry the connection. Saves a report in MUOS/log on SD1.
# ICON: network
# EXECUTION_MODE: progress
# CAN_CANCEL: 0
# TURBO: 0
# PROTOCOL_VERSION: 1

umask 077
iface=wlan0

if [ "${1:-}" != "--capture" ]; then
	. /opt/muos/script/var/config.sh
	. /opt/muos/script/var/ui.sh

	TASK_BEGIN "wifi_capture" "Wi-Fi Capture"
	TASK_STATUS "Preparing the report on SD1"
	mount=$(GET_VAR device storage/rom/mount)
	if [ -z "$mount" ] || ! mountpoint -q "$mount"; then
		TASK_ERROR "storage" "SD1 is not mounted"
		exit 1
	fi

	dir="$mount/MUOS/log"
	report="$dir/wifi_capture_$(date +%Y%m%d_%H%M%S)_$$.txt"
	if ! (umask 022; mkdir -p "$dir" && set -C && printf 'Wi-Fi capture started at %s\n' "$(date)" >"$report"); then
		TASK_ERROR "report" "Could not create a report in $dir"
		exit 1
	fi

	TASK_DETAIL "$report"
	setsid sh "$0" --capture </dev/null >>"$report" 2>&1 3>&- &
	worker=$!
	for _ in 1 2 3 4 5; do
		if grep -qx 'Capture ready' "$report"; then
			TASK_COMPLETE "Recording for 90 seconds. Close this panel and retry Wi-Fi."
			exit 0
		fi
		kill -0 "$worker" 2>/dev/null || break
		sleep 1
	done
	TASK_ERROR "capture" "Recorder did not confirm startup. See $report"
	exit 1
fi

work=$(mktemp -d) || exit 1
iw_pid=
wpa_pid=
cleanup() {
	for pid in $iw_pid $wpa_pid; do
		kill "$pid" 2>/dev/null
		wait "$pid" 2>/dev/null
	done
	rm -f "$work/iw" "$work/wpa" "$work/input"
	rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

buffered() {
	if command -v stdbuf >/dev/null 2>&1; then
		exec stdbuf -oL "$@"
	fi
	exec "$@"
}

printf 'Kernel %s, interface %s\n' "$(uname -r)" "$iface"
if command -v iw >/dev/null 2>&1; then
	if command -v script >/dev/null 2>&1; then
		# A pseudo-terminal keeps short event bursts visible on builds without stdbuf.
		script -q -c 'exec iw event -t' /dev/null >"$work/iw" 2>&1 &
	else
		buffered iw event -t >"$work/iw" 2>&1 &
	fi
	iw_pid=$!
else
	echo 'iw unavailable'
fi
if command -v wpa_cli >/dev/null 2>&1 && mkfifo "$work/input"; then
	# Keep interactive mode listening across supplicant restarts.
	exec 4<>"$work/input"
	buffered wpa_cli -i "$iface" <&4 >"$work/wpa" 2>&1 &
	wpa_pid=$!
	printf 'level 1\n' >&4
else
	echo 'Supplicant event monitor unavailable'
fi
if [ -z "$iw_pid" ] && [ -z "$wpa_pid" ]; then
	echo 'No wireless event monitor available'
	exit 1
fi
echo 'Capture ready'
elapsed=0
while [ "$elapsed" -lt 90 ]; do
	sleep 5
	elapsed=$((elapsed + 5))
	state=$(timeout 2 wpa_cli -i "$iface" status 2>/dev/null | sed -n 's/^wpa_state=//p')
	printf '%ss  WPA state: %s\n' "$elapsed" "${state:-unavailable}"
done
if [ -n "$wpa_pid" ]; then
	printf 'quit\n' >&4
	exec 4>&-
fi
sleep 1

redact() {
	sed -E -e 's/([[:xdigit:]]{2}:){5}[[:xdigit:]]{2}/[MAC]/g' \
		-e 's/"[^"]*"/"[hidden]"/g' -e 's/(ssid|SSID)=[^ ]+/ssid=[hidden]/g'
}
echo 'Wireless events'
if [ -f "$work/iw" ]; then
	grep -F "$iface " "$work/iw" | grep -v 'scan finished' | redact
fi
echo 'Supplicant events'
if [ -f "$work/wpa" ]; then
	grep -Ei 'CTRL-EVENT-|handshake|failed to connect|connection (lost|established)' "$work/wpa" | redact
fi
# Emit fixed descriptions only. Driver and supplicant key diagnostics may include secrets.
security_events() {
	awk '{
		line = tolower($0)
		if (line ~ /fail|reject|invalid|unsupported|not supported|mismatch/) {
			if (line ~ /igtk|bigtk|management group key/) print "Management key failure"
			else if (line ~ /gtk|group key/) print "Group key failure"
			else if (line ~ /ptk|pairwise key/) print "Pairwise key failure"
			else if (line ~ /set.key|install.*key/) print "Key installation failure"
			else if (line ~ /pmf|mfp|802.11w/) print "Management frame protection failure"
			else if (line ~ /rsn ie|rsne|rsn information/) print "RSN information element failure"
			else if (line ~ /mic verification|invalid mic/) print "Message integrity check failure"
		} else if (line ~ /key negotiation completed/) print "WPA key negotiation completed"
	}'
}
echo 'Supplicant security diagnostics'
[ ! -f "$work/wpa" ] || security_events <"$work/wpa"
echo 'Driver security diagnostics'
dmesg | grep -Ei 'rtw|8821|wlan0|cfg80211' | security_events

if [ -f "$work/iw" ] && command -v wpa_cli >/dev/null 2>&1; then
	echo 'Advertised security of access points associated during capture'
	awk '/connected to / {print $NF}' "$work/iw" | tr -d '\r' | sort -u |
		while read -r bssid; do
			timeout 2 wpa_cli -i "$iface" bss "$bssid" 2>/dev/null |
				grep -E '^(flags|freq)='
		done
fi
echo 'Recent wireless kernel messages at end of capture'
dmesg | grep -Ei '8821|rtw|wlan0|deauth|disassoc|eapol|sdio' |
	grep -Eiv 'psk|pass(word|phrase)?|ssid|key[ :=]' | tail -80 | redact
echo 'Capture complete'
