#!/bin/sh

. /opt/muos/script/var/display.sh
. /opt/muos/script/var/launch.sh

# The fbdev blitter synchronises scanout to the panel.  Disabling it exposes
# uneven application submission cadence as visible repeats/flicker.
SETUP_SDL_ENVIRONMENT skip_blitter

SET_VAR "system" "foreground_process" "muxretro"

# Check for Mali kbase kernel node and malisx2 ICD
if [ -e "/dev/mali0" ] && [ -f "/usr/share/vulkan/icd.d/malisx2/malisx2_icd.json" ]; then
    export VK_DRIVER_FILES="/usr/share/vulkan/icd.d/malisx2/malisx2_icd.json"
    export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/malisx2/malisx2_icd.json"
fi

READ_VAR VULKAN_ROTATION "device" "screen/vulkan_rotation"
if [ -n "$VULKAN_ROTATION" ] && [ "$SDL_DEVICE_MODE" != 1 ]; then
	export MUXRETRO_VULKAN_ROTATE="$VULKAN_ROTATION"
fi

# FreeJ2ME starts its Java side with a bare "java", so the runtime has to be on the path
case "$CORE" in
	*j2me*)
		export JAVA_HOME="$MUOS_SHARE_DIR/emulator/zulu"
		PATH=$JAVA_HOME/bin:$PATH
		export PATH

		# Pickles stops Java outright while paused, so FreeJ2ME must not pause the game itself on resume
		FREEJ2ME_NO_AUTOPAUSE=1
		export FREEJ2ME_NO_AUTOPAUSE

		# FreeJ2ME keeps a copy of its options per game and prefers it over the core options, so a
		# changed resolution would never apply. Game saves live in rms and are left alone.
		find "$MUOS_STORE_DIR/pickles/sram/freej2me/freej2me/config" -type f -name game.conf -exec rm -f {} + 2>/dev/null
		;;
esac

FRESH_ARG=""
[ -e "/tmp/ra_no_load" ] && FRESH_ARG="--fresh"

/opt/muos/frontend/module/muxretro "$MUOS_SHARE_DIR/core/$CORE" "$FILE" $FRESH_ARG
