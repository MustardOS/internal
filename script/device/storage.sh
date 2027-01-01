#!/bin/sh

. /opt/muos/script/var/boot.sh
. /opt/muos/script/var/retro.sh
. /opt/muos/script/var/storage.sh
. /opt/muos/script/var/sync.sh
. /opt/muos/script/var/ui.sh

TYPE="${1:-}"
ACTION="${2:-}"
DURING_BOOT="${3:-0}" # 1 = do not trigger bind logic if we are booting

[ -z "$TYPE" ] && {
	printf "Missing storage type ( rom | sdcard | usb | ...? )\n" >&2
	exit 2
}

[ -z "$ACTION" ] && {
	printf "Missing action (mount | eject | down | status)\n" >&2
	exit 2
}

READ_VAR FIRST_INIT "config" "boot/first_init"
READ_VAR ROM_MOUNT "device" "storage/rom/mount"
READ_VAR CARD_MODE "config" "danger/cardmode"

READ_VAR DEV "device" "storage/$TYPE/dev"
[ "$TYPE" = sdcard ] && DEV=$(SECONDARY_DEVICE)
READ_VAR SEP "device" "storage/$TYPE/sep"
READ_VAR NUM "device" "storage/$TYPE/num"

READ_VAR MOUNT_POINT "device" "storage/$TYPE/mount"

DEVICE="${DEV}${SEP}${NUM}"

# Fall back to whole-disk device if partition does not exist
if [ ! -b "/dev/$DEVICE" ] && [ -b "/dev/$DEV" ]; then
	DEVICE="$DEV"
fi

MOUNTED() {
	grep -qs " $MOUNT_POINT " /proc/mounts
}

MOUNT_READY() {
	SET_VAR "device" "storage/$TYPE/active" "1"

	# Apply scheduler tuning if supported
	if [ -e "/sys/block/$DEV/queue/scheduler" ]; then
		if [ "$CARD_MODE" = "noop" ]; then
			echo "none" >"/sys/block/$DEV/queue/scheduler" 2>/dev/null || echo "noop" >"/sys/block/$DEV/queue/scheduler" 2>/dev/null
			echo "write back" >"/sys/block/$DEV/queue/write_cache" 2>/dev/null
		else
			echo "deadline" >"/sys/block/$DEV/queue/scheduler" 2>/dev/null
			echo "write through" >"/sys/block/$DEV/queue/write_cache" 2>/dev/null
		fi
	fi

	KERNEL_TUNING "$DEV"

	while read -r STORAGE_DIR STORAGE_CAP; do
		[ -n "$STORAGE_DIR" ] || continue
		[ -z "$STORAGE_CAP" ] || CAPABLE "$STORAGE_CAP" || continue
		if ! mkdir -p "$MOUNT_POINT/$STORAGE_DIR"; then
			LOG_ERROR "$0" 0 "STORAGE" "Could not create $MOUNT_POINT/$STORAGE_DIR"
			UNMOUNT_DEVICE || LOG_ERROR "$0" 0 "STORAGE" "Could not unmount $MOUNT_POINT"
			return 1
		fi
	done <"$MUOS_SHARE_DIR/conf/storage.dirs"

	if [ -d "$MOUNT_POINT/MUOS/info/name" ]; then
		SYNC_FILE "$ROM_MOUNT" "$MOUNT_POINT" "MUOS/info/name/tag.txt" size "atomic,verify"
		SYNC_FILE "$ROM_MOUNT" "$MOUNT_POINT" "MUOS/info/name/folder.json" size "atomic,verify"
		SYNC_FILE "$ROM_MOUNT" "$MOUNT_POINT" "MUOS/info/name/global.json" size "atomic,verify"
	fi

	if [ "$FIRST_INIT" -eq 0 ]; then
		DELETE_CRUFT "$MOUNT_POINT"

		if [ "$TYPE" = "sdcard" ] && [ -d "$MOUNT_POINT/MUOS/theme/MustardOS" ]; then
			LOG_INFO "$0" 0 "STORAGE" "Refreshing default MustardOS theme on SD2"
			rm -rf "$MOUNT_POINT/MUOS/theme/MustardOS"
			mkdir -p "$MOUNT_POINT/MUOS/theme/MustardOS"
			cp -a "$MUOS_SHARE_DIR/theme/MustardOS/." "$MOUNT_POINT/MUOS/theme/MustardOS/"
		fi
	fi

	return 0
}

PROBE_DEVICE() {
	FS_INFO="$(blkid -c /dev/null -o export "/dev/$DEVICE" 2>/dev/null)"
	FS_TYPE=
	FS_LABEL=
	while IFS='=' read -r FS_KEY FS_VAL; do
		case "$FS_KEY" in
			TYPE) FS_TYPE="$FS_VAL" ;;
			LABEL) FS_LABEL="$FS_VAL" ;;
		esac
	done <<EOF
$FS_INFO
EOF
}

FS_OPTIONS() {
	case "$1" in
		exfat) FS_OPTS="rw,noatime,nofail" ;;
		vfat) FS_OPTS="rw,utf8,noatime,nofail" ;;
		ext4) FS_OPTS="rw,noatime,nofail" ;;
		*) return 1 ;;
	esac
}

REFRESH_LABEL() {
	(
		WAIT_FOR_FIRST_PAINT 300
		FRESH_LABEL="$(blkid -c /dev/null -o value -s LABEL "/dev/$DEVICE" 2>/dev/null)"
		[ "$FRESH_LABEL" = "$FS_LABEL" ] || SET_VAR "device" "storage/$TYPE/label" "$FRESH_LABEL"
	) </dev/null >/dev/null 2>&1 &
}

MOUNT_DEVICE() {
	mkdir -p "$MOUNT_POINT" || return 1

	READ_VAR FS_TYPE "device" "storage/$TYPE/type"
	READ_VAR FS_LABEL "device" "storage/$TYPE/label"

	if [ ! -e "$MUOS_CONF_SYSTEM/reclaim/$TYPE" ] && [ -b "/dev/$DEVICE" ] && FS_OPTIONS "$FS_TYPE" &&
		MOUNT_FILESYSTEM "$FS_TYPE" "$FS_OPTS" "/dev/$DEVICE" "$MOUNT_POINT" 2>/dev/null; then
		REFRESH_LABEL
		MOUNT_READY
		return
	fi

	PROBE_DEVICE
	FS_OPTIONS "$FS_TYPE" || return 1

	RECLAIM_FLAG="$MUOS_CONF_SYSTEM/reclaim/$TYPE"
	if [ -e "$RECLAIM_FLAG" ]; then
		if [ "$FS_TYPE" = exfat ]; then
			if RECLAIM_OUT=$(/opt/muos/frontend/tool/muexfat reclaim "/dev/$DEVICE" 2>&1); then
				LOG_INFO "$0" 0 "STORAGE" "Reclaimed unused space on $DEVICE: $RECLAIM_OUT"
			else
				LOG_WARN "$0" 0 "STORAGE" "Could not reclaim unused space on $DEVICE: $RECLAIM_OUT"
			fi
		fi
		rm -f "$RECLAIM_FLAG"
	fi

	MOUNT_FILESYSTEM "$FS_TYPE" "$FS_OPTS" "/dev/$DEVICE" "$MOUNT_POINT" || return 1

	SET_VAR "device" "storage/$TYPE/type" "$FS_TYPE"
	SET_VAR "device" "storage/$TYPE/label" "${FS_LABEL:-}"
	MOUNT_READY
}

UNMOUNT_DEVICE() {
	sync

	if umount "$MOUNT_POINT" 2>/dev/null; then
		SET_VAR "device" "storage/$TYPE/active" "0"
		return 0
	fi

	return 1
}

DO_MOUNT() {
	if MOUNTED; then
		TASK_STATUS "$(printf "%s already mounted" "$TYPE")"
		exit 0
	fi

	if MOUNT_DEVICE; then
		[ "$DURING_BOOT" -eq 0 ] && /opt/muos/script/device/bind.sh
		TASK_STATUS "$(printf "%s mounted" "$TYPE")"
		TASK_DETAIL "$(printf "/dev/%s to %s" "$DEVICE" "$MOUNT_POINT")"
		exit 0
	fi

	# At this point we don not know if it failed due to...
	# Missing device / Unsupported filesystem / General mount error
	if [ ! -b "/dev/$DEVICE" ]; then
		TASK_ERROR "no_device" "$(printf "%s device not present: /dev/%s" "$TYPE" "$DEVICE")"
	else
		TASK_ERROR "mount_failed" "$(printf "%s could not be mounted: /dev/%s" "$TYPE" "$DEVICE")"
	fi

	SET_VAR "device" "storage/$TYPE/active" "0"

	exit 1
}

DO_EJECT() {
	if ! MOUNTED; then
		SET_VAR "device" "storage/$TYPE/active" "0"
		TASK_STATUS "$(printf "%s already unmounted" "$TYPE")"
		exit 0
	fi

	REBIND_STORAGE=0
	if [ "$DURING_BOOT" -eq 0 ]; then
		case "$TYPE" in
			rom | sdcard)
				if ! /opt/muos/script/device/bind.sh down; then
					/opt/muos/script/device/bind.sh >/dev/null 2>&1
					TASK_ERROR "eject_failed" "Storage bind mounts could not be removed."
					exit 1
				fi
				REBIND_STORAGE=1
				;;
		esac
	fi

	if UNMOUNT_DEVICE; then
		if [ "$REBIND_STORAGE" -eq 1 ] && ! /opt/muos/script/device/bind.sh; then
			TASK_ERROR "bind_failed" "Storage was ejected but remaining paths could not be rebound."
			exit 1
		fi
		TASK_STATUS "$(printf "%s ejected" "$TYPE")"
		exit 0
	fi

	[ "$REBIND_STORAGE" -eq 1 ] && /opt/muos/script/device/bind.sh >/dev/null 2>&1

	TASK_ERROR "eject_failed" "$(printf "%s could not be ejected: %s" "$TYPE" "$MOUNT_POINT")"
	exit 1
}

DO_DOWN() {
	if ! MOUNTED; then
		SET_VAR "device" "storage/$TYPE/active" "0"
		TASK_STATUS "$(printf "%s already unmounted" "$TYPE")"
		exit 0
	fi

	if UNMOUNT_DEVICE; then
		TASK_STATUS "$(printf "%s unmounted" "$TYPE")"
		exit 0
	fi

	TASK_ERROR "unmount_failed" "$(printf "%s could not be unmounted: %s" "$TYPE" "$MOUNT_POINT")"

	exit 1
}

DO_STATUS() {
	if MOUNTED; then
		TASK_STATUS "$(printf "%s mounted" "$TYPE")"
		exit 0
	fi

	TASK_STATUS "$(printf "%s not mounted" "$TYPE")"
	exit 1
}

case "$ACTION" in
	mount) DO_MOUNT ;;
	eject) DO_EJECT ;;
	down) DO_DOWN ;;
	status) DO_STATUS ;;
	*)
		printf "Usage: %s <rom | sdcard | usb | ...?> <mount | eject | down | status>\n" "$0" >&2
		exit 2
		;;
esac
