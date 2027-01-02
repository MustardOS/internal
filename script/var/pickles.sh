#!/bin/sh

BLANK_SAVE() {
	[ ! -s "$1" ] && return 0
	[ "$(tr -d '\000' <"$1" | head -c 1 | wc -c)" -eq 0 ] && return 0
	[ "$(tr -d '\377' <"$1" | head -c 1 | wc -c)" -eq 0 ]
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

MARK_IMPORT() {
	[ -f "$1/states.ini" ] || return 0
	grep -q '^\[import\]' "$1/states.ini" && return 0
	MARKED="$1/.states.$$"
	if { printf '[import]\nsource=%s\n\n' "$2" && cat "$1/states.ini"; } >"$MARKED"; then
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
