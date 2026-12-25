#!/bin/sh

. /opt/muos/script/var/config.sh

USAGE() {
	printf 'Usage: %s restart|shutdown|report\n' "$0" >&2
	exit 1
}

REPORT_STATE="$MUOS_RUN_DIR/landing/state/report.json"

SAVE_STATE() {
	printf '{"started":%s,"state":"%s","root":"%s","file":"%s"}\n' "$REPORT_STARTED" "$1" "$2" "$3" >"$REPORT_STATE.tmp" && mv -f "$REPORT_STATE.tmp" "$REPORT_STATE"
}

MAKE_REPORT() {
	LOCK_RUN web_report report || return "$LOCK_STATUS"

	REPORT_POINTER="$MUOS_RUN_DIR/diagnostics_file"
	rm -f "$REPORT_POINTER"
	REPORT_STARTED=$(date +%s)
	SAVE_STATE working
	"$MUOS_SHARE_DIR/task/System Diagnostics.sh" >/dev/null 2>&1

	REPORT_FILE=
	[ -r "$REPORT_POINTER" ] && IFS= read -r REPORT_FILE <"$REPORT_POINTER"
	REPORT_ROOT=${REPORT_FILE%/*}
	case "$REPORT_ROOT" in
		/mnt/mmc | /mnt/sdcard | /mnt/usb)
			SAVE_STATE ready "${REPORT_ROOT##*/}" "${REPORT_FILE##*/}"
			;;
		*)
			SAVE_STATE failed
			return 1
			;;
	esac
}

[ "$#" -eq 1 ] || USAGE

case "$1" in
	restart) exec /opt/muos/script/mux/quit.sh reboot osf 1 ;;
	shutdown) exec /opt/muos/script/mux/quit.sh poweroff osf 1 ;;
	report) MAKE_REPORT ;;
	*) USAGE ;;
esac
