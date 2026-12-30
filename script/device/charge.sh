#!/bin/sh

. /opt/muos/script/var/boot.sh
. /opt/muos/script/var/display.sh

READ_VAR BOOT_MODE "device" "battery/boot_mode"
READ_VAR FACTORY_RESET "config" "boot/factory_reset"
READ_VAR DEBUGFS "device" "board/debugfs"
READ_VAR GOVERNOR "device" "cpu/governor"
READ_VAR LED "device" "led/normal"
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
		cmdline:*)
			read -r CMDLINE </proc/cmdline
			case " $CMDLINE " in *" ${BOOT_MODE#cmdline:} "*) return 0 ;; esac
			return 1
			;;
		*)
			[ -r "$BOOT_MODE" ] && read -r MODE <"$BOOT_MODE" && [ "$MODE" -eq 1 ]
			;;
	esac
}

if CHARGER_BOOT && [ "$FACTORY_RESET" -eq 0 ]; then
	LED_CONTROL_CHANGE off

	[ "$DEBUGFS" -eq 1 ] && mount -t debugfs debugfs /sys/kernel/debug

	/opt/muos/script/system/training.sh &
	echo "powersave" >"$GOVERNOR"
	EXEC_MUX "" "muxcharge"

	[ "$(cat "$EXIT_STATUS_FILE" 2>/dev/null)" = 1 ] && /opt/muos/script/system/halt.sh poweroff

	echo "performance" >"$GOVERNOR"
	[ -z "$LED" ] || echo 1 >"$LED"
fi
