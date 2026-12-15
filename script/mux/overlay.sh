#!/bin/sh

. /opt/muos/script/var/log.sh

if [ -e "$OVERLAY_NOP" ]; then
	LOG_INFO "$0" 0 "OVERLAY" "Enabling overlay - removing '$OVERLAY_NOP'"
	rm -f "$OVERLAY_NOP"
else
	LOG_INFO "$0" 0 "OVERLAY" "Disabling overlay - creating '$OVERLAY_NOP'"
	: >"$OVERLAY_NOP"
fi

exit 0
