#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/archive-init-test.XXXXXX")
trap 'rm -rf "$TMP"' 0
trap 'exit 1' HUP INT TERM
export MUOS_STORE_DIR="$TMP/store"
mkdir -p "$MUOS_STORE_DIR/init" "$MUOS_STORE_DIR/hook/startup" "$TMP/pkg/init/nested dir"
printf old >"$MUOS_STORE_DIR/init/other.sh"
printf existing >"$MUOS_STORE_DIR/hook/startup/other.sh"
printf script >"$TMP/pkg/init/app.sh"
printf legitimate >"$TMP/pkg/init/.archive-init.friendly"
mkdir "$TMP/pkg/init/.archive-init.folder"
printf folder-data >"$TMP/pkg/init/.archive-init.folder/keep"
printf startup-data >"$TMP/pkg/init/.muos-archive-staging"
printf config >"$TMP/pkg/init/.app.env"
printf nested >"$TMP/pkg/init/nested dir/data"
(cd "$TMP/pkg" && zip -qr "$TMP/legacy.muxzip" init)
. "$ROOT/script/archive/init.sh"
findmnt() {
	case "${TEST_MOUNT_SPLIT:-0}:$3" in 1:*/startup) printf '/other\n' ;; *) printf '/hook\n' ;; esac
}
ARCHIVE="$TMP/legacy.muxzip"
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$TMP/legacy.muxzip" 'init/*' -d "$DEST"
ARC_EXTRACT_POST 0
[ "$(cat "$MUOS_STORE_DIR/init/other.sh")" = old ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/other.sh")" = existing ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = script ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/.archive-init.friendly")" = legitimate ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/.archive-init.folder/keep")" = folder-data ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/.muos-archive-staging")" = startup-data ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/.app.env")" = config ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/nested dir/data")" = nested ]
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$TMP/legacy.muxzip" 'init/*' -d "$DEST"
ARC_EXTRACT_POST 0
[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = script ]
# A failed cleanup must not report successful installation.
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$ARCHIVE" 'init/*' -d "$DEST"
rmdir() { return 1; }
if ARC_EXTRACT_POST 0; then echo 'failed cleanup accepted' >&2; exit 1; fi
unset -f rmdir
[ -d "$INIT_STAGE_ROOT" ]
[ ! -e "$INIT_STAGE" ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/.archive-init.friendly")" = legitimate ]
rmdir "$INIT_STAGE_ROOT"
printf customised >"$MUOS_STORE_DIR/hook/startup/app.sh"
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$TMP/legacy.muxzip" 'init/*' -d "$DEST"
ARC_EXTRACT_POST 0
[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = script ]
printf customised >"$MUOS_STORE_DIR/hook/startup/app.sh"
printf untouched >"$MUOS_STORE_DIR/hook/startup/nested dir/data"
printf failed >"$TMP/pkg/init/new.sh"
(cd "$TMP/pkg" && zip -qr "$TMP/failed.muxzip" init)
ARCHIVE="$TMP/failed.muxzip"
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$ARCHIVE" 'init/*' -d "$DEST"
if ARC_EXTRACT_POST 0; then echo 'changed conflict accepted' >&2; exit 1; fi
[ ! -e "$MUOS_STORE_DIR/hook/startup/new.sh" ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = customised ]
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$TMP/failed.muxzip" 'init/*' -d "$DEST"
ARC_EXTRACT_POST 1 || :
[ ! -e "$MUOS_STORE_DIR/hook/startup/new.sh" ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/nested dir/data")" = untouched ]
[ "$(cat "$MUOS_STORE_DIR/init/other.sh")" = old ]
[ "$(cat "$MUOS_STORE_DIR/hook/startup/other.sh")" = existing ]
[ ! -e "$MUOS_STORE_DIR/hook/.muos-archive-staging" ]

# Never install an incomplete extraction, even if the caller reported success.
ARCHIVE="$TMP/legacy.muxzip"
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$ARCHIVE" 'init/*' -d "$DEST"
rm "$DEST/init/app.sh"
if ARC_EXTRACT_POST 0; then echo 'incomplete extraction accepted' >&2; exit 1; fi

# Restore the previous version on a failed backup, replacement or later move.
printf nested >"$MUOS_STORE_DIR/hook/startup/nested dir/data"
for FAIL_AT in 1 2 3; do
	ARCHIVE="$TMP/failed.muxzip"
	ARC_EXTRACT
	ARC_EXTRACT_STAGE
	unzip -oq "$ARCHIVE" 'init/*' -d "$DEST"
	MOVE_COUNT=0
	mv() {
		MOVE_COUNT=$((MOVE_COUNT + 1))
		[ "$MOVE_COUNT" -ne "$FAIL_AT" ] || return 1
		command mv "$@"
	}
	if ARC_EXTRACT_POST 0; then echo 'failed upgrade accepted' >&2; exit 1; fi
	unset -f mv
	[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = customised ]
	[ ! -e "$MUOS_STORE_DIR/hook/startup/new.sh" ]
	[ ! -e "$INIT_STAGE_ROOT" ]
done

# Redirection failures on a special built-in can exit the shell before rollback.
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$ARCHIVE" 'init/*' -d "$DEST"
mkdir "$INIT_STAGE/moved/app.sh"
if ARC_EXTRACT_POST 0; then echo 'failed marker accepted' >&2; exit 1; fi
[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = customised ]
[ ! -e "$MUOS_STORE_DIR/hook/startup/new.sh" ]
[ ! -e "$INIT_STAGE_ROOT" ]

# A comparison error is not evidence that the file needs replacing.
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$ARCHIVE" 'init/*' -d "$DEST"
cmp() {
	case "$2" in */init/app.sh) return 2 ;; esac
	command cmp "$@"
}
if ARC_EXTRACT_POST 0; then echo 'comparison error ignored' >&2; exit 1; fi
unset -f cmp
[ "$(cat "$MUOS_STORE_DIR/hook/startup/app.sh")" = customised ]
[ ! -e "$MUOS_STORE_DIR/hook/startup/new.sh" ]
[ ! -e "$INIT_STAGE_ROOT" ]

# A failed second move rolls back the first and leaves the existing files intact.
ARCHIVE="$TMP/legacy.muxzip"
rm -rf "$MUOS_STORE_DIR/hook/startup"
mkdir -p "$MUOS_STORE_DIR/hook/startup"
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$TMP/legacy.muxzip" 'init/*' -d "$DEST"
MOVE_COUNT=0
mv() {
	MOVE_COUNT=$((MOVE_COUNT + 1))
	[ "$MOVE_COUNT" -ne 2 ] || return 1
	command mv "$@"
}
if ARC_EXTRACT_POST 0; then echo 'failed move accepted' >&2; exit 1; fi
unset -f mv
[ ! -e "$MUOS_STORE_DIR/hook/startup/app.sh" ]
[ ! -e "$MUOS_STORE_DIR/hook/startup/.app.env" ]
[ -z "$(find "$MUOS_STORE_DIR/hook/startup" -mindepth 1 -maxdepth 1 -print)" ]

# If rollback also fails, preserve the remaining staged data for recovery.
ARC_EXTRACT
ARC_EXTRACT_STAGE
unzip -oq "$TMP/legacy.muxzip" 'init/*' -d "$DEST"
MOVE_COUNT=0
mv() {
	MOVE_COUNT=$((MOVE_COUNT + 1))
	[ "$MOVE_COUNT" -eq 1 ] || return 1
	command mv "$@"
}
if ARC_EXTRACT_POST 0; then echo 'failed rollback accepted' >&2; exit 1; fi
unset -f mv
[ -d "$INIT_STAGE/init" ]
[ -e "$MUOS_STORE_DIR/hook/startup/app.sh" ]
[ -e "$INIT_STAGE/init/.app.env" ]
OLD_STAGE="$INIT_STAGE"
if ARC_EXTRACT_STAGE; then echo 'stale stage accepted' >&2; exit 1; fi
[ -e "$OLD_STAGE/init/.app.env" ]
rm -rf "$INIT_STAGE_ROOT" "$MUOS_STORE_DIR/hook/startup/app.sh"

# Never alter an existing reserved path, including a symlink.
printf reserved >"$MUOS_STORE_DIR/hook/.muos-archive-staging"
if ARC_EXTRACT_STAGE; then echo 'occupied stage path accepted' >&2; exit 1; fi
[ "$(cat "$MUOS_STORE_DIR/hook/.muos-archive-staging")" = reserved ]
rm "$MUOS_STORE_DIR/hook/.muos-archive-staging"
mkdir "$MUOS_STORE_DIR/hook/.muos-archive-staging"
printf user-data >"$MUOS_STORE_DIR/hook/.muos-archive-staging/keep"
if ARC_EXTRACT_STAGE; then echo 'occupied stage directory accepted' >&2; exit 1; fi
[ "$(cat "$MUOS_STORE_DIR/hook/.muos-archive-staging/keep")" = user-data ]
rm -rf "$MUOS_STORE_DIR/hook/.muos-archive-staging"
ln -s "$TMP" "$MUOS_STORE_DIR/hook/.muos-archive-staging"
if ARC_EXTRACT_STAGE; then echo 'stage symlink accepted' >&2; exit 1; fi
[ -L "$MUOS_STORE_DIR/hook/.muos-archive-staging" ]
rm "$MUOS_STORE_DIR/hook/.muos-archive-staging"

# A separately mounted startup cannot use a sibling stage safely.
TEST_MOUNT_SPLIT=1
if ARC_EXTRACT_STAGE; then echo 'cross-mount stage accepted' >&2; exit 1; fi
TEST_MOUNT_SPLIT=0
[ ! -e "$MUOS_STORE_DIR/hook/.muos-archive-staging" ]

# Reject symlinks in staged archive data and symlinked destination components.
ARC_EXTRACT
ARC_EXTRACT_STAGE
mkdir "$DEST/init"
ln -s "$TMP" "$DEST/init/link"
if ARC_EXTRACT_POST 0; then echo 'staged symlink accepted' >&2; exit 1; fi
[ ! -e "$INIT_STAGE_ROOT" ]
rmdir "$MUOS_STORE_DIR/hook/startup"
ln -s "$TMP" "$MUOS_STORE_DIR/hook/startup"
if ARC_EXTRACT_STAGE; then echo 'destination symlink accepted' >&2; exit 1; fi
rm "$MUOS_STORE_DIR/hook/startup"

# Reject archive names that would collide or be rewritten on FAT.
python3 - "$TMP" <<'PYZIP'
import sys, warnings, zipfile
warnings.simplefilter("ignore", UserWarning)
cases = {
    "case": ["init/Foo", "init/foo"],
    "nested": ["init/Dir/one", "init/dir/two"],
    "duplicate": ["init/same", "init/same"],
    "trailing": ["init/name."],
    "alias": ["init/LONGFI~1.TXT"],
    "version": ["init/file;1"],
    "escape": ["init/#U0442"],
    "control": ["init/name\nother"],
    "long": ["init/" + "a" * 256],
    "reserved": ["init/CON.txt"],
    "unicode": ["init/тест"],
}
for name, entries in cases.items():
    with zipfile.ZipFile(sys.argv[1] + "/" + name + ".muxzip", "w") as archive:
        for entry in entries:
            archive.writestr(entry, "content")
PYZIP
for CASE in case nested duplicate trailing alias version escape control long reserved unicode; do
	ARCHIVE="$TMP/$CASE.muxzip"
	ARC_EXTRACT
	if ARC_EXTRACT_STAGE; then echo "unsafe archive accepted: $CASE" >&2; exit 1; fi
	[ ! -e "$MUOS_STORE_DIR/hook/.muos-archive-staging" ]
done

# Exercise the real section dispatcher with both legacy and ordinary sections.
awk '/^EXTRACT_SECTIONS\(\)/ { capture=1 } /^# Backups hold/ { capture=0 } capture' "$ROOT/script/mux/extract.sh" |
	sed "s|/opt/muos/script/archive/|$ROOT/script/archive/|" >"$TMP/sections.sh"
GET_TOP_LEVEL_DIRS() { unzip -Z1 "$1" | awk -F/ 'NF > 1 {print $1}' | sort -u; }
GET_ARCHIVE_BYTES() { printf 1; }
RESOLVE_ARCHIVE_BIND_PATH() { :; }
CHECK_SPACE_FOR_DEST() { printf '%s:%s\n' "$2" "$3" >>"$TMP/space-checks"; }
LOG_DEBUG() { :; }
LOG_ERROR() { :; }
LOG_WARN() { :; }
LOG_SUCCESS() { :; }
TASK_STATUS() { :; }
TASK_DETAIL() { :; }
TASK_ERROR() { :; }
ALL_DONE() { exit "$1"; }
awk '/^ARC_UNSET\(\)/ { capture=1 } /^# Keeps a transcript/ { capture=0 } capture' "$ROOT/script/var/zip.sh" >"$TMP/unset.sh"
. "$TMP/unset.sh"
EXTRACT_ARCHIVE() {
	unzip -oq "$2" "$4" -d "$3" || return 1
	[ "${FAIL_EXTRACTION:-0}" -eq 0 ]
}
. "$TMP/sections.sh"
rm -rf "$MUOS_STORE_DIR/hook/startup"
mkdir -p "$TMP/mixed/init" "$TMP/mixed/hook/awake"
printf migrated >"$TMP/mixed/init/legacy.sh"
printf awake >"$TMP/mixed/hook/awake/new.sh"
(cd "$TMP/mixed" && zip -qr "$TMP/mixed.muxzip" init hook)
ARCHIVE="$TMP/mixed.muxzip"
EXTRACT_SECTIONS
grep -Fx "init:$MUOS_STORE_DIR/hook/startup" "$TMP/space-checks" >/dev/null
[ "$(cat "$MUOS_STORE_DIR/hook/startup/legacy.sh")" = migrated ]
[ "$(cat "$MUOS_STORE_DIR/hook/awake/new.sh")" = awake ]
rm "$MUOS_STORE_DIR/hook/startup/legacy.sh"
mkdir "$MUOS_STORE_DIR/hook/startup/legacy.sh"
if ( EXTRACT_SECTIONS ); then echo 'failed post hook accepted' >&2; exit 1; fi
rmdir "$MUOS_STORE_DIR/hook/startup/legacy.sh"
FAIL_EXTRACTION=1
if ( EXTRACT_SECTIONS ); then echo 'failed extraction accepted' >&2; exit 1; fi
[ ! -e "$MUOS_STORE_DIR/hook/startup/legacy.sh" ]
FAIL_EXTRACTION=0
ARCHIVE="$TMP/case.muxzip"
if ( EXTRACT_SECTIONS ); then echo 'ambiguous init accepted by dispatcher' >&2; exit 1; fi

printf 'archive init regression passed\n'
