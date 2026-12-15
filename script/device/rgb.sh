#!/bin/sh

. /opt/muos/script/var/config.sh
READ_VAR CONFIG_BOOT_DEVICE_MODE "config" "boot/device_mode"
[ "$CONFIG_BOOT_DEVICE_MODE" -eq 1 ] && exit 0

LED_SYSFS="/sys/class/led_anim"
SERIAL_DEVICE="/dev/ttyS5"
MCU_PWR="/sys/class/power_supply/axp2202-battery/mcu_pwr"

BACKEND="AUTO" # AUTO | SYSFS | SERIAL

PID_FILE="$MUOS_RUN_DIR/rgb.pid"
DEFAULT_INTERVAL_MS=50

FLAG_DUR_ALL=""

FLAG_DUR_L=""
FLAG_DUR_R=""
FLAG_DUR_M=""

FLAG_DUR_F1=""
FLAG_DUR_F2=""

FLAG_CYC_ALL=""

FLAG_CYC_L=""
FLAG_CYC_R=""
FLAG_CYC_M=""

FLAG_CYC_F1=""
FLAG_CYC_F2=""

USAGE() {
	printf "%s\n" \
		"Usage:
  $0 [-b auto|sysfs|serial] [--dur MS] [--dur-l MS] [--dur-r MS] [--dur-m MS] [--dur-f1 MS] [--dur-f2 MS] \\
     [--cycles N] [--cycles-l N] [--cycles-r N] [--cycles-m N] [--cycles-f1 N] [--cycles-f2 N] \\
     <mode> <brightness> [args...]
  $0 service {start|stop|status|restart} [...]

Backends:
  SYSFS  : /sys/class/led_anim
  SERIAL : /dev/ttyS5
  AUTO   : default (prefers SYSFS if present, else SERIAL)

SYSFS:
  Modes      : 1=static, 2=breath fast, 3=breath med, 4=breath slow, 5=blink1, 6=blink2, 7=blink3, 8=linear, 9=sniff
  Brightness : 0-60 (clamped)
  Args:
    <L_r> <L_g> <L_b> [<R_r> <R_g> <R_b>] [M_r M_g M_b] [F1_r F1_g F1_b] [F2_r F2_g F2_b]
  Options:
    --dur, --dur-l, --dur-r, --dur-m, --dur-f1, --dur-f2         (default 1000 ms)
    --cycles, --cycles-l, --cycles-r, --cycles-m, --cycles-f1, --cycles-f2   (default -1)

SERIAL:
  Modes      : 1=solid, 2=breath fast, 3=breath med, 4=breath slow, 5=mono rainbow, 6=multi rainbow
  Brightness : 0-255 (clamped)
  Mode 1     : <right_r> <right_g> <right_b> <left_r> <left_g> <left_b>
  Modes 2-4  : <r> <g> <b>
  Modes 5-6  : <speed 0-255>
  Randomise  : use service:  $0 service start [-b serial|auto] 1 <brightness> random [interval_ms]"
}

CLAMP() {
	V=$1

	MIN=$2
	MAX=$3

	[ "$V" -lt "$MIN" ] && V=$MIN
	[ "$V" -gt "$MAX" ] && V=$MAX

	printf "%d" "$V"
}

CLAMP_RGB() {
	CLAMP "$1" 0 255
}

TO_HEX3() {
	printf "%02X%02X%02X" "$1" "$2" "$3"
}

EFFECT_MAP_SYSFS() {
	case "$1" in
		1) printf "%d" 4 ;; # static
		2) printf "%d" 2 ;; # breath fast duration 3000
		3) printf "%d" 2 ;; # breath med  duration 5000
		4) printf "%d" 2 ;; # breath slow duration 10000
		5) printf "%d" 5 ;; # blink1
		6) printf "%d" 6 ;; # blink2
		7) printf "%d" 7 ;; # blink3
		8) printf "%d" 1 ;; # linear
		9) printf "%d" 3 ;; # sniff
		*) return 1 ;;
	esac
}

DURATION_MAP_SYSFS() {
	case "$1" in
		2) printf "%d" 3000 ;; # breath fast duration 3000
		3) printf "%d" 5000 ;; # breath med  duration 5000
		4) printf "%d" 10000 ;; # breath slow duration 10000
		*) printf "%d" "$2" ;; # fallback to second arg
	esac
}

DETECT_BACKEND() {
	if [ "$BACKEND" = "AUTO" ]; then
		if [ -d "$LED_SYSFS" ]; then
			BACKEND="SYSFS"
		elif [ -c "$SERIAL_DEVICE" ]; then
			BACKEND="SERIAL"
		else
			printf "Error: no supported LED backend found (missing %s and %s)\n" "$LED_SYSFS" "$SERIAL_DEVICE" >&2
			exit 1
		fi
	fi
}

SLEEP_MS() {
	MS=$1
	sleep "$(printf "%d.%03d" "$((MS / 1000))" "$((MS % 1000))")"
}

IS_PID_ALIVE() {
	PID=$1
	[ -n "$PID" ] && kill -0 "$PID" 2>/dev/null
}

READ_PID() {
	[ -f "$PID_FILE" ] && awk 'NF{print $1; exit}' "$PID_FILE"
}

WRITE_PID() {
	printf "%s\n" "$1" >"$PID_FILE"
}

CLEAR_PID() {
	rm -f "$PID_FILE"
}

CHECKSUM_U8() {
	SUM=0
	for B in "$@"; do
		SUM=$(((SUM + B) & 255))
	done
	printf "%d" "$SUM"
}

SERIAL_WRITE() {
	# argv are decimal bytes 0..255; convert to a single escaped string then output as raw bytes
	printf '%b' "$(printf '\\x%02X' "$@")" >"$SERIAL_DEVICE"
}

SERIAL_PREPARE() {
	[ -w "$MCU_PWR" ] && printf "1\n" >"$MCU_PWR"
	stty -F "$SERIAL_DEVICE" 115200 cs8 -parenb -cstopb -opost -isig -icanon -echo 2>/dev/null

	# Small warm-up so first frame is not lost
	sleep 0.1
}

SERIAL_SEND_MODE1_COLORS() {
	# Args: <brightness> <RR> <RG> <RB> <LR> <LG> <LB>
	BRI=$(CLAMP "$1" 0 255)

	RR=$(CLAMP_RGB "$2")
	RG=$(CLAMP_RGB "$3")
	RB=$(CLAMP_RGB "$4")

	LR=$(CLAMP_RGB "$5")
	LG=$(CLAMP_RGB "$6")
	LB=$(CLAMP_RGB "$7")

	set -- 1 "$BRI"

	I=0
	while [ "$I" -lt 8 ]; do
		set -- "$@" "$RR" "$RG" "$RB"
		I=$((I + 1))
	done

	I=0
	while [ "$I" -lt 8 ]; do
		set -- "$@" "$LR" "$LG" "$LB"
		I=$((I + 1))
	done

	CHK=$(CHECKSUM_U8 "$@")

	[ "${RGB_DEBUG:-0}" -eq 1 ] && {
		printf 'TX:' >&2
		for X in "$@" "$CHK"; do printf ' %02X' "$X" >&2; done
		printf '\n' >&2
	}

	SERIAL_WRITE "$@" "$CHK"
}

SERIAL_RANDOMISE_DAEMON() {
	BRI=$1
	IMS=$2

	DETECT_BACKEND

	if [ "$BACKEND" != "SERIAL" ]; then
		printf "Error: random requires SERIAL backend.\n" >&2
		return 1
	fi

	SERIAL_PREPARE
	trap 'exit 0' INT TERM

	while :; do
		RANDOM_VALUES=$(od -An -N6 -tu1 /dev/urandom 2>/dev/null) || continue
		read -r RR RG RB LR LG LB <<-EOF
		$RANDOM_VALUES
		EOF
		case "$RR:$RG:$RB:$LR:$LG:$LB" in *[!0-9:]* | *::* | :* | *:) continue ;; esac

		SERIAL_SEND_MODE1_COLORS "$BRI" "$RR" "$RG" "$RB" "$LR" "$LG" "$LB"
		SLEEP_MS "$IMS"
	done
}

SYSFS_HAS() {
	[ -w "$LED_SYSFS/$1" ]
}

SYSFS_WRITE() {
	P="$LED_SYSFS/$1"
	V=$2
	[ -w "$P" ] && printf "%s\n" "$V" >"$P"
}

LED_IS_GRB() {
	READ_VAR DEVICE_LED_CHANNEL_ORDER "device" "led/channel_order"
	[ "$DEVICE_LED_CHANNEL_ORDER" = grb ]
}

SCALE_CHANNEL() {
	V=$(CLAMP_RGB "$1")
	BRI_RAW=$(CLAMP "$2" 0 255)
	printf "%d" "$(((V * BRI_RAW) / 255))"
}

# The brick pro is a special little fella...
WRITE_RAW_ZONE_FRAME() {
	RS1R=$1
	RS1G=$2
	RS1B=$3

	RS2R=$4
	RS2G=$5
	RS2B=$6

	SHL1R=$7
	SHL1G=$8
	SHL1B=$9

	shift 9

	SHL2R=$1
	SHL2G=$2
	SHL2B=$3

	SHR2R=$4
	SHR2G=$5
	SHR2B=$6

	SHR1R=$7
	SHR1G=$8
	SHR1B=$9

	FRAME=""
	READ_VAR ZONE_FRAME "device" "led/zone_frame"
	set -- $ZONE_FRAME
	ZONE_COUNT=${1:-0}
	[ "$#" -gt 0 ] && shift
	I=0
	while [ "$I" -lt "$ZONE_COUNT" ]; do
		F="000000"
		for ZONE_SLOT in "$@"; do
			[ "${ZONE_SLOT%%:*}" = "$I" ] || continue
			ZONE_REST=${ZONE_SLOT#*:}
			ZONE_NAME=${ZONE_REST%%:*}
			ZONE_ORDER=${ZONE_REST#*:}
			eval "ZR=\${${ZONE_NAME}R} ZG=\${${ZONE_NAME}G} ZB=\${${ZONE_NAME}B}"
			case "$ZONE_ORDER" in
				grb) F=$(TO_HEX3 "$ZG" "$ZR" "$ZB") ;;
				*) F=$(TO_HEX3 "$ZR" "$ZG" "$ZB") ;;
			esac
		done
		FRAME="${FRAME}${F} "
		I=$((I + 1))
	done

	SYSFS_WRITE "frame_hex" "$FRAME"
}

APPLY_SYSFS() {
	MODE=$1
	BRI_RAW=$2
	BRI=$(($2 * 60 / 255))
	shift 2

	case "$MODE" in 1 | 2 | 3 | 4 | 5 | 6 | 7) : ;; *)
		printf "Invalid mode for SYSFS: %s (1-7)\n" "$MODE" >&2
		exit 1
		;;
	esac

	BRI=$(CLAMP "$BRI" 0 60)

	LR=$1
	LG=$2
	LB=$3

	RR=${4:-$LR}
	RG=${5:-$LG}
	RB=${6:-$LB}

	MR=${7:-$LR}
	MG=${8:-$LG}
	MB=${9:-$LB}

	F1R=${10:-$LR}
	F1G=${11:-$LG}
	F1B=${12:-$LB}

	F2R=${13:-$RR}
	F2G=${14:-$RG}
	F2B=${15:-$RB}

	# Right stick (two arcs) and the four shoulder button LEDs only reached
	# via WRITE_RAW_ZONE_FRAME on the brick-pro. Same fallback convention as
	# the zones above.  So RS1 mirrors R, RS2 mirrors RS1, the left shoulder
	# pair mirrors F1, the right shoulder pair mirrors F2. Mmm confusing!
	RS1R=${16:-$RR}
	RS1G=${17:-$RG}
	RS1B=${18:-$RB}

	RS2R=${19:-$RS1R}
	RS2G=${20:-$RS1G}
	RS2B=${21:-$RS1B}

	SHL1R=${22:-$F1R}
	SHL1G=${23:-$F1G}
	SHL1B=${24:-$F1B}

	SHL2R=${25:-$SHL1R}
	SHL2G=${26:-$SHL1G}
	SHL2B=${27:-$SHL1B}

	SHR2R=${28:-$F2R}
	SHR2G=${29:-$F2G}
	SHR2B=${30:-$F2B}

	SHR1R=${31:-$SHR2R}
	SHR1G=${32:-$SHR2G}
	SHR1B=${33:-$SHR2B}

	if [ -z "$LR" ] || [ -z "$LG" ] || [ -z "$LB" ] || [ -z "$RR" ] || [ -z "$RG" ] || [ -z "$RB" ]; then
		printf "SYSFS usage:\n  %s -b sysfs [--dur ...] [--cycles ...] <mode 1-7> <brightness 0-60> \\\n    <L_r L_g L_b> <R_r R_g R_b> [M_r M_g M_b] [F1_r F1_g F1_b] [F2_r F2_g F2_b]\n" "$0" >&2
		exit 1
	fi

	LR=$(CLAMP_RGB "$LR")
	LG=$(CLAMP_RGB "$LG")
	LB=$(CLAMP_RGB "$LB")

	RR=$(CLAMP_RGB "$RR")
	RG=$(CLAMP_RGB "$RG")
	RB=$(CLAMP_RGB "$RB")

	MR=$(CLAMP_RGB "$MR")
	MG=$(CLAMP_RGB "$MG")
	MB=$(CLAMP_RGB "$MB")

	F1R=$(CLAMP_RGB "$F1R")
	F1G=$(CLAMP_RGB "$F1G")
	F1B=$(CLAMP_RGB "$F1B")

	F2R=$(CLAMP_RGB "$F2R")
	F2G=$(CLAMP_RGB "$F2G")
	F2B=$(CLAMP_RGB "$F2B")

	# Hex strings (driver expects trailing space!)
	if LED_IS_GRB; then
		HEX_L=$(TO_HEX3 "$LG" "$LR" "$LB")
		HEX_R=$(TO_HEX3 "$RG" "$RR" "$RB")
	else
		HEX_L=$(TO_HEX3 "$LR" "$LG" "$LB")
		HEX_R=$(TO_HEX3 "$RR" "$RG" "$RB")
	fi
	HEX_L_SP="${HEX_L} "
	HEX_R_SP="${HEX_R} "

	HEX_M=$(TO_HEX3 "$MR" "$MG" "$MB")
	HEX_M_SP="${HEX_M} "

	HEX_F1=$(TO_HEX3 "$F1R" "$F1G" "$F1B")
	HEX_F1_SP="${HEX_F1} "

	HEX_F2=$(TO_HEX3 "$F2R" "$F2G" "$F2B")
	HEX_F2_SP="${HEX_F2} "

	EFFECT=$(EFFECT_MAP_SYSFS "$MODE") || {
		printf "Bad mode mapping.\n" >&2
		exit 1
	}

	SYSFS_WRITE "max_scale" "$BRI"

	if [ "$HEX_L" = "$HEX_R" ] && SYSFS_HAS "effect_rgb_hex_lr"; then
		SYSFS_WRITE "effect_rgb_hex_lr" "$HEX_L_SP"
	else
		SYSFS_WRITE "effect_rgb_hex_l" "$HEX_L_SP"
		SYSFS_WRITE "effect_rgb_hex_r" "$HEX_R_SP"
	fi

	SYSFS_WRITE "effect_rgb_hex_m" "$HEX_M_SP"

	SYSFS_WRITE "effect_rgb_hex_f1" "$HEX_F1_SP"
	SYSFS_WRITE "effect_rgb_hex_f2" "$HEX_F2_SP"

	DUR_ALL=${FLAG_DUR_ALL:-${LED_DUR:-1000}}
	DUR_ALL=$(DURATION_MAP_SYSFS "$MODE" "$DUR_ALL")

	DUR_LV=${FLAG_DUR_L:-${LED_DUR_L:-$DUR_ALL}}
	DUR_RV=${FLAG_DUR_R:-${LED_DUR_R:-$DUR_ALL}}
	DUR_MV=${FLAG_DUR_M:-${LED_DUR_M:-$DUR_ALL}}

	DUR_F1V=${FLAG_DUR_F1:-${LED_DUR_F1:-$DUR_ALL}}
	DUR_F2V=${FLAG_DUR_F2:-${LED_DUR_F2:-$DUR_ALL}}

	CYC_ALL=${FLAG_CYC_ALL:-${LED_CYCLES:--1}}

	CYC_LV=${FLAG_CYC_L:-${LED_CYCLES_L:-$CYC_ALL}}
	CYC_RV=${FLAG_CYC_R:-${LED_CYCLES_R:-$CYC_ALL}}
	CYC_MV=${FLAG_CYC_M:-${LED_CYCLES_M:-$CYC_ALL}}

	CYC_F1V=${FLAG_CYC_F1:-${LED_CYCLES_F1:-$CYC_ALL}}
	CYC_F2V=${FLAG_CYC_F2:-${LED_CYCLES_F2:-$CYC_ALL}}

	if SYSFS_HAS "effect_duration_lr" && [ "$DUR_LV" = "$DUR_RV" ]; then
		SYSFS_WRITE "effect_duration_lr" "$DUR_LV"
	else
		SYSFS_WRITE "effect_duration_l" "$DUR_LV"
		SYSFS_WRITE "effect_duration_r" "$DUR_RV"
	fi

	SYSFS_WRITE "effect_duration_m" "$DUR_MV"
	SYSFS_WRITE "effect_duration_f1" "$DUR_F1V"
	SYSFS_WRITE "effect_duration_f2" "$DUR_F2V"

	if SYSFS_HAS "effect_cycles_lr" && [ "$CYC_LV" = "$CYC_RV" ]; then
		SYSFS_WRITE "effect_cycles_lr" "$CYC_LV"
	else
		SYSFS_WRITE "effect_cycles_l" "$CYC_LV"
		SYSFS_WRITE "effect_cycles_r" "$CYC_RV"
	fi

	SYSFS_WRITE "effect_cycles_m" "$CYC_MV"
	SYSFS_WRITE "effect_cycles_f1" "$CYC_F1V"
	SYSFS_WRITE "effect_cycles_f2" "$CYC_F2V"

	if [ "$HEX_L" = "$HEX_R" ] && SYSFS_HAS "effect_lr"; then
		SYSFS_WRITE "effect_lr" "$EFFECT"
	else
		SYSFS_WRITE "effect_l" "$EFFECT"
		SYSFS_WRITE "effect_r" "$EFFECT"
	fi

	SYSFS_WRITE "effect_m" "$EFFECT"
	SYSFS_WRITE "effect_f1" "$EFFECT"
	SYSFS_WRITE "effect_f2" "$EFFECT"

	SYSFS_WRITE "effect_enable" "1"

	READ_VAR DEVICE_LED_ZONE_FRAME "device" "led/zone_frame"
	if [ -n "$DEVICE_LED_ZONE_FRAME" ]; then
		WRITE_RAW_ZONE_FRAME \
			"$(SCALE_CHANNEL "$RS1R" "$BRI_RAW")" "$(SCALE_CHANNEL "$RS1G" "$BRI_RAW")" "$(SCALE_CHANNEL "$RS1B" "$BRI_RAW")" \
			"$(SCALE_CHANNEL "$RS2R" "$BRI_RAW")" "$(SCALE_CHANNEL "$RS2G" "$BRI_RAW")" "$(SCALE_CHANNEL "$RS2B" "$BRI_RAW")" \
			"$(SCALE_CHANNEL "$SHL1R" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHL1G" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHL1B" "$BRI_RAW")" \
			"$(SCALE_CHANNEL "$SHL2R" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHL2G" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHL2B" "$BRI_RAW")" \
			"$(SCALE_CHANNEL "$SHR2R" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHR2G" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHR2B" "$BRI_RAW")" \
			"$(SCALE_CHANNEL "$SHR1R" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHR1G" "$BRI_RAW")" "$(SCALE_CHANNEL "$SHR1B" "$BRI_RAW")"
	fi

	printf "LED mode %s applied (SYSFS)\n" "$MODE"
	printf "Brightness: %s\n" "$BRI"
	printf "Left:   RGB(%s %s %s) = #%s\n" "$LR" "$LG" "$LB" "$HEX_L"
	printf "Right:  RGB(%s %s %s) = #%s\n" "$RR" "$RG" "$RB" "$HEX_R"
	printf "Middle: RGB(%s %s %s) = #%s\n" "$MR" "$MG" "$MB" "$HEX_M"
	printf "F1:     RGB(%s %s %s) = #%s\n" "$F1R" "$F1G" "$F1B" "$HEX_F1"
	printf "F2:     RGB(%s %s %s) = #%s\n" "$F2R" "$F2G" "$F2B" "$HEX_F2"
	printf "Durations ms: L=%s R=%s M=%s F1=%s F2=%s | Cycles: L=%s R=%s M=%s F1=%s F2=%s\n" \
		"$DUR_LV" "$DUR_RV" "$DUR_MV" "$DUR_F1V" "$DUR_F2V" \
		"$CYC_LV" "$CYC_RV" "$CYC_MV" "$CYC_F1V" "$CYC_F2V"
}

APPLY_SERIAL() {
	MODE=$1
	BRI=$2
	shift 2

	case "$MODE" in 1 | 2 | 3 | 4 | 5 | 6) : ;; *)
		printf "Invalid mode for SERIAL: %s (1-6)\n" "$MODE" >&2
		exit 1
		;;
	esac

	BRI=$(CLAMP "$BRI" 0 255)
	SERIAL_PREPARE

	if [ "$MODE" -ge 5 ] && [ "$MODE" -le 6 ]; then
		[ $# -eq 1 ] || {
			printf "SERIAL usage (5-6): %s -b serial <5|6> <brightness> <speed 0-255>\n" "$0" >&2
			exit 1
		}

		SPEED=$(CLAMP "$1" 0 255)
		CHK=$(CHECKSUM_U8 "$MODE" "$BRI" 1 1 "$SPEED")

		[ "${RGB_DEBUG:-0}" -eq 1 ] && {
			printf 'TX:' >&2
			for X in "$MODE" "$BRI" 1 1 "$SPEED" "$CHK"; do printf ' %02X' "$X" >&2; done
			printf '\n' >&2
		}

		SERIAL_WRITE "$MODE" "$BRI" 1 1 "$SPEED" "$CHK"
		printf "LED mode %s set with brightness %s (SERIAL)\n" "$MODE" "$BRI"
	elif [ "$MODE" -eq 1 ] && [ $# -ge 1 ] && [ "$1" = "random" ]; then
		printf "Use service mode for random:\n  %s service start -b serial 1 %s random [interval_ms]\n" "$0" "$BRI" >&2
		exit 1
	elif [ "$MODE" -eq 1 ]; then
		[ $# -eq 6 ] || {
			printf "SERIAL usage (1): %s -b serial 1 <brightness> <right_r> <right_g> <right_b> <left_r> <left_g> <left_b>\n" "$0" >&2
			exit 1
		}

		RR=$(CLAMP_RGB "$1")
		RG=$(CLAMP_RGB "$2")
		RB=$(CLAMP_RGB "$3")

		LR=$(CLAMP_RGB "$4")
		LG=$(CLAMP_RGB "$5")
		LB=$(CLAMP_RGB "$6")

		set -- "$MODE" "$BRI"

		I=0
		while [ "$I" -lt 8 ]; do
			set -- "$@" "$RR" "$RG" "$RB"
			I=$((I + 1))
		done

		I=0
		while [ "$I" -lt 8 ]; do
			set -- "$@" "$LR" "$LG" "$LB"
			I=$((I + 1))
		done

		CHK=$(CHECKSUM_U8 "$@")

		[ "${RGB_DEBUG:-0}" -eq 1 ] && {
			printf 'TX:' >&2
			for X in "$@" "$CHK"; do printf ' %02X' "$X" >&2; done
			printf '\n' >&2
		}

		SERIAL_WRITE "$@" "$CHK"
		printf "LED mode %s set with brightness %s (SERIAL)\n" "$MODE" "$BRI"
	else
		[ $# -eq 3 ] || {
			printf "SERIAL usage (2-4): %s -b serial <2|3|4> <brightness> <r> <g> <b>\n" "$0" >&2
			exit 1
		}

		R=$(CLAMP_RGB "$1")
		G=$(CLAMP_RGB "$2")
		B=$(CLAMP_RGB "$3")

		set -- "$MODE" "$BRI"

		I=0
		while [ "$I" -lt 16 ]; do
			set -- "$@" "$R" "$G" "$B"
			I=$((I + 1))
		done

		CHK=$(CHECKSUM_U8 "$@")

		[ "${RGB_DEBUG:-0}" -eq 1 ] && {
			printf 'TX:' >&2
			for X in "$@" "$CHK"; do printf ' %02X' "$X" >&2; done
			printf '\n' >&2
		}

		SERIAL_WRITE "$@" "$CHK"
		printf "LED mode %s set with brightness %s (SERIAL)\n" "$MODE" "$BRI"
	fi
}

if [ "${1:-}" = "service" ]; then
	SUBCMD=$2
	shift 2
	case "$SUBCMD" in
		start)
			BACKEND="AUTO"
			if [ "${1:-}" = "-b" ]; then
				BACKEND_OPT=$2
				case "$BACKEND_OPT" in
					auto | AUTO) BACKEND="AUTO" ;;
					serial | SERIAL) BACKEND="SERIAL" ;;
					sysfs | SYSFS)
						printf "Error: service random is SERIAL only.\n" >&2
						exit 1
						;;
					*)
						printf "Error: invalid backend '%s'\n" "$BACKEND_OPT" >&2
						exit 1
						;;
				esac
				shift 2
			fi

			if [ $# -lt 3 ] || [ "$1" -ne 1 ] || [ "$3" != "random" ]; then
				printf "Usage: %s service start [-b serial|auto] 1 <brightness> random [interval_ms]\n" "$0" >&2
				exit 1
			fi

			MODE=$1
			BRI=$2

			INTERVAL_MS=${4:-$DEFAULT_INTERVAL_MS}

			case "$BRI" in *[!0-9]* | "")
				printf "Brightness must be numeric.\n" >&2
				exit 1
				;;
			esac

			case "$INTERVAL_MS" in *[!0-9]* | "")
				printf "Interval must be numeric ms.\n" >&2
				exit 1
				;;
			esac

			OLDPID=$(READ_PID)
			if IS_PID_ALIVE "$OLDPID"; then
				printf "RGB random already running (pid %s)\n" "$OLDPID"
				exit 0
			fi

			(
				exec </dev/null >/dev/null 2>&1
				SERIAL_RANDOMISE_DAEMON "$BRI" "$INTERVAL_MS"
			) &

			NEWPID=$!
			if IS_PID_ALIVE "$NEWPID"; then
				WRITE_PID "$NEWPID"
				printf "Started RGB random (pid %s, interval %sms, brightness %s)\n" "$NEWPID" "$INTERVAL_MS" "$BRI"
				exit 0
			fi

			printf "Failed to start daemon.\n" >&2
			exit 1
			;;
		stop)
			PID=$(READ_PID)
			if ! IS_PID_ALIVE "$PID"; then
				printf "No running RGB random service.\n"
				CLEAR_PID
				exit 0
			fi

			kill "$PID" 2>/dev/null || :

			I=0
			while [ $I -lt 20 ]; do
				IS_PID_ALIVE "$PID" || break
				SLEEP_MS 100
				I=$((I + 1))
			done

			if IS_PID_ALIVE "$PID"; then
				kill -9 "$PID" 2>/dev/null
			fi
			CLEAR_PID

			printf "Stopped RGB random (pid %s)\n" "$PID"
			exit 0
			;;
		status)
			PID=$(READ_PID)
			if IS_PID_ALIVE "$PID"; then
				printf "RGB random is running (pid %s)\n" "$PID"
				exit 0
			else
				printf "RGB random is not running\n"
				exit 1
			fi
			;;
		restart)
			"$0" service stop
			exec "$0" service start "$@"
			;;
		*)
			printf "Usage: %s service {start|stop|status|restart} [...]\n" "$0" >&2
			exit 1
			;;
	esac
fi

while :; do
	case "${1:-}" in
		-b)
			case "${2:-}" in
				auto | AUTO) BACKEND="AUTO" ;;
				sysfs | SYSFS) BACKEND="SYSFS" ;;
				serial | SERIAL) BACKEND="SERIAL" ;;
				*)
					printf "Invalid backend: %s\n" "${2:-}" >&2
					USAGE
					exit 1
					;;
			esac
			shift 2
			;;
		-h | --help)
			USAGE
			exit 0
			;;
		--dur)
			FLAG_DUR_ALL="$2"
			shift 2
			;;
		--dur-l)
			FLAG_DUR_L="$2"
			shift 2
			;;
		--dur-r)
			FLAG_DUR_R="$2"
			shift 2
			;;
		--dur-m)
			FLAG_DUR_M="$2"
			shift 2
			;;
		--dur-f1)
			FLAG_DUR_F1="$2"
			shift 2
			;;
		--dur-f2)
			FLAG_DUR_F2="$2"
			shift 2
			;;
		--cycles)
			FLAG_CYC_ALL="$2"
			shift 2
			;;
		--cycles-l)
			FLAG_CYC_L="$2"
			shift 2
			;;
		--cycles-r)
			FLAG_CYC_R="$2"
			shift 2
			;;
		--cycles-m)
			FLAG_CYC_M="$2"
			shift 2
			;;
		--cycles-f1)
			FLAG_CYC_F1="$2"
			shift 2
			;;
		--cycles-f2)
			FLAG_CYC_F2="$2"
			shift 2
			;;
		--)
			shift
			break
			;;
		-*)
			printf "Unknown option: %s\n" "$1" >&2
			USAGE
			exit 1
			;;
		*) break ;;
	esac
done

[ $# -ge 2 ] || {
	USAGE
	exit 1
}

MODE=$1
BRI=$2
shift 2

DETECT_BACKEND

case "$BACKEND" in
	SYSFS)
		[ -d "$LED_SYSFS" ] || {
			printf "Error: SYSFS backend selected but %s not present.\n" "$LED_SYSFS" >&2
			exit 1
		}

		APPLY_SYSFS "$MODE" "$BRI" "$@"
		;;
	SERIAL)
		[ -c "$SERIAL_DEVICE" ] || {
			printf "Error: SERIAL backend selected but %s not present.\n" "$SERIAL_DEVICE" >&2
			exit 1
		}

		APPLY_SERIAL "$MODE" "$BRI" "$@"
		;;
	*)
		printf "Internal error: unknown backend '%s'\n" "$BACKEND" >&2
		exit 1
		;;
esac
