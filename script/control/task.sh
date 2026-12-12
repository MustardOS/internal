#!/bin/sh

. /opt/muos/script/var/config.sh

MUOS_TASK_DIR="$MUOS_SHARE_DIR/task"

HIDE_TASKS=$(GET_VAR "device" "mux/hide_task")
IFS='|'
for HIDE_TASK in $HIDE_TASKS; do
	[ -n "$HIDE_TASK" ] && rm -f "$MUOS_TASK_DIR/$HIDE_TASK"
done
unset IFS
