#!/bin/sh
# HELP: Restores the default PPSSPP settings and hotkeys. Any PPSSPP settings you have changed will be replaced.
# ICON: retroarch
# EXECUTION_MODE: progress
# CAN_CANCEL: 0
# PROTOCOL_VERSION: 1

. /opt/muos/script/var/base.sh
. /opt/muos/script/var/ui.sh

TASK_BEGIN "restore_ppsspp_configuration" "Restore PPSSPP Configuration"


TASK_STATUS "Restoring PPSSPP Configuration"

PPSSPP_SYS="$MUOS_SHARE_DIR/emulator/ppsspp/.config/ppsspp/PSP/SYSTEM"
rm -f "${PPSSPP_SYS}/controls.ini" "${PPSSPP_SYS}/ppsspp.ini" "${PPSSPP_SYS}/FailedGraphicsBackends.txt"

/opt/muos/script/control/ppsspp.sh

TASK_STATUS "Sync Filesystem"
sync

TASK_COMPLETE "PPSSPP configuration restored"

exit 0
