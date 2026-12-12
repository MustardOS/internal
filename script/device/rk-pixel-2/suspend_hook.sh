#!/bin/sh

# Pixel 2: no backlight level goes dark on this panel, so the whole display
# pipeline is switched off while asleep. panel-off.ko runs the DRM suspend
# helper when loaded and the resume helper when unloaded (see
# device/rk-pixel-2/module/README.md). DRM clients are stopped around the
# change because a commit against a suspended pipeline fails.
SUSPEND_HOOK_DISPLAY() {
	# Same kernel build guard as the power key module in module.sh
	PANEL_OFF_BUILD="#4 SMP Sun Jun 7 23:27:50 EDT 2026"
	PANEL_OFF_KO="/opt/muos/device/module/panel-off.ko"
	[ "$(uname -v)" = "$PANEL_OFF_BUILD" ] && [ -f "$PANEL_OFF_KO" ] || return 0

	DRM_CLIENTS=$(pidof muxfrontend muxretro retroarch)
	[ -n "$DRM_CLIENTS" ] && kill -STOP $DRM_CLIENTS

	case "$1" in
		off) grep -q '^panel_off ' /proc/modules || insmod "$PANEL_OFF_KO" ;;
		on) grep -q '^panel_off ' /proc/modules && rmmod panel_off ;;
	esac

	# On the way down mususpend quiesces these itself, so only resume on the way back
	[ "$1" = on ] && [ -n "$DRM_CLIENTS" ] && kill -CONT $DRM_CLIENTS
	return 0
}

# Pixel 2 host port (WiFi dongle). VBUS stays on through mem and the dongle,
# its driver already unloaded by the network stop, keeps drawing. Drop VBUS
# by forcing the phy to peripheral, and unbind dwc2: left bound in device mode
# across mem it never goes back to host. On wake, back to otg and bind fresh.
SUSPEND_HOOK_USB() {
	PIXEL2_PHY=/sys/devices/platform/ff2c0000.syscon/ff2c0000.syscon:usb2-phy@100
	PIXEL2_DWC2=/sys/bus/platform/drivers/dwc2

	case "$1" in
		off)
			PIXEL2_USB_HOST=0
			grep -qs '^USB-HOST=1' "$PIXEL2_PHY"/extcon/extcon*/state || return 0
			# The role change re-runs charger detection, and an ac/usb wakeup
			# event during the freeze aborts the suspend
			for PIXEL2_SUPPLY in ac usb; do
				echo disabled >"/sys/class/power_supply/$PIXEL2_SUPPLY/power/wakeup"
			done
			echo peripheral >"$PIXEL2_PHY/otg_mode"
			sleep 1
			echo ff300000.usb >"$PIXEL2_DWC2/unbind"
			PIXEL2_USB_HOST=1
			;;
		on)
			[ "${PIXEL2_USB_HOST:-0}" -eq 1 ] || return 0
			PIXEL2_USB_HOST=0
			for PIXEL2_SUPPLY in ac usb; do
				echo enabled >"/sys/class/power_supply/$PIXEL2_SUPPLY/power/wakeup"
			done
			echo otg >"$PIXEL2_PHY/otg_mode"
			echo ff300000.usb >"$PIXEL2_DWC2/bind"
			PIXEL2_USB_WAIT && return 0

			echo ff300000.usb >"$PIXEL2_DWC2/unbind"
			sleep 1
			echo ff300000.usb >"$PIXEL2_DWC2/bind"
			PIXEL2_USB_WAIT
			;;
	esac
	return 0
}

# Up to 10 s for the dongle to enumerate, so the network start finds it
PIXEL2_USB_WAIT() {
	PIXEL2_WAIT=0
	while [ "$PIXEL2_WAIT" -lt 100 ]; do
		[ -e /sys/bus/usb/devices/1-1 ] && return 0
		PIXEL2_WAIT=$((PIXEL2_WAIT + 1))
		sleep 0.1
	done
	return 1
}
