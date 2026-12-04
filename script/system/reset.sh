#!/bin/sh

. /opt/muos/script/var/storage.sh

ROM_DEV="$(GET_VAR "device" "storage/rom/dev")"
ROM_SEP="$(GET_VAR "device" "storage/rom/sep")"
ROM_NUM="$(GET_VAR "device" "storage/rom/num")"
ROM_TYPE="$(GET_VAR "device" "storage/rom/type")"
ROM_MOUNT="$(GET_VAR "device" "storage/rom/mount")"

NETWORK_ENABLED="$(GET_VAR "device" "board/network")"
NET_IFACE="$(GET_VAR "device" "network/iface")"

ROM_PART="/dev/${ROM_DEV}${ROM_SEP}${ROM_NUM}"

if [ "$ROM_TYPE" = exfat ] && ! EXFAT_READY; then
	LOG_WARN "$0" 0 "FACTORY RESET" "This device cannot mount exFAT, formatting the storage as FAT32 instead"
	ROM_TYPE=vfat
	SET_VAR "device" "storage/rom/type" "$ROM_TYPE"
fi

case "$ROM_TYPE" in
	exfat) ROM_MOUNT_OPTS="rw,noatime,nofail" ;;
	vfat) ROM_MOUNT_OPTS="rw,utf8,noatime,nofail" ;;
	*) ROM_MOUNT_OPTS="rw,noatime,nofail" ;;
esac

if [ -n "$ROM_NUM" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Expanding ROM Partition"
	printf "w\nw\n" | fdisk /dev/"$ROM_DEV"

	LOG_INFO "$0" 0 "FACTORY RESET" "Repairing Partition Table"
	printf "OK\nFix\n" | parted ---pretend-input-tty /dev/"$ROM_DEV" print >/dev/null 2>&1
	printf "OK\nFix\n" | parted ---pretend-input-tty /dev/"$ROM_DEV" resizepart "$ROM_NUM" 100%
else
	LOG_INFO "$0" 0 "FACTORY RESET" "Using Whole-Device ROM Storage"
fi

mkdir -p "$ROM_MOUNT"

# FAT32 labels are traditionally capitals only, while exFAT and ext keep mixed case
case "$ROM_TYPE" in
	vfat) ROM_LABEL="MUSTARDOS" ;;
	*) ROM_LABEL="MustardOS" ;;
esac

LOG_INFO "$0" 0 "FACTORY RESET" "Formatting ROM Partition"
FORMAT_OUTPUT=$(MAKE_FILESYSTEM "$ROM_TYPE" "$ROM_PART" "$ROM_LABEL" 2>&1) || {
	mkdir -p "$MUOS_LOG_DIR"
	printf '%s\n' "$FORMAT_OUTPUT" >"$MUOS_LOG_DIR/factory-format.txt"
	printf '%s\n' "$FORMAT_OUTPUT" >&2
	LOG_ERROR "$0" 0 "FACTORY RESET" "$(printf "Could not format %s as %s" "$ROM_PART" "$ROM_TYPE")"
	killall -q mpv muxmessage
	CRITICAL_FAILURE format "$ROM_PART" "$ROM_TYPE"
	exit 1
}

if [ -n "$ROM_NUM" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Setting ROM Partition Flags"
	parted ---pretend-input-tty /dev/"$ROM_DEV" set "$ROM_NUM" boot off
	parted ---pretend-input-tty /dev/"$ROM_DEV" set "$ROM_NUM" hidden off
	parted ---pretend-input-tty /dev/"$ROM_DEV" set "$ROM_NUM" msftdata on
fi

LOG_INFO "$0" 0 "FACTORY RESET" "Mounting ROM Partition"
if MOUNT_FILESYSTEM "$ROM_TYPE" "$ROM_MOUNT_OPTS" "$ROM_PART" "$ROM_MOUNT"; then
	SET_VAR "device" "storage/rom/active" "1"
else
	killall -q mpv muxmessage
	CRITICAL_FAILURE mount "$ROM_MOUNT" "$ROM_PART"
	exit 1
fi

MUOS_DIR="$ROM_MOUNT/MUOS"

LOG_INFO "$0" 0 "FACTORY RESET" "Restoring ROM Filesystem"
mkdir -p "$MUOS_DIR"
unzip -oq "$MUOS_SHARE_DIR/archive/muos.init.zip" "init/*" -d "$ROM_MOUNT"

# Because of how we prepare the archive we need to do some extra juggling
INIT_DIR="$ROM_MOUNT/init"
if [ -d "$INIT_DIR" ]; then
	find "$INIT_DIR" -mindepth 1 -maxdepth 1 -exec mv -f {} "$ROM_MOUNT"/ \;
	rm -rf "$INIT_DIR"
fi

# Windows and macOS cannot read an ext filesystem, so the drive name and icons would never be shown
case "$ROM_TYPE" in
	ext2 | ext3 | ext4) rm -f "$ROM_MOUNT/autorun.inf" "$ROM_MOUNT/muoslogo.ico" "$ROM_MOUNT/.VolumeIcon.icns" ;;
	*) fatattr +h "$ROM_MOUNT/.VolumeIcon.icns" 2>/dev/null || : ;;
esac

LOG_INFO "$0" 0 "FACTORY RESET" "Generating Filesystem Paths"
DIRS='
application
chutney
hook/awake
hook/content_finish
hook/content_start
hook/network_connect
hook/network_disconnect
hook/shutdown
hook/sleep
hook/startup
info/catalogue
info/collection
info/history
info/launch
info/layout
info/name
info/track
lab
log/boot
log/profile
log/dmesg
log/retroarch
network
package/catalogue
package/config
pickles
profile
save/drastic/backup
save/drastic/savestates
save/drastic-legacy/backup
save/drastic-legacy/savestates
save/file/OpenBOR-Ext
save/file/PPSSPP-Ext
save/file/YabaSanshiro-Ext
save/pico8/bbs
save/pico8/cdata
save/pico8/cstore
save/pico8/desktop
save/state/PPSSPP-Ext
save/state/YabaSanshiro-Ext
screenshot
wasabi
'

for D in $DIRS; do
	mkdir -p "$MUOS_DIR/$D"
done

OEM_WIFI_STASH="$MUOS_RUN_DIR/oem_wifi.conf"
if [ -f "$OEM_WIFI_STASH" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Saving OEM network profile"
	/opt/muos/script/system/profile.sh wifi-profile "$OEM_WIFI_STASH" "$MUOS_DIR/network" ||
		LOG_WARN "$0" 0 "FACTORY RESET" "OEM network profile could not be saved"
	rm -f "$OEM_WIFI_STASH"
fi

/opt/muos/script/system/profile.sh flush "$MUOS_DIR/log/profile"

LOG_INFO "$0" 0 "FACTORY RESET" "Generating Default RetroArch Config Archive"
ARCHIVE="$MUOS_DIR/package/config/MustardOS Default.muxcfg"
SRC_DIR="$MUOS_SHARE_DIR/info/config"
(cd "$SRC_DIR" && zip -r -9 -q -y -X "$ARCHIVE" .)

LOG_INFO "$0" 0 "FACTORY RESET" "Copying Default Friendly Name Files"
SRC_DIR="$MUOS_SHARE_DIR/info"
DST_DIR="$MUOS_DIR/info"
cp -a "$SRC_DIR"/name/. "$DST_DIR/name/"
cp -a "$SRC_DIR"/skip.ini "$DST_DIR/"

LOG_INFO "$0" 0 "FACTORY RESET" "Resetting Passcode Configuration"
rm -rf "$MUOS_DIR/config/passcode"

LOG_INFO "$0" 0 "FACTORY RESET" "Copying Default MustardOS Themes"
SRC_DIR="$MUOS_SHARE_DIR/theme"
DST_DIR="$MUOS_DIR/theme"
cp -a "$SRC_DIR"/. "$DST_DIR/"

PM_DIR="/mnt/mmc/MUOS/PortMaster"
PM_ZIP="$MUOS_SHARE_DIR/archive/muos.portmaster.zip"
if [ -e "$PM_ZIP" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Decompressing PortMaster Application"
	unzip -oq "$PM_ZIP" -d /
	chmod -R 755 "$PM_DIR"
fi

RT_DIR="$PM_DIR/runtimes"
RT_ZIP="$MUOS_SHARE_DIR/archive/runtimes.popular.aarch64.zip"
if [ -e "$RT_ZIP" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Decompressing PortMaster Runtimes"
	mkdir -p "$RT_DIR"
	unzip -oq "$RT_ZIP" -d "$RT_DIR"
fi

LOG_INFO "$0" 0 "FACTORY RESET" "Generating Unique System ID"
SET_VAR "system" "uuid" "$(uuidgen)"

if [ "$NETWORK_ENABLED" -eq 1 ]; then
	if command -v macchanger >/dev/null 2>&1; then
		LOG_INFO "$0" 0 "FACTORY RESET" "Changing Network MAC Address"
		macchanger -r "$NET_IFACE"
	else
		LOG_INFO "$0" 0 "FACTORY RESET" "Keeping Existing Network MAC Address"
	fi

	LOG_INFO "$0" 0 "FACTORY RESET" "Setting Hostname"
	HN="$(hostname)-$(/opt/muos/script/system/serial.sh | tail -c 6)"
	hostname "$HN"
	printf "%s" "$HN" >/etc/hostname
fi

LOG_INFO "$0" 0 "FACTORY RESET" "Syncing Partitions"
sync

LOG_INFO "$0" 0 "FACTORY RESET" "Finalising ROM Partition"
if umount "$ROM_MOUNT"; then
	SET_VAR "device" "storage/rom/active" "0"
else
	LOG_ERROR "$0" 0 "FACTORY RESET" "$(printf "Could not unmount %s" "$ROM_MOUNT")"
	killall -q mpv muxmessage
	CRITICAL_FAILURE mount "Could not finalise $ROM_MOUNT"
	exit 1
fi
