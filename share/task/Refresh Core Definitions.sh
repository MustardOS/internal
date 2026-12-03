#!/bin/sh
# HELP: Returns every system to the core definitions that came with this version of MustardOS, so newly added cores show up. Older copies kept on the storage card, including your own edits, are moved into info/manifest-backup instead of being deleted. Core assignments are rebuilt afterwards.
# ICON: junk
# EXECUTION_MODE: progress
# CAN_CANCEL: 0
# PROTOCOL_VERSION: 1

. /opt/muos/script/var/base.sh
. /opt/muos/script/var/ui.sh

TASK_BEGIN "refresh_core_definitions" "Refresh Core Definitions"

MANIFEST_DIR="$MUOS_STORE_DIR/info/manifest"
BACKUP_DIR="$MUOS_STORE_DIR/info/manifest-backup/$(date +%Y%m%d-%H%M%S)"

MOVED=0
for DEFS in core coresync; do
	[ -d "$MANIFEST_DIR/$DEFS" ] || continue
	[ -n "$(ls -A "$MANIFEST_DIR/$DEFS")" ] || continue

	TASK_STATUS "Moving stored $DEFS definitions to the backup"
	mkdir -p "$BACKUP_DIR"
	mv "$MANIFEST_DIR/$DEFS" "$BACKUP_DIR/" || {
		TASK_ERROR "move" "Could not move $MANIFEST_DIR/$DEFS"
		exit 1
	}
	mkdir -p "$MANIFEST_DIR/$DEFS"
	MOVED=$((MOVED + 1))
done

TASK_STATUS "Rebuilding core assignments"
/opt/muos/script/system/assign.sh -p -v

TASK_STATUS "Sync Filesystem"
sync

if [ "$MOVED" -gt 0 ]; then
	TASK_COMPLETE "Core definitions refreshed, older copies are in $BACKUP_DIR"
else
	TASK_COMPLETE "Core definitions were already current"
fi
sleep 5

exit 0
