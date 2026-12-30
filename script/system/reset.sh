#!/bin/sh

. /opt/muos/script/var/storage.sh

READ_VAR ROM_DEV "device" "storage/rom/dev"
READ_VAR ROM_SEP "device" "storage/rom/sep"
READ_VAR ROM_NUM "device" "storage/rom/num"
READ_VAR ROM_TYPE "device" "storage/rom/type"
READ_VAR ROM_MOUNT "device" "storage/rom/mount"

NETWORK_ENABLED=$(BOARD_HAS network && echo 1 || echo 0)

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

KERNEL_RESIZES_PARTITIONS() {
	case "$(uname -r)" in
		[0-2].* | 3.[0-5] | 3.[0-5].*) return 1 ;;
	esac
}

FORGET_ROM_PARTITION() {
	partx -d --nr "$ROM_NUM" "/dev/$ROM_DEV" || {
		LOG_WARN "$0" 0 "FACTORY RESET" "The kernel is still using $ROM_PART"
		return 1
	}
	ROM_PART_WAIT=0
	while [ -e "$ROM_PART" ] && [ "$ROM_PART_WAIT" -lt 40 ]; do
		sleep 0.05
		ROM_PART_WAIT=$((ROM_PART_WAIT + 1))
	done
}

if [ -n "$ROM_NUM" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Expanding ROM Partition"
	printf "w\nw\n" | fdisk /dev/"$ROM_DEV"

	LOG_INFO "$0" 0 "FACTORY RESET" "Repairing Partition Table"
	printf "OK\nFix\n" | parted ---pretend-input-tty /dev/"$ROM_DEV" print >/dev/null 2>&1
	KERNEL_RESIZES_PARTITIONS || FORGET_ROM_PARTITION
	printf "OK\nFix\n" | parted ---pretend-input-tty /dev/"$ROM_DEV" resizepart "$ROM_NUM" 100%
	WAIT_FOR_PATH 5000 "$ROM_PART"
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
	LOG_ERROR "$0" 0 "FACTORY RESET" "Could not format $ROM_PART as $ROM_TYPE"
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

INIT_LIST="$MUOS_SHARE_DIR/archive/muos.init.list"
if [ -f "$INIT_LIST" ]; then
	while IFS="$(printf '\t')" read -r INIT_FROM INIT_TO; do
		[ -n "$INIT_TO" ] || continue
		mkdir -p "$ROM_MOUNT/${INIT_TO%/*}"
		cp -f "$MUOS_SHARE_DIR/$INIT_FROM" "$ROM_MOUNT/$INIT_TO"
	done <"$INIT_LIST"
fi

# Windows and macOS cannot read an ext filesystem, so the drive name and icons would never be shown
case "$ROM_TYPE" in
	ext2 | ext3 | ext4) rm -f "$ROM_MOUNT/autorun.inf" "$ROM_MOUNT/muoslogo.ico" "$ROM_MOUNT/.VolumeIcon.icns" ;;
	*) fatattr +h "$ROM_MOUNT/.VolumeIcon.icns" 2>/dev/null || : ;;
esac

LOG_INFO "$0" 0 "FACTORY RESET" "Generating Filesystem Paths"
while read -r USER_DIR USER_CAP; do
	[ -n "$USER_DIR" ] || continue
	[ -z "$USER_CAP" ] || CAPABLE "$USER_CAP" || continue
	mkdir -p "$MUOS_DIR/$USER_DIR"
done <"$MUOS_SHARE_DIR/conf/userdata.dirs"

OEM_WIFI_STASH="$MUOS_RUN_DIR/oem_wifi.conf"
if [ -f "$OEM_WIFI_STASH" ]; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Saving OEM network profile"
	/opt/muos/script/system/profile.sh wifi-profile "$OEM_WIFI_STASH" "$MUOS_DIR/network" ||
		LOG_WARN "$0" 0 "FACTORY RESET" "OEM network profile could not be saved"
	rm -f "$OEM_WIFI_STASH"
fi

/opt/muos/script/system/profile.sh flush "$MUOS_DIR/log/profile"

if CAPABLE retroarch; then
	LOG_INFO "$0" 0 "FACTORY RESET" "Generating Default RetroArch Config Archive"
	ARCHIVE="$MUOS_DIR/package/config/MustardOS Default.muxcfg"
	SRC_DIR="$MUOS_SHARE_DIR/info/config"
	(cd "$SRC_DIR" && zip -r -9 -q -y -X "$ARCHIVE" .)
fi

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

LOG_INFO "$0" 0 "FACTORY RESET" "Writing Boot Logo from the Active Theme"
(
	. /opt/muos/script/var/theme.sh
	UPDATE_BOOTLOGO
) >/dev/null 2>&1 || LOG_WARN "$0" 0 "FACTORY RESET" "The boot logo could not be written from the active theme"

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
	LOG_INFO "$0" 0 "FACTORY RESET" "Setting Hostname"
	HN_SUFFIX=$(/opt/muos/script/system/serial.sh | tail -c 6)
	HN_BASE=$(cat "$MUOS_SHARE_DIR/conf/rootfs/hostname" 2>/dev/null)
	[ -n "$HN_BASE" ] || HN_BASE=$(hostname)
	HN_BASE=${HN_BASE%%-"$HN_SUFFIX"*}
	HN="$HN_BASE-$HN_SUFFIX"
	hostname "$HN"
	printf "%s" "$HN" >/etc/hostname
fi

LOG_INFO "$0" 0 "FACTORY RESET" "Syncing Partitions"
sync

LOG_INFO "$0" 0 "FACTORY RESET" "Finalising ROM Partition"
if umount "$ROM_MOUNT"; then
	SET_VAR "device" "storage/rom/active" "0"
else
	LOG_ERROR "$0" 0 "FACTORY RESET" "Could not unmount $ROM_MOUNT"
	killall -q mpv muxmessage
	CRITICAL_FAILURE mount "Could not finalise $ROM_MOUNT"
	exit 1
fi
