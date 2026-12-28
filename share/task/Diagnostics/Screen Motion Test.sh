#!/bin/sh
# HELP: Screen Motion Test - Scrolls colours across the screen and counts late frames so you can spot stutter and tearing
# ICON: diagnostic
# EXECUTION_MODE: fullscreen
# CAN_CANCEL: 0
# TURBO: 0
# PROTOCOL_VERSION: 1

. /opt/muos/script/var/diag.sh
. /opt/muos/script/var/display.sh

RESULT=$MUOS_RUN_DIR/motion.txt
printf 'No frames were counted.\n' >"$RESULT"

SETUP_SDL_ENVIRONMENT skip_blitter
FOREGROUND=$(GET_VAR "system" "foreground_process")
SET_VAR "system" "foreground_process" "muxretro"
/opt/muos/frontend/module/muxretro /opt/muos/frontend/tool/motion_libretro.so "$RESULT"
SET_VAR "system" "foreground_process" "$FOREGROUND"

DIAG_BEGIN "screen_motion_test" "Screen Motion Test"
DIAG_SECTION "Frames"
DIAG_APPEND <"$RESULT"
rm -f "$RESULT"

COUNTED=$(sed -n 's/^ *Frames counted: //p' "$DIAG_REPORT")
LATE=$(sed -n 's/^ *Late frames: //p' "$DIAG_REPORT")
[ $((${LATE:-0} * 100)) -gt "${COUNTED:-0}" ] && DIAG_FINDING "DISPLAY" "$LATE of $COUNTED frames came late."
DIAG_FINISH
