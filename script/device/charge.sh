#!/bin/sh

. /opt/muos/script/var/boot.sh
. /opt/muos/script/var/display.sh

BOOT_MODE=$(GET_VAR "device" "battery/boot_mode")
FACTORY_RESET=$(GET_VAR "config" "boot/factory_reset")
DEBUGFS=$(GET_VAR "device" "board/debugfs")
GOVERNOR=$(GET_VAR "device" "cpu/governor")
LED=$(GET_VAR "device" "led/normal")
EXIT_STATUS_FILE="/tmp/charger_exit"

CHARGER_BOOT() {
	case "$BOOT_MODE" in
		'') return 1 ;;
		i2c:*)
			I2C_SPEC=${BOOT_MODE#i2c:}
			I2C_BUS=${I2C_SPEC%%:*}
			I2C_SPEC=${I2C_SPEC#*:}
			I2C_ADDR=${I2C_SPEC%%:*}
			I2C_SPEC=${I2C_SPEC#*:}
			I2C_REG=${I2C_SPEC%%:*}
			I2C_MASK=${I2C_SPEC#*:}
			I2C_VALUE=$(i2cget -f -y "$I2C_BUS" "$I2C_ADDR" "$I2C_REG" 2>/dev/null) || return 1
			[ $((I2C_VALUE & I2C_MASK)) -ne 0 ]
			;;
		*)
			[ -r "$BOOT_MODE" ] && read -r MODE <"$BOOT_MODE" && [ "$MODE" -eq 1 ]
			;;
	esac
}

if CHARGER_BOOT && [ "$FACTORY_RESET" -eq 0 ]; then
	LED_CONTROL_CHANGE off

	[ "$DEBUGFS" -eq 1 ] && mount -t debugfs debugfs /sys/kernel/debug

	echo "powersave" >"$GOVERNOR"
	EXEC_MUX "" "muxcharge"

	[ "$(cat "$EXIT_STATUS_FILE" 2>/dev/null)" = 1 ] && /opt/muos/script/system/halt.sh poweroff

	echo "performance" >"$GOVERNOR"
	echo 1 >"$LED"
fi
