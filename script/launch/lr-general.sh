#!/bin/sh

. /opt/muos/script/var/retro.sh
. /opt/muos/script/var/launch.sh

# Keep the fbdev scanout blitter enabled for stable panel cadence.  RetroArch
# and Pickles both perform their own rendering and do not require this bypass.
SETUP_SDL_ENVIRONMENT skip_blitter

SET_VAR "system" "foreground_process" "retroarch"

RA_ARGS=$(CONFIGURE_RETROARCH)
IS_SWAP=$(DETECT_CONTROL_SWAP)

# Check for Mali kbase kernel node and malisx2 ICD
if [ -e "/dev/mali0" ] && [ -f "/usr/share/vulkan/icd.d/malisx2/malisx2_icd.json" ]; then
    export VK_DRIVER_FILES="/usr/share/vulkan/icd.d/malisx2/malisx2_icd.json"
    export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/malisx2/malisx2_icd.json"
fi

case "$CORE" in
	*flycast* | *morpheuscast*) export SDL_NO_SIGNAL_HANDLERS=1 ;;
esac

case "$CORE" in
	*j2me*)
		export JAVA_HOME="$MUOS_SHARE_DIR/emulator/zulu"
		PATH=$JAVA_HOME/bin:$PATH
		export PATH
		;;
esac

set -- -v -f
[ -n "$RA_ARGS" ] && set -- "$@" "$RA_ARGS"
retroarch "$@" -L "$MUOS_SHARE_DIR/core/$CORE" "$FILE"
RC=$?

[ "$IS_SWAP" -eq 1 ] && DETECT_CONTROL_SWAP

exit "$RC"
