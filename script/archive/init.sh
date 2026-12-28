#!/bin/sh
# shellcheck disable=SC2034

ARC_DIR="$MUOS_STORE_DIR"
ARC_LABEL="Init Scripts"
ARC_SPACE="$ARC_DIR/hook/startup"

ARC_EXTRACT() {
	DEST="$ARC_DIR"
	LABEL="$ARC_LABEL"
}

# Refuse ambiguous FAT names before unzip can overwrite one archive member with another.
INIT_CHECK_NAMES() {
	unzip -Z1 "$ARCHIVE" >"$INIT_STAGE/names" || return 1
	LC_ALL=C awk '
		/^init\// {
			path = substr($0, 6)
			if (path == "") next
			dir = (path ~ /\/$/)
			if (dir) sub(/\/$/, "", path)
			n = split(path, part, "/")
			full = ""
			for (i = 1; i <= n; i++) {
				name = part[i]
				if (name == "" || length(name) > 255 || name == "." || name == ".." ||
					name ~ /[^ -~]/ || name ~ /[\\:*?"<>|^~;#]/ || name ~ /[. ]$/) exit 1
				base = tolower(name)
				sub(/\..*$/, "", base)
				if (base ~ /^(con|prn|aux|nul|com[1-9]|lpt[1-9])$/) exit 1
				full = (full == "" ? name : full "/" name)
				key = tolower(full)
				kind = (i < n || dir ? "d" : "f")
				if (key in seen && (seen[key] != full || types[key] != kind || kind == "f")) exit 1
				if (!(key in seen)) print "init/" full
				seen[key] = full
				types[key] = kind
			}
		}
	' "$INIT_STAGE/names" >"$INIT_STAGE/expected-unsorted" || return 1
	LC_ALL=C sort "$INIT_STAGE/expected-unsorted" >"$INIT_STAGE/expected"
}

# Staging is a sibling of startup, so installed names never look like stale stages.
INIT_CLEANUP() {
	[ "${INIT_STAGE_ROOT:-}" = "$ARC_DIR/hook/.muos-archive-staging" ] || return 1
	case "${INIT_STAGE:-}" in
		"$ARC_DIR"/hook/.muos-archive-staging/stage.??????) ;;
		*) return 1 ;;
	esac
	[ ! -L "$ARC_DIR/hook" ] && [ ! -L "$INIT_STAGE_ROOT" ] && [ ! -L "$INIT_STAGE" ] || return 1
	if ! rm -rf "$INIT_STAGE" || ! rmdir "$INIT_STAGE_ROOT"; then
		printf "Init staging cleanup failed; inspect %s\n" "$INIT_STAGE_ROOT" >&2
		return 1
	fi
}

ARC_EXTRACT_STAGE() {
	[ ! -L "$ARC_DIR/hook" ] && [ ! -L "$ARC_DIR/hook/startup" ] || return 1
	mkdir -p "$ARC_DIR/hook/startup" || return 1
	INIT_HOOK_MOUNT="$(findmnt -rn -T "$ARC_DIR/hook" -o TARGET)" || return 1
	INIT_STARTUP_MOUNT="$(findmnt -rn -T "$ARC_DIR/hook/startup" -o TARGET)" || return 1
	[ -n "$INIT_HOOK_MOUNT" ] && [ "$INIT_HOOK_MOUNT" = "$INIT_STARTUP_MOUNT" ] || return 1
	INIT_STAGE_ROOT="$ARC_DIR/hook/.muos-archive-staging"
	if ! mkdir -m 700 "$INIT_STAGE_ROOT"; then
		printf "Init staging path unavailable; existing data left untouched: %s\n" "$INIT_STAGE_ROOT" >&2
		return 1
	fi
	INIT_STAGE="$(mktemp -d "$INIT_STAGE_ROOT/stage.XXXXXX")" || { rmdir "$INIT_STAGE_ROOT"; return 1; }
	mkdir "$INIT_STAGE/moved" "$INIT_STAGE/backup" || { INIT_CLEANUP; return 1; }
	if ! INIT_CHECK_NAMES; then
		printf "Init archive has unsupported or colliding names\n" >&2
		INIT_CLEANUP
		return 1
	fi
	DEST="$INIT_STAGE"
}

INIT_ROLLBACK() {
	INIT_ROLLBACK_FAILED=0
	for INIT_MARK in "$INIT_STAGE"/moved/* "$INIT_STAGE"/moved/.[!.]* "$INIT_STAGE"/moved/..?*; do
		[ -f "$INIT_MARK" ] || continue
		INIT_NAME="${INIT_MARK##*/}"
		INIT_TARGET="$ARC_DIR/hook/startup/$INIT_NAME"
		# A marker precedes the rename. Its source is still present if the rename failed.
		if [ ! -e "$INIT_STAGE/init/$INIT_NAME" ] && [ ! -L "$INIT_STAGE/init/$INIT_NAME" ]; then
			mv -n "$INIT_TARGET" "$INIT_STAGE/init/$INIT_NAME" || INIT_ROLLBACK_FAILED=1
			[ -e "$INIT_STAGE/init/$INIT_NAME" ] || INIT_ROLLBACK_FAILED=1
		fi
	done
	for INIT_OLD in "$INIT_STAGE"/backup/* "$INIT_STAGE"/backup/.[!.]* "$INIT_STAGE"/backup/..?*; do
		[ -f "$INIT_OLD" ] || continue
		INIT_TARGET="$ARC_DIR/hook/startup/${INIT_OLD##*/}"
		if [ -e "$INIT_TARGET" ] || [ -L "$INIT_TARGET" ] ||
			! mv -n "$INIT_OLD" "$INIT_TARGET" || [ -e "$INIT_OLD" ]; then
			INIT_ROLLBACK_FAILED=1
		fi
	done
	if [ "$INIT_ROLLBACK_FAILED" -ne 0 ]; then
		printf "Init rollback incomplete; retain %s for recovery\n" "$INIT_STAGE" >&2
		return 1
	fi
	INIT_CLEANUP
}

INIT_IDENTICAL() {
	[ ! -L "$2" ] || return 1
	if [ -f "$1" ] && [ -f "$2" ]; then
		cmp -s "$1" "$2"
	elif [ -d "$1" ] && [ -d "$2" ]; then
		if find "$2" ! -type f ! -type d -print | grep -q .; then return 1; fi
		diff -r "$1" "$2" >/dev/null 2>&1
	else
		return 1
	fi
}

ARC_EXTRACT_POST() {
	case "${INIT_STAGE:-}" in
		"$ARC_DIR"/hook/.muos-archive-staging/stage.??????) ;;
		*) return 1 ;;
	esac
	if [ -L "$ARC_DIR/hook" ] || [ -L "$ARC_DIR/hook/startup" ] ||
		[ -L "$INIT_STAGE_ROOT" ] || [ ! -d "$INIT_STAGE_ROOT" ] ||
		[ -L "$INIT_STAGE" ] || [ ! -d "$INIT_STAGE" ] ||
		[ -L "$INIT_STAGE/backup" ] || [ ! -d "$INIT_STAGE/backup" ] ||
		[ -L "$INIT_STAGE/moved" ] || [ ! -d "$INIT_STAGE/moved" ]; then
		printf "Unsafe init staging directory: %s\n" "$INIT_STAGE" >&2
		return 1
	fi
	if [ "$1" -ne 0 ]; then
		INIT_CLEANUP
		return 1
	fi

	if [ -L "$INIT_STAGE/init" ] || [ ! -d "$INIT_STAGE/init" ] ||
		find "$INIT_STAGE/init" ! -type f ! -type d -print | grep -q .; then
		printf "Unsafe init staging directory\n" >&2
		INIT_CLEANUP
		return 1
	fi

	if ! (cd "$INIT_STAGE" && find init -mindepth 1 -print > actual-unsorted &&
		LC_ALL=C sort actual-unsorted > actual) || ! cmp -s "$INIT_STAGE/expected" "$INIT_STAGE/actual"; then
		printf "Init extraction does not match archive contents\n" >&2
		INIT_CLEANUP
		return 1
	fi

	for INIT_ITEM in "$INIT_STAGE"/init/* "$INIT_STAGE"/init/.[!.]* "$INIT_STAGE"/init/..?*; do
		[ -e "$INIT_ITEM" ] || [ -L "$INIT_ITEM" ] || continue
		INIT_TARGET="$ARC_DIR/hook/startup/${INIT_ITEM##*/}"
		if [ -e "$INIT_TARGET" ] || [ -L "$INIT_TARGET" ]; then
			[ ! -L "$INIT_TARGET" ] && [ -f "$INIT_ITEM" ] && [ -f "$INIT_TARGET" ] && continue
			INIT_IDENTICAL "$INIT_ITEM" "$INIT_TARGET" && continue
			printf "Init script conflict: %s\n" "$INIT_TARGET"
			INIT_CLEANUP
			return 1
		fi
	done

	for INIT_ITEM in "$INIT_STAGE"/init/* "$INIT_STAGE"/init/.[!.]* "$INIT_STAGE"/init/..?*; do
		[ -e "$INIT_ITEM" ] || [ -L "$INIT_ITEM" ] || continue
		INIT_TARGET="$ARC_DIR/hook/startup/${INIT_ITEM##*/}"
		if [ -e "$INIT_TARGET" ] || [ -L "$INIT_TARGET" ]; then
			if INIT_IDENTICAL "$INIT_ITEM" "$INIT_TARGET"; then
				continue
			elif [ "$?" -ne 1 ]; then
				INIT_ROLLBACK
				return 1
			fi
			# Preserve legacy upgrades of regular files, but keep the previous version until commit.
			if [ -L "$INIT_TARGET" ] || [ ! -f "$INIT_ITEM" ] || [ ! -f "$INIT_TARGET" ] ||
				! mv -n "$INIT_TARGET" "$INIT_STAGE/backup/${INIT_ITEM##*/}" || [ -e "$INIT_TARGET" ]; then
				INIT_ROLLBACK
				return 1
			fi
		fi
		printf '' >"$INIT_STAGE/moved/${INIT_ITEM##*/}" || { INIT_ROLLBACK; return 1; }
		if ! mv -n "$INIT_ITEM" "$INIT_TARGET" || [ -e "$INIT_ITEM" ] || [ -L "$INIT_ITEM" ]; then
			INIT_ROLLBACK
			return 1
		fi
	done
	INIT_CLEANUP
}
