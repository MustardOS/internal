#!/bin/sh

[ -n "${MUOS_CONFIG_LOADED-}" ] && return 0
MUOS_CONFIG_LOADED=1
[ -n "${MUOS_BASE_LOADED-}" ] || . "${MUOS_VAR_DIR:-/opt/muos/script/var}/base.sh"

CR=$(printf '\r')

VALID_VAR_PATH() {
	case "${1:-}" in
		"" | /* | */../* | ../* | */.. | .. | *//* | *[!A-Za-z0-9_./-]*) return 1 ;;
		*) return 0 ;;
	esac
}

SET_VAR() {
	case "$1" in
		GLOBAL | global | CONFIG | config) NS=global ;;
		DEVICE | device) NS=device ;;
		KIOSK | kiosk) NS=kiosk ;;
		SYSTEM | system) NS=system ;;
		*) return 1 ;;
	esac

	VALID_VAR_PATH "$2" || return 1

	[ -x "$MUOS_VAR_BIN" ] && {
		"$MUOS_VAR_BIN" set "$NS" "$2" "$3"
		return $?
	}

	SET_VAR_DIRECT "$1" "$2" "$3"
}

SET_VAR_DIRECT() {
	BASE=
	case "$1" in
		GLOBAL | global | CONFIG | config) BASE=$MUOS_CONF_GLOBAL ;;
		DEVICE | device) BASE=$MUOS_CONF_DEVICE ;;
		KIOSK | kiosk) BASE=$MUOS_CONF_KIOSK ;;
		SYSTEM | system) BASE=$MUOS_CONF_SYSTEM ;;
	esac

	[ -n "$BASE" ] || return 1
	VALID_VAR_PATH "$2" || return 1

	VAR_DIR=${2%/*}
	[ "$VAR_DIR" = "$2" ] && VAR_DIR=.
	[ -d "$BASE/$VAR_DIR" ] || return 1

	TMP="${BASE}/${2}.tmp.$$"
	if ! { printf "%s" "$3" >"$TMP" && mv -f "$TMP" "$BASE/$2"; }; then
		rm -f "$TMP"
		return 1
	fi
}

SET_VAR_DURABLE() {
	case "$1" in
		GLOBAL | global | CONFIG | config) NS=global ;;
		DEVICE | device) NS=device ;;
		KIOSK | kiosk) NS=kiosk ;;
		SYSTEM | system) NS=system ;;
		*) return 1 ;;
	esac

	VALID_VAR_PATH "$2" || return 1

	if [ -x "$MUOS_VAR_BIN" ] && "$MUOS_VAR_BIN" set --durable "$NS" "$2" "$3" 2>/dev/null; then
		return 0
	fi

	SET_VAR_DIRECT "$1" "$2" "$3" || return 1
	sync
}

GLYPH_FIRST_CONNECT() {
	[ "$(GET_VAR "config" "visual/${1}_first")" = 1 ] && return 0

	SET_VAR "config" "visual/$1" 1
	SET_VAR "config" "visual/${1}_first" 1
}

READ_VAR() {
	case "${1:-}" in
		"" | [0-9]* | *[!A-Za-z0-9_]*) return 1 ;;
	esac

	eval "$1="

	READ_VAR_BASE=
	case "$2" in
		GLOBAL | global | CONFIG | config) READ_VAR_BASE=$MUOS_CONF_GLOBAL ;;
		DEVICE | device) READ_VAR_BASE=$MUOS_CONF_DEVICE ;;
		KIOSK | kiosk) READ_VAR_BASE=$MUOS_CONF_KIOSK ;;
		SYSTEM | system) READ_VAR_BASE=$MUOS_CONF_SYSTEM ;;
	esac

	[ -n "$READ_VAR_BASE" ] || return 1
	VALID_VAR_PATH "$3" || return 1

	[ -r "$READ_VAR_BASE/$3" ] || return 0

	READ_VAR_VAL=
	IFS= read -r READ_VAR_VAL <"$READ_VAR_BASE/$3"

	READ_VAR_VAL=${READ_VAR_VAL%"$CR"}

	if [ "$READ_VAR_BASE" = "$MUOS_CONF_DEVICE" ]; then
		case "$3" in
			board/network | board/bluetooth | board/hdmi | board/portmaster) CAPABLE "${3#board/}" || READ_VAR_VAL=0 ;;
		esac
	fi

	eval "$1=\$READ_VAR_VAL"
}

GET_VAR() {
	READ_VAR GET_VAR_VAL "$1" "$2" || return 1
	printf "%s" "$GET_VAR_VAL"
}

BOARD_HAS() {
	[ "$(GET_VAR "device" "board/$1")" = "1" ] && CAPABLE "$1"
}

CAPABLE() {
	CAP_FILE="${MUOS_CAPABILITY:-/opt/muos/capability}/$1"
	[ -r "$CAP_FILE" ] || return 0
	CAP_VAL=
	IFS= read -r CAP_VAL <"$CAP_FILE"
	[ "${CAP_VAL%"$CR"}" != 0 ]
}

DEL_VAR() {
	BASE=
	case "$1" in
		GLOBAL | global | CONFIG | config) BASE=$MUOS_CONF_GLOBAL ;;
		DEVICE | device) BASE=$MUOS_CONF_DEVICE ;;
		KIOSK | kiosk) BASE=$MUOS_CONF_KIOSK ;;
		SYSTEM | system) BASE=$MUOS_CONF_SYSTEM ;;
	esac

	[ -n "$BASE" ] || return 1

	case "$2" in
		*/*)
			DIR=${2%/*}
			PATTERN=${2##*/}
			;;
		*)
			DIR=.
			PATTERN=$2
			;;
	esac

	VALID_VAR_PATH "$DIR" || return 1
	case "$PATTERN" in
		\**) ;;
		*) VALID_VAR_PATH "$PATTERN" || return 1 ;;
	esac
	FULL_DIR="$BASE/$DIR"

	[ -d "$FULL_DIR" ] || return 0

	case "$PATTERN" in
		\**)
			EXCL_SPEC="${PATTERN#\*}"
			EXCLUDES=

			if [ -n "$EXCL_SPEC" ]; then
				OLD_IFS="$IFS"
				IFS='|'
				for TOKEN in $EXCL_SPEC; do
					EXCLUDES="$EXCLUDES ${TOKEN#!}"
				done
				IFS="$OLD_IFS"
			fi

			for FILE in "$FULL_DIR"/*; do
				[ -f "$FILE" ] || continue
				FNAME=${FILE##*/}

				SKIP=0
				for EXCL in $EXCLUDES; do
					[ "$FNAME" = "$EXCL" ] && SKIP=1 && break
				done

				[ "$SKIP" -eq 0 ] && {
					rm -f "$FILE"
					if [ "$DIR" = "." ]; then
						DROP_VAR "$1" "$FNAME"
					else
						DROP_VAR "$1" "$DIR/$FNAME"
					fi
				}
			done
			;;
		*)
			rm -f "$FULL_DIR/$PATTERN"
			DROP_VAR "$1" "$2"
			;;
	esac
}

DROP_VAR() {
	[ -x "$MUOS_VAR_BIN" ] || return 0

	case "$1" in
		GLOBAL | global | CONFIG | config) NS=global ;;
		DEVICE | device) NS=device ;;
		KIOSK | kiosk) NS=kiosk ;;
		SYSTEM | system) NS=system ;;
		*) return 0 ;;
	esac

	"$MUOS_VAR_BIN" del "$NS" "$2" 2>/dev/null || return 0
}

BOARD_DEFAULT_KEYS="settings/power/sleep_mode"

BOARD_DEFAULT() {
	case "$1" in
		settings/power/sleep_mode)
			READ_VAR BD_SLEEP "device" "board/sleep_mode_default"
			printf '%s' "${BD_SLEEP:-0}"
			;;
	esac
}

APPLY_BOARD_DEFAULTS() {
	for BD_KEY in $BOARD_DEFAULT_KEYS; do
		SET_VAR_DURABLE "config" "$BD_KEY" "$(BOARD_DEFAULT "$BD_KEY")"
	done
}

SEED_BOARD_DEFAULTS() {
	for BD_KEY in $BOARD_DEFAULT_KEYS; do
		[ -n "$(GET_VAR "config" "$BD_KEY")" ] || SET_VAR "config" "$BD_KEY" "$(BOARD_DEFAULT "$BD_KEY")"
	done
}

if ! CAPABLE udev; then
	SDL_JOYSTICK_DISABLE_UDEV=1
	export SDL_JOYSTICK_DISABLE_UDEV
fi
