#!/bin/sh

. /opt/muos/script/var/audio.sh
. /opt/muos/script/var/service.sh
. /opt/muos/script/var/theme.sh

READ_VAR RUMBLE_DEVICE "device" "board/rumble"
READ_VAR RUMBLE_SETTING "config" "settings/advanced/rumble"

INIT_DIR="/opt/muos/script/init"

# Set when the sleep shutdown alarm woke the device, nothing should light up or buzz
QUIET_HALT=0
[ -e "$MUOS_RUN_DIR/quiet_halt" ] && QUIET_HALT=1

USAGE() {
	printf 'Usage: %s {poweroff|reboot} [factory]\n' "$0" >&2
	exit 1
}

case "$#" in
	1 | 2) ;;
	*) USAGE ;;
esac
case "$1" in
	poweroff | reboot) ;;
	*) USAGE ;;
esac

case "${2:-}" in
	"" | factory) ;;
	*) USAGE ;;
esac

ACTION=$1
HALT_MODE=${2:-normal}

# Runs CMD in its own process group (via setsid) so SIGTERM/SIGKILL reach the
# entire subtree. Falls back from TERM to KILL after the grace period.
#
# Usage: RUN_WITH_TIMEOUT TERM_SEC KILL_SEC CMD [ARG]...
RUN_WITH_TIMEOUT() {
	TERM_SEC=$1
	KILL_SEC=$2
	shift 2

	setsid "$@" &
	CMD_PID=$!
	CMD_POLL=0
	CMD_POLL_MAX=$((TERM_SEC * 50))

	while [ -r "/proc/$CMD_PID/stat" ] && [ "$CMD_POLL" -lt "$CMD_POLL_MAX" ]; do
		read -r _ _ CMD_STATE _ <"/proc/$CMD_PID/stat" 2>/dev/null || break
		[ "$CMD_STATE" = Z ] && break
		sleep 0.02
		CMD_POLL=$((CMD_POLL + 1))
	done

	if [ -r "/proc/$CMD_PID/stat" ]; then
		read -r _ _ CMD_STATE _ <"/proc/$CMD_PID/stat" 2>/dev/null || CMD_STATE=Z
		[ "$CMD_STATE" = Z ] || kill -TERM -"$CMD_PID" 2>/dev/null
	fi

	CMD_POLL=0
	CMD_POLL_MAX=$((KILL_SEC * 50))
	while [ -r "/proc/$CMD_PID/stat" ] && [ "$CMD_POLL" -lt "$CMD_POLL_MAX" ]; do
		read -r _ _ CMD_STATE _ <"/proc/$CMD_PID/stat" 2>/dev/null || break
		[ "$CMD_STATE" = Z ] && break
		sleep 0.02
		CMD_POLL=$((CMD_POLL + 1))
	done

	if [ -r "/proc/$CMD_PID/stat" ]; then
		read -r _ _ CMD_STATE _ <"/proc/$CMD_PID/stat" 2>/dev/null || CMD_STATE=Z
		if [ "$CMD_STATE" != Z ]; then
			kill -KILL -"$CMD_PID" 2>/dev/null
			return 124
		fi
	fi

	wait "$CMD_PID"
}

# Iterate one init directory's S??* scripts in reverse order,
# invoking each with `stop` under its own per-script timeout.
#
# Usage: STOP_DIR PATH LABEL
STOP_DIR() {
	DIR=$1
	LABEL=$2
	SKIP=${3:-}

	if [ ! -d "$DIR" ]; then
		LOG_WARN "$0" 0 "HALT" "Skipping $LABEL: $DIR does not exist"
		return 0
	fi

	SCRIPT_LIST=$(find "$DIR" -maxdepth 1 -name 'S??*' -type f 2>/dev/null | sort -r)
	if [ -z "$SCRIPT_LIST" ]; then
		LOG_WARN "$0" 0 "HALT" "Skipping $LABEL: no S??* scripts found in $DIR"
		return 0
	fi

	printf '%s\n' "$SCRIPT_LIST" | while IFS= read -r SCRIPT; do
		[ -f "$SCRIPT" ] || continue
		NAME=$(basename "$SCRIPT")
		case " $SKIP " in *" $NAME "*) continue ;; esac
		LOG_INFO "$0" 0 "HALT" "Stopping $NAME ($LABEL)"
		case "$SCRIPT" in
			*.sh) RUN_WITH_TIMEOUT 8 3 /bin/sh "$SCRIPT" stop ;;
			*) RUN_WITH_TIMEOUT 8 3 "$SCRIPT" stop ;;
		esac
	done
}

/opt/muos/script/init/S80audio.sh store
SET_SAVED_AUDIO_VOLUME "$(GET_BOOT_AUDIO_VOLUME)"
VOLUME_RAMP down

STOP_SERVICES() {
	STOP_DIR "$INIT_DIR" "normal"
	[ "$HALT_MODE" = factory ] && return 0
	STOP_DIR "$INIT_DIR/async" "async" "S06mount.sh"
	# Clean bind teardown and filesystem writeback may legitimately take longer
	# than an ordinary service stop on slower or heavily used SD cards.
	RUN_WITH_TIMEOUT 20 5 /bin/sh "$INIT_DIR/async/S06mount.sh" stop
}

if [ "$QUIET_HALT" -eq 0 ]; then
	LOG_INFO "$0" 0 "HALT" "Running indicator LED shutdown sweep"
	RUN_DEVICE_SCRIPT led.sh shutdown
fi

case "$ACTION" in
	poweroff | shutdown) SPLASH_ROLE=shutdown ;;
	*) SPLASH_ROLE=$ACTION ;;
esac

LOG_INFO "$0" 0 "HALT" "Stopping muX services"
MESSAGE stop
MUXCTL stop

if pgrep '^mux' >/dev/null 2>&1; then
	LOG_INFO "$0" 0 "HALT" "Killing remaining muX modules"
	MUX_WAIT=0
	while [ "$MUX_WAIT" -lt 30 ]; do
		MUX_PIDS=$(pgrep '^mux') || break
		for MUX_PID in $MUX_PIDS; do
			kill -9 "$MUX_PID" 2>/dev/null
		done

		sleep 0.1
		MUX_WAIT=$((MUX_WAIT + 1))
	done
	pgrep '^mux' >/dev/null 2>&1 && LOG_WARN "$0" 0 "HALT" "muX processes remained after three seconds"
fi

SPLASH_DIR="/tmp/mustardos"
SPLASH_READY="$SPLASH_DIR/musplash.ready"
SPLASH_TRACE="$SPLASH_DIR/musplash.trace"
mkdir -p "$SPLASH_DIR"
chmod 700 "$SPLASH_DIR"
rm -f "$SPLASH_READY"

DISPLAY_HOLD="/lib/modules/$(uname -r)/extra/disphold.ko"
if [ -r "$DISPLAY_HOLD" ]; then
	if grep -q '^disphold ' /proc/modules 2>/dev/null; then
		LOG_INFO "$0" 0 "HALT" "Display shutdown hold already active"
	elif insmod "$DISPLAY_HOLD"; then
		LOG_INFO "$0" 0 "HALT" "Display shutdown hold active"
	else
		LOG_WARN "$0" 0 "HALT" "Display shutdown hold unavailable"
	fi
fi

DRAW_SPLASH() {
	LOG_INFO "$0" 0 "HALT" "Drawing splash"
	(SHOW_SPLASH "$SPLASH_ROLE" "$SPLASH_READY" 1) &
	SPLASH_PID=$!
	SPLASH_POLL=0
	SPLASH_GONE=0
	while [ "$SPLASH_POLL" -lt 30 ] && [ ! -f "$SPLASH_READY" ]; do
		SPLASH_STATE=
		[ -r "/proc/$SPLASH_PID/stat" ] && read -r _ _ SPLASH_STATE _ <"/proc/$SPLASH_PID/stat" 2>/dev/null
		if [ -z "$SPLASH_STATE" ] || [ "$SPLASH_STATE" = Z ]; then
			SPLASH_GONE=1
			break
		fi
		sleep 0.1
		SPLASH_POLL=$((SPLASH_POLL + 1))
	done

	if [ -f "$SPLASH_READY" ]; then
		LOG_INFO "$0" 0 "HALT" "Splash ready"
	elif [ "$SPLASH_GONE" -eq 1 ]; then
		# Nothing was drawn, so whatever the frontend left behind is still on screen
		LOG_WARN "$0" 0 "HALT" "Splash stopped before drawing anything after ${SPLASH_POLL}00ms"
	else
		LOG_WARN "$0" 0 "HALT" "Splash did not become ready within three seconds"
		kill -TERM "$SPLASH_PID" 2>/dev/null
		sleep 0.1
		kill -KILL "$SPLASH_PID" 2>/dev/null
	fi

	SPLASH_STATE=
	[ -r "/proc/$SPLASH_PID/stat" ] && read -r _ _ SPLASH_STATE _ <"/proc/$SPLASH_PID/stat" 2>/dev/null
	if [ -z "$SPLASH_STATE" ] || [ "$SPLASH_STATE" = Z ]; then
		wait "$SPLASH_PID" 2>/dev/null
	fi
	rm -f "$SPLASH_READY"
}

if [ "$QUIET_HALT" -eq 1 ]; then
	LOG_INFO "$0" 0 "HALT" "Woken by the shutdown alarm, skipping the splash"
elif [ "$(GET_VAR "device" "screen/halt_splash")" = 0 ]; then
	LOG_INFO "$0" 0 "HALT" "This display cannot draw a splash once the frontend has closed, skipping it"
else
	DRAW_SPLASH
fi

LOG_INFO "$0" 0 "HALT" "Stopping web services"
RUN_WITH_TIMEOUT 5 1 /opt/muos/script/web/service.sh stopall >/dev/null 2>&1

# Check if random theme is enabled and run the random theme script if necessary
READ_VAR CONFIG_SETTINGS_ADVANCED_RANDOM_THEME "config" "settings/advanced/random_theme"
if [ "$CONFIG_SETTINGS_ADVANCED_RANDOM_THEME" -eq 1 ] 2>/dev/null; then
	LOG_INFO "$0" 0 "HALT" "Applying random theme"
	RUN_WITH_TIMEOUT 10 2 env MUOS_TASK_UI=halt /opt/muos/script/package/theme.sh install "?R"
fi

READ_VAR CONFIG_SETTINGS_THEME_MENU_RANDOM "config" "settings/theme/menu_random"
if [ "$CONFIG_SETTINGS_THEME_MENU_RANDOM" -eq 1 ] 2>/dev/null; then
	LOG_INFO "$0" 0 "HALT" "Applying random main menu style"
	READ_VAR MENU_STYLE "config" "settings/theme/menu_style"
	NEW_STYLE=$MENU_STYLE
	while [ "$NEW_STYLE" = "$MENU_STYLE" ]; do
		set -- 2 3 4 5 6 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24
		shift "$(($(od -An -N2 -tu2 /dev/urandom) % $#))"
		NEW_STYLE=$1
	done
	SET_VAR "config" "settings/theme/menu_style" "$NEW_STYLE"
fi

LOG_INFO "$0" 0 "HALT" "Running User Shutdown Hooks"
RUN_WITH_TIMEOUT 30 2 /opt/muos/script/system/hook.sh shutdown "$ACTION" || LOG_WARN "$0" 0 "HALT" "User shutdown hooks did not complete"

LOG_INFO "$0" 0 "HALT" "Disabling swap"
RUN_WITH_TIMEOUT 5 1 swapoff -a || LOG_WARN "$0" 0 "HALT" "Swap disable did not complete"

# hwclock can hang if the RTC I2C bus is in a bad state apparently
RTC_CLOCK_DEV=$(RTC_CLOCK)
if command -v hwclock >/dev/null 2>&1 && [ -n "$RTC_CLOCK_DEV" ] && [ -e "$RTC_CLOCK_DEV" ]; then
	LOG_INFO "$0" 0 "HALT" "Syncing RTC to hardware"
	RUN_WITH_TIMEOUT 5 2 hwclock -f "$RTC_CLOCK_DEV" --systohc --utc &
	HWCLOCK_PID=$!
fi

LOG_INFO "$0" 0 "HALT" "Resetting used_reset variable"
SET_VAR "system" "used_reset" 0

# Run S??* stop scripts directly in reverse order
LOG_INFO "$0" 0 "HALT" "Stopping system services"
MUOS_HALT=1
export MUOS_HALT
RUN_WITH_TIMEOUT 2 1 /bin/sh "$INIT_DIR/async/S05device.sh" stop
STOP_SERVICES

LOG_SUCCESS "$0" 0 "HALT" "Service stop sequence complete!"

LOG_INFO "$0" 0 "HALT" "Flushing config cache"
if [ -x "$MUOS_VAR_BIN" ]; then
	RUN_WITH_TIMEOUT 3 1 "$MUOS_VAR_BIN" flush || LOG_WARN "$0" 0 "HALT" "Config cache flush reported failed writes"
fi

# Vibrate the device if the user has specifically set it on shutdown
[ "$QUIET_HALT" -eq 1 ] && RUMBLE_SETTING=0
case "$RUMBLE_SETTING" in
	2 | 4 | 6)
		LOG_INFO "$0" 0 "HALT" "Running shutdown rumble"
		RUMBLE "$RUMBLE_DEVICE" 0.3
		;;
esac

# Sync filesystems before handing off. If the user hard resets, or anything
# below cannot finish, syncing here reduces the likelihood of corrupting any
# configs, RetroArch autosaves, etc...
[ -z "${HWCLOCK_PID:-}" ] || wait "$HWCLOCK_PID"

LOG_INFO "$0" 0 "HALT" "Syncing writes to disk"
RUN_WITH_TIMEOUT 8 2 sync || LOG_WARN "$0" 0 "HALT" "Disk sync did not complete"

(
	trap '' HUP INT TERM
	sleep 30
	"$ACTION" -f
) &

RELEASE_MOUNT() {
	[ "$1" != / ] || return 1

	for HOLD_SIGNAL in TERM KILL KILL; do
		HOLDERS=
		for HOLDER in $(fuser -m "$1" 2>/dev/null); do
			case "$HOLDER" in "" | 0 | 1 | "$$" | "$PPID" | "${SPLASH_PID:-}" | *[!0-9]*) continue ;; esac
			HOLDERS="$HOLDERS $HOLDER"
			LOG_WARN "$0" 0 "HALT" "Stopping '$(cat "/proc/$HOLDER/comm" 2>/dev/null)' ($HOLDER), it still uses $1"
		done
		[ -n "$HOLDERS" ] || return 0

		kill -"$HOLD_SIGNAL" $HOLDERS 2>/dev/null
		sleep 0.2
	done
}

# NOTE: We deliberately do NOT call `umount -ar` here!
#
# Calling umount -ar from this script can hang in D-state (uninterruptible sleep) if
# a FUSE mount's userspace daemon stops responding. RUN_WITH_TIMEOUT cannot rescue a
# process stuck in D-state because signals are queued but not delivered until it
# returns from kernel space. https://www.youtube.com/watch?v=rksCTVFtjM4
#
# The `/etc/inittab` does declare `::shutdown:/bin/umount -a -r`, but that never
# runs: BusyBox poweroff and reboot with -f bypass init and call the reboot
# syscall straight out, so nothing marks the filesystems clean.  Left like that
# every following boot replays the ext4 journal before it can even start, which
# is both slow and a standing risk to whatever was still in flight.
#
# So the block backed filesystems are remounted read only here instead.  FUSE is
# skipped for the D-state reason above, and a filesystem that refuses because
# something still holds a write handle simply stays as it was, which is no
# worse than not trying I suppose!
REMOUNT_READ_ONLY() {
	MOUNT_LIST=$(awk '
		$1 ~ /^\/dev\// && $3 ~ /^(ext2|ext3|ext4|vfat|msdos|exfat)$/ && $4 !~ /^ro(,|$)/ {
			if (!($1 in target) || length($2) < length(target[$1])) target[$1] = $2
		}
		END {
			for (device in target) if (target[device] != "/") print target[device]
			for (device in target) if (target[device] == "/") print target[device]
		}
	' /proc/mounts)
	[ -n "$MOUNT_LIST" ] || return 0

	for MOUNT_POINT in $MOUNT_LIST; do
		if RUN_WITH_TIMEOUT 3 1 mount -o remount,ro "$MOUNT_POINT" ||
			{ RELEASE_MOUNT "$MOUNT_POINT" && RUN_WITH_TIMEOUT 3 1 mount -o remount,ro "$MOUNT_POINT"; }; then
			LOG_INFO "$0" 0 "HALT" "Remounted $MOUNT_POINT read only"
		else
			LOG_WARN "$0" 0 "HALT" "Could not remount $MOUNT_POINT read only, still in use"
		fi
	done
}

# fuse-exfat (devices whose device storage/exfat is fuse, such as the G350) only
# writes the volume's clean flag when the filesystem is unmounted, and the read
# only remount above skips FUSE. So those mounts alone are unmounted here,
# newest first so binds of the storage go before the storage itself.
UNMOUNT_FUSE_EXFAT() {
	READ_VAR DEVICE_STORAGE_EXFAT "device" "storage/exfat"
	[ "$DEVICE_STORAGE_EXFAT" = fuse ] || return 0

	FUSE_LIST=$(awk '$1 ~ /^\/dev\// && $3 == "fuseblk" { print $2 }' /proc/mounts | awk '{ line[NR] = $0 } END { for (i = NR; i > 0; i--) print line[i] }')
	[ -n "$FUSE_LIST" ] || return 0

	for MOUNT_POINT in $FUSE_LIST; do
		if RUN_WITH_TIMEOUT 5 1 umount "$MOUNT_POINT"; then
			LOG_INFO "$0" 0 "HALT" "Unmounted FUSE exFAT $MOUNT_POINT"
		else
			LOG_WARN "$0" 0 "HALT" "Could not unmount FUSE exFAT $MOUNT_POINT"
		fi
	done
}

LOG_INFO "$0" 0 "HALT" "Unmounting FUSE exFAT filesystems"
UNMOUNT_FUSE_EXFAT

[ ! -s "$SPLASH_TRACE" ] || cat "$SPLASH_TRACE" >>"$MUOS_LOG_DIR/musplash.trace"

LOG_INFO "$0" 0 "HALT" "Remounting filesystems read only"
REMOUNT_READ_ONLY
RUN_WITH_TIMEOUT 5 1 sync || LOG_WARN "$0" 0 "HALT" "Final disk sync did not complete"

PMIC_FILE_OFF() {
	[ "$#" -ge 3 ] && [ -w "$1" ] || return 0

	printf '%x\n' "$2" >"$1" || return 0
	PMIC_VALUE=$(cat "$1" 2>/dev/null)
	PMIC_VALUE=${PMIC_VALUE##*=}
	case "$PMIC_VALUE" in [0-9a-fA-F] | [0-9a-fA-F][0-9a-fA-F]) ;; *) return 0 ;; esac

	printf '%02x%02x\n' "$2" "$((0x$PMIC_VALUE | $3))" >"$1"
	sleep 1
}

# The Vita Pro kernel has no power off handler for its RK806 PMIC, because the device
# tree property that would add one stops the board booting.  Without it poweroff only
# halts the CPU and the board keeps drawing from the battery, so once everything is
# read only and synced the PMIC is told to switch off directly (SYS_CFG3, DEV_OFF bit)
#
# The AW87391 speaker amplifiers run straight from the battery and outlive the PMIC,
# hissing until they drain it, so both are powered down first.
PMIC_POWER_OFF() {
	[ "$ACTION" = poweroff ] || return 0

	RUN_DEVICE_SCRIPT amp.sh stop

	READ_VAR PMIC_CONF "device" "board/pmic_poweroff"
	set -- $PMIC_CONF
	case "${1:-}" in
		/*)
			PMIC_FILE_OFF "$@"
			return 0
			;;
	esac
	[ "$#" -ge 4 ] || return 0
	PMIC_BUS=$1
	PMIC_ADDRESS=$2
	PMIC_REGISTER=$3
	PMIC_BIT=$4

	[ -e "/sys/bus/i2c/devices/i2c-$PMIC_BUS" ] || return 0
	PMIC_VALUE=$(i2cget -f -y "$PMIC_BUS" "$PMIC_ADDRESS" "$PMIC_REGISTER" 2>/dev/null) || return 0
	case "$PMIC_VALUE" in 0x[0-9a-fA-F][0-9a-fA-F]) ;; *) return 0 ;; esac

	i2cset -f -y "$PMIC_BUS" "$PMIC_ADDRESS" "$PMIC_REGISTER" "$(printf '0x%02x' $((PMIC_VALUE | PMIC_BIT)))"
}

# A warm SoC reset can leave the H700 DRAM in a state which the bootloader
# cannot retrain, making a reboot look like a shutdown. The AXP2202 provides a
# one-shot hardware restart which fully power-cycles the SoC and DRAM while
# keeping VRTC alive. board/pmic_restart names the PMIC, and the normal kernel
# reboot below stays as a fallback if the PMIC cannot be reached.
PMIC_RESTART() {
	[ "$ACTION" = reboot ] || return 0

	READ_VAR PMIC_CONF "device" "board/pmic_restart"
	set -- $PMIC_CONF
	[ "$#" -ge 4 ] || return 0
	PMIC_BUS=$1
	PMIC_ADDRESS=$2
	PMIC_REGISTER=$3
	PMIC_BIT=$4
	PMIC_NAME=${5:-}
	PMIC_DEVICE="/sys/bus/i2c/devices/$(printf '%d-%04x' "$PMIC_BUS" "$PMIC_ADDRESS")"

	[ -e "$PMIC_DEVICE" ] || return 0
	[ -z "$PMIC_NAME" ] || [ "$(cat "$PMIC_DEVICE/name" 2>/dev/null)" = "$PMIC_NAME" ] || return 0

	PMIC_VALUE=$(i2cget -f -y "$PMIC_BUS" "$PMIC_ADDRESS" "$PMIC_REGISTER" 2>/dev/null) || return 0
	case "$PMIC_VALUE" in 0x[0-9a-fA-F][0-9a-fA-F]) ;; *) return 0 ;; esac

	PMIC_RESTART_VALUE=$(printf '0x%02x' $((PMIC_VALUE | PMIC_BIT)))
	LOG_INFO "$0" 0 "HALT" "Requesting PMIC power-cycle"
	if i2cset -f -y "$PMIC_BUS" "$PMIC_ADDRESS" "$PMIC_REGISTER" "$PMIC_RESTART_VALUE"; then
		sleep 2
	else
		LOG_WARN "$0" 0 "HALT" "PMIC power-cycle request failed"
	fi
}

RESET_NETWORK_DRIVER() {
	NET_ACTIVE=$(NET_IFACE_NAME)
	[ -e "/sys/class/net/${NET_ACTIVE:-none}/device/driver/unbind" ] || return 0
	NET_DEVICE=$(readlink -f "/sys/class/net/$NET_ACTIVE/device")
	NET_DRIVER=$(readlink -f "$NET_DEVICE/driver")

	LOG_INFO "$0" 0 "HALT" "Reattaching the network driver"
	RUN_WITH_TIMEOUT 5 1 sh -c 'printf "%s" "$1" >"$2/unbind" && printf "%s" "$1" >"$2/bind"' sh "${NET_DEVICE##*/}" "$NET_DRIVER" ||
		LOG_WARN "$0" 0 "HALT" "Could not reattach the network driver"
}

SOFT_RESTART() {
	[ "$ACTION" = reboot ] || return 1
	READ_VAR RESTART_SOFT "device" "board/soft_restart"
	[ "$RESTART_SOFT" = 1 ] || return 1

	RESET_NETWORK_DRIVER

	LOG_INFO "$0" 0 "HALT" "Restarting without a hardware reset"
	touch "$MUOS_RUN_DIR/soft_restart" || return 1
	kill -QUIT 1
}

if SOFT_RESTART; then
	[ "$HALT_MODE" != factory ] || exit 0
	sleep 30
fi

LOG_INFO "$0" 0 "HALT" "Handing off to $ACTION -f"
PMIC_POWER_OFF
PMIC_RESTART
READ_VAR POWEROFF_RESET "device" "board/poweroff_reset"
[ "$ACTION:$POWEROFF_RESET" != poweroff:1 ] || reboot -f
"$ACTION" -f

if [ "$ACTION" = poweroff ]; then
	READ_VAR POWEROFF_WRITE "device" "board/poweroff_write"
	[ -z "$POWEROFF_WRITE" ] || echo "${POWEROFF_WRITE#* }" >"${POWEROFF_WRITE%% *}"
fi
