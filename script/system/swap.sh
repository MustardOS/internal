#!/bin/sh

. /opt/muos/script/var/log.sh

ZRAM_FILE="/dev/zram0"
READ_VAR ZRAM_SIZE "config" "settings/advanced/zramfile"

SWAP_FILE="/opt/muswap"
READ_VAR SWAP_SIZE "config" "settings/advanced/swapfile"

CREATE_ZRAM() {
	if [ "$2" -eq 1 ]; then
		LOG_INFO "$1" 0 "ZRAMFILE" "Creating Zramfile"
		ZRAM_FORCE=
		READ_VAR DEVICE_SWAP_ZRAM_FORCE "device" "swap/zram_force"
		[ "$DEVICE_SWAP_ZRAM_FORCE" = 1 ] && ZRAM_FORCE=-f
		for ZRAM_MODULE in $(GET_VAR "device" "swap/zram_modules"); do
			modprobe $ZRAM_FORCE "$ZRAM_MODULE"
		done
		READ_VAR ALG "device" "swap/zram_alg"
		zramctl --size "${ZRAM_SIZE}M" ${ALG:+--algorithm "$ALG"} "$ZRAM_FILE"
	fi

	if ! grep -q "^$ZRAM_FILE" /proc/swaps; then
		LOG_INFO "$1" 0 "ZRAMFILE" "Mounting Zramfile"
		mkswap "$ZRAM_FILE"
		swapon --priority -1 "$ZRAM_FILE"
		printf "0\n" >/proc/sys/vm/page-cluster
	fi
}

SWAP_ROOM() {
	ROOM_FREE=$(df -Pk /opt 2>/dev/null | awk 'NR == 2 { print int($4 / 1024) }')
	ROOM_FILE=0
	[ -e "$SWAP_FILE" ] && ROOM_FILE=$(($(du -b "$SWAP_FILE" | awk '{print $1}') / 1048576))
	READ_VAR ROOM_RESERVE "config" "system/swap_reserve"
	case "$ROOM_RESERVE" in '' | *[!0-9]*) ROOM_RESERVE=256 ;; esac
	ROOM=$(((${ROOM_FREE:-0} + ROOM_FILE - ROOM_RESERVE) / 128 * 128))
	[ "$ROOM" -gt 0 ] || ROOM=0
	printf '%s' "$ROOM"
}

CREATE_SWAP() {
	if [ "$2" -eq 1 ]; then
		LOG_INFO "$1" 0 "SWAPFILE" "Creating Swapfile"
		if ! dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$SWAP_SIZE"; then
			LOG_WARN "$1" 0 "SWAPFILE" "Not enough room for the Swapfile"
			rm -f "$SWAP_FILE"
			return 1
		fi
	fi

	if ! grep -q "^$SWAP_FILE" /proc/swaps; then
		LOG_INFO "$1" 0 "SWAPFILE" "Mounting Swapfile"
		chmod 0600 "$SWAP_FILE"
		mkswap "$SWAP_FILE"
		swapon --priority -2 "$SWAP_FILE"
	fi
}

PURGE_ZRAM() {
	if grep -q "^$ZRAM_FILE" /proc/swaps; then
		LOG_INFO "$1" 0 "ZRAMFILE" "Purging Zramfile"
		swapoff "$ZRAM_FILE"
	fi
}

PURGE_SWAP() {
	if grep -q "^$SWAP_FILE" /proc/swaps; then
		LOG_INFO "$1" 0 "SWAPFILE" "Purging Swapfile"
		swapoff "$SWAP_FILE"
	fi
	rm -f "$SWAP_FILE"
}

if [ "$ZRAM_SIZE" -eq 0 ]; then
	PURGE_ZRAM "$0"
else
	if zramctl | grep -q "^$ZRAM_FILE "; then
		CURRENT_SIZE=$(zramctl | awk -v dev="$ZRAM_FILE" '$1==dev {print $3}')
		CURRENT_BYTE=$(echo "$CURRENT_SIZE" | awk '{
            unit = substr($0, length($0), 1);
            num = substr($0, 1, length($0)-1);
            if (unit == "G")
                printf("%d", num * 1024 * 1024 * 1024);
            else if (unit == "M")
                printf("%d", num * 1024 * 1024);
            else if (unit == "K")
                printf("%d", num * 1024);
            else
                printf("%d", num);
        }')

		NEW_SIZE=$((ZRAM_SIZE * 1024 * 1024))

		if [ "$CURRENT_BYTE" -ne "$NEW_SIZE" ]; then
			PURGE_ZRAM "$0"
			CREATE_ZRAM "$0" "1"
		else
			CREATE_ZRAM "$0" "0"
		fi
	else
		CREATE_ZRAM "$0" "1"
	fi
fi

if [ "$SWAP_SIZE" -gt 0 ]; then
	SWAP_LIMIT=$(SWAP_ROOM)
	if [ "$SWAP_SIZE" -gt "$SWAP_LIMIT" ]; then
		LOG_WARN "$0" 0 "SWAPFILE" "Swapfile capped from ${SWAP_SIZE}MB to ${SWAP_LIMIT}MB to keep room on the rootfs"
		SWAP_SIZE=$SWAP_LIMIT
	fi
fi

if [ "$SWAP_SIZE" -eq 0 ]; then
	PURGE_SWAP "$0"
else
	if [ -e "$SWAP_FILE" ]; then
		CURRENT_SIZE=$(du -b "$SWAP_FILE" | awk '{print $1}')
		NEW_SIZE=$((SWAP_SIZE * 1024 * 1024))
		if [ "$CURRENT_SIZE" -ne "$NEW_SIZE" ]; then
			PURGE_SWAP "$0"
			CREATE_SWAP "$0" "1"
		else
			CREATE_SWAP "$0" "0"
		fi
	else
		CREATE_SWAP "$0" "1"
	fi
fi
