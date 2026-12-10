#!/bin/sh

. /opt/muos/script/var/service.sh
. /opt/muos/script/var/storage.sh

LOG_INFO "$0" 0 "FACTORY RESET" "Setting date time to default"
date 010100002026
RTC_CLOCK_DEV=$(RTC_CLOCK)
if command -v hwclock >/dev/null 2>&1 && [ -n "$RTC_CLOCK_DEV" ] && [ -e "$RTC_CLOCK_DEV" ]; then
	hwclock -f "$RTC_CLOCK_DEV" -w || LOG_WARN "$0" 0 "FACTORY RESET" "Unable to update the hardware clock"
fi

WARN_WAIT=0
while [ ! -e "$MUOS_RUN_DIR/muwarn_started" ] && [ "$WARN_WAIT" -lt 80 ]; do
	sleep 0.25
	WARN_WAIT=$((WARN_WAIT + 1))
done
[ -e "$MUOS_RUN_DIR/muwarn_started" ] || LOG_WARN "$0" 0 "FACTORY RESET" "The disclaimer did not start, carrying on"

WARN_WAIT=0
while ! pgrep "muwarn" >/dev/null 2>&1 && [ "$WARN_WAIT" -lt 8 ]; do
	sleep 0.25
	WARN_WAIT=$((WARN_WAIT + 1))
done

while pgrep "muwarn" >/dev/null 2>&1; do sleep 0.25; done

RUN_DEVICE_SCRIPT amp.sh
/opt/muos/script/device/speaker.sh
/opt/muos/script/init/S80pipewire.sh prime || LOG_WARN "$0" 0 "FACTORY RESET" "Audio output priming did not complete"

AUTO_INSTALL_FS=""
OEM_WIFI_STASH="$MUOS_RUN_DIR/oem_wifi.conf"

# Factory defaults go in before the OEM profile, so a profile can still choose its own
SET_VAR_DURABLE "config" "settings/advanced/rumble" "0"
SET_VAR_DURABLE "config" "settings/power/saver_type" "1"

APPLY_BOARD_DEFAULTS

IMPORT_OEM_PROFILE() {
	OEM_PROFILE_IMPORTED=0
	OEM_WIFI_IMPORTED=0
	OEM_MOUNT=$(mktemp -d /tmp/oem-profile.XXXXXX) || return 0

	for OEM_STORAGE in sdcard rom; do
		OEM_DEV=$(GET_VAR "device" "storage/$OEM_STORAGE/dev")
		OEM_SEP=$(GET_VAR "device" "storage/$OEM_STORAGE/sep")
		OEM_NUM=$(GET_VAR "device" "storage/$OEM_STORAGE/num")
		[ -n "$OEM_DEV" ] || continue

		if [ -n "$OEM_NUM" ]; then
			OEM_PARTS="/dev/$OEM_DEV$OEM_SEP$OEM_NUM"
		else
			OEM_PARTS="/dev/${OEM_DEV}p1 /dev/${OEM_DEV}1 /dev/$OEM_DEV"
		fi

		for OEM_PART in $OEM_PARTS; do
			[ -b "$OEM_PART" ] || continue
			OEM_MOUNTED=0
			for OEM_TYPE in exfat vfat ext4; do
				if MOUNT_FILESYSTEM "$OEM_TYPE" ro "$OEM_PART" "$OEM_MOUNT" 2>/dev/null; then
					OEM_MOUNTED=1
					break
				fi
			done
			[ "$OEM_MOUNTED" -eq 1 ] || continue

			WIFI_FILE=""
			OEM_FILE=""
			for OEM_DIR in "$OEM_MOUNT/MUOS/profile" "$OEM_MOUNT"; do
				[ -d "$OEM_DIR" ] || continue
				[ -n "$WIFI_FILE" ] || WIFI_FILE=$(find "$OEM_DIR" -maxdepth 1 -type f -iname wifi.conf | head -n 1)
				[ -n "$OEM_FILE" ] || OEM_FILE=$(find "$OEM_DIR" -maxdepth 1 -type f -iname profile.conf | head -n 1)
			done

			if [ "$OEM_WIFI_IMPORTED" -eq 0 ] && [ -n "$WIFI_FILE" ]; then
			LOG_INFO "$0" 0 "FACTORY RESET" "Importing OEM network settings"
			if /opt/muos/script/system/profile.sh import-wifi "$WIFI_FILE"; then
				(umask 077 && cp "$WIFI_FILE" "$OEM_WIFI_STASH") ||
					LOG_WARN "$0" 0 "FACTORY RESET" "OEM network settings could not be kept for the network profile"
				OEM_WIFI_IMPORTED=1
			else
				LOG_WARN "$0" 0 "FACTORY RESET" "OEM network settings could not be applied"
			fi
			fi

			if [ "$OEM_PROFILE_IMPORTED" -eq 0 ] && [ -n "$OEM_FILE" ]; then
				if AUTO_INSTALL_FS=$(/opt/muos/script/system/profile.sh oem-install "$OEM_FILE"); then
					LOG_INFO "$0" 0 "FACTORY RESET" "$(printf "OEM profile requests an automatic install on %s" "$AUTO_INSTALL_FS")"
				else
					AUTO_INSTALL_FS=""
				fi

				: >"$MUOS_RUN_DIR/oem_profile"
				LOG_INFO "$0" 0 "FACTORY RESET" "Importing OEM profile"
				if /opt/muos/script/system/profile.sh import-oem "$OEM_FILE"; then
					OEM_PROFILE_IMPORTED=1
				else
					LOG_WARN "$0" 0 "FACTORY RESET" "OEM profile could not be applied"
				fi
			fi

			umount "$OEM_MOUNT" 2>/dev/null
			[ "$OEM_PROFILE_IMPORTED" -eq 1 ] && [ "$OEM_WIFI_IMPORTED" -eq 1 ] && break 2
		done
	done

	rmdir "$OEM_MOUNT" 2>/dev/null
}

IMPORT_OEM_PROFILE

RUN_DEVICE_SCRIPT amp.sh &

if [ -n "$AUTO_INSTALL_FS" ]; then
	SET_VAR "device" "storage/rom/type" "$AUTO_INSTALL_FS"
	LOG_INFO "$0" 0 "FACTORY RESET" "$(printf "Skipping the installer, the storage will be formatted as %s" "$AUTO_INSTALL_FS")"
	printf "install" >"$ACT_GO"
else
	printf "installer" >"$ACT_GO"
fi
/opt/muos/script/mux/install.sh

printf 0 >"/tmp/msg_progress"
[ -f "/tmp/msg_finish" ] && rm -f "/tmp/msg_finish"

LOG_INFO "$0" 0 "FACTORY RESET" "Starting Hotkey Daemon"
HOTKEY start

LOG_INFO "$0" 0 "FACTORY RESET" "Setting ARMHF Requirements"
ARMHF="ld-linux-armhf.so.3"
if [ ! -e "/lib/${ARMHF}" ] && [ -e "/lib32/${ARMHF}" ]; then
	LOG_INFO "$0" 0 "BOOTING" "Configuring Dynamic Linker Run Time Bindings"
	ln -s "/lib32/${ARMHF}" "/lib/${ARMHF}"
fi

CREDITS_DIR="/tmp/mustardos"
CREDITS_COMPLETE="$CREDITS_DIR/mucredits.complete"
mkdir -p "$CREDITS_DIR"
rm -f "$CREDITS_COMPLETE"

/opt/muos/frontend/module/mucredits &
CREDITS_PID=$!
CREDITS_GRACE=0

LOG_INFO "$0" 0 "FACTORY RESET" "Initialising Factory Reset Script behind the supporter credits"
(
	if command -v ldconfig >/dev/null 2>&1; then
		ldconfig -v >"/opt/muos/ldconfig.log"
	fi
	exec /opt/muos/script/system/reset.sh
) &
RESET_PID=$!

while [ -r "/proc/$CREDITS_PID/stat" ]; do
	read -r _ _ CREDITS_STATE _ <"/proc/$CREDITS_PID/stat" 2>/dev/null || break
	[ "$CREDITS_STATE" = Z ] && break

	if [ -e "$CREDITS_COMPLETE" ]; then
		CREDITS_GRACE=$((CREDITS_GRACE + 1))
		[ "$CREDITS_GRACE" -eq 50 ] && kill -TERM "$CREDITS_PID" 2>/dev/null
		if [ "$CREDITS_GRACE" -ge 60 ]; then
			kill -KILL "$CREDITS_PID" 2>/dev/null
			break
		fi
	fi

	sleep 0.1
done

if [ ! -r "/proc/$CREDITS_PID/stat" ]; then
	wait "$CREDITS_PID" 2>/dev/null
else
	read -r _ _ CREDITS_STATE _ <"/proc/$CREDITS_PID/stat" 2>/dev/null
	[ "$CREDITS_STATE" = Z ] && wait "$CREDITS_PID" 2>/dev/null
fi

rm -f "$CREDITS_COMPLETE"

if kill -0 "$RESET_PID" 2>/dev/null; then
	LOG_INFO "$0" 0 "FACTORY RESET" "The credits finished first, showing install progress until it is done"
	/opt/muos/frontend/module/muxmessage 0 "$MUOS_SHARE_DIR/media/message.json" -d 5
fi

RESET_RC=0
wait "$RESET_PID" || RESET_RC=$?
touch "/tmp/msg_finish"
sleep 1
[ "$RESET_RC" -eq 0 ] || exit 1

# Devices set to fuse in device storage/exfat keep fuse-exfat, as their kernel has no exFAT driver.
if EXFAT_USES_FUSE; then
	rm -f /sbin/mount.exfat
	if EXFAT_FUSE_READY; then
		LOG_INFO "$0" 0 "FACTORY RESET" "FUSE exFAT support active"
	else
		LOG_ERROR "$0" 0 "FACTORY RESET" "FUSE exFAT support unavailable"
	fi
elif [ -e /sbin/mount.exfat ] || [ -L /sbin/mount.exfat ] || [ -e /sbin/mount.exfat-fuse ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Removing unsupported FUSE exFAT helper"
	rm -f /sbin/mount.exfat /sbin/mount.exfat-fuse
fi

if EXFAT_USES_FUSE; then
	:
elif EXFAT_NATIVE_BUILTIN; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Built-in exFAT support active"
elif EXFAT_NATIVE_READY; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Native exFAT module active"
else
	LOG_ERROR "$0" 0 "FACTORY RESET" "Native exFAT support unavailable; FUSE fallback is disabled"
fi


SET_VAR_DURABLE "config" "boot/factory_reset" "0"
