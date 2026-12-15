#!/bin/sh

. /opt/muos/script/var/log.sh

[ "${1:-load}" = load ] || exit 0
READ_VAR CONFIG_DANGER_EMMC "config" "danger/emmc"
[ "$CONFIG_DANGER_EMMC" = 1 ] || exit 0

READ_VAR EMMC_MODULE "device" "storage/emmc_module"
READ_VAR EMMC_DEV "device" "storage/emmc_dev"

if [ -n "$EMMC_MODULE" ]; then
	if [ ! -f "$EMMC_MODULE" ]; then
		LOG_ERROR "$0" 0 "MODULE" "Internal storage module is missing: $EMMC_MODULE"
		exit 1
	fi

	EMMC_NAME=$(basename "$EMMC_MODULE" .ko)
	grep -q "^$EMMC_NAME " /proc/modules && exit 0
	insmod "$EMMC_MODULE" || {
		LOG_ERROR "$0" 0 "MODULE" "Could not expose internal storage"
		exit 1
	}
elif [ -n "$EMMC_DEV" ]; then
	[ -b "$EMMC_DEV" ] || {
		LOG_ERROR "$0" 0 "STORAGE" "Internal eMMC was not found at $EMMC_DEV"
		exit 1
	}
	LOG_INFO "$0" 0 "STORAGE" "Internal storage available at $EMMC_DEV"
fi
