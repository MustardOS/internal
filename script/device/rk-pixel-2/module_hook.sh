#!/bin/sh

. /opt/muos/script/var/log.sh

[ "$1" = load ] || exit 0

# Started here rather than S05device so it is not queued behind S02network
pgrep -f "$DEVICE_SCRIPT_DIR/rk-pixel-2/pwrkey.sh" >/dev/null 2>&1 ||
	RUN_DEVICE_SCRIPT pwrkey.sh &
