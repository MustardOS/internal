#!/bin/sh

G350_SUSPEND_DEBUG="/opt/muos/config/g350-suspend-debug"

SUSPEND_HOOK_PREPARE_WAKE() {
	[ "${SUSPEND_TEST_ACTIVE:-0}" -eq 1 ] || [ -r "$G350_SUSPEND_DEBUG" ] || return 0
	G350_PMIC_PATH=/sys/devices/platform/ff180000.i2c/i2c-0/0-0020

	G350_CONSOLE_SUSPEND_OLD=
	G350_PRINTK_OLD=
	[ -r /sys/module/printk/parameters/console_suspend ] && \
		IFS= read -r G350_CONSOLE_SUSPEND_OLD </sys/module/printk/parameters/console_suspend
	[ -r /proc/sys/kernel/printk ] && IFS= read -r G350_PRINTK_OLD </proc/sys/kernel/printk

	# The G350 ships with an old crappy 4.4 kernel. Serialising the device PM
	# avoids dependency races during suspend or resume, while the extra PM output
	# is captured by the device tree console if the kernel never returns properly...
	[ -w /sys/power/pm_async ] && printf '%s' 0 >/sys/power/pm_async
	[ -w /sys/power/pm_print_times ] && printf '%s' 1 >/sys/power/pm_print_times
	[ -w /sys/module/printk/parameters/console_suspend ] && \
		printf '%s' N >/sys/module/printk/parameters/console_suspend
	[ -w /proc/sys/kernel/printk ] && printf '%s\n' '8 4 1 7' >/proc/sys/kernel/printk

	for G350_WAKE_CONTROL in \
		"$G350_PMIC_PATH"/power/wakeup \
		"$G350_PMIC_PATH"/*/power/wakeup \
		"$G350_PMIC_PATH"/input/*/device/power/wakeup \
		/sys/devices/platform/ff180000.i2c/power/wakeup \
		/sys/devices/platform/ff040000.gpio/power/wakeup; do
		[ -w "$G350_WAKE_CONTROL" ] && printf '%s' enabled >"$G350_WAKE_CONTROL"
	done
}

SUSPEND_HOOK_RESTORE() {
	[ -n "$G350_CONSOLE_SUSPEND_OLD" ] && \
		[ -w /sys/module/printk/parameters/console_suspend ] && \
		printf '%s' "$G350_CONSOLE_SUSPEND_OLD" >/sys/module/printk/parameters/console_suspend
	[ -n "$G350_PRINTK_OLD" ] && [ -w /proc/sys/kernel/printk ] && \
		printf '%s\n' "$G350_PRINTK_OLD" >/proc/sys/kernel/printk
}

SUSPEND_HOOK_PREPARE_TEST() {
	SUSPEND_TEST_ACTIVE=0
	G350_INITCALL_DEBUG_OLD=
	G350_PM_TEST_REQUEST=/opt/muos/config/g350-pm-test
	G350_PM_TEST_RUNNING=/opt/muos/config/g350-pm-test.running

	[ -r "$G350_PM_TEST_REQUEST" ] || return 0
	[ -w /sys/power/pm_test ] || {
		mv "$G350_PM_TEST_REQUEST" /opt/muos/config/g350-pm-test.unsupported
		return 1
	}

	G350_PM_TEST_LEVEL=
	IFS= read -r G350_PM_TEST_LEVEL <"$G350_PM_TEST_REQUEST" || return 1
	case "$G350_PM_TEST_LEVEL" in
		freezer | devices | platform | processors | core) ;;
		*)
			mv "$G350_PM_TEST_REQUEST" /opt/muos/config/g350-pm-test.invalid
			return 1
			;;
	esac

	mv "$G350_PM_TEST_REQUEST" "$G350_PM_TEST_RUNNING"
	printf '%s' "$G350_PM_TEST_LEVEL" >/sys/power/pm_test

	G350_INITCALL_DEBUG_PATH=/sys/module/kernel/parameters/initcall_debug

	if [ -r "$G350_INITCALL_DEBUG_PATH" ]; then
		IFS= read -r G350_INITCALL_DEBUG_OLD <"$G350_INITCALL_DEBUG_PATH"
	fi

	[ -w "$G350_INITCALL_DEBUG_PATH" ] && printf '%s' Y >"$G350_INITCALL_DEBUG_PATH"

	SUSPEND_STATE=mem
	SUSPEND_TEST_ACTIVE=1

	sync
}

SUSPEND_HOOK_COMPLETE_TEST() {
	[ "$SUSPEND_TEST_ACTIVE" -eq 1 ] || return 0

	printf '%s' none >/sys/power/pm_test
	[ -n "$G350_INITCALL_DEBUG_OLD" ] && [ -w "$G350_INITCALL_DEBUG_PATH" ] && printf '%s' "$G350_INITCALL_DEBUG_OLD" >"$G350_INITCALL_DEBUG_PATH"

	mv "$G350_PM_TEST_RUNNING" "/opt/muos/config/g350-pm-test.$1"
}

# We'll keep a log of this until we figure out why the fuck it isn't waking up properly.
SUSPEND_HOOK_LOG() {
	[ -r "$G350_SUSPEND_DEBUG" ] || [ "${SUSPEND_TEST_ACTIVE:-0}" -eq 1 ] || return 0
	G350_PMIC_PATH=/sys/devices/platform/ff180000.i2c/i2c-0/0-0020

	{
		printf '\nphase=%s uptime=' "$1"
		cat /proc/uptime

		printf 'state=%s supported=' "$SUSPEND_STATE"
		cat /sys/power/state

		if [ -r /sys/power/pm_test ]; then
			printf 'pm_test='
			cat /sys/power/pm_test
		fi

		for G350_WAKE_CONTROL in \
			"$G350_PMIC_PATH"/power/wakeup \
			"$G350_PMIC_PATH"/*/power/wakeup \
			"$G350_PMIC_PATH"/input/*/device/power/wakeup \
			/sys/devices/platform/ff180000.i2c/power/wakeup \
			/sys/devices/platform/ff040000.gpio/power/wakeup; do
			[ -r "$G350_WAKE_CONTROL" ] || continue
			printf 'wakeup[%s]=' "$G350_WAKE_CONTROL"
			cat "$G350_WAKE_CONTROL"
		done

		grep -E 'rk8xx|rk808|rk817|ff180000|gpio0' /proc/interrupts 2>/dev/null || :
		grep -E 'rk8xx|rk808|rk817|ff180000|gpio0' /sys/kernel/debug/wakeup_sources 2>/dev/null || :
	} >>/opt/muos/config/g350-suspend.log 2>&1

	sync
}
