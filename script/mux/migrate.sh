#!/bin/sh

. /opt/muos/script/var/log.sh
. /opt/muos/script/var/service.sh
. /opt/muos/script/var/ui.sh
. /opt/muos/script/var/transfer.sh

LOCK_RUN storage-write "$@" || {
	[ "$LOCK_STATUS" -eq 75 ] && TASK_ERROR "storage_busy" "Storage is busy with another catalogue or migration operation."
	exit "$LOCK_STATUS"
}

LOG_INFO "$0" 0 "MIGRATE" "Storage migration started"

TASK_IS_NATIVE || FRONTEND stop

SLEEP_AND_GO() {
	TRANSFER_ABORT
	LOG_INFO "$0" 0 "MIGRATE" "Exiting with code $1"
	TASK_IS_NATIVE || {
		sleep 5
		FRONTEND start storage
	}
	exit "$1"
}

trap 'LOG_WARN "$0" 0 "MIGRATE" "Interrupted by signal"; TASK_ERROR "interrupted" "Interrupted - aborting."; SLEEP_AND_GO 130' INT TERM HUP

READ_VAR SD1_ROOT "device" "storage/rom/mount"
READ_VAR SD2_ROOT "device" "storage/sdcard/mount"

LOG_INFO "$0" 0 "MIGRATE" "Migrating to secondary storage: ${*}"

TRANSFER_RUN "MIGRATE" "storage_migrate.log" "$SD1_ROOT" "$SD2_ROOT" "$@" || SLEEP_AND_GO 1

TASK_STATUS "Sync Filesystem"
sync || {
	TASK_ERROR "sync_failed" "Copied data could not be synchronised."
	SLEEP_AND_GO 1
}

LOG_INFO "$0" 0 "MIGRATE" "Rebinding storage paths"
TASK_STATUS "Rebinding Storage Paths"

if ! /opt/muos/script/device/bind.sh down >/dev/null; then
	/opt/muos/script/device/bind.sh >/dev/null 2>&1
	TASK_ERROR "unbind_failed" "Existing storage paths could not be cleanly unbound."
	SLEEP_AND_GO 1
fi

if ! /opt/muos/script/device/bind.sh >/dev/null; then
	TASK_ERROR "bind_failed" "Migrated storage paths could not be rebound."
	SLEEP_AND_GO 1
fi

LOG_SUCCESS "$0" 0 "MIGRATE" "Migration of '$TRANSFER_LIST' completed"
TASK_COMPLETE "Migration completed"
SLEEP_AND_GO 0
