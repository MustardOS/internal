#!/bin/sh

. /opt/muos/script/var/config.sh

CARD="${CARD:-0}"
AUDIO_SWAP="/opt/muos/config/settings/advanced/audio_swap"

CHANNEL_SWITCH() {
	SWAP_MATRIX=$(GET_VAR "device" "audio/swap_matrix")
	SWAP_CSET=$(GET_VAR "device" "audio/swap_cset")

	if [ -n "$SWAP_MATRIX" ]; then
		FV="off"
		SV="off"

		[ "$1" -eq 0 ] && FV="off" && SV="on"
		[ "$1" -eq 1 ] && FV="on" && SV="off"

		IFS='|' read -r SWAP_LL SWAP_LR SWAP_RL SWAP_RR <<EOF
$SWAP_MATRIX
EOF
		amixer -q -c "$CARD" set "$SWAP_LL" "$FV"
		amixer -q -c "$CARD" set "$SWAP_LR" "$SV"
		amixer -q -c "$CARD" set "$SWAP_RL" "$SV"
		amixer -q -c "$CARD" set "$SWAP_RR" "$FV"
	elif [ -n "$SWAP_CSET" ]; then
		# $2 = 0 (off), 1 (on)
		amixer -q -c "$CARD" cset name="$SWAP_CSET" "$2"
	fi
}

STATE="$(cat "$AUDIO_SWAP" 2>/dev/null)" || exit 0

case "$STATE" in
	0) CHANNEL_SWITCH 1 0 ;; # normal
	1) CHANNEL_SWITCH 0 1 ;; # swapped
esac

exit 0
