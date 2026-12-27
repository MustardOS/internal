#!/bin/sh

. /opt/muos/script/var/log.sh

[ "$1" = load ] || exit 0

if ! pvrsrvctl --start --no-module >/dev/null 2>&1; then
	LOG_ERROR "$0" 0 "MODULE" "Could not start the graphics driver"
	exit 1
fi
