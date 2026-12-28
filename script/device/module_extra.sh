#!/bin/sh

MODULES=$(cat /opt/muos/device/config/board/module_extra)
[ -n "$MODULES" ] || exit 0

if [ "$(uname -v)" != "$(cat /opt/muos/device/config/board/module_build)" ]; then
	. /opt/muos/script/var/log.sh
	LOG_WARN "$0" 0 "MODULE" "$MODULES skipped: kernel build does not match"
	exit 1
fi

for MODULE in $MODULES; do
	NAME=${MODULE%%:*}
	[ -d "/sys/module/$NAME" ] || [ -e "/dev/$NAME" ] || insmod "/opt/muos/device/module/${MODULE#*:}"
done
