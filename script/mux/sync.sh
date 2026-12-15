#!/bin/sh

. /opt/muos/script/var/log.sh
. /opt/muos/script/var/service.sh
. /opt/muos/script/var/ui.sh
. /opt/muos/script/var/transfer.sh

LOG_INFO "$0" 0 "SYNC" "Storage sync started"

TASK_IS_NATIVE || FRONTEND stop

SLEEP_AND_GO() {
	TRANSFER_ABORT
	LOG_INFO "$0" 0 "SYNC" "Exiting with code $1"
	TASK_IS_NATIVE || {
		sleep 5
		FRONTEND start storage
	}
	exit "$1"
}

trap 'LOG_WARN "$0" 0 "SYNC" "Interrupted by signal"; TASK_ERROR "interrupted" "Interrupted - aborting."; SLEEP_AND_GO 130' INT TERM HUP

READ_VAR SD1_ROOT "device" "storage/rom/mount"
READ_VAR SD2_ROOT "device" "storage/sdcard/mount"

LOG_INFO "$0" 0 "SYNC" "Syncing from secondary storage: ${*}"

TRANSFER_RUN "SYNC" "storage_sync.log" "$SD2_ROOT" "$SD1_ROOT" "$@" || SLEEP_AND_GO 1

TASK_STATUS "Sync Filesystem"
sync

LOG_SUCCESS "$0" 0 "SYNC" "Sync of '$TRANSFER_LIST' completed"
TASK_COMPLETE "Sync completed"
SLEEP_AND_GO 0
