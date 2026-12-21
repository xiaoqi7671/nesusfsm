#!/bin/sh
# NeSuSFSM - NewSuSFSManager
PATH=/data/adb/ksu/bin:/data/data/com.termux/files/usr/bin:$PATH
# the installer sources this file against the freshly unpacked build, which the
# manager keeps outside the module dir until the next boot
MODDIR="${NESUSFSM_MODDIR_OVERRIDE:-/data/adb/modules/nesusfsm}"
# the manager unpacks an update here and swaps it into MODDIR at boot, not at
# install time: until then MODDIR keeps the previous build
STAGED_DIR="/data/adb/modules_update/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"
USER_SCRIPTS_DIR="$PERSISTENT_DIR/scripts"
USER_LUA_DIR="$USER_SCRIPTS_DIR/user"
SCRATCH_ROOT="$USER_SCRIPTS_DIR/scratch"
CORE_DIR="$MODDIR/core"
LUA_BIN="$MODDIR/bin/lua-aarch64"
# the runtime and the shipped scripts are seeded into the config dir: one place
# to look at, one place to back up, and an update cannot leave a stale copy
# behind because seeding overwrites it. the module copy stays as the pristine
# source and as the fallback for a seed that was interrupted
RUNTIME_DIR="$PERSISTENT_DIR/runtime"
BUNDLED_DIR="$PERSISTENT_DIR/scripts/bundled"
[ -x "$RUNTIME_DIR/lua-aarch64" ] && LUA_BIN="$RUNTIME_DIR/lua-aarch64"
[ -f "$RUNTIME_DIR/core/host.lua" ] && [ -f "$RUNTIME_DIR/core/metaedit.lua" ] &&
	CORE_DIR="$RUNTIME_DIR/core"
POSTFS_SCRIPTS_FILE="$PERSISTENT_DIR/scripts_postfs.txt"
BOOTCOMPLETED_SCRIPTS_FILE="$PERSISTENT_DIR/scripts_bootcompleted.txt"
SUSFS_BIN=/data/adb/ksu/bin/ksu_susfs
SUSFS_MIN_VERSION="v2.2.0"

. "${NESUSFSM_LIB:-$MODDIR/utils.sh}"

# busybox ships with KernelSU, but the list-merging helpers must keep working
# on a bare Android too (toybox awk exists everywhere since Android 9)
if command -v busybox >/dev/null 2>&1; then
	AWK="busybox awk"
else
	AWK="awk"
fi

versionCode=$(grep versionCode $MODDIR/module.prop 2>/dev/null | sed 's/versionCode=//g' )

# machine-readable modes must emit nothing but JSON on stdout
case "$1" in
	--backups-json|--backup-status-json|--backup-json|--scripts-json|--review|--meta|--set-config|--set-script-meta|--script-caps|--caps-log) NO_BANNER=1 ;;
esac

[ -z "$WEBUI_QUIET" ] && [ "${NO_BANNER:-0}" != "1" ] && banner

susfs() {
	[ -x "$SUSFS_BIN" ] || { echo "[x] ksu_susfs not found at $SUSFS_BIN"; return 1; }
	"$SUSFS_BIN" "$@"
}

version_ge() {
	# a version like v2.2.0-rc1 or v2.2.0+git must not turn into a numeric test
	# error (which would then be read as "unsupported version")
	ver1=$(echo "${1#v}" | tr -cd '0-9.')
	ver2=$(echo "${2#v}" | tr -cd '0-9.')

	major1=$(echo "$ver1" | cut -d. -f1); major1=${major1:-0}
	minor1=$(echo "$ver1" | cut -d. -f2); minor1=${minor1:-0}
	patch1=$(echo "$ver1" | cut -d. -f3); patch1=${patch1:-0}

	major2=$(echo "$ver2" | cut -d. -f1); major2=${major2:-0}
	minor2=$(echo "$ver2" | cut -d. -f2); minor2=${minor2:-0}
	patch2=$(echo "$ver2" | cut -d. -f3); patch2=${patch2:-0}

	[ "$major1" -gt "$major2" ] && return 0
	[ "$major1" -lt "$major2" ] && return 1
	[ "$minor1" -gt "$minor2" ] && return 0
	[ "$minor1" -lt "$minor2" ] && return 1
	[ "$patch1" -ge "$patch2" ]
}

[ ! -d "$PERSISTENT_DIR" ] && mkdir -p "$PERSISTENT_DIR"

get_conf() {
	# get_conf KEY DEFAULT [FILE]
	cfg_get "$1" "$2" "${3:-$PERSISTENT_DIR/config.txt}"
}

read_list() {
	[ -f "$1" ] || return
	sed 's/#.*//' "$1" | grep -v '^[[:space:]]*$'
}

[ ! -d "$USER_SCRIPTS_DIR" ] && mkdir -p "$USER_SCRIPTS_DIR"
[ ! -f "$POSTFS_SCRIPTS_FILE" ] && : > "$POSTFS_SCRIPTS_FILE"
[ ! -f "$BOOTCOMPLETED_SCRIPTS_FILE" ] && : > "$BOOTCOMPLETED_SCRIPTS_FILE"

CRON_SCRIPTS_FILE="$PERSISTENT_DIR/scripts_cron.txt"
[ ! -f "$CRON_SCRIPTS_FILE" ] && : > "$CRON_SCRIPTS_FILE"
CROND_DIR="$PERSISTENT_DIR/crontabs"

run_stage_scripts() {
	stage_file="$1"
	lua_stage="$2"
	[ -f "$stage_file" ] || return
	list=$(read_list "$stage_file") || return
	[ -z "$list" ] && return
	echo "$list" | while IFS= read -r name; do
		case "$name" in
			"!"*) continue ;;
			*.sh) echo "[!] shell scripts are no longer executed, skipped: $name"; continue ;;
		esac
		script=$(resolve_script "$name")
		if [ -z "$script" ]; then
			echo "[!] script not found, skipping: $name"
			continue
		fi
		case "$script" in
			"$MODDIR/scripts"/*) : ;;   # shipped with the module: reviewed in the repo
			*)
				if ! is_trusted "$script"; then
					echo "[!] not approved yet, not running: $(basename "$script")"
					echo "[!] review it with: nesusfsm --review $script"
					echo "[!] approve it with: nesusfsm --approve $script"
					continue
				fi
				;;
		esac
		echo "[>] running $script"
		run_lua_script "$script" "$lua_stage"
	done
}

# registry entries are "bundled:name.lua" or "user:name.lua"; a bare name is a
# user script. bundled scripts are read from the config dir, where the installer
# seeds them and the boot repair refreshes them; the module copy is the fallback
# for a seed that never ran.
resolve_script() {
	_entry="$1"
	case "$_entry" in
		bundled:*)
			_n="${_entry#bundled:}"
			case "$_n" in */*|*..*) return 1 ;; esac
			_p="$BUNDLED_DIR/$_n"
			[ -f "$_p" ] && { echo "$_p"; return 0; }
			_p="$MODDIR/scripts/$_n"
			[ -f "$_p" ] && { echo "$_p"; return 0; }
			;;
		user:*)
			_n="${_entry#user:}"
			case "$_n" in */*|*..*) return 1 ;; esac
			_p="$USER_LUA_DIR/$_n"
			[ -f "$_p" ] && { echo "$_p"; return 0; }
			;;
		*)
			case "$_entry" in */*|*..*) return 1 ;; esac
			_p="$USER_LUA_DIR/$_entry"
			[ -f "$_p" ] && { echo "$_p"; return 0; }
			;;
	esac
	return 1
}

lua_ready() {
	[ -x "$LUA_BIN" ] || return 1
	_arch=$(uname -m 2>/dev/null)
	[ "$_arch" = "aarch64" ] || return 1
	return 0
}

# run one script inside the sandbox host. the host decides what the script may
# do; this function only picks the stage (which sets the time budget).
run_lua_script() {
	_script="$1"
	_stage="${2:-manual}"
	[ -f "$_script" ] || { echo "[x] script not found: $_script"; return 1; }
	if ! lua_ready; then
		echo "[x] lua runtime unavailable ($LUA_BIN, $(uname -m 2>/dev/null)) - scripts skipped"
		return 1
	fi

	# the script's own declaration is checked before it starts: failing at the
	# first call would run half of it, and the half that ran is the half the
	# user did not want
	_caps=$(caps_of "$_script")
	# a grant that no longer matches the file on disk is not carried over; say
	# so once, here, so a switched-off group is never mistaken for a bug
	caps_stale "$_script" && \
		echo "[!] $(basename "$_script") changed since you set its capabilities - back to read,kernel until you confirm them again"
	_missing=$(caps_missing "$_caps" "$(needs_of "$_script")")
	if [ -n "$_missing" ]; then
		echo "[!] $(basename "$_script") declares it needs: $_missing"
		echo "[!] that capability is switched off for this script"
		echo "[!] allow it in UserHub -> the gear button on the script, or:"
		echo "[!]   nesusfsm --set-script-caps '$_script' '$_caps${_missing:+,$_missing}'"
		return 4
	fi

	NESUSFSM_MODDIR="$MODDIR" NESUSFSM_DATA="$PERSISTENT_DIR" \
		NESUSFSM_SUSFS_BIN="$SUSFS_BIN" NESUSFSM_CAPS="$_caps" \
		"$LUA_BIN" "$CORE_DIR/host.lua" "$_script" --stage "$_stage"
}

review_script() {
	_path="$1"
	_json="$2"
	[ -f "$_path" ] || { echo "[x] script not found: $_path"; return 1; }
	if ! lua_ready; then
		echo "[x] lua runtime unavailable, cannot review"
		return 1
	fi
	if [ "$_json" = "--json" ]; then
		NESUSFSM_MODDIR="$MODDIR" "$LUA_BIN" "$CORE_DIR/host.lua" --review "$_path" --json
	else
		NESUSFSM_MODDIR="$MODDIR" "$LUA_BIN" "$CORE_DIR/host.lua" --review "$_path"
	fi
}

# nothing script related is written outside the script dir: both scratch areas
# live under $USER_SCRIPTS_DIR and the public one never survives a pass
# the public area is one run by definition. the private area is *not* touched
# here: whether it survives is the script author's call, declared in the script
# itself (meta{ scratch = "persist" }), and the core host enforces it.
scratch_begin() {
	mkdir -p "$SCRATCH_ROOT" 2>/dev/null
	rm -rf "$SCRATCH_ROOT/shared" 2>/dev/null
	mkdir -p "$SCRATCH_ROOT/shared" 2>/dev/null
}

scratch_end() {
	rm -rf "$SCRATCH_ROOT/shared" 2>/dev/null
}

sync_cron_scripts() {
	rotate_cron_log
	command -v busybox >/dev/null 2>&1 || { echo "[!] busybox not found, scheduling unavailable"; return 1; }
	[ ! -d "$CROND_DIR" ] && mkdir -p "$CROND_DIR"

	pkill -f "busybox crond -bc $CROND_DIR" 2>/dev/null
	sleep 1

	busybox crond -bc "$CROND_DIR" -L /dev/null

	tmp="${CROND_DIR}/root.tmp.$$"
	: > "$tmp"

	list=$(read_list "$CRON_SCRIPTS_FILE") || { rm -f "$tmp"; return; }
	echo "$list" | while IFS= read -r line; do
		schedule=$(echo "$line" | cut -d' ' -f1-5)
		name=$(echo "$line" | cut -d' ' -f6-)
		[ -z "$name" ] && continue
		_cron_path=$(resolve_script "$name")
		[ -n "$_cron_path" ] || { echo "[!] cron script not found, skipping: $name"; continue; }
		_cron_tag=$(basename "$_cron_path")
		echo "$schedule { echo \"[\$(date '+%Y-%m-%d %H:%M:%S')] START $_cron_tag\"; sh $MODDIR/nesusfsm.sh --run-script $_cron_path; echo \"[\$(date '+%Y-%m-%d %H:%M:%S')] END $_cron_tag exit=\$?\"; } >> $PERSISTENT_DIR/cron.log 2>&1" >> "$tmp"
	done

	busybox crontab -c "$CROND_DIR" "$tmp" 2>/dev/null
	rm -f "$tmp"

	echo "[+] cron schedule synced"
}

rotate_cron_log() {
	_log="$PERSISTENT_DIR/cron.log"
	[ -f "$_log" ] || return 0
	_size=$(wc -c < "$_log" 2>/dev/null | tr -d ' ')
	[ -n "$_size" ] && [ "$_size" -gt 262144 ] || return 0
	tail -n 500 "$_log" > "$_log.tmp.$$" 2>/dev/null &&
		mv -f "$_log.tmp.$$" "$_log" 2>/dev/null
}

run_script() {
	script="$1"
	rotate_cron_log
	[ -z "$script" ] && { echo "[x] no script specified"; echo "[!] syntax: --run-script <path.lua>"; exit 1; }
	# bundled:name / user:name is how the registries and the WebUI name a
	# script; resolve it here so both spellings work from a shell
	case "$script" in
		bundled:*|user:*)
			_resolved=$(resolve_script "$script") ||
				{ echo "[x] script not found: $script"; exit 1; }
			script="$_resolved"
			;;
	esac
	case "$script" in
		*.lua) : ;;
		*.sh) echo "[x] shell scripts are not executed any more: $script"; exit 1 ;;
		*) echo "[x] only .lua scripts are allowed: $script"; exit 1 ;;
	esac
	case "$script" in
		"$USER_SCRIPTS_DIR"/*|"$BUNDLED_DIR"/*|"$MODDIR/scripts"/*) : ;;
		*) echo "[x] script outside the script directories: $script"; exit 1 ;;
	esac
	[ -f "$script" ] || { echo "[x] script not found: $script"; exit 1; }
	[ -r "$script" ] || { echo "[x] script not readable: $script"; exit 1; }

	# the same gate the boot stages use. without it, cron and a root shell
	# would run a script whose approval was revoked by an edit, which is
	# exactly what the approval is there to prevent.
	case "$script" in
		"$MODDIR/scripts"/*|"$BUNDLED_DIR"/*) : ;;
		*)
			if ! is_trusted "$script"; then
				echo "[!] not approved yet, not running: $(basename "$script")"
				echo "[!] review it with: nesusfsm --review $script"
				echo "[!] approve it with: nesusfsm --approve $script"
				exit 3
			fi
			;;
	esac

	echo "[>] running $script"
	run_lua_script "$script" manual
	echo "[*] exit code: $?"
}

apply_list() {
	default="$1"; cmd="$2"; mode="$3"; file="${4:-$default}"

	# dedupe rewrites the list file: skip it during the early boot stage
	if [ -f "$file" ] && [ -z "$NESUSFSM_EARLY" ]; then
		tmp="${file}.tmp.$$"
		$AWK '
			/^#id / { print; next }
			/^[[:space:]]*#/ { next }
			/^[[:space:]]*$/ { next }
			!seen[$0]++
		' "$file" > "$tmp"
		# only replace when something actually changed (atomic, no in-place edit)
		if [ -s "$tmp" ] && ! cmp -s "$tmp" "$file"; then
			mv -f "$tmp" "$file"
		else
			rm -f "$tmp"
		fi
	fi

	list=$(read_list "$file") || return
	[ -z "$list" ] && return
	echo "$list" | while IFS= read -r p; do
		if [ "$mode" = "1" ] && [ ! -e "$p" ]; then echo "[!] skip missing path: $p"; continue; fi
		if [ "$mode" = "2" ] && [ ! -e "$p" ]; then continue; fi
		echo "[>] $cmd $p"
		susfs "$cmd" "$p"
	done
}

append_to_default() {
	default="$1"
	src="${2:-$default}"
	[ "$src" = "$default" ] && return 0
	case "$src" in
		*.txt) : ;;
		*) echo "[x] only .txt files allowed: $src"; return 1 ;;
	esac
	[ -f "$src" ] || { echo "[x] file not found: $src"; return 1; }
	[ -r "$src" ] || { echo "[x] file not readable: $src"; return 1; }
	[ -s "$src" ] || { echo "[x] file empty: $src"; return 1; }

	# merge into a temp file, dedupe, then rename over the old one
	tmp="${default}.tmp.$$"
	{ cat "$default" 2>/dev/null; cat "$src"; } | $AWK '
		/^#id / { print; next }
		/^[[:space:]]*#/ { next }
		!seen[$0]++
	' > "$tmp" || { rm -f "$tmp"; return 1; }

	# exactly one comment line survives in a config file: the #id sentinel
	# that names it. every human note lives in meta/<file> instead.
	case "$(head -n1 "$tmp" 2>/dev/null)" in
		"#id "*) : ;;
		*) { echo "#id $(basename "$default")"; cat "$tmp"; } > "$tmp.h" && mv -f "$tmp.h" "$tmp" ;;
	esac

	# identical result: do not touch the file at all. the shipped boot scripts
	# run this on every boot, and rewriting an unchanged config is exactly the
	# disk write the early stage is supposed to avoid
	if [ -f "$default" ] && command -v cmp >/dev/null 2>&1 && cmp -s "$tmp" "$default"; then
		rm -f "$tmp"
		echo "[=] $default already up to date"
		return 0
	fi

	mv -f "$tmp" "$default" || { rm -f "$tmp"; return 1; }

	echo "[>] appended $src -> $default"
	autobackup "append:$(basename "$src")"
}

apply_sus_paths() { [ -n "$1" ] && { append_to_default "$PERSISTENT_DIR/sus_paths.txt" "$1" || return 1; }; apply_list "$PERSISTENT_DIR/sus_paths.txt" add_sus_path 1; }
apply_sus_paths_loop() { [ -n "$1" ] && { append_to_default "$PERSISTENT_DIR/sus_paths_loop.txt" "$1" || return 1; }; apply_list "$PERSISTENT_DIR/sus_paths_loop.txt" add_sus_path_loop 0; }

# sus_paths_wait.txt is for paths that may not exist yet at boot. Only existing
# ones are registered immediately; the watcher retries the rest and re-adds a
# path whenever it is deleted and created again.
SUS_PATHS_WAIT_FILE="$PERSISTENT_DIR/sus_paths_wait.txt"
apply_sus_paths_wait() {
	_import="$1"
	[ -n "$_import" ] && { append_to_default "$SUS_PATHS_WAIT_FILE" "$_import" || return 1; }
	[ -f "$SUS_PATHS_WAIT_FILE" ] || return 0
	_list=$(read_list "$SUS_PATHS_WAIT_FILE" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk 'NF && !seen[$0]++') || return 0
	[ -z "$_list" ] && return 0
	printf '%s\n' "$_list" | while IFS= read -r _p; do
		case "$_p" in
			/*) : ;;
			*) echo "[!] skip non-absolute path: $_p"; continue ;;
		esac
		case "$_p" in
			*'|'*) echo "[!] skip path containing '|': $_p"; continue ;;
		esac
		if [ ! -e "$_p" ] && [ ! -L "$_p" ]; then
			echo "[*] waiting for path: $_p"
			continue
		fi
		echo "[>] add_sus_path_loop $_p"
		susfs add_sus_path_loop "$_p"
	done
}

# app_hide.txt stores package names only; the paths are derived here so the
# regular path lists stay untouched. existing dirs are hidden right away;
# missing ones are logged and picked up by the watcher when they appear, and
# re-added when they are deleted and recreated. both the lower /data/media form
# and the /sdcard form are needed (the zero-width path filter bypass reaches
# the lower form when HMA vold app-data is off).
APP_HIDE_FILE="$PERSISTENT_DIR/app_hide.txt"
apply_app_hide_paths() {
	_import="$1"
	[ -n "$_import" ] && { append_to_default "$APP_HIDE_FILE" "$_import" || return 1; }
	file="$APP_HIDE_FILE"
	[ -f "$file" ] || return 0
	list=$(read_list "$file" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk 'NF && !seen[$0]++') || return
	[ -z "$list" ] && return
	echo "$list" | while IFS= read -r pkg; do
		case "$pkg" in
			""|.*|*[!A-Za-z0-9_.]*) echo "[!] skip invalid package name: $pkg"; continue ;;
		esac
		for kind in data obb; do
			lower="/data/media/0/Android/$kind/$pkg"
			if [ ! -d "$lower" ]; then
				echo "[*] waiting for sandbox dir: $lower"
				continue
			fi
			for path in "$lower" "/sdcard/Android/$kind/$pkg"; do
				echo "[>] add_sus_path_loop $path"
				susfs add_sus_path_loop "$path"
			done
		done
	done
}

# Collect every path the watcher should follow: explicit entries from
# sus_paths_wait.txt (W) and the lower Android/data|obb dirs derived from
# app_hide.txt packages (A). "A" rows also get the matching /sdcard path.
watch_collect_targets() {
	_out="$1"
	{
		if [ -f "$SUS_PATHS_WAIT_FILE" ]; then
			read_list "$SUS_PATHS_WAIT_FILE" 2>/dev/null |
				tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' |
				awk 'NF && $0 !~ /\|/ { print "W " $0 }'
		fi
		if [ -f "$APP_HIDE_FILE" ]; then
			read_list "$APP_HIDE_FILE" 2>/dev/null |
				tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' |
				awk 'NF && !seen[$0]++ {
					if ($0 !~ /^\./ && $0 ~ /^[A-Za-z0-9_.]+$/) {
						print "A /data/media/0/Android/data/" $0
						print "A /data/media/0/Android/obb/" $0
					}
				}'
		fi
	} | awk 'NF && !seen[$0]++' > "$_out"
}

watch_add_one() {
	_wp="$1"
	_wo=$("$SUSFS_BIN" add_sus_path_loop "$_wp" 2>&1)
	_wr=$?
	[ "$_wr" -eq 0 ] && return 0
	case "$_wo" in
		*already*|*ALREADY*|*exist*|*EXIST*|*duplicate*|*Duplicate*|*重复*|*已存在*) return 0 ;;
	esac
	echo "[x] add_sus_path_loop $_wp: $_wo"
	return 1
}

watch_register_path() {
	_wk="$1"; _wp="$2"
	watch_add_one "$_wp" || return 1
	if [ "$_wk" = "A" ]; then
		case "$_wp" in
			/data/media/0/Android/data/*|/data/media/0/Android/obb/*)
				_rel=${_wp#/data/media/0/}
				watch_add_one "/sdcard/$_rel" || return 1
				;;
		esac
	fi
	return 0
}

# Background loop for paths that are not there yet. A path is registered only
# while it exists; the stored dev:inode fingerprint catches a delete+recreate
# that happened between two polls, not only a path that was missing for a full
# poll. State lives in memory, so a restart simply re-registers current paths.
watch_sus_paths() {
	_wd="/data/local/tmp/nesusfsm_watch"
	mkdir -p "$_wd" 2>/dev/null || return 1
	_pidf="$_wd/pid"
	_old=$(cat "$_pidf" 2>/dev/null)
	if [ -n "$_old" ] && [ "$_old" != "$$" ] && kill -0 "$_old" 2>/dev/null; then
		case "$(tr '\0' ' ' < "/proc/$_old/cmdline" 2>/dev/null)" in
			*watch-sus-paths*)
				echo "[=] path watcher already running (pid $_old)"
				return 0
				;;
		esac
	fi
	echo "$$" > "$_pidf"
	trap 'rm -f "$_pidf"' 0
	trap 'rm -f "$_pidf"; exit 0' TERM INT
	_hidden=""
	_failed_shown=""
	_unavail=0
	_targets="$_wd/targets.$$"
	echo "[*] path watcher started (every 3s): sus_paths_wait.txt + app_hide dirs"
	while true; do
		if [ ! -x "$SUSFS_BIN" ]; then
			if [ "$_unavail" = 0 ]; then
				echo "[!] ksu_susfs unavailable; path watcher waiting"
				_unavail=1
			fi
			sleep 5
			continue
		fi
		_unavail=0
		watch_collect_targets "$_targets"
		_new_hidden=""
		while IFS=' ' read -r _kind _p; do
			[ -n "$_p" ] || continue
			if [ ! -e "$_p" ] && [ ! -L "$_p" ]; then
				case "$_hidden" in
					*"|$_p|"*) echo "[*] path gone, waiting for recreate: $_p" ;;
				esac
				continue
			fi
			_fp=$(stat -c '%d:%i' "$_p" 2>/dev/null)
			[ -n "$_fp" ] || _fp=unknown
			case "$_hidden" in
				*"|$_p|$_fp|"*)
					_new_hidden="$_new_hidden|$_p|$_fp|"
					continue
					;;
			esac
			_why="new"
			case "$_hidden" in *"|$_p|"*) _why="recreated" ;; esac
			if watch_register_path "$_kind" "$_p"; then
				echo "[+] ${_why} path hidden: $_p"
				_new_hidden="$_new_hidden|$_p|$_fp|"
			else
				case "$_failed_shown" in
					*"|$_p|"*) : ;;
					*) echo "[!] could not hide yet: $_p"; _failed_shown="$_failed_shown|$_p|" ;;
				esac
			fi
		done < "$_targets"
		_hidden="$_new_hidden"
		sleep 3
	done
}
apply_sus_maps() { [ -n "$1" ] && { append_to_default "$PERSISTENT_DIR/sus_maps.txt" "$1" || return 1; }; apply_list "$PERSISTENT_DIR/sus_maps.txt" add_sus_map 1; }

apply_kstat() {
	mode="$1"
	[ -n "$2" ] && { append_to_default "$PERSISTENT_DIR/kstat_paths.txt" "$2" || return 1; }
	file="$PERSISTENT_DIR/kstat_paths.txt"
	list=$(read_list "$file") || return
	[ -z "$list" ] && return
	echo "$list" | while IFS= read -r line; do
		path=$(echo "$line" | awk '{print $1}')
		[ -z "$path" ] && continue
		args=$(echo "$line" | cut -d' ' -f2-)
		case "$mode" in
			add)
				if [ -n "$args" ]; then
					echo "[>] add_sus_kstat_statically $path $args"
					susfs add_sus_kstat_statically "$path" $args
				else
					echo "[>] add_sus_kstat $path"
					susfs add_sus_kstat "$path"
				fi
				;;
			update)
				echo "[>] update_sus_kstat $path"
				susfs update_sus_kstat "$path"
				;;
		esac
	done
}

apply_kstat_add() { apply_kstat add "$1"; }
apply_kstat_update() { apply_kstat update "$1"; }

apply_open_redirect() {
	[ -n "$1" ] && { append_to_default "$PERSISTENT_DIR/open_redirect.txt" "$1" || return 1; }
	file="$PERSISTENT_DIR/open_redirect.txt"
	list=$(read_list "$file") || return
	[ -z "$list" ] && return
	echo "$list" | while IFS= read -r line; do
		target=$(echo "$line" | awk '{print $1}')
		redirect=$(echo "$line" | awk '{print $2}')
		scheme=$(echo "$line" | awk '{print $3}')
		[ -z "$target" ] || [ -z "$redirect" ] || [ -z "$scheme" ] && continue
		[ -e "$target" ] && [ -e "$redirect" ] || { echo "[!] skip: $target -> $redirect (missing endpoint)"; continue; }
		echo "[>] add_open_redirect $target -> $redirect (scheme $scheme)"
		susfs add_open_redirect "$target" "$redirect" "$scheme"
	done
}



apply_uname() {
	[ -n "$1" ] && {
		case "$1" in
			*.txt) : ;;
			*) echo "[x] only .txt files allowed: $1"; return 1 ;;
		esac
		[ -f "$1" ] || { echo "[x] file not found: $1"; return 1; }
		[ -r "$1" ] || { echo "[x] file not readable: $1"; return 1; }
		[ -s "$1" ] || { echo "[x] file empty: $1"; return 1; }

		release=$(grep "^release=" "$1" | tail -n1 | cut -d'=' -f2-)
		version=$(grep "^version=" "$1" | tail -n1 | cut -d'=' -f2-)

		[ -z "$release" ] && { echo "[x] release missing in $1"; return 1; }
		[ -z "$version" ] && { echo "[x] version missing in $1"; return 1; }

		# one pass, temp + rename: truncating the live file here would be the
		# exact "crash leaves an empty config" failure this module exists to avoid
		_tmp="$PERSISTENT_DIR/uname.txt.tmp.$$"
		if [ -f "$PERSISTENT_DIR/uname.txt" ]; then
			grep -v -e "^release=" -e "^version=" "$PERSISTENT_DIR/uname.txt" > "$_tmp" 2>/dev/null
		else
			: > "$_tmp"
		fi
		printf "release=%s\nversion=%s\n" "$release" "$version" >> "$_tmp" &&
			mv -f "$_tmp" "$PERSISTENT_DIR/uname.txt" || { rm -f "$_tmp"; echo "[x] cannot write uname.txt"; return 1; }
		autobackup "uname"
	}

	file="$PERSISTENT_DIR/uname.txt"
	[ -f "$file" ] || return

	release=$(grep "^release=" "$file" | tail -n1 | cut -d'=' -f2-)
	version=$(grep "^version=" "$file" | tail -n1 | cut -d'=' -f2-)

	[ -z "$release" ] && { echo "[x] release missing in $file"; return 1; }
	[ -z "$version" ] && { echo "[x] version missing in $file"; return 1; }

	echo "[>] set_uname '$release' '$version'"
	susfs set_uname "$release" "$version"
}

apply_cmdline_bootconfig() {
	[ -n "$1" ] && { append_to_default "$PERSISTENT_DIR/cmdline_or_bootconfig.txt" "$1" || return 1; }
	file="$PERSISTENT_DIR/cmdline_or_bootconfig.txt"
	[ -s "$file" ] || return
	echo "[>] set_cmdline_or_bootconfig $file"
	susfs set_cmdline_or_bootconfig "$file"
}

# the live status used to be written into module.prop's description line. that
# line is the module's introduction in the manager's list: it grew a keyword per
# run, and a crash mid-write could truncate the file. it now lives in .state,
# where a status belongs, and the description stays one sentence.
set_status() {
	mkdir -p "$STATE_DIR" 2>/dev/null
	[ "$(cat "$STATE_DIR/last_status" 2>/dev/null)" = "$1" ] && return 0
	printf '%s\n' "$1" > "$STATE_DIR/last_status.tmp.$$" 2>/dev/null &&
		mv -f "$STATE_DIR/last_status.tmp.$$" "$STATE_DIR/last_status" 2>/dev/null
	rm -f "$STATE_DIR/last_status.tmp.$$" 2>/dev/null
}

status_report() {
	# The description line lives in module.prop, which is on the module dir and
	# gets rewritten every time. Writing that while the kernel is still coming up
	# is how you end up with a truncated or missing file after a crash, so:
	#   - the status updater refuses to run at all while boot_stage=early
	#   - no write before boot_completed + STATUS_MIN_UPTIME
	#   - no write more often than STATUS_UPDATE_INTERVAL
	_force="${1:-}"

	# hard gate: post-fs-data sets this, boot-completed clears it. Nothing here
	# may be bypassed by --force, this is the crash window.
	if [ "$(boot_stage)" = "early" ]; then
		echo "[*] status write blocked: still in early boot stage"
		return 0
	fi

	if [ "$_force" != "force" ] && ! boot_settled; then
		echo "[*] status write deferred (boot not settled)"
		return 0
	fi

	# a previous crash may have left module.prop truncated: heal before rewriting
	heal_module_prop

	if [ "$_force" != "force" ]; then
		_throttle=$(cfg_get STATUS_UPDATE_INTERVAL 600)
		_stamp="$STATE_DIR/last_status"
		_now=$(date +%s 2>/dev/null)
		if [ -n "$_now" ] && [ -f "$_stamp" ]; then
			_prev=$(cat "$_stamp" 2>/dev/null)
			if [ -n "$_prev" ] && [ "$((_now - _prev))" -lt "$_throttle" ] 2>/dev/null; then
				echo "[*] status write skipped (last update $((_now - _prev))s ago, interval ${_throttle}s)"
				return 0
			fi
		fi
		mkdir -p "$STATE_DIR" 2>/dev/null
		[ -n "$_now" ] && echo "$_now" > "$_stamp"
	fi

	if [ -f $MODDIR/disable ]; then
		echo "[*] not running since module has been disabled"
		set_status "status: disabled ❌ | $(date)"
		return
	fi

	if [ ! -x "$SUSFS_BIN" ]; then
		echo "[x] ksu_susfs binary not found at $SUSFS_BIN 😭"
		echo "[x] get ksu_susfs yourself from your kernel/SUSFS build and put it at $SUSFS_BIN"
		set_status "status: susfs userspace tool missing 😭 - install ksu_susfs"
		return
	fi

	susfs_version=$(susfs show version 2>/dev/null)
	if [ -z "$susfs_version" ] || ! version_ge "$susfs_version" "$SUSFS_MIN_VERSION"; then
		echo "[x] unsupported susfs version: '$susfs_version' 😭"
		echo "[x] need $SUSFS_MIN_VERSION or higher"
		set_status "status: unsupported susfs $susfs_version ❌ | need $SUSFS_MIN_VERSION+"
		return
	fi

	feat=$(susfs show enabled_features 2>/dev/null | wc -l)
	variant=$(susfs show variant 2>/dev/null)
	set_status "status: active ✅ | susfs $susfs_version ($variant) | features: $feat 🧩"
	echo "[+] $susfs_version | $variant | features: $feat"
}

apply_toggles() {
	stage="$1"
	file="${2:-$PERSISTENT_DIR/config.txt}"
	[ -f "$file" ] || return
	if [ "$stage" = "early" ]; then
		hide_mnts=$(get_conf HIDE_SUS_MNTS_NON_SU "" "$file")
		enable_log=$(get_conf ENABLE_LOG "" "$file")
		avc_spoof=$(get_conf ENABLE_AVC_LOG_SPOOFING "" "$file")

		[ -n "$hide_mnts" ] && { echo "[>] hide_sus_mnts_for_non_su_procs $hide_mnts (early)"; susfs hide_sus_mnts_for_non_su_procs "$hide_mnts"; }
		[ -n "$enable_log" ] && { echo "[>] enable_log $enable_log"; susfs enable_log "$enable_log"; }
		[ -n "$avc_spoof" ] && { echo "[>] enable_avc_log_spoofing $avc_spoof"; susfs enable_avc_log_spoofing "$avc_spoof"; }
	elif [ "$stage" = "late" ]; then
		hide_mnts=$(get_conf HIDE_SUS_MNTS_NON_SU "" "$file")
		[ -n "$hide_mnts" ] && { echo "[>] hide_sus_mnts_for_non_su_procs $hide_mnts (late)"; susfs hide_sus_mnts_for_non_su_procs "$hide_mnts"; }
	fi
	autobackup "toggles:$stage"
}

stage_early() {
	echo "[+] stage: early (post-fs-data)"
	scratch_begin
	run_stage_scripts "$POSTFS_SCRIPTS_FILE" early
	# explicit configs come last: what the user typed must win over a default
	apply_kstat_add
	apply_uname
	apply_open_redirect
	apply_cmdline_bootconfig
	apply_toggles early
	scratch_end
}

stage_late() {
	echo "[+] stage: late (boot-completed)"
	scratch_begin
	run_stage_scripts "$BOOTCOMPLETED_SCRIPTS_FILE" boot
	apply_sus_paths
	apply_sus_paths_loop
	apply_sus_paths_wait
	apply_app_hide_paths
	apply_sus_maps
	apply_kstat_update
	apply_toggles late
	scratch_end
	sync_cron_scripts
	status_report
}

run() {
	stage_early
	stage_late
}

action() { run; }

# runtime reapply of every late-stage config group (the "reload" entry point)
reload() {
	echo "[+] reloading all configs (late stage)"
	stage_late
}

# called after anything that rewrites a tracked file
autobackup() {
	# no disk writes during the early boot stage
	[ -n "$NESUSFSM_EARLY" ] && return 0
	[ "$(cfg_get ENABLE_AUTO_BACKUP 1)" = "1" ] || return 0
	snapshot_configs "${1:-auto}" auto >/dev/null 2>&1
}

# machine-readable script inventory for the WebUI: one shell call, no parsing
# of headers in JS, and the approval state travels with it
scripts_json() {
	printf '['
	_first=1
	_bundles="$BUNDLED_DIR"
	[ -n "$(ls -1 "$BUNDLED_DIR"/*.lua 2>/dev/null)" ] || _bundles="$MODDIR/scripts"
	for _f in "$USER_LUA_DIR"/*.lua "$_bundles"/*.lua; do
		[ -f "$_f" ] || continue
		_b=$(basename "$_f")
		_scope=user
		case "$_f" in "$USER_LUA_DIR"/*) _scope=user ;; *) _scope=bundled ;; esac
		_meta=$("$LUA_BIN" "$CORE_DIR/host.lua" --describe "$_f" 2>/dev/null)
		case "$_meta" in
			'{"ok":true'*) : ;;
			*) _meta='{"ok":false,"id":"","name":"","author":"","desc":"","stage":"","core":"","tags":"","scratch":""}' ;;
		esac
		_appr=false
		if [ "$_scope" = "bundled" ]; then _appr=true; elif is_trusted "$_f"; then _appr=true; fi
		# mtime is what the "recently modified" sort needs; a phone without
		# stat -c still works, it just sorts everything as equally old
		_mt=$(stat -c %Y "$_f" 2>/dev/null || echo 0)
		_in_postfs=false; _in_boot=false; _in_cron=false
		[ -f "$POSTFS_SCRIPTS_FILE" ] && grep -qxE "(bundled:|user:)?$_b" "$POSTFS_SCRIPTS_FILE" && _in_postfs=true
		[ -f "$BOOTCOMPLETED_SCRIPTS_FILE" ] && grep -qxE "(bundled:|user:)?$_b" "$BOOTCOMPLETED_SCRIPTS_FILE" && _in_boot=true
		[ -f "$CRON_SCRIPTS_FILE" ] && grep -qE "(^| )$_b$" "$CRON_SCRIPTS_FILE" && _in_cron=true
		[ "$_first" = "1" ] || printf ','
		_first=0
		_caps=$(caps_of "$_f")
		_stale=false
		caps_stale "$_f" && _stale=true
		printf '{"path":"%s","file":"%s","scope":"%s","approved":%s,"postfs":%s,"boot":%s,"cron":%s,"mtime":%s,"caps":"%s","caps_stale":%s,"meta":%s}' \
			"$_f" "$_b" "$_scope" "$_appr" "$_in_postfs" "$_in_boot" "$_in_cron" "${_mt:-0}" "$_caps" "$_stale" "$_meta"
	done
	printf ']\n'
}

# comments used to live inside the config files, interleaved with the data, and
# a rewrite from any tool could eat them. 1.6.1 splits them out: a config file
# keeps exactly one comment line, "#id <name>", and every note moves to
# meta/<name>, seeded from the module and then never written again.
migrate_comments() {
	_src="${NESUSFSM_SRC_DIR:-$MODDIR}"
	_marker="$STATE_DIR/comments_migrated"
	_ver="1.6.1"

	[ "$(cat "$_marker" 2>/dev/null)" = "$_ver" ] && return 0

	mkdir -p "$PERSISTENT_DIR/meta" 2>/dev/null
	if [ -d "$_src/meta" ]; then
		for _m in "$_src/meta/"*; do
			[ -f "$_m" ] || continue
			[ -f "$PERSISTENT_DIR/meta/$(basename "$_m")" ] ||
				cp -f "$_m" "$PERSISTENT_DIR/meta/" 2>/dev/null
		done
	fi

	for _f in $SAFE_LIST; do
		_p="$PERSISTENT_DIR/$_f"
		[ -f "$_p" ] || continue

		# anything that is a comment but not the sentinel is the user's (or the
		# old shipped) note: move it, never silently delete it
		_extra=$(grep '^[[:space:]]*#' "$_p" 2>/dev/null | grep -v '^#id ' | grep -v '^[[:space:]]*$')
		if [ -n "$_extra" ]; then
			_m="$PERSISTENT_DIR/meta/$_f"
			{
				[ -f "$_m" ] && cat "$_m"
				echo
				echo "## moved out of $_f on 1.6.1"
				echo
				echo "$_extra" | sed 's/^[[:space:]]*# \{0,1\}//'
			} > "$_m.tmp.$$" && mv -f "$_m.tmp.$$" "$_m"
			echo "[*] $_f: notes moved to meta/$_f"
		fi

		_tmp="$_p.tmp.$$"
		{ echo "#id $_f"; grep -v '^[[:space:]]*#' "$_p" 2>/dev/null; } > "$_tmp" || { rm -f "$_tmp"; continue; }
		cmp -s "$_tmp" "$_p" 2>/dev/null || mv -f "$_tmp" "$_p"
		rm -f "$_tmp"
	done

	mkdir -p "$STATE_DIR" 2>/dev/null
	echo "$_ver" > "$_marker" 2>/dev/null
	echo "[+] config notes separated into meta/"
}

# --- script trust ----------------------------------------------------------
# a user script only runs after the user looked at what it does and approved
# that exact content. the approval is bound to the md5, so editing the file
# puts it back into "needs approval" instead of silently running new code.
TRUST_FILE="$STATE_DIR/script_trust"

# per-script capabilities, separate from the approval on purpose: editing the
# code invalidates the approval, it does not re-open a capability the user
# turned off, and a reversal of one must not touch the other
CAPS_FILE="$STATE_DIR/script_caps"
CAPS_LOG="$STATE_DIR/script_caps.log"
CAPS_DEFAULT="read,kernel"
CAPS_KNOWN="kernel config files"

trust_key() {
	# one line per approval: "<md5> <absolute path>"
	_h=$(_hash_one "$1")
	[ -n "$_h" ] || return 1
	echo "$_h $1"
}

is_trusted() {
	[ -f "$TRUST_FILE" ] || return 1
	_k=$(trust_key "$1") || return 1
	grep -qxF "$_k" "$TRUST_FILE" 2>/dev/null
}

approve_script() {
	_path="$1"
	[ -f "$_path" ] || { echo "[x] script not found: $_path"; return 1; }
	mkdir -p "$STATE_DIR" 2>/dev/null
	_k=$(trust_key "$_path") || { echo "[x] cannot hash $_path"; return 1; }
	grep -qxF "$_k" "$TRUST_FILE" 2>/dev/null && { echo "[=] already approved"; return 0; }
	echo "$_k" >> "$TRUST_FILE"
	echo "[+] approved: $(basename "$_path")"
}

revoke_script() {
	_path="$1"
	[ -f "$TRUST_FILE" ] || return 0
	_tmp="$TRUST_FILE.tmp.$$"
	grep -vF "$(echo "$_path")" "$TRUST_FILE" > "$_tmp" 2>/dev/null || : > "$_tmp"
	mv -f "$_tmp" "$TRUST_FILE"
	echo "[+] approval withdrawn: $(basename "$_path")"
}

# --- script capabilities ---------------------------------------------------
# four groups: read (always), kernel, config, files. a script declares what it
# cannot work without in meta{ needs = "kernel,config" }; the user grants or
# revokes each group per script. needs is a request, never a grant.

# a grant is stored as "<file> <md5> <caps>". the md5 is the point of the
# format: a grant belongs to the content the user looked at. replace the file
# and the recorded md5 stops matching, so the script falls back to the default
# instead of inheriting what the user once gave an older version of it.
#
#   none  - no record, the default applies
#   ok    - the record matches the file on disk right now
#   stale - a record exists but not for this content: the default applies and
#           the WebUI asks for the groups to be confirmed again
#   fixed - a shipped script: its capabilities are part of the module, not a
#           user choice, and the gear button shows them read-only
caps_state() {
	_file="$1"
	case "$_file" in
		# this one deletes the susfs markers on shared storage: it cannot do its
		# job without files, and crippling it by default would leave the markers
		# behind - which is the fingerprint it exists to remove. the lever for a
		# user who does not want it is the schedule, not a half-permission
		"$MODDIR/scripts/clean-markers.lua"|"$BUNDLED_DIR/clean-markers.lua") echo "fixed read,kernel,files"; return 0 ;;
		"$MODDIR/scripts"/*|"$BUNDLED_DIR"/*) echo "fixed $CAPS_DEFAULT"; return 0 ;;
	esac
	_b=$(basename "$_file")
	[ -f "$CAPS_FILE" ] || { echo "none $CAPS_DEFAULT"; return 0; }

	_nf=$(awk -v b="$_b" '$1==b {print NF; exit}' "$CAPS_FILE" 2>/dev/null)
	[ -n "$_nf" ] || { echo "none $CAPS_DEFAULT"; return 0; }

	if [ "$_nf" -lt 3 ] 2>/dev/null; then
		# written by 2.0.x: a bare "<file> <caps>" line is not tied to any
		# content, so it is not trusted after an upgrade
		echo "stale $CAPS_DEFAULT"; return 0
	fi

	_sum=$(awk -v b="$_b" '$1==b {print $2; exit}' "$CAPS_FILE" 2>/dev/null)
	_caps=$(awk -v b="$_b" '{c=""; for (i=3;i<=NF;i++) c=c (i>3?",":"") $i; print c; exit}' "$CAPS_FILE" 2>/dev/null)
	if [ -n "$_sum" ] && [ "$_sum" = "$(_hash_one "$_file")" ]; then
		echo "ok ${_caps:-$CAPS_DEFAULT}"
	else
		echo "stale $CAPS_DEFAULT"
	fi
}

caps_of() { _s=$(caps_state "$1"); echo "${_s#* }"; }

caps_stale() { _s=$(caps_state "$1"); [ "${_s%% *}" = "stale" ]; }

# who widened a script's reach, and when. capped at 200 lines, because it only
# ever has to answer one question later: "was this me"
caps_log_add() {
	# caps_log_add <file> <old> <new>
	mkdir -p "$STATE_DIR" 2>/dev/null
	printf '%s\t%s\t%s -> %s\t%s\n' \
		"$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null)" "$(basename "$1")" \
		"${2:-none}" "${3:-none}" "$(id -un 2>/dev/null || echo user)" >> "$CAPS_LOG" 2>/dev/null
	_t="$CAPS_LOG.tmp.$$"
	tail -n 200 "$CAPS_LOG" > "$_t" 2>/dev/null && mv -f "$_t" "$CAPS_LOG"
	rm -f "$_t" 2>/dev/null
}

needs_of() {
	# read with the binary/core that ships with the *source* tree: during an
	# install $MODDIR is the old (or not yet existing) installed module, so
	# asking it about the new scripts answers nothing at all
	_src="${NESUSFSM_SRC_DIR:-$MODDIR}"
	_d=$("$_src/bin/lua-aarch64" "$_src/core/host.lua" --describe "$1" 2>/dev/null)
	case "$_d" in
		*'"ok":true'*) ;;
		*) [ -n "$_d" ] || echo "[!] cannot read needs of $(basename "$1")" >&2 ;;
	esac
	echo "$_d" | sed -n 's/.*"needs":"\([^"]*\)".*/\1/p'
}

caps_has() {
	case ",$1," in *",$2,"*) return 0 ;; esac
	return 1
}

caps_missing() {
	# caps_missing <have> <needs> -> the needs that are not in have
	_out=""
	_old_ifs=$IFS; IFS=,
	for _n in $2; do
		[ -n "$_n" ] || continue
		caps_has "$1" "$_n" || _out="${_out:+$_out,}$_n"
	done
	IFS=$_old_ifs
	echo "$_out"
}

set_script_caps() {
	_file="$1"; _caps="$2"
	case "$_file" in
		"$USER_LUA_DIR"/*.lua) : ;;
		"$MODDIR/scripts"/*)
			echo "[x] $(basename "$_file") ships with the module - its capabilities are not a switch"
			return 1 ;;
		*) echo "[x] not a script of this module: $_file"; return 1 ;;
	esac
	[ -f "$_file" ] || { echo "[x] script not found: $_file"; return 1; }
	_sum=$(_hash_one "$_file") || { echo "[x] cannot hash $_file"; return 1; }

	# normalise: read is not a switch, it is what the sandbox always allows
	_keep="read"
	_old_ifs=$IFS; IFS=,
	for _c in $_caps; do
		case "$_c" in
			kernel|config|files) _keep="$_keep,$_c" ;;
			read) : ;;
			*) echo "[x] unknown capability: $_c"; IFS=$_old_ifs; return 1 ;;
		esac
	done
	IFS=$_old_ifs

	_old=$(caps_of "$_file")
	mkdir -p "$STATE_DIR" 2>/dev/null
	_b=$(basename "$_file")
	_tmp="$CAPS_FILE.tmp.$$"
	# the default needs no line at all: fewer records, and a script that never
	# got anything is never reported as "stale"
	if [ "$_keep" = "$CAPS_DEFAULT" ]; then
		grep -vF "$_b " "$CAPS_FILE" 2>/dev/null > "$_tmp" || : > "$_tmp"
	else
		{ grep -vF "$_b " "$CAPS_FILE" 2>/dev/null; echo "$_b $_sum $_keep"; } > "$_tmp"
	fi
	mv -f "$_tmp" "$CAPS_FILE" || { rm -f "$_tmp"; return 1; }
	[ "$_old" = "$_keep" ] || caps_log_add "$_file" "$_old" "$_keep"

	_missing=$(caps_missing "$_keep" "$(needs_of "$_file")")
	if [ -n "$_missing" ]; then
		echo "[!] $(basename "$_file") still needs: $_missing"
	else
		echo "[+] capabilities of $_b: $_keep"
	fi
}

# the WebUI edits name/author/desc/tags/scratch here instead of running sed on
# the file: a value can hold commas, quotes or braces and the block still has to
# parse. touching only the meta block is not a code change, so an approval the
# user already gave survives it; change anything outside the block and the
# script goes back to "needs approval".
set_script_meta() {
	_file="$1"; _key="$2"; _val="$3"

	case "$_file" in
		"$USER_LUA_DIR"/*.lua) : ;;
		*) echo "[x] only your own scripts can be edited: $_file"; return 1 ;;
	esac
	case "$_file" in *..*) echo "[x] bad path: $_file"; return 1 ;; esac
	[ -f "$_file" ] || { echo "[x] script not found: $_file"; return 1; }

	case "$_key" in
		name|author|desc|tags|scratch) : ;;
		*) echo "[x] unknown meta field: $_key"; return 1 ;;
	esac
	if [ "$_key" = "scratch" ]; then
		case "$_val" in
			run|persist) : ;;
			*) echo "[x] scratch must be run or persist"; return 1 ;;
		esac
	fi

	[ -x "$LUA_BIN" ] || { echo "[x] lua runtime missing: $LUA_BIN"; return 1; }

	mkdir -p "$STATE_DIR" 2>/dev/null
	_t1="$STATE_DIR/.meta.$$.1"; _t2="$STATE_DIR/.meta.$$.2"

	"$LUA_BIN" "$CORE_DIR/metaedit.lua" body "$_file" > "$_t1" 2>/dev/null
	_before=$(_hash_one "$_t1")
	_trusted=0
	is_trusted "$_file" && _trusted=1

	"$LUA_BIN" "$CORE_DIR/metaedit.lua" set "$_file" "$_key" "$_val" || { rm -f "$_t1"; return 1; }

	"$LUA_BIN" "$CORE_DIR/metaedit.lua" body "$_file" > "$_t2" 2>/dev/null
	_after=$(_hash_one "$_t2")
	rm -f "$_t1" "$_t2"

	if [ "$_trusted" = "1" ] && [ "$_before" = "$_after" ]; then
		approve_script "$_file" >/dev/null 2>&1
		echo "[=] meta updated, approval kept (code unchanged)"
	elif [ "$_trusted" = "1" ]; then
		echo "[!] meta updated, but the code changed too - approve it again"
	else
		echo "[+] meta updated: $_key"
	fi
}


# anything shell-script shaped under scripts/ is either a shipped wrapper from
# 1.5.x or a user script from before 1.6.0. Neither may run any more, and the
# shipped ones must not sit there looking loadable. Idempotent on purpose: it
# runs on install and on every boot, so a half-finished upgrade heals itself.
diagnose() {
	# one command that answers "what is actually on this device", because every
	# round of "the new scripts did not arrive" has been argued without it
	_out="${1:-/data/local/tmp/nesusfsm-diag.txt}"
	mkdir -p "$(dirname "$_out")" 2>/dev/null
	{
		echo "== nesusfsm diagnose $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) =="
		echo "module   : $MODDIR ($(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null))"
		echo "webui    : $MODDIR/webroot/index.html $([ -f "$MODDIR/webroot/index.html" ] && echo present || echo MISSING)"
		echo "lua      : $MODDIR/bin/lua-aarch64 $([ -x "$MODDIR/bin/lua-aarch64" ] && echo executable || echo 'MISSING/not executable')"
		echo "data     : $PERSISTENT_DIR"
		if [ -d "$STAGED_DIR" ]; then
			echo "staged   : $STAGED_DIR ($(sed -n 's/^version=//p' "$STAGED_DIR/module.prop" 2>/dev/null) waiting, $(ls -1 "$STAGED_DIR"/scripts/*.lua 2>/dev/null | wc -l | tr -d ' ') lua there)"
			echo "           the manager swaps it in at boot; --apply-staged does it now"
		else
			echo "staged   : nothing in $STAGED_DIR"
		fi
		echo
		echo "-- module scripts --"
		ls -l "$MODDIR/scripts" 2>&1 | sed 's/^/   /'
		echo
		echo "-- payload verify --"
		verify_payload 2>&1 | sed 's/^/   /'
		echo
		echo "-- stage lists --"
		for _l in "$POSTFS_SCRIPTS_FILE" "$BOOTCOMPLETED_SCRIPTS_FILE" "$CRON_SCRIPTS_FILE"; do
			echo "   $(basename "$_l"):"
			[ -f "$_l" ] && sed 's/^/      /' "$_l" || echo "      (missing)"
		done
		echo
		echo "-- data dir --"
		ls -l "$PERSISTENT_DIR" 2>&1 | sed 's/^/   /'
		ls -l "$PERSISTENT_DIR/scripts" 2>&1 | sed 's/^/   /'
		echo
		echo "-- script inventory (what the WebUI gets) --"
		_j=$(scripts_json 2>/dev/null)
		echo "   bytes: $(printf '%s' "$_j" | wc -c | tr -d ' ')"
		echo "   head : $(printf '%s' "$_j" | cut -c1-200)"
		echo
		echo "-- install log (last 40) --"
		tail -n 40 "$STATE_DIR/install.log" 2>/dev/null | sed 's/^/   /'
		echo
		echo "-- payload_check --"
		cat "$STATE_DIR/payload_check" 2>/dev/null | sed 's/^/   /'
	} > "$_out" 2>&1
	echo "[+] wrote $_out"
	echo "[*] send that file: it says what is in the module, what is registered, and what the WebUI list contains"
}

verify_payload() {
	# the payload's own manifest: name + md5 for every file this build shipped.
	# version strings cannot answer "did the new script actually land" - a hot
	# install merges, a failed one half-copies, and module.prop is rewritten at
	# runtime anyway. hashes can.
	_lst="$MODDIR/payload.md5"
	_quiet=0
	_record=0
	for _a in "$@"; do
		case "$_a" in
			--quiet) _quiet=1 ;;
			--record) _record=1 ;;
		esac
	done
	[ -f "$_lst" ] || { echo "[!] no payload.md5 in this build: cannot verify"; return 1; }
	_ok=0
	_bad=0
	_miss=0
	while read -r _h _p; do
		[ -n "$_h" ] || continue
		_f="$MODDIR/$_p"
		if [ ! -f "$_f" ]; then
			[ "$_quiet" -eq 1 ] || echo "missing  $_p"
			_miss=$((_miss + 1))
			continue
		fi
		_c=$(md5sum "$_f" 2>/dev/null | cut -d' ' -f1)
		if [ "$_c" = "$_h" ]; then
			_ok=$((_ok + 1))
		else
			[ "$_quiet" -eq 1 ] || echo "stale    $_p"
			_bad=$((_bad + 1))
		fi
	done < "$_lst"
	if [ "$_bad" -eq 0 ] && [ "$_miss" -eq 0 ]; then
		_res="ok"
		echo "[+] payload verified: $_ok file(s) match this build"
	else
		_res="fail"
		echo "[!] payload: $_ok ok, $_bad stale, $_miss missing"
	fi
	if [ "$_record" -eq 1 ]; then
		mkdir -p "$STATE_DIR" 2>/dev/null
		printf '%s %s %s ok=%s stale=%s missing=%s\n' "$_res" \
			"$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)" \
			"$_ok" "$_bad" "$_miss" > "$STATE_DIR/payload_check" 2>/dev/null
	fi
	[ "$_res" = "ok" ]
}

sync_module_scripts() {
	seed_runtime
	[ "$SEED_CHANGED" -gt 0 ] && echo "[+] refreshed $SEED_CHANGED file(s) in the live copy"
	# the module's own scripts/ is part of the payload, not of the config: this
	# build ships scripts.manifest, so anything of that shape on disk which is
	# not on the list is an older install's leftover (a hot install merges, it
	# does not replace) and anything on the list but missing is a broken payload.
	# both are said out loud - "the new scripts never arrived" is not a thing the
	# user should have to discover in a file manager
	_man="$MODDIR/scripts.manifest"
	[ -f "$_man" ] || { echo "[*] no payload manifest: module scripts left alone"; return 0; }
	_removed=0
	for _f in "$MODDIR"/scripts/*; do
		[ -f "$_f" ] || continue
		_b=$(basename "$_f")
		grep -qxF "$_b" "$_man" 2>/dev/null && continue
		rm -f "$_f" && _removed=$((_removed + 1)) &&
			echo "[*] removed stale module script: $_b"
	done
	_missing=""
	_have=0
	while IFS= read -r _n; do
		[ -n "$_n" ] || continue
		if [ -f "$MODDIR/scripts/$_n" ]; then
			_have=$((_have + 1))
		else
			_missing="$_missing $_n"
		fi
	done < "$_man"
	if [ -n "$_missing" ]; then
		echo "[!] missing from this build:$_missing"
	elif [ "$_removed" -eq 0 ]; then
		echo "[+] module payload matches this build: $_have script(s)"
	fi
	return 0
}

purge_legacy_scripts() {
	# --delete: stop keeping bodies at all. Everything a shell script can do here
	# is a ksu_susfs call the Lua scripts already make, so a user who says "I
	# deleted them, keep them deleted" means it.
	_delete=0
	[ "$1" = "--delete" ] && _delete=1
	[ -d "$USER_SCRIPTS_DIR" ] || return 0
	_n=0
	for _f in "$USER_SCRIPTS_DIR"/nesusfsm_*.sh; do
		[ -f "$_f" ] || continue
		rm -f "$_f" && _n=$((_n + 1))
	done
	# every place a stray .sh can sit: the 1.x flat dir, the 2.x user dir, and
	# the module's own scripts/ (a hot install merges instead of replacing)
	for _f in "$USER_SCRIPTS_DIR"/*.sh "$USER_LUA_DIR"/*.sh \
		"$MODDIR"/scripts/*.sh "${NESUSFSM_SRC_DIR:-$MODDIR}"/scripts/*.sh; do
		[ -f "$_f" ] || continue
		# the shipped wrappers are the module's own code, never the user's: there
		# is nothing to preserve in them, and keeping them in legacy/ is what kept
		# a "deleted" install looking undeleted
		case "$(basename "$_f")" in
			nesusfsm_*)
				rm -f "$_f" && _n=$((_n + 1))
				continue
				;;
		esac
		if [ "$_delete" -eq 1 ]; then
			rm -f "$_f" && _n=$((_n + 1))
			continue
		fi
		case "$_f" in
			"$USER_SCRIPTS_DIR"/legacy/*) : ;;
			*)
				mkdir -p "$USER_SCRIPTS_DIR/legacy" 2>/dev/null
				# a body that is already in legacy/ is not archived twice
				if [ -f "$USER_SCRIPTS_DIR/legacy/$(basename "$_f")" ]; then
					rm -f "$_f" && _n=$((_n + 1))
				else
					mv -f "$_f" "$USER_SCRIPTS_DIR/legacy/" 2>/dev/null && _n=$((_n + 1))
				fi
				;;
		esac
	done
	# 1.x scratch file, written by the old uname wrapper: nothing reads it now
	if [ -f "$PERSISTENT_DIR/tmp_uname.txt" ]; then
		rm -f "$PERSISTENT_DIR/tmp_uname.txt" && echo "[+] removed tmp_uname.txt (1.x leftover)"
	fi

	# wrappers archived by an earlier version are the same shipped code: drop them
	# out of legacy/ too, so "I deleted the old scripts" stays true
	for _f in "$USER_SCRIPTS_DIR"/legacy/nesusfsm_*.sh; do
		[ -f "$_f" ] || continue
		rm -f "$_f" && _n=$((_n + 1))
	done

	if [ "$_delete" -eq 1 ]; then
		_old=$(ls -1 "$USER_SCRIPTS_DIR"/legacy/*.sh 2>/dev/null | wc -l | tr -d ' ')
		rm -rf "$USER_SCRIPTS_DIR/legacy" 2>/dev/null
		[ "$_old" -gt 0 ] && echo "[+] deleted $_old archived shell script(s); legacy/ is gone"
	fi
	if [ "$_n" -gt 0 ]; then
		if [ "$_delete" -eq 1 ]; then
			echo "[+] deleted $_n shell script(s)"
		else
			echo "[+] removed $_n shell script(s): shipped wrappers deleted, your own kept in scripts/legacy"
		fi
	fi
	[ "$_n" -eq 0 ] && [ "$_delete" -eq 0 ] && echo "[*] no shell scripts to purge"
	return 0
}

# --- script migration ------------------------------------------------------
# 1.6.0 replaced the shell scripts with the lua runtime. What has to happen on
# upgrade: the old .sh files must stop running, the shipped ones must be gone
# (they are bundled now and come from the module dir), and the stage lists have
# to point at the new entries. Nothing is deleted before a snapshot is taken.
write_stage_list() {
	_file="$1"
	shift
	_tmp="$_file.tmp.$$"
	: > "$_tmp"
	for _line in "$@"; do echo "$_line" >> "$_tmp"; done
	mv -f "$_tmp" "$_file" || { rm -f "$_tmp"; return 1; }
}

# does a shipped script write the config? those are the ones an installer may
# leave out: registering one hands it a persistent write on a device nobody
# asked about. the volume key at install time, or NESUSFSM_ALLOW_CONFIG_SCRIPTS=1
# for a terminal run, is the only way in.
script_needs_config() {
	# _sn, not _n: callers loop over _n and a helper that writes it silently
	# empties their variable (this is exactly how the stage lists were written
	# as a bare "bundled:" once)
	_sn=$(needs_of "$1" 2>/dev/null)
	case ",$_sn," in *,config,*) return 0 ;; esac
	return 1
}

# merge, never overwrite. the shipped entries belong to the module; every other
# line is the user's and survives an upgrade. a line pointing at a script that is
# not there is dropped - that is exactly what a stale .sh registration is.
stage_list_merge() {
	_file="$1"
	shift
	_tmp="$_file.tmp.$$"
	_keep="$_file.keep.$$"
	: > "$_keep"
	if [ -f "$_file" ]; then
		while IFS= read -r _l; do
			case "$_l" in ""|\#*) continue ;; esac
			case "$_l" in bundled:*) continue ;; esac
			case "$_l" in *.sh) continue ;; esac
			_n="${_l#user:}"
			[ -f "$USER_LUA_DIR/$_n" ] || continue
			grep -qxF "$_n" "$_keep" 2>/dev/null && continue
			echo "$_n" >> "$_keep"
		done < "$_file"
	fi
	{
		for _e in "$@"; do echo "$_e"; done
		while IFS= read -r _n; do echo "user:$_n"; done < "$_keep"
	} > "$_tmp"
	rm -f "$_keep"
	if [ -f "$_file" ] && cmp -s "$_tmp" "$_file"; then
		rm -f "$_tmp"
		return 0
	fi
	mv -f "$_tmp" "$_file" || { rm -f "$_tmp"; return 1; }
	echo "[+] $(basename "$_file") rewritten"
}

# the stage lists are the one thing an upgrade must fix even when everything else
# reports "already migrated": an old list points at nesusfsm_*.sh files that no
# longer exist, and that is why a kept configuration used to end up with five
# entries that all said "script not found".
sync_stage_lists() {
	_src="${NESUSFSM_SRC_DIR:-$MODDIR}"
	_allow="${NESUSFSM_ALLOW_CONFIG_SCRIPTS:-0}"

	_postfs=""
	for _n in spoof-uname.lua spoof-cmdline.lua; do
		[ -f "$_src/scripts/$_n" ] || continue
		if [ "$_allow" != "1" ] && script_needs_config "$_src/scripts/$_n"; then
			echo "[!] $_n writes your config - not registered (volume up at install to include it)"
			continue
		fi
		_postfs="$_postfs bundled:$_n"
	done

	_boot=""
	for _n in hide-maps.lua hide-paths-loop.lua clean-markers.lua; do
		[ -f "$_src/scripts/$_n" ] || continue
		if [ "$_allow" != "1" ] && script_needs_config "$_src/scripts/$_n"; then
			echo "[!] $_n writes your config - not registered (volume up at install to include it)"
			continue
		fi
		_boot="$_boot bundled:$_n"
	done

	stage_list_merge "$POSTFS_SCRIPTS_FILE" $_postfs
	stage_list_merge "$BOOTCOMPLETED_SCRIPTS_FILE" $_boot

	# cron schedules that still name a shell script are dead weight: the shell
	# runtime is gone, the entry would fail every tick
	if [ -f "$CRON_SCRIPTS_FILE" ]; then
		_cron_tmp="$CRON_SCRIPTS_FILE.tmp.$$"
		: > "$_cron_tmp"
		while IFS= read -r _l; do
			case "$_l" in ""|\#*) continue ;; esac
			case "$_l" in *.sh) continue ;; esac
			grep -qxF "$_l" "$_cron_tmp" 2>/dev/null && continue
			echo "$_l" >> "$_cron_tmp"
		done < "$CRON_SCRIPTS_FILE"
		if cmp -s "$_cron_tmp" "$CRON_SCRIPTS_FILE"; then
			rm -f "$_cron_tmp"
		else
			mv -f "$_cron_tmp" "$CRON_SCRIPTS_FILE" && echo "[+] scripts_cron.txt rewritten"
		fi
	fi
}

migrate_scripts() {
	_marker="$STATE_DIR/scripts_migrated"
	_ver="1.6.0"
	mkdir -p "$PERSISTENT_DIR" "$USER_LUA_DIR" "$SCRATCH_ROOT" 2>/dev/null

	# the shipped shell wrappers are never the user's: sweep them even when the
	# rest of the migration already ran, so a half-finished upgrade heals itself
	for _s in "$USER_SCRIPTS_DIR"/nesusfsm_*.sh; do
		[ -f "$_s" ] && { rm -f "$_s"; echo "[*] removed shipped wrapper: $(basename "$_s")"; }
	done

	# a .sh that survived in scripts/user/ (allowed, never executed) has to go to
	# legacy/ as well: the marker only covers the heavy path, and this sweep runs
	# on every install so an interrupted upgrade cannot leave one behind
	for _s in "$USER_LUA_DIR"/*.sh; do
		[ -f "$_s" ] || continue
		mkdir -p "$USER_SCRIPTS_DIR/legacy" 2>/dev/null
		mv -f "$_s" "$USER_SCRIPTS_DIR/legacy/$(basename "$_s")" 2>/dev/null &&
			echo "[*] moved $(basename "$_s") to scripts/legacy (shell is not executed)"
	done

	if [ "$(cat "$_marker" 2>/dev/null)" != "$_ver" ]; then
		echo "[+] migrating script layout to the lua layout ($_ver)"
		snapshot_configs "pre-migrate:$_ver" force >/dev/null 2>&1 && echo "[*] snapshot taken"

		mkdir -p "$USER_SCRIPTS_DIR/legacy" 2>/dev/null
		_moved=0
		for _f in "$USER_SCRIPTS_DIR"/*.sh; do
			[ -f "$_f" ] || continue
			_b=$(basename "$_f")
			case "$_b" in
				nesusfsm_*)
					# shipped by the module, never the user's own: the lua version
					# replaces it and the old one must not be runnable any more
					rm -f "$_f"
					;;
				*)
					mv -f "$_f" "$USER_SCRIPTS_DIR/legacy/$_b" 2>/dev/null && _moved=$((_moved + 1))
					;;
			esac
		done
		[ "$_moved" -gt 0 ] && echo "[*] $_moved old shell script(s) kept in scripts/legacy (not executed)"

		# 1.6.1 briefly shipped a user-facing switch for the private scratch area.
		# it is the script author's decision, not the user's, so the key is dropped.
		if [ -f "$PERSISTENT_DIR/config.txt" ] && grep -q '^SCRATCH_PRIVATE_MODE=' "$PERSISTENT_DIR/config.txt" 2>/dev/null; then
			_grep_out=$(grep -v '^SCRATCH_PRIVATE_MODE=' "$PERSISTENT_DIR/config.txt")
			printf '%s\n' "$_grep_out" | atomic_write "$PERSISTENT_DIR/config.txt" && echo "[*] dropped SCRATCH_PRIVATE_MODE (author-side setting now)"
		fi

		migrate_comments

		mkdir -p "$STATE_DIR" 2>/dev/null
		echo "$_ver" > "$_marker" 2>/dev/null
		echo "[+] script layout migrated"
	else
		echo "[=] script layout already migrated"
	fi

	# always, on every install and every hot install: see the comment above
	sync_stage_lists
}
# --- end script migration ---

# one KEY=VALUE line in config.txt, atomically. the WebUI uses this for its
# switches so a toggle can never leave a half-written file behind.
set_config() {
	_k="$1"
	_v="$2"
	case "$_k" in
		''|*[!A-Z0-9_]*) echo "[x] invalid config key: $_k"; return 1 ;;
	esac
	_f="$PERSISTENT_DIR/config.txt"
	[ -f "$_f" ] || { echo "#id config.txt" > "$_f"; }
	_a=$($AWK -v k="$_k" -v v="$_v" -v id="$(head -n1 "$_f" 2>/dev/null)" '
		BEGIN { if (id ~ /^#id /) print id; else print "#id config.txt"; done = 0 }
		/^#id / { next }
		index($0, k "=") == 1 { if (!done) { print k "=" v; done = 1 }; next }
		{ print }
		END { if (!done) print k "=" v }
	' "$_f") || return 1
	printf '%s\n' "$_a" | atomic_write "$_f" || return 1
	echo "[>] $_k=$_v"
	autobackup "set:$_k"
}

# the human notes for a config file live outside it now
show_meta() {
	_n="$1"
	[ -z "$_n" ] && { echo "[x] usage: --meta <config file name>"; return 1; }
	_m="$PERSISTENT_DIR/meta/$_n"
	[ -f "$_m" ] || _m="$MODDIR/meta/$_n"
	[ -f "$_m" ] || { echo "[*] no notes for $_n"; return 0; }
	cat "$_m"
}

# --- meta notes ------------------------------------------------------------
# the notes in meta/ belong to the package: their wording changes when the
# module does. a note that still matches the copy shipped last time was never
# touched, so it is replaced; one that differs is the user's and stays.
# a new release can add a config file. Existing installs keep their files, but
# a missing one is seeded from the package template so the CLI and WebUI never
# have to guess whether an empty file is "new" or user-cleared.
seed_missing_configs() {
	_src="${NESUSFSM_SRC_DIR:-$MODDIR}/configs"
	[ -d "$_src" ] || return 0
	_n=0
	for _f in "$_src"/*.txt; do
		[ -f "$_f" ] || continue
		_b=$(basename "$_f")
		[ -f "$PERSISTENT_DIR/$_b" ] && continue
		cp -f "$_f" "$PERSISTENT_DIR/$_b" 2>/dev/null &&
			chmod 644 "$PERSISTENT_DIR/$_b" 2>/dev/null &&
			{ echo "[+] seeded config: $_b"; _n=$((_n + 1)); }
	done
	[ "$_n" -gt 0 ] && autobackup "seed-configs"
	return 0
}

refresh_meta_notes() {
	_ship="${NESUSFSM_SRC_DIR:-$MODDIR}/meta"
	_live="$PERSISTENT_DIR/meta"
	_keep="$STATE_DIR/meta_seed"
	[ -d "$_ship" ] || return 0
	mkdir -p "$_live" "$_keep" 2>/dev/null || return 0
	_new=0
	_kept=0
	for _m in "$_ship"/*; do
		[ -f "$_m" ] || continue
		_b=$(basename "$_m")
		if [ ! -f "$_live/$_b" ]; then
			cp -f "$_m" "$_live/$_b" 2>/dev/null && _new=$((_new + 1))
		elif [ -f "$_keep/$_b" ] && cmp -s "$_live/$_b" "$_keep/$_b"; then
			cmp -s "$_m" "$_live/$_b" || { cp -f "$_m" "$_live/$_b" 2>/dev/null && _new=$((_new + 1)); }
		elif [ ! -f "$_keep/$_b" ]; then
			# first run of this bookkeeping: adopt the live note as-is
			:
		else
			_kept=$((_kept + 1))
		fi
		cp -f "$_m" "$_keep/$_b" 2>/dev/null
	done
	[ "$_new" -gt 0 ] && echo "[*] meta notes: $_new refreshed to this version's wording"
	[ "$_kept" -gt 0 ] && echo "[*] meta notes: $_kept kept (you had edited them)"
	return 0
}

# --- seeding ---------------------------------------------------------------
# copy the shipped runtime and scripts into the config dir, only when the bytes
# differ, so it is safe to call on every boot. returns the number of files it
# refreshed in SEED_CHANGED.
SEED_CHANGED=0
SEED_FORCE=0
seed_runtime() {
	SEED_CHANGED=0
	mkdir -p "$RUNTIME_DIR/core" "$BUNDLED_DIR" 2>/dev/null || return 1
	for _rel in bin/lua-aarch64 core/host.lua core/review.lua core/metaedit.lua; do
		_src="$MODDIR/$_rel"
		[ -f "$_src" ] || continue
		case "$_rel" in
			bin/*) _dst="$RUNTIME_DIR/$(basename "$_rel")" ;;
			*)     _dst="$RUNTIME_DIR/core/$(basename "$_rel")" ;;
		esac
		[ -f "$_dst" ] && cmp -s "$_src" "$_dst" && continue
		cp -f "$_src" "$_dst" 2>/dev/null || continue
		SEED_CHANGED=$((SEED_CHANGED + 1))
	done
	chmod 755 "$RUNTIME_DIR/lua-aarch64" 2>/dev/null
	chmod 644 "$RUNTIME_DIR/core"/*.lua 2>/dev/null

	# a shipped script you edited is yours: the live copy only gets replaced when
	# it still is what the last seed put there. --seed-runtime --force overwrites
	# anyway, for the case where the edit was a mistake
	SEED_KEPT=0
	_tab="$STATE_DIR/seed_md5"
	for _src in "$MODDIR"/scripts/*.lua; do
		[ -f "$_src" ] || continue
		_b=$(basename "$_src")
		_dst="$BUNDLED_DIR/$_b"
		_shipped=$(_hash_one "$_src")
		_last=$(awk -v b="$_b" '$1 == b { print $2; exit }' "$_tab" 2>/dev/null)
		if [ -f "$_dst" ]; then
			_live=$(_hash_one "$_dst")
			if [ -n "$_last" ] && [ "$_live" != "$_last" ] && [ "$SEED_FORCE" != "1" ]; then
				SEED_KEPT=$((SEED_KEPT + 1))
				printf '%s %s\n' "$_b" "$_shipped"
				continue
			fi
			[ "$_live" = "$_shipped" ] && { printf '%s %s\n' "$_b" "$_shipped"; continue; }
		fi
		cp -f "$_src" "$_dst" 2>/dev/null || continue
		SEED_CHANGED=$((SEED_CHANGED + 1))
		printf '%s %s\n' "$_b" "$_shipped"
	done > "$_tab.new" 2>/dev/null
	[ -s "$_tab.new" ] && mv -f "$_tab.new" "$_tab" 2>/dev/null
	rm -f "$_tab.new" 2>/dev/null
	chmod 644 "$BUNDLED_DIR"/*.lua 2>/dev/null

	# a script this build no longer ships must not linger in the live dir
	for _dst in "$BUNDLED_DIR"/*.lua; do
		[ -f "$_dst" ] || continue
		[ -f "$MODDIR/scripts/$(basename "$_dst")" ] || rm -f "$_dst"
	done
	return 0
}

seed_runtime_report() {
	seed_runtime
	_l=$(ls -1 "$BUNDLED_DIR"/*.lua 2>/dev/null | wc -l | tr -d ' ')
	echo "[+] live copy: $RUNTIME_DIR, $BUNDLED_DIR ($_l script(s)), refreshed $SEED_CHANGED file(s)"
	[ "${SEED_KEPT:-0}" -gt 0 ] && echo "[*] kept ${SEED_KEPT} script(s) you had edited (--seed-runtime --force replaces them)"
}

# --- staged updates --------------------------------------------------------
# KernelSU never writes into /data/adb/modules/<id> while the system runs. An
# install lands in /data/adb/modules_update/<id> and the swap happens at boot.
# Readers of the file manager therefore see the previous build, which looks
# exactly like "the install did nothing".
staged_version() {
	[ -d "$STAGED_DIR" ] || return 1
	sed -n 's/^version=//p' "$STAGED_DIR/module.prop" 2>/dev/null | head -n1
}

staged_complete() {
	[ -d "$STAGED_DIR" ] || return 1
	[ -s "$STAGED_DIR/module.prop" ] || return 1
	[ -s "$STAGED_DIR/bin/lua-aarch64" ] || return 1
	[ -n "$(ls -1 "$STAGED_DIR"/scripts/*.lua 2>/dev/null)" ] || return 1
	return 0
}

apply_staged() {
	_want=$(staged_version)
	if [ -z "$_want" ]; then
		echo "[*] nothing staged in $STAGED_DIR: the installed build is what runs"
		return 0
	fi
	if ! staged_complete; then
		echo "[!] $STAGED_DIR is incomplete (no lua binary or no scripts)"
		echo "    not applying it. reinstall the zip, or reboot and let the manager swap"
		return 1
	fi
	_have=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n1)
	echo "[*] installed: ${_have:-unknown}   staged: $_want"
	# copy without deleting: the staged tree is the complete build
	cp -a "$STAGED_DIR"/. "$MODDIR"/ 2>/dev/null || { echo "[!] copy failed"; return 1; }
	sync
	_n=$(ls -1 "$MODDIR"/scripts/*.lua 2>/dev/null | wc -l | tr -d ' ')
	_now=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n1)
	[ "$_now" = "$_want" ] || { echo "[!] module.prop still says ${_now:-?}: keep $STAGED_DIR and reboot"; return 1; }
	[ "$_n" -ge 1 ] || { echo "[!] no scripts after the copy: keep $STAGED_DIR and reboot"; return 1; }
	rm -rf "$STAGED_DIR" 2>/dev/null
	echo "[+] applied $_want to $MODDIR ($_n bundled script(s))"
	echo "[+] removed the staged copy; nothing left for the next boot to swap"
	echo "[*] the payload was replaced under the running shell, so: nesusfsm --reload"
}

# --- snapshot backend ------------------------------------------------------
snapshot_doctor() {
	# the archive tool is a foreign binary in the payload: prove it runs, proves
	# it writes, proves it reads back, before anyone trusts it with a backup
	echo "[*] binary   : $SEVEN_Z"
	if [ ! -x "$SEVEN_Z" ]; then
		echo "[!] not executable - snapshots fall back to tar.gz"
		return 1
	fi
	if ! "$SEVEN_Z" i >/dev/null 2>&1; then
		echo "[!] it does not run on this device (wrong arch, missing linker?)"
		echo "[!] snapshots fall back to tar.gz"
		return 1
	fi
	echo "[*] version  : $("$SEVEN_Z" i 2>/dev/null | sed -n 's/^7-Zip [^ ]* \([0-9][0-9.]*\).*/\1/p' | head -n1)"
	echo "[*] backend  : $(_snap_backend)"
	_t="$BACKUP_ROOT/.doctor.$$"
	rm -rf "$_t" && mkdir -p "$_t/in" && printf 'hello\n' > "$_t/in/MANIFEST"
	# relative path on purpose: an absolute one would be stored inside the
	# archive, and every extraction would recreate the whole directory tree
	if ( cd "$_t/in" && "$SEVEN_Z" a -t7z -ms=off -mx=1 "$_t/probe.7z" MANIFEST ) >/dev/null 2>&1; then
		echo "[+] write    : ok"
	else
		echo "[!] write    : failed"
		rm -rf "$_t"; return 1
	fi
	if "$SEVEN_Z" l -slt "$_t/probe.7z" 2>/dev/null | grep -q '^Path = '; then
		echo "[+] list     : ok"
	else
		echo "[!] list     : failed"
		rm -rf "$_t"; return 1
	fi
	if "$SEVEN_Z" x -y -o"$_t/out" "$_t/probe.7z" >/dev/null 2>&1 && [ -f "$_t/out/MANIFEST" ]; then
		echo "[+] extract  : ok"
	else
		echo "[!] extract  : failed"
		rm -rf "$_t"; return 1
	fi
	rm -rf "$_t"
	echo "[+] snapshots use 7z, one file each, reason inside the archive"
}

drop_legacy_snapshots() {
	# 2.4.0 and older wrote tar.gz. this build does not read them back, so they
	# are dead weight - but they are still the user's data, so the deletion is
	# only ever explicit
	_n=$(legacy_snapshot_count)
	if [ "$_n" = "0" ]; then
		echo "[*] no legacy tar.gz snapshots"
		return 0
	fi
	echo "[*] removing $_n tar.gz snapshot(s) this build cannot restore"
	for _l in "$BACKUP_ROOT"/*.tar.gz "$BACKUP_ROOT"/*.meta; do
		[ -f "$_l" ] || continue
		rm -f "$_l" && echo "[-] $(basename "$_l")"
	done
	for _d in "$BACKUP_ROOT"/snap-*/; do
		[ -d "$_d" ] || continue
		rm -rf "$_d" && echo "[-] $(basename "$_d")/"
	done
	echo "[+] done"
}

show_status() {
	echo "[*] kernel susfs : $(check_kernel_susfs && echo "yes (config or helper)" || echo "not confirmed")"
	echo "[*] userspace    : ${SUSFS_BIN}"
	echo "[*] version      : $(susfs show version 2>/dev/null)"
	echo "[*] variant      : $(susfs show variant 2>/dev/null)"
	echo "[*] features     :"
	susfs show enabled_features 2>/dev/null
	echo "[*] backup root  : $BACKUP_ROOT ($(du -sh "$BACKUP_ROOT" 2>/dev/null | cut -f1))"
	echo "[*] auto backup  : $(cfg_get ENABLE_AUTO_BACKUP 1) (every $(cfg_get AUTO_BACKUP_INTERVAL 1800)s)"
	echo "[*] retention    : $(cfg_get KEEP_BACKUPS 12) snaps / $(cfg_get BACKUP_MAX_AGE_DAYS 7)d / $(cfg_get BACKUP_MAX_MB 20)MB"
	_n7=$(ls "$BACKUP_ROOT"/*.7z 2>/dev/null | wc -l | tr -d ' ')
	_nt=$(legacy_snapshot_count)
	echo "[*] snapshots    : $_n7 (7z), $_nt (tar.gz) - archiver: $(_snap_backend)"
	if [ "${_nt:-0}" -gt 0 ] && [ "$(_snap_backend)" = "7z" ]; then
		echo "                   tar.gz archives are from 2.4.0 or older and are not"
		echo "                   restored by this build (--drop-legacy-snapshots deletes them)"
	fi
	_latest=$(latest_backup)
	[ -n "$_latest" ] && echo "[*] latest       : $_latest ($(snapshot_meta_field "$_latest" reason))"
	_keepver=$(sed -n 's/^versionCode=//p' "$MODULE_PROP_KEEP" 2>/dev/null | head -n1)
	echo "[*] prop keep    : $(module_prop_intact "$MODULE_PROP_KEEP" && echo "intact (versionCode ${_keepver:-?})" || echo "missing")"
	echo "[*] boot stage   : $(boot_stage)"
	_stg=$(staged_version)
	if [ -n "$_stg" ]; then
		echo "[*] staged       : $_stg in modules_update, not applied yet"
		echo "                   reboot, or: nesusfsm --apply-staged"
	fi
	_lua_n=$(ls -1 "$USER_LUA_DIR"/*.lua 2>/dev/null | wc -l)
	_sh_n=$(ls -1 "$USER_SCRIPTS_DIR"/*.sh "$USER_LUA_DIR"/*.sh 2>/dev/null | wc -l)
	_leg_n=$(ls -1 "$USER_SCRIPTS_DIR"/legacy/*.sh 2>/dev/null | wc -l)
	echo "[*] scripts      : $_lua_n user lua, $_sh_n stray shell, $_leg_n in legacy (not executed)"
	_bund=$(ls -1 "$BUNDLED_DIR"/*.lua 2>/dev/null | wc -l)
	_bsrc=$(ls -1 "$MODDIR"/scripts/*.lua 2>/dev/null | wc -l)
	_pf=$([ -f "$POSTFS_SCRIPTS_FILE" ] && grep -cvE '^\s*(#|$)' "$POSTFS_SCRIPTS_FILE" 2>/dev/null || echo 0)
	_bc=$([ -f "$BOOTCOMPLETED_SCRIPTS_FILE" ] && grep -cvE '^\s*(#|$)' "$BOOTCOMPLETED_SCRIPTS_FILE" 2>/dev/null || echo 0)
	echo "[*] bundled      : $_bund in $BUNDLED_DIR"
	[ "$_bund" != "$_bsrc" ] && echo "                   $_bsrc in the package ($MODDIR/scripts)"
	echo "[*] schedule     : early=$_pf, boot=$_bc"
	echo "[*] runtime      : $LUA_BIN"
	echo "                   $CORE_DIR"
	[ -f "$MODDIR/scripts.manifest" ] &&
		echo "[*] payload      : $(wc -l < "$MODDIR/scripts.manifest" 2>/dev/null | tr -d ' ') in manifest"
	if [ -f "$PERSISTENT_DIR/.state/payload_check" ]; then
		echo "[*] verified     : $(cat "$PERSISTENT_DIR/.state/payload_check" 2>/dev/null)"
	else
		echo "[*] verified     : not yet (runs at boot, or: nesusfsm --verify)"
	fi
	echo "[*] status line  : every $(cfg_get STATUS_UPDATE_INTERVAL 600)s, blocked while boot_stage=early"
}

show_help () {
	echo "[%] $( grep '^description=' $MODDIR/module.prop | sed 's/description=//' )"
	echo "usage:"
	printf " --reload \t\t\t\treapply every config now (late stage, no reboot)\n"
	printf " --action \t\t\t\tfull apply (early+late stage)\n"
	printf " --stage-early \t\t\t\tpost-fs-data stage only\n"
	printf " --stage-late \t\t\t\tboot-completed stage only\n"
	printf " --status \t\t\t\tshow susfs version / variant / enabled features\n"
	printf " --status-report \t\t\tsilently refresh module.prop's live status line\n"
	printf "\n"
	printf "if [file] is given it is appended (deduped) into the default list, then applied:\n"
	printf " --apply-sus-paths [file] \t\tadd_sus_path from list\n"
	printf " --apply-sus-paths-loop [file] \t\tadd_sus_path_loop from list\n"
	printf " --apply-sus-paths-wait [file] \t\tapply existing paths from sus_paths_wait.txt (watcher handles missing/recreated)\n"
	printf " --apply-app-hide [file] \t\tapply root-app sandbox paths from app_hide.txt\n"
	printf " --watch-sus-paths \t\t\tbackground watcher for missing/recreated paths\n"
	printf " --apply-sus-maps [file] \t\tadd_sus_map from list\n"
	printf " --apply-kstat-add [file] \t\tstage add_sus_kstat from list\n"
	printf " --apply-kstat-update [file] \t\tcommit update_sus_kstat from list\n"
	printf " --apply-open-redirect [file] \t\tadd_open_redirect from list\n"
	printf " --apply-uname [file] \t\t\tset_uname from config\n"
	printf " --apply-cmdline-bootconfig [file] \tset_cmdline_or_bootconfig from file\n"
	printf " --apply-toggles <early|late> [file] \tapply hide_sus_mnts/enable_log/avc_log_spoofing from config\n"
	printf " --run-script <file.lua> \t\trun a user script from UserHub\n"
	printf " --script-caps <file.lua> \t\tprint the capabilities allowed for a script\n"
	printf " --set-script-caps <file.lua> <csv> \tallow read,kernel,config,files for a script\n"
	printf " --caps-log [n] \t\t\tshow who changed which capabilities, newest last\n"
	printf " --install-log [n] \t\t\twhat the last install actually did (migration output)\n"
	printf " --sync-module \t\t\treseed the live runtime and scripts, drop extras\n"
	printf " --seed-runtime \t\t\tcopy the shipped runtime and scripts now\n"
	printf " --apply-staged \t\t\tswap a staged update in now, no reboot\n"
	printf " --snapshot-doctor \t\t\tprove the archive tool writes and reads\n"
	printf " --drop-legacy-snapshots \tdelete tar.gz snapshots this build cannot restore\n"
	printf " --verify [--quiet] \t\t\tcheck every payload file against its md5\n"
	printf " --diagnose [path] \t\t\tdump everything needed to debug an install\n"
	printf " --review <file.lua> [--json] \t\tlist what a script is allowed to do, no execution\n"
	printf " --approve <file.lua> \t\t\tapprove this exact content (bound to its md5)\n"
	printf " --revoke <file.lua> \t\t\twithdraw an approval\n"
	printf " --migrate \t\t\t\tbring the script dir up to the current layout\n"
	printf " --purge-legacy [--delete] \t\tremove shell scripts from before 1.6.0 (--delete drops your own too)\n"
	printf " --meta <file> \t\t\tdisplay the notes that used to sit inside that config\n"
	printf " --set-config <KEY> <value> \t\tset one config.txt value atomically\n"
	printf " --run-postfs-scripts \t\t\trun all UserHub scripts flagged for post-fs-data\n"
	printf " --run-bootcompleted-scripts \t\trun all UserHub scripts flagged for boot-completed\n"
	printf " --sync-cron-scripts \t\t\trebuild the cron schedule from scripts_cron.txt\n"
	printf "\n"
	printf "backup (enabled by default, snapshots live outside the config dir):\n"
	printf " --backup [reason] \t\t\tsnapshot every tracked file now\n"
	printf " --backups \t\t\t\tlist snapshots\n"
	printf " --backups-json \t\t\tmachine-readable snapshot list\n"
	printf " --backup-status-json \t\t\tmachine-readable backup state\n"
	printf " --restore [snap|latest] \t\trestore a snapshot into the config dir\n"
	printf " --self-heal \t\t\t\tbring back missing/truncated configs from the latest snapshot\n"
	printf "\n"
	printf " --help \t\t\t\tdisplays this message\n"
}

case "$1" in
	--reload) reload; exit ;;
	--action) action; exit ;;
	--stage-early) NESUSFSM_EARLY=1; export NESUSFSM_EARLY; stage_early; exit ;;
	--stage-late) stage_late; exit ;;
	--status) show_status; exit ;;
	--status-report) status_report "$2"; exit ;;
	--backup) snapshot_configs "${2:-manual}" force; exit ;;
	--backup-auto) snapshot_configs "${2:-auto}" auto; exit ;;
	--backups) list_backups; exit ;;
	--backups-json) list_backups_json; exit ;;
	--backup-json) backup_page_json; exit ;;
	--backup-status-json) backup_status_json; exit ;;
	--restore) restore_backup "${2:-latest}"; exit ;;
	--self-heal) self_heal_configs; exit ;;
	--apply-sus-paths) apply_sus_paths "$2"; exit ;;
	--apply-sus-paths-loop) apply_sus_paths_loop "$2"; exit ;;
	--apply-sus-paths-wait) apply_sus_paths_wait "$2"; exit ;;
	--apply-app-hide) apply_app_hide_paths "$2"; exit ;;
	--watch-sus-paths) watch_sus_paths; exit ;;
	--apply-sus-maps) apply_sus_maps "$2"; exit ;;
	--apply-kstat-add) apply_kstat_add "$2"; exit ;;
	--apply-kstat-update) apply_kstat_update "$2"; exit ;;
	--apply-open-redirect) apply_open_redirect "$2"; exit ;;
	--apply-uname) apply_uname "$2"; exit ;;
	--apply-cmdline-bootconfig) apply_cmdline_bootconfig "$2"; exit ;;
	--apply-toggles) apply_toggles "$2" "$3"; exit ;;
	--run-script) shift; run_script "$1"; exit ;;
	--run-postfs-scripts) run_stage_scripts "$POSTFS_SCRIPTS_FILE"; exit ;;
	--run-bootcompleted-scripts) run_stage_scripts "$BOOTCOMPLETED_SCRIPTS_FILE"; exit ;;
	--sync-cron-scripts) sync_cron_scripts; exit ;;
	--migrate) seed_missing_configs; purge_legacy_scripts; migrate_scripts; refresh_meta_notes; exit ;;
	--purge-legacy) shift; purge_legacy_scripts "${1:-}"; exit ;;
	--sync-module) sync_module_scripts; exit ;;
	--seed-runtime)
		shift
		[ "${1:-}" = "--force" ] && SEED_FORCE=1
		seed_runtime_report
		exit
		;;
	--apply-staged) apply_staged; exit ;;
	--snapshot-doctor) snapshot_doctor; exit ;;
	--drop-legacy-snapshots) drop_legacy_snapshots; exit ;;
	--verify) shift; verify_payload "$@"; exit ;;
	--diagnose) shift; diagnose "$1"; exit ;;
	--meta) shift; show_meta "$1"; exit ;;
	--set-config) shift; set_config "$1" "$2"; exit ;;
	--set-script-meta) shift; set_script_meta "$1" "$2" "$3"; exit ;;
	--script-caps) shift; _s=$(caps_state "$1"); echo "${_s#* }" ;;
	--set-script-caps) shift; set_script_caps "$1" "$2"; exit ;;
	--caps-log)
		shift
		[ -f "$CAPS_LOG" ] || { echo "[*] no capability change recorded yet"; exit 0; }
		if [ -n "$1" ] && [ "$1" -gt 0 ] 2>/dev/null; then
			tail -n "$1" "$CAPS_LOG"
		else
			cat "$CAPS_LOG"
		fi
		exit ;;
	--install-log)
		shift
		_lg="$STATE_DIR/install.log"
		[ -f "$_lg" ] || { echo "[*] no install log yet"; exit 0; }
		if [ -n "$1" ] && [ "$1" -gt 0 ] 2>/dev/null; then
			tail -n "$1" "$_lg"
		else
			cat "$_lg"
		fi
		exit ;;
	--scripts-json) NO_BANNER=1; scripts_json; exit ;;
	--review) shift; review_script "$1" "$2"; exit ;;
	--approve) shift; approve_script "$1"; exit ;;
	--revoke) shift; revoke_script "$1"; exit ;;
	--help) show_help; exit 0 ;;
	*)
		echo "[x] unknown option: ${1:-<none>}"
		echo "[!] run 'nesusfsm --help' for the list"
		exit 1
		;;
esac

# EOF
