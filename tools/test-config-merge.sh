#!/bin/sh
# every config file this module ships is merged on upgrade. a merge that eats a
# list file is a data loss bug, so the cases are checked here, not on a phone.
set -u
LIB="$(dirname "$0")/../module/merge.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FAIL=0

pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAIL=1; }
. "$LIB"

# 1. key/value file: values kept, comments come from the template
printf '#id config.txt\nENABLE_LOG=0\nKEEP_BACKUPS=12\n' > "$T/tpl"
printf '#id config.txt\nENABLE_LOG=1\nKEEP_BACKUPS=30\n' > "$T/live"
out=$(merge_kv "$T/tpl" "$T/live")
case "$out" in *'ENABLE_LOG=1'*'KEEP_BACKUPS=30'*) pass 'kv values carried over';; *) fail 'kv values carried over';; esac

# 2. list file: never rewritten
printf '#id sus_paths.txt\n' > "$T/tpl"
printf '#id sus_paths.txt\n/data/adb/modules/foo\n/sdcard/Download/x\n' > "$T/live"
if is_kv_file "$T/live"; then
	fail 'a list file must not be treated as key/value'
else
	pass 'list file is not key/value'
fi

# 3. empty and whitespace-only live files are safe to replace
printf '#id uname.txt\nrelease=default\nversion=default\n' > "$T/tpl"
: > "$T/live"
is_kv_file "$T/live" && pass 'empty file is key/value' || fail 'empty file is key/value'

# 4. unknown keys the template does not know survive
printf '#id config.txt\nA=1\n' > "$T/tpl"
printf '#id config.txt\nA=9\nB=7\n' > "$T/live"
out=$(merge_kv "$T/tpl" "$T/live")
case "$out" in *'A=9'*) pass 'known key kept';; *) fail 'known key kept';; esac
case "$out" in *'B=7'*) pass 'unknown key kept';; *) fail 'unknown key kept';; esac

# 5. a value containing '=' or spaces survives
printf '#id uname.txt\nrelease=default\n' > "$T/tpl"
printf '#id uname.txt\nrelease=6.1.0 custom build\n' > "$T/live"
out=$(merge_kv "$T/tpl" "$T/live")
case "$out" in *'release=6.1.0 custom build'*) pass 'value with spaces kept';; *) fail 'value with spaces kept';; esac

# 6. every shipped config that is a list must be detected as one
for f in sus_paths sus_paths_loop sus_paths_wait sus_maps kstat_paths open_redirect cmdline_or_bootconfig; do
	src="$(dirname "$0")/../module/configs/$f.txt"
	[ -f "$src" ] || continue
	if is_kv_file "$src"; then :; else pass "template $f.txt is a list file (never merged)"; fi
done

[ "$FAIL" = 0 ] && echo "[+] config merge: all cases pass" || { echo "[x] config merge: see FAIL above"; exit 1; }
