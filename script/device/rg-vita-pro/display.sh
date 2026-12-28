#!/bin/sh

. /opt/muos/script/var/log.sh

VOP_NAME="27d00000.vop"
FB_BLANK="/sys/class/graphics/fb0/blank"

SAMPLE_SECONDS=0.1
STALL_THRESHOLD=1000
READY_ATTEMPTS=40
READY_DELAY=0.05
RESET_ATTEMPTS=3

MMU_COMMAND=0x08
MMU_INT_MASK=0x1c
MMU_AUTO_GATING=0x24
MMU_ENABLE_PAGING=0
MMU_ZAP_CACHE=4
MMU_INT_ALL=3
MMU_GATING_VALUE=0x80000003

TRACE() {
	[ -w /dev/kmsg ] || return 0
	printf '<6>muos-display: %s\n' "$*" >/dev/kmsg
}

VOP_IRQ_TOTAL() {
	awk -v name="$VOP_NAME" '
		index($0, name) {
			for (i = 2; i <= NF; i++) {
				if ($i !~ /^[0-9]+$/) break
				total += $i
			}
		}
		END { print total + 0 }
	' /proc/interrupts
}

VOP_STALLED() {
	BEFORE=$(VOP_IRQ_TOTAL)
	sleep "$SAMPLE_SECONDS"
	AFTER=$(VOP_IRQ_TOTAL)
	DELTA=$((AFTER - BEFORE))
	TRACE "VOP IRQ delta over ${SAMPLE_SECONDS}s: $DELTA"
	[ "$DELTA" -gt "$STALL_THRESHOLD" ]
}

RESET_SCANOUT() {
	READ_VAR SCANOUT_MMU "device" "screen/scanout_mmu"
	READ_VAR SCANOUT_RESET "device" "screen/scanout_reset"
	[ -n "$SCANOUT_MMU" ] && [ -n "$SCANOUT_RESET" ] || return 1

	MMU_TABLE=$(devmem "${SCANOUT_MMU%% *}" 32) || return 1
	[ $((MMU_TABLE)) -ne 0 ] || return 1

	RESET_REGISTER=${SCANOUT_RESET%% *}
	for RESET_VALUE in ${SCANOUT_RESET#* }; do
		devmem "$RESET_REGISTER" 32 "$RESET_VALUE"
	done

	for MMU in $SCANOUT_MMU; do
		devmem "$MMU" 32 "$MMU_TABLE"
		devmem $((MMU + MMU_COMMAND)) 32 "$MMU_ZAP_CACHE"
		devmem $((MMU + MMU_INT_MASK)) 32 "$MMU_INT_ALL"
		devmem $((MMU + MMU_AUTO_GATING)) 32 "$MMU_GATING_VALUE"
		devmem $((MMU + MMU_COMMAND)) 32 "$MMU_ENABLE_PAGING"
	done
}

WAIT_FOR_PANEL() {
	ATTEMPT=0
	while [ "$ATTEMPT" -lt "$READY_ATTEMPTS" ]; do
		[ -w "$FB_BLANK" ] && return 0
		ATTEMPT=$((ATTEMPT + 1))
		sleep "$READY_DELAY"
	done

	return 1
}

RECOVER() {
	if ! WAIT_FOR_PANEL; then
		TRACE "panel framebuffer did not become ready"
		LOG_WARN "$0" 0 "DISPLAY" "Panel framebuffer did not become ready for handover observation"
		return 0
	fi
	TRACE "observing panel handover"

	if ! VOP_STALLED; then
		TRACE "panel handover scanout is stable"
		return 0
	fi

	ATTEMPT=0
	while [ "$ATTEMPT" -lt "$RESET_ATTEMPTS" ]; do
		ATTEMPT=$((ATTEMPT + 1))
		RESET_SCANOUT || break
		VOP_STALLED && continue

		TRACE "scanout restarted after a stuck memory read (attempt $ATTEMPT)"
		LOG_WARN "$0" 0 "DISPLAY" "Scanout restarted after a stuck memory read"
		return 0
	done

	TRACE "scanout is still stuck"
	LOG_WARN "$0" 0 "DISPLAY" "Scanout is still stuck after a memory read stopped"
	return 0
}

case "$1" in
	recover) RECOVER ;;
	*)
		printf 'Usage: %s recover\n' "$0" >&2
		exit 1
		;;
esac
