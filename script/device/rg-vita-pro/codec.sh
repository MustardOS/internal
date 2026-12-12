#!/bin/sh

. /opt/muos/script/var/log.sh

CODEC_CARD=rockchipes8388

case "$1" in
	recover)
		amixer -q -c "$CODEC_CARD" cset name='Speaker Switch' on >/dev/null 2>&1
		amixer -q -c "$CODEC_CARD" cset name='spk switch' on >/dev/null 2>&1
		case "$(amixer -c "$CODEC_CARD" cget name='PCM Volume' 2>/dev/null)" in
			*": values=0,0"*)
				LOG_WARN "$0" 0 "PIPEWIRE" "Saved audio state was silent, restoring the speaker level"
				amixer -q -c "$CODEC_CARD" cset name='PCM Volume' 100% >/dev/null 2>&1
				;;
		esac
		;;
	quiesce)
		amixer -q -c "$CODEC_CARD" cset name='Speaker Switch' off >/dev/null 2>&1
		amixer -q -c "$CODEC_CARD" cset name='spk switch' off >/dev/null 2>&1
		;;
esac
