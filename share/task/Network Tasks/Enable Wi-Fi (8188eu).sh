#!/bin/sh
# HELP: Sets the device up to use a USB Wi-Fi adapter with the RTL8188EU chipset. Use this on devices without built-in Wi-Fi, then restart before connecting.
# ICON: ethernet
# EXECUTION_MODE: progress
# CAN_CANCEL: 0
# PROTOCOL_VERSION: 1

# USB Wi-Fi script created for muOS 2508.0 Goose +
# This script will set wlan0 to use the 8188eu driver
# Additionally it'll enable network and PortMaster, and generate SSH Keys if needed.

. /opt/muos/script/var/config.sh
. /opt/muos/script/var/ui.sh

TASK_BEGIN "enable_wi_fi_8188eu" "Enable Wi-Fi (8188eu)"


SET_VAR "device" "board/network" "1"
SET_VAR "device" "board/portmaster" "1"

ALT_MODULE=$(GET_VAR "device" "network/alt_module")
ALT_NAME=$(GET_VAR "device" "network/alt_name")

if [ -n "$ALT_MODULE" ] && [ -n "$ALT_NAME" ]; then
	SET_VAR "device" "network/module" "$ALT_MODULE"
	SET_VAR "device" "network/name" "$ALT_NAME"
fi

TASK_STATUS "Sync Filesystem"
sync

TASK_COMPLETE "Wi-Fi driver enabled"
TASK_STATUS "Please restart your device!"
sleep 3

exit 0
