#!/bin/sh

. /opt/muos/script/var/config.sh

FORCE_COPY=0
[ "$1" = "FORCE_COPY" ] && FORCE_COPY=1

GCDB_STORE="$MUOS_SHARE_DIR/info/gamecontrollerdb"
GCDB_FULL="$MUOS_SHARE_DIR/conf/gamecontrollerdb.txt"
GCDB_FIXED="$MUOS_SHARE_DIR/conf/controllers.txt"
READ_VAR PORTMASTER_NAME "device" "board/controller_name"
[ -n "$PORTMASTER_NAME" ] || PORTMASTER_NAME="Deeplay-keys"

mkdir -p "$GCDB_STORE"

for SRC in "$DEVICE_CONTROL_DIR/gamecontrollerdb"/*.txt; do
	[ -f "$SRC" ] || continue

	DST="$GCDB_STORE/$(basename "$SRC")"
	STAMP="# Built from $(cat "$GCDB_FULL" "$GCDB_FIXED" "$SRC" 2>/dev/null | cksum)"

	if [ "$FORCE_COPY" -eq 1 ] || [ ! -f "$DST" ] || [ "$(tail -n 1 "$DST")" != "$STAMP" ] || ! grep -Fq ",$PORTMASTER_NAME," "$DST"; then
		TMP="$DST.tmp.$$"
		KEEP="$DST.keep.$$"

		: >"$KEEP"
		[ "$FORCE_COPY" -eq 0 ] && [ -f "$DST" ] && sed '/^#/,$d' "$DST" >"$KEEP"

		set -- part=1 "$SRC" part=2 "$KEEP"
		[ -f "$GCDB_FULL" ] && set -- "$@" part=3 "$GCDB_FULL"
		[ -f "$GCDB_FIXED" ] && set -- part=0 "$GCDB_FIXED" "$@"

		awk -F, -v OFS=, -v name="$PORTMASTER_NAME" -v stamp="$STAMP" '
			function add_name() {
				if ($2 == name) return
				$2 = name
				named[++count] = $0
			}
			part == 0 { if (NF > 1) fixed[$1] = $0; next }
			part == 1 { if (!/^#/ && NF > 1) board[$1] = 1; next }
			part == 2 && NF > 1 { user[$1] = 1; print; if ($1 in board) add_name(); next }
			part == 3 && /^#/ { if (!title++) print; next }
			part == 3 { if (/platform:Linux,/ && !($1 in user) && !($1 in board)) print ($1 in fixed) ? fixed[$1] : $0; next }
			part == 4 && /^#/ { print; next }
			part == 4 && NF > 1 && !($1 in user) { print; add_name() }
			END {
				for (i = 1; i <= count; i++) print named[i]
				print stamp
			}
		' "$@" part=4 "$SRC" >"$TMP" && mv -f "$TMP" "$DST"

		rm -f "$TMP" "$KEEP"
	fi
done

# Purge anything with the 'system' reserved name
rm -f "$GCDB_STORE/system.txt"
: >"$GCDB_STORE/system.txt"
