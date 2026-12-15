#!/bin/sh

[ -n "$MUOS_DISPLAY_LOADED" ] || . /opt/muos/script/var/display.sh

READ_VAR RUMBLE_PIN "device" "board/rumble"

READ_VAR RUMBLE_SETTING "config" "settings/advanced/rumble"

DO_START() {
	READ_VAR RUMBLE_GPIO_DIR "device" "board/rumble_gpio_dir"
	case "$RUMBLE_GPIO_DIR:$RUMBLE_PIN" in
		out:/sys/class/gpio/gpio*/value)
			RUMBLE_GPIO=${RUMBLE_PIN%/value}
			[ -e "$RUMBLE_GPIO" ] || printf "%s" "${RUMBLE_GPIO#/sys/class/gpio/gpio}" >/sys/class/gpio/export
			printf "out" >"$RUMBLE_GPIO/direction"
			printf "0" >"$RUMBLE_PIN"
			;;
		low:/sys/class/gpio/gpio*/value)
			RUMBLE_GPIO=${RUMBLE_PIN%/value}
			[ -d "$RUMBLE_GPIO" ] || printf '%s' "${RUMBLE_GPIO#/sys/class/gpio/gpio}" >/sys/class/gpio/export 2>/dev/null
			[ ! -d "$RUMBLE_GPIO" ] || printf '%s' low >"$RUMBLE_GPIO/direction"
			;;
	esac

	read -r RUMBLE_PWM_CHIP RUMBLE_PWM_PERIOD <<EOF
$(GET_VAR "device" "board/rumble_pwm")
EOF
	if [ -n "$RUMBLE_PWM_CHIP" ]; then
		RUMBLE_PWM=/sys/class/pwm/$RUMBLE_PWM_CHIP
		[ -e "$RUMBLE_PWM/pwm0" ] || printf "0" >"$RUMBLE_PWM/export"
		printf "%s" "$RUMBLE_PWM_PERIOD" >"$RUMBLE_PWM/pwm0/period"
		printf "%s" "$RUMBLE_PWM_PERIOD" >"$RUMBLE_PWM/pwm0/duty_cycle"
		printf "1" >"$RUMBLE_PWM/pwm0/enable"
	fi

	LOG_INFO "$0" 0 "BOOTING" "Device Rumble Check"
	READ_VAR DEVICE_BOARD_RUMBLE_QUIET_BOOT "device" "board/rumble_quiet_boot"
	[ "$DEVICE_BOARD_RUMBLE_QUIET_BOOT" = 1 ] && return 0
	case "$RUMBLE_SETTING" in
		1 | 4 | 5) RUMBLE "$RUMBLE_PIN" 0.3 ;;
	esac
}

case "$1" in
	start)
		DO_START
		;;
	stop)
		# GPIO and PWM state is not reversible at runtime
		;;
	restart)
		DO_START
		;;
	*)
		printf "Usage: %s {start|stop|restart}\n" "$0" >&2
		exit 1
		;;
esac
