#!/bin/sh
# shellcheck source=/dev/null

. /opt/muos/script/var/config.sh

COLDPLUG() {
	for _ in 1 2; do
		cat /sys/bus/*/devices/*/modalias /sys/class/input/*/modalias 2>/dev/null | sort -u | xargs modprobe -qab 2>/dev/null
	done
}

KERNEL_FILLS_DEV() {
	grep -qw devtmpfs /proc/filesystems
}

FILL_DEV() {
	KERNEL_FILLS_DEV && return 0
	printf '%s' /sbin/mdev >/proc/sys/kernel/hotplug
	/sbin/mdev -s
}

if ! CAPABLE udev || ! KERNEL_FILLS_DEV; then
	case "$1" in
		start)
			printf "Loading drivers without udev: "
			FILL_DEV
			COLDPLUG
			echo "done"
			;;
	esac
	exit 0
fi

UDEV_CONFIG="/etc/udev/udev.conf"
test -r "$UDEV_CONFIG" || exit 6
. "$UDEV_CONFIG"

FIRST_PAINT_FLAG="/run/muos/first_paint"
DEFERRED_SUBSYSTEMS="sdio net bluetooth ieee80211 rfkill scsi scsi_device scsi_disk scsi_host bsg media video4linux ppp"
SKIPPED_SUBSYSTEMS="tty vc mem devlink"

TRIGGER_DEFERRED() {
	WAIT_FOR_PATH 15000 "$FIRST_PAINT_FLAG"

	set --
	for SUBSYSTEM in $DEFERRED_SUBSYSTEMS; do
		set -- "$@" --subsystem-match="$SUBSYSTEM"
	done

	udevadm trigger --type=devices --action=add "$@"
	udevadm settle --timeout=5
}

case "$1" in
	start)
		printf "Populating %s using udev: " "${udev_root:-/dev}"
		[ -e "/proc/sys/kernel/hotplug" ] && printf '\000\000\000\000' >"/proc/sys/kernel/hotplug"
		/sbin/udevd -d || {
			echo "FAIL"
			exit 1
		}

		set --
		for SUBSYSTEM in $DEFERRED_SUBSYSTEMS $SKIPPED_SUBSYSTEMS; do
			set -- "$@" --subsystem-nomatch="$SUBSYSTEM"
		done

		udevadm trigger --type=devices --action=add "$@"
		udevadm settle --timeout=5 || echo "udevadm settle failed"

		TRIGGER_DEFERRED </dev/null >/dev/null 2>&1 &
		echo "done"
		;;
	stop)
		udevadm control --stop-exec-queue
		killall udevd 2>/dev/null
		;;
	*)
		echo "Usage: $0 {start|stop}"
		exit 1
		;;
esac

exit 0
