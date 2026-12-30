#!/bin/sh

KERNEL_DRIVER=/sys/bus/usb/drivers/btusb
MAKER_DRIVER=/sys/bus/usb/drivers/rtk_btusb
MAKER_GADGET=/sys/kernel/config/usb_gadget/rockchip
MAKER_ADB=/dev/usb-ffs/adb

[ "$1" = load ] || exit 0

if [ -d "$MAKER_GADGET" ]; then
	printf '\n' >"$MAKER_GADGET/UDC" 2>/dev/null
	umount "$MAKER_ADB" 2>/dev/null
	rm -f "$MAKER_GADGET"/os_desc/*.* "$MAKER_GADGET"/configs/*/f-*
	rmdir "$MAKER_GADGET"/configs/*/strings/* "$MAKER_GADGET"/configs/* \
		"$MAKER_GADGET"/functions/* "$MAKER_GADGET"/strings/* "$MAKER_GADGET" 2>/dev/null
fi

[ -d "$MAKER_DRIVER" ] || exit 0

for PORT in "$KERNEL_DRIVER"/*:*; do
	[ -e "$PORT" ] || continue
	PORT=${PORT##*/}
	printf '%s' "$PORT" >"$KERNEL_DRIVER/unbind"
	printf '%s' "$PORT" >"$MAKER_DRIVER/bind" 2>/dev/null || printf '%s' "$PORT" >"$KERNEL_DRIVER/bind"
done
