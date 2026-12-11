MUOS_ROOT=/muos-root
mkdir -p "$MUOS_ROOT"
if mount -t ext4 -o rw,noatime /dev/mmcblk1p2 "$MUOS_ROOT" && [ -x "$MUOS_ROOT/sbin/init" ]; then
	[ -n "$TEE_PID" ] && kill "$TEE_PID" 2>/dev/null
	redirect_output_to_screen
	delete_descriptors
	umount -l /flash
	for MUOS_MOVE in dev proc sys run; do
		[ -d "/$MUOS_MOVE" ] && [ -d "$MUOS_ROOT/$MUOS_MOVE" ] && /usr/bin/busybox mount --move "/$MUOS_MOVE" "$MUOS_ROOT/$MUOS_MOVE"
	done
	exec /usr/bin/busybox switch_root "$MUOS_ROOT" /sbin/init
fi
