#!/bin/sh

. /opt/muos/script/var/stage.sh
. /opt/muos/script/var/display.sh
. /opt/muos/script/var/launch.sh

PPSSPP_DIR="$MUOS_SHARE_DIR/emulator/ppsspp"

SETUP_STAGE_OVERLAY
SETUP_SDL_ENVIRONMENT

RESET_GRAPHICS_BACKEND() {
	sed -i '/^GraphicsBackend\|^FailedGraphicsBackends\|^DisabledGraphicsBackends/d' "$PPSSPP_DIR/.config/ppsspp/PSP/SYSTEM/ppsspp.ini"
	rm -f "$PPSSPP_DIR/.config/ppsspp/PSP/SYSTEM/FailedGraphicsBackends.txt"
}

READ_VAR KMS_ORIENTATION "device" "screen/kms_orientation"
if [ -n "$KMS_ORIENTATION" ]; then
	export SDL_KMSDRM_ORIENTATION="$KMS_ORIENTATION"
	READ_VAR PPSSPP_DISPLAY_ROTATION "device" "screen/kms_rotation"
	export PPSSPP_DISPLAY_ROTATION
fi

# Prevent blackscreen due to "an issue with the ordering of the RGBA 8888 or something like that" (acmeplus 2025)
READ_VAR DEVICE_SCREEN_SET_ALPHA "device" "screen/set_alpha"
[ "$DEVICE_SCREEN_SET_ALPHA" != "1" ] || setalpha 0

# PowerVR returns no core GLES functions through eglGetProcAddress, which hides GLES 3 from PPSSPP
READ_VAR DEVICE_GPU_EGL_PROC_PRELOAD "device" "gpu/egl_proc_preload"
[ "$DEVICE_GPU_EGL_PROC_PRELOAD" = 1 ] && export LD_PRELOAD="$PPSSPP_DIR/libs/libeglproc.so${LD_PRELOAD:+:$LD_PRELOAD}"

READ_VAR DEVICE_GPU_RESET_BACKEND "device" "gpu/reset_backend"
[ "$DEVICE_GPU_RESET_BACKEND" = 1 ] && RESET_GRAPHICS_BACKEND

case "$FILE" in
	*.psp)
		# Mechanism to launch PSP folder-style games
		GAME=$(basename "$FILE" | sed -e 's/\.[^.]*$//')
		GAMEDIR=$(dirname "$FILE")
		if [ -e "$PPSSPP_DIR/.config/ppsspp/PSP/GAME/$GAME/EBOOT.PBP" ]; then
			FILE="$PPSSPP_DIR/.config/ppsspp/PSP/GAME/$GAME/EBOOT.PBP"
		else
			GAMESUBDIR=$(find "$GAMEDIR" -maxdepth 2 -type d \( -iname "$GAME" -o -iname ".$GAME" \))
			if [ -n "$GAMESUBDIR" ]; then
				if [ -e "$GAMESUBDIR/EBOOT.PBP" ]; then
					FILE="$GAMESUBDIR/EBOOT.PBP"
				fi
			fi
		fi
		;;
esac

HOME="$PPSSPP_DIR"
export HOME

XDG_CONFIG_HOME="$HOME/.config"
export XDG_CONFIG_HOME

rm -rf "$PPSSPP_DIR/.config/ppsspp/PSP/SYSTEM/CACHE/"*
cd "$PPSSPP_DIR" || exit

SET_VAR "system" "foreground_process" "PPSSPP"

./PPSSPP --pause-menu-exit "$FILE"
