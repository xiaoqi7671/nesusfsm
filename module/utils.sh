#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# manager-only: nothing in this file may load, download or insmod a kernel module.
PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/data/data/com.termux/files/usr/bin:$PATH
MODDIR="${NESUSFSM_MODDIR_OVERRIDE:-/data/adb/modules/nesusfsm}"
STAGED_DIR="/data/adb/modules_update/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"
RUNTIME_DIR="$PERSISTENT_DIR/runtime"
BUNDLED_DIR="$PERSISTENT_DIR/scripts/bundled"
# the archive tool that makes a snapshot self-contained: 7z keeps the file index
# at the end of the file, so reading one snapshot's name/size/time/reason costs a
# read of its tail, not a decompression of the whole thing
SEVEN_Z="${SEVEN_Z:-$MODDIR/bin/7zr}"
SUSFS_BIN="${SUSFS_BIN:-/data/adb/ksu/bin/ksu_susfs}"
SUSFS_MIN_VERSION="v2.2.0"

# backups live outside the config dir on purpose: if /data/adb/nesusfsm gets
# truncated or wiped by a crash, the snapshots must still be there
BACKUP_ROOT="/data/adb/nesusfsm_backups"
STATE_DIR="$PERSISTENT_DIR/.state"
BOOT_STAGE_FILE="$STATE_DIR/boot_stage"

# cold copy of module.prop: written once per version, never on the status loop
MODULE_PROP_KEEP="$BACKUP_ROOT/module.prop.keep"

# every file this module rewrites or reads at boot: treated as unsafe storage
SAFE_LIST="config.txt sus_paths.txt sus_paths_loop.txt sus_paths_wait.txt app_hide.txt sus_maps.txt kstat_paths.txt open_redirect.txt uname.txt cmdline_or_bootconfig.txt scripts_postfs.txt scripts_bootcompleted.txt scripts_cron.txt"

# state that belongs to the user's decisions rather than to the module's
# runtime: an approval costs a review to redo, a capability switch costs a
# decision. they go into the snapshot too, and they are md5-bound, so a
# restored entry cannot silently apply to code it was not given for.
STATE_SNAPSHOT_LIST="script_caps script_trust script_caps.log"

banner() {
	local dir="${1:-$MODDIR}"
	local module_prop="$dir/module.prop"
	local banner_file="$dir/banner"
	local author=$(sed -n 's/^author=//p' "$module_prop" 2>/dev/null)
	local version=$(sed -n 's/^version=//p' "$module_prop" 2>/dev/null)

	[ -f "$banner_file" ] && cat "$banner_file"

	echo "Authors:  ${author:-Unknown}"
	echo "Version: ${version:-Unknown}"
	_sv=$(sed -n 's/^version=//p' "$STAGED_DIR/module.prop" 2>/dev/null | head -n1)
	if [ -n "$_sv" ] && [ "$_sv" != "$version" ]; then
		echo "Staged:  $_sv (in modules_update - not applied yet)"
		echo "         nesusfsm --apply-staged    to use it now"
	fi
	echo
}

# --- preflight, observation only -------------------------------------------
# these two only look. Nothing here downloads, insmods or enables anything:
# the whole point of this module is that it never touches the kernel side.

# does the user-space helper exist and answer at all?
check_susfs_tool() {
	[ -x "$SUSFS_BIN" ] || return 1
	"$SUSFS_BIN" show version >/dev/null 2>&1
}

# is susfs compiled into the running kernel? Android usually ships no
# /proc/config.gz, so a helper that answers counts as "yes as far as we can
# tell" - the status line says exactly that instead of pretending to know.
check_kernel_susfs() {
	if [ -r /proc/config.gz ] && command -v zcat >/dev/null 2>&1; then
		zcat /proc/config.gz 2>/dev/null | grep -q '^CONFIG_KSU_SUSFS=y' && return 0
	fi
	if [ -r "/boot/config-$(uname -r)" ]; then
		grep -q '^CONFIG_KSU_SUSFS=y' "/boot/config-$(uname -r)" 2>/dev/null && return 0
	fi
	check_susfs_tool
}

cfg_get() {
	# cfg_get KEY DEFAULT [FILE]
	_key="$1"
	_default="$2"
	_file="${3:-$PERSISTENT_DIR/config.txt}"
	_val=$(grep "^${_key}=" "$_file" 2>/dev/null | tail -n1 | cut -d'=' -f2-)
	[ -z "$_val" ] && _val="$_default"
	echo "$_val"
}

get_all_files() {
	local dir="$1"
	find "$dir" -type f 2>/dev/null | sed "s|^$dir/||"
}

# --- boot stage ------------------------------------------------------------
set_boot_stage() {
	mkdir -p "$STATE_DIR" 2>/dev/null || return 1
	echo "$1" > "$BOOT_STAGE_FILE.tmp.$$" 2>/dev/null &&
		mv -f "$BOOT_STAGE_FILE.tmp.$$" "$BOOT_STAGE_FILE" 2>/dev/null
}

boot_stage() { cat "$BOOT_STAGE_FILE" 2>/dev/null; }

# never touch files while the kernel is still coming up
boot_settled() {
	[ "$(getprop sys.boot_completed)" = "1" ] || return 1
	_uptime=$(cut -d. -f1 /proc/uptime 2>/dev/null)
	[ -n "$_uptime" ] || return 1
	[ "$_uptime" -ge "$(cfg_get STATUS_MIN_UPTIME 120)" ] || return 1
	return 0
}

# --- write safety ----------------------------------------------------------
# rename is atomic, "cat > file" is not: a crash mid-write leaves a truncated
# config behind. Every write of a tracked file goes through this.
atomic_write() {
	# atomic_write <file>   (stdin -> file, atomically)
	_target="$1"
	[ -z "$_target" ] && return 1
	_tmp="${_target}.tmp.$$"
	cat > "$_tmp" || { rm -f "$_tmp"; return 1; }
	mv -f "$_tmp" "$_target" || { rm -f "$_tmp"; return 1; }
	return 0
}

# --- module.prop cold copy -------------------------------------------------
module_prop_intact() {
	# a prop that lost everything but the description line is not intact
	[ -s "$1" ] || return 1
	for _k in id name version versionCode author description; do
		grep -q "^${_k}=." "$1" 2>/dev/null || return 1
	done
	return 0
}

# write the cold copy only when its versionCode differs from the installed one,
# so the status loop never touches it
module_prop_keep_sync() {
	_src="$MODDIR/module.prop.baseline"
	[ -s "$_src" ] || _src="$MODDIR/module.prop"
	[ -s "$_src" ] || return 1

	if [ -s "$MODULE_PROP_KEEP" ]; then
		_new=$(sed -n 's/^versionCode=//p' "$_src" 2>/dev/null | head -n1)
		_old=$(sed -n 's/^versionCode=//p' "$MODULE_PROP_KEEP" 2>/dev/null | head -n1)
		if [ -n "$_new" ] && [ "$_new" = "$_old" ]; then
			return 0
		fi
	fi

	mkdir -p "$BACKUP_ROOT" 2>/dev/null
	cat "$_src" > "$MODULE_PROP_KEEP.tmp.$$" 2>/dev/null &&
		mv -f "$MODULE_PROP_KEEP.tmp.$$" "$MODULE_PROP_KEEP" 2>/dev/null
}

heal_module_prop() {
	module_prop_intact "$MODDIR/module.prop" && return 0

	for _c in "$MODULE_PROP_KEEP" "$MODDIR/module.prop.baseline"; do
		[ -s "$_c" ] || continue
		module_prop_intact "$_c" || continue
		cp -f "$_c" "$MODDIR/module.prop.tmp.$$" 2>/dev/null &&
			mv -f "$MODDIR/module.prop.tmp.$$" "$MODDIR/module.prop" 2>/dev/null || continue
		echo "[+] module.prop restored from $(basename "$_c")"
		echo "[$(date 2>/dev/null)] module.prop restored from $_c" >> "$PERSISTENT_DIR/backup.log" 2>/dev/null
		return 0
	done

	echo "[!] module.prop is damaged and no usable copy was found"
	return 1
}

# --- snapshot subsystem ----------------------------------------------------
# android ships a tar+gzip (toybox) and KernelSU ships busybox; both are fine
compressor() {
	command -v busybox >/dev/null 2>&1 && { echo busybox; return 0; }
	command -v tar >/dev/null 2>&1 && { echo tar; return 0; }
	echo ""
}

# 7z when the shipped binary runs, gzip+tar otherwise. a broken archive tool must
# never be the reason backups stop: the fallback is the format 2.4.0 wrote.
_snap_backend() {
	if [ -z "${_SNAP_BACKEND:-}" ]; then
		if [ -x "$SEVEN_Z" ] && "$SEVEN_Z" i >/dev/null 2>&1; then
			_SNAP_BACKEND=7z
		else
			_SNAP_BACKEND=tar
		fi
	fi
	echo "$_SNAP_BACKEND"
}

snapshot_bases() {
	# snapshots are .7z. tar.gz archives written by 2.4.0 and older are not read
	# back any more; they stay on disk until --drop-legacy-snapshots says so.
	# only when the archive tool itself is missing does this fall back to tar.gz,
	# because a device that can still make backups is better than a strict one
	if [ "$(_snap_backend)" = "tar" ]; then
		for _a in "$BACKUP_ROOT"/*.tar.gz; do
			[ -f "$_a" ] && basename "$_a" .tar.gz
		done 2>/dev/null | sort -u
		return 0
	fi
	for _a in "$BACKUP_ROOT"/*.7z; do
		[ -f "$_a" ] && basename "$_a" .7z
	done 2>/dev/null | sort -u
}

legacy_snapshot_count() {
	_n=0
	for _l in "$BACKUP_ROOT"/*.tar.gz "$BACKUP_ROOT"/snap-*/; do
		[ -e "$_l" ] && _n=$((_n + 1))
	done
	echo "$_n"
}

snapshot_name_time() {
	# snap-20261212-193053 -> "2026-12-12 19:30:53": the name already carries it,
	# so nothing extra is stored and nothing has to be opened
	printf '%s\n' "$1" | sed -n 's/^snap-\(....\)\(..\)\(..\)-\(..\)\(..\)\(..\).*/\1-\2-\3 \4:\5:\6/p'
}

snapshot_meta_field() {
	# snapshot_meta_field <base> <reason|time|size|format>
	_b="$1"; _k="$2"; _p="$BACKUP_ROOT/$_b.7z"
	case "$_k" in
		time) snapshot_name_time "$_b"; return 0 ;;
	esac
	[ -f "$_p" ] || return 0
	[ "$(_snap_backend)" = "7z" ] || return 0
	# the reason rides in the name of a zero-byte marker entry, and 7z keeps its
	# entry index at the end of the file: reading it is a tail read, not a
	# decompression of the archive
	"$SEVEN_Z" l -slt "$_p" 2>/dev/null | awk -v want="$_k" '
		/^Path = / {
			line = substr($0, 8)
			if (line ~ /^META_reason=/) reason = substr(line, 13)
			next
		}
		/^Physical Size = / { if (!size) size = substr($0, 17) + 0 }
		END {
			if (want == "reason") print reason
			else if (want == "size") { if (size >= 1048576) printf("%.1fM\n", size / 1048576); else printf("%.0fK\n", size / 1024) }
			else if (want == "format") print "7z"
		}'
}

snapshot_path() {
	if [ -f "$BACKUP_ROOT/$1.7z" ]; then echo "$BACKUP_ROOT/$1.7z"; return 0; fi
	[ -f "$BACKUP_ROOT/$1.tar.gz" ] && echo "$BACKUP_ROOT/$1.tar.gz"
	return 0
}

latest_backup() { snapshot_bases | tail -n1; }

# content hash, not metadata: two edits within the same second, or an edit that
# keeps the size, must still register as a change
_hasher() {
	if command -v md5sum >/dev/null 2>&1; then echo md5sum; return 0; fi
	if command -v cksum >/dev/null 2>&1; then echo cksum; return 0; fi
	echo ""
}

_hash_one() {
	# _hash_one <file> -> digest, or size+mtime when no hasher exists
	_h=$(_hasher)
	case "$_h" in
		md5sum) md5sum "$1" 2>/dev/null | cut -d' ' -f1 ;;
		cksum)  cksum "$1" 2>/dev/null | cut -d' ' -f1-2 ;;
		*)      ls -l "$1" 2>/dev/null | awk '{print $5, $6, $7, $8}' ;;
	esac
}

config_fingerprint() {
	{
		for _f in $SAFE_LIST; do
			[ -f "$PERSISTENT_DIR/$_f" ] || continue
			printf '%s\t' "$_f"
			_hash_one "$PERSISTENT_DIR/$_f"
		done
		for _d in scripts meta; do
			[ -d "$PERSISTENT_DIR/$_d" ] || continue
			find "$PERSISTENT_DIR/$_d" -type f 2>/dev/null | sort | while read -r _s; do
				printf '%s\t' "${_s#$PERSISTENT_DIR/}"
				_hash_one "$_s"
			done
		done
		# a capability the user switched on, or an approval they gave, is a
		# change worth a snapshot on its own
		for _f in $STATE_SNAPSHOT_LIST; do
			[ -f "$STATE_DIR/$_f" ] || continue
			printf '.state/%s\t' "$_f"
			_hash_one "$STATE_DIR/$_f"
		done
	} 2>/dev/null | { _h=$(_hasher); case "$_h" in md5sum) md5sum ;; cksum) cksum ;; *) cat ;; esac; } | cut -d' ' -f1
}

prune_backups() {
	_keep=$(cfg_get KEEP_BACKUPS 12)
	[ "$_keep" -ge 1 ] 2>/dev/null || _keep=12
	_maxage=$(cfg_get BACKUP_MAX_AGE_DAYS 7)
	_maxmb=$(cfg_get BACKUP_MAX_MB 20)

	# 1) age
	if [ "$_maxage" -ge 1 ] 2>/dev/null; then
		find "$BACKUP_ROOT" -maxdepth 1 -name 'snap-*.7z' -mtime +"$_maxage" 2>/dev/null |
			while read -r _old; do rm -rf "$_old"; done
	fi

	# 2) count
	_total=$(snapshot_bases | wc -l)
	if [ "$_total" -gt "$_keep" ]; then
		snapshot_bases | head -n $((_total - _keep)) | while read -r _b; do
			rm -f "$BACKUP_ROOT/$_b.7z"
		done
	fi

	# 3) total size cap
	[ "$_maxmb" -ge 1 ] 2>/dev/null || return 0
	_used=$(du -sm "$BACKUP_ROOT" 2>/dev/null | cut -f1)
	[ -z "$_used" ] && return 0
	while [ "$_used" -gt "$_maxmb" ]; do
		_b=$(snapshot_bases | head -n1)
		[ -z "$_b" ] && break
		rm -rf "$BACKUP_ROOT/$_b" "$BACKUP_ROOT/$_b.tar.gz" "$BACKUP_ROOT/$_b.meta"
		_used=$(du -sm "$BACKUP_ROOT" 2>/dev/null | cut -f1)
	done
}

# --- backup lock -----------------------------------------------------------
# the WebUI save path and the service timer can try to snapshot at the same
# time; without a lock one of them can prune the snapshot the other just wrote
BACKUP_LOCK="$BACKUP_ROOT/.lock"

backup_lock() {
	# reentrant: --restore snapshots before restoring, and must not release the
	# outer lock when the nested snapshot finishes
	_BACKUP_LOCK_DEPTH=$((${_BACKUP_LOCK_DEPTH:-0} + 1))
	[ "$_BACKUP_LOCK_DEPTH" -gt 1 ] && return 0
	mkdir -p "$BACKUP_ROOT" 2>/dev/null
	_i=0
	while ! mkdir "$BACKUP_LOCK" 2>/dev/null; do
		_i=$((_i + 1))
		if [ "$_i" -ge 50 ]; then
			# holder died mid-snapshot: the lock is a directory, never data
			rm -rf "$BACKUP_LOCK"
			mkdir "$BACKUP_LOCK" 2>/dev/null && break
		fi
		sleep 0.1 2>/dev/null || sleep 1
	done
	echo $$ > "$BACKUP_LOCK/pid" 2>/dev/null
}

backup_unlock() {
	[ "${_BACKUP_LOCK_DEPTH:-0}" -gt 0 ] && _BACKUP_LOCK_DEPTH=$((_BACKUP_LOCK_DEPTH - 1))
	[ "${_BACKUP_LOCK_DEPTH:-0}" -gt 0 ] && return 0
	rm -rf "$BACKUP_LOCK" 2>/dev/null
}

# leftovers from a killed snapshot/restore/heal: invisible to prune_backups but
# counted by du when the size cap is enforced, so they can evict real snapshots
clean_backup_leftovers() {
	rm -rf "$BACKUP_ROOT"/.stage.* "$BACKUP_ROOT"/.restore.* "$BACKUP_ROOT"/.heal.* 2>/dev/null
}

snapshot_configs() {
	backup_lock
	_snapshot_configs_body "$@"
	_rc=$?
	backup_unlock
	return $_rc
}

_snapshot_configs_body() {
	# snapshot_configs [reason] [auto]
	_reason="${1:-manual}"
	_mode="${2:-force}"

	[ "$(cfg_get ENABLE_AUTO_BACKUP 1)" = "1" ] || { [ "$_mode" = "auto" ] && return 0; }

	mkdir -p "$BACKUP_ROOT" "$STATE_DIR" 2>/dev/null || return 1

	_hash=$(config_fingerprint)

	if [ "$_mode" = "auto" ]; then
		_last="$STATE_DIR/last_backup_hash"
		[ -f "$_last" ] && [ "$(cat "$_last" 2>/dev/null)" = "$_hash" ] && return 0

		_min=$(cfg_get BACKUP_MIN_INTERVAL 300)
		_now=$(date +%s 2>/dev/null)
		_prev=$(cat "$STATE_DIR/last_backup_time" 2>/dev/null)
		if [ -n "$_now" ] && [ -n "$_prev" ] && [ "$((_now - _prev))" -lt "$_min" ] 2>/dev/null; then
			return 0
		fi
	fi

	_stamp=$(date +%Y%m%d-%H%M%S 2>/dev/null)
	[ -z "$_stamp" ] && _stamp=$(date +%s 2>/dev/null)
	[ -z "$_stamp" ] && return 1

	_base="snap-$_stamp"
	_n=1
	while [ -e "$BACKUP_ROOT/$_base.tar.gz" ] || [ -d "$BACKUP_ROOT/$_base" ]; do
		_base="snap-$_stamp-$_n"
		_n=$((_n + 1))
	done

	clean_backup_leftovers
	_stage="$BACKUP_ROOT/.stage.$$"
	rm -rf "$_stage"
	mkdir -p "$_stage" || return 1
	# created up front so a snapshot always has one, whatever happens below
	: > "$_stage/MANIFEST"

	for _f in $SAFE_LIST; do
		[ -f "$PERSISTENT_DIR/$_f" ] && cp -f "$PERSISTENT_DIR/$_f" "$_stage/" 2>/dev/null
	done
	# scripts are part of the module's state and are protected like configs.
	# two documented exceptions: a file renamed to *.nobak, and a script that
	# says so itself with meta{ backup = "off" } - the review screen shows that
	# before anyone approves it
	[ -d "$PERSISTENT_DIR/scripts" ] && cp -a "$PERSISTENT_DIR/scripts" "$_stage/" 2>/dev/null
	for _nob in "$PERSISTENT_DIR"/scripts/user/*.nobak "$PERSISTENT_DIR"/scripts/scratch/*/*.nobak; do
		[ -f "$_nob" ] || continue
		rm -f "$_stage/scripts/${_nob#$PERSISTENT_DIR/scripts/}" 2>/dev/null
	done
	# a .sh in scripts/ or scripts/user/ cannot run any more (there is no shell
	# runtime), and carrying a second copy of it into every snapshot is how a
	# restore put the old layout back after the installer had just cleared it.
	# the bodies that matter are kept once, in scripts/legacy
	for _dead in "$_stage"/scripts/*.sh "$_stage"/scripts/user/*.sh; do
		[ -f "$_dead" ] || continue
		rm -f "$_dead" 2>/dev/null
	done
	for _opt in "$PERSISTENT_DIR"/scripts/user/*.lua; do
		[ -f "$_opt" ] || continue
		grep -qE 'backup[[:space:]]*=[[:space:]]*"off"' "$_opt" 2>/dev/null &&
			rm -f "$_stage/scripts/user/$(basename "$_opt")" 2>/dev/null
	done
	[ -d "$PERSISTENT_DIR/meta" ] && cp -a "$PERSISTENT_DIR/meta" "$_stage/" 2>/dev/null
	[ -d "$PERSISTENT_DIR/crontabs" ] && cp -a "$PERSISTENT_DIR/crontabs" "$_stage/" 2>/dev/null
	if [ -f "$PERSISTENT_DIR/.webui_config/custom.css" ]; then
		mkdir -p "$_stage/.webui_config" 2>/dev/null
		cp -f "$PERSISTENT_DIR/.webui_config/custom.css" "$_stage/.webui_config/" 2>/dev/null
	fi
	for _sf in $STATE_SNAPSHOT_LIST; do
		[ -f "$STATE_DIR/$_sf" ] || continue
		mkdir -p "$_stage/.state" 2>/dev/null
		cp -f "$STATE_DIR/$_sf" "$_stage/.state/" 2>/dev/null
	done
	[ -f "$MODDIR/module.prop" ] && cp -f "$MODDIR/module.prop" "$_stage/" 2>/dev/null

	# what this snapshot is goes inside it, as the first entry, instead of
	# sitting next to it: one file per snapshot, and copying the archive
	# somewhere else no longer loses the reason it was taken
	_mtime=$(date 2>/dev/null)
	_mver=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)
	_mcount=$(find "$_stage" -type f 2>/dev/null | wc -l | tr -d ' ')
	_manifest() {
		# _manifest <format>
		printf 'reason=%s\nhash=%s\ntime=%s\nformat=%s\nversion=%s\nfiles=%s\n' \
			"$_reason" "$_hash" "$_mtime" "$1" "$_mver" "$_mcount" > "$_stage/MANIFEST"
	}
	_manifest 7z

	# the reason travels as a zero-byte marker entry whose *name* carries it:
	# 7z keeps its entry index at the tail, so any reader gets the reason from a
	# tail read and never opens the payload. the MANIFEST inside stays the
	# authoritative copy, this is only the index
	_safe_reason=$(printf '%s' "$_reason" | tr '/' '_')
	: > "$_stage/META_reason=$_safe_reason" 2>/dev/null

	_out=""
	if [ "$(_snap_backend)" = "7z" ]; then
		# MANIFEST and the marker first in the file list: nothing depends on the
		# order for 7z, but a stream reader benefits
		# the list lives outside the staging dir: a list file inside it would be
		# found by its own find, and tar/7z would then archive a file that is
		# still being written
		_list="$BACKUP_ROOT/.filelist.$$"
		# list the staging dir, never the directory the CLI happens to run from:
		# doing this outside a cd archived the module payload into a config backup
		(
			cd "$_stage" || exit 1
			printf 'MANIFEST\n'
			printf 'META_reason=%s\n' "$_safe_reason"
			find . -type f ! -name MANIFEST ! -name 'META_reason=*' 2>/dev/null |
				sed 's|^\./||' | sort
		) > "$_list"
		# -ms=off: every file gets its own block, so restoring one file never
		# decompresses the rest. -mx=5: the ratio that costs nothing to unpack
		( cd "$_stage" && "$SEVEN_Z" a -t7z -ms=off -mx=5 "$BACKUP_ROOT/$_base.7z" @"$_list" ) \
			>/dev/null 2>&1 && _out="$BACKUP_ROOT/$_base.7z"
		rm -f "$_list" 2>/dev/null
	elif [ "$(_snap_backend)" = "tar" ]; then
		# no working 7zr on this device: keep making tar.gz rather than nothing
		_manifest tar.gz
		_comp=$(compressor)
		if [ "$_comp" = "busybox" ]; then
			( cd "$_stage" && busybox tar -czf "$BACKUP_ROOT/$_base.tar.gz" . ) >/dev/null 2>&1 &&
				_out="$BACKUP_ROOT/$_base.tar.gz"
		elif [ "$_comp" = "tar" ]; then
			( cd "$_stage" && tar -czf "$BACKUP_ROOT/$_base.tar.gz" . ) >/dev/null 2>&1 &&
				_out="$BACKUP_ROOT/$_base.tar.gz"
		fi
	fi

	if [ -z "$_out" ]; then
		# nothing could write the archive: say it, do not leave a half snapshot
		rm -rf "$_stage"
		echo "[x] snapshot failed: $(_snap_backend) could not write the archive" >&2
		return 1
	fi
	rm -rf "$_stage"

	echo "$_hash" > "$STATE_DIR/last_backup_hash"
	[ -n "$(date +%s 2>/dev/null)" ] && date +%s > "$STATE_DIR/last_backup_time"

	module_prop_keep_sync
	prune_backups

	echo "$_out"
	return 0
}

list_backups() {
	[ -d "$BACKUP_ROOT" ] || { echo "[*] no snapshots yet"; return 0; }
	_latest=$(latest_backup)
	_any=0
	for _b in $(snapshot_bases); do
		_any=1
		_p=$(snapshot_path "$_b")
		_tag=""
		[ "$_b" = "$_latest" ] && _tag=" (latest)"
		_reason=$(snapshot_meta_field "$_b" reason)
		_time=$(snapshot_meta_field "$_b" time)
		printf '%s\t%s\t%s\t%s%s\n' "$_b" "$(du -sh "$_p" 2>/dev/null | cut -f1)" "${_reason:-?}" "${_time:-?}" "$_tag"
	done
	[ "$_any" = "0" ] && echo "[*] no snapshots yet"
	echo "[*] keep: $(cfg_get KEEP_BACKUPS 12) | max age: $(cfg_get BACKUP_MAX_AGE_DAYS 7)d | max size: $(cfg_get BACKUP_MAX_MB 20)MB | used: $(du -sh "$BACKUP_ROOT" 2>/dev/null | cut -f1)"
}

_json_str() {
	# JSON string safety without jq: drop control chars, then escape \ and "
	# (a reason is user text: --backup 'why "not" \ again')
	printf '%s' "$1" | tr -d '\r\n\t' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# --- one page, one read ------------------------------------------------------
# The backup page needs a count, a total size and one row per snapshot. It used
# to ask for each field separately, in shell, per snapshot: hundreds of forks for
# a screenful. 7z keeps its entry index at the end of the archive, so a single
# listing of every archive answers the whole page, and awk assembles the JSON.
backup_page_json() {
	_keep=$(cfg_get KEEP_BACKUPS 12)
	_maxage=$(cfg_get BACKUP_MAX_AGE_DAYS 7)
	_maxmb=$(cfg_get BACKUP_MAX_MB 20)
	_auto=$(cfg_get ENABLE_AUTO_BACKUP 1)
	_interval=$(cfg_get AUTO_BACKUP_INTERVAL 1800)
	_minint=$(cfg_get BACKUP_MIN_INTERVAL 300)
	_keepstate=missing
	module_prop_intact "$MODULE_PROP_KEEP" && _keepstate=intact
	_legacy=$(legacy_snapshot_count)

	# Names, sizes and times come from the directory listing: `ls` cannot be
	# wrong about a file it can see, and `7z l` takes exactly one archive - every
	# argument after the first is a file-name filter, which is why listing several
	# archives in one call reported a single one.
	_backend_now=$(_snap_backend)
	# both formats, always: an archive that is on disk is shown, whichever
	# backend happens to work right now. hiding tar.gz when the user has not
	# dropped them yet is how "只显示一个快照" looked from the other side
	_rows=$(ls -l "$BACKUP_ROOT"/*.7z "$BACKUP_ROOT"/*.tar.gz 2>/dev/null | awk '
		/^-/ {
			size = $5 + 0
			name = $NF
			sub(/.*\//, "", name)
			kind = "7z"
			if (name ~ /\.tar\.gz$/) { sub(/\.tar\.gz$/, "", name); kind = "tar" }
			else sub(/\.7z$/, "", name)
			printf "%s\t%s\t%s\n", name, size, kind
		}')

	# why each snapshot exists is read from the archive's entry index, once per
	# archive, and remembered: an archive never changes after it is written, so a
	# cached reason cannot go stale - only a new snapshot needs a lookup
	_cache="$STATE_DIR/snapshot_reasons"
	_newcache="$_cache.tmp.$$"
	: > "$_newcache" 2>/dev/null

	_rows=$(printf '%s\n' "$_rows" | while IFS='	' read -r _name _bytes _kind <&3; do
		[ -n "$_name" ] || continue
		_reason=$(awk -v n="$_name" '$1 == n { print $2; exit }' "$_cache" 2>/dev/null)
		if [ -z "$_reason" ] && [ "$_kind" = "7z" ] && [ -f "$BACKUP_ROOT/$_name.7z" ]; then
			# name, size and time never come from here - only the reason does, and
			# only for an archive that is not in the cache yet
			_reason=$("$SEVEN_Z" l -slt "$BACKUP_ROOT/$_name.7z" 2>/dev/null |
				sed -n 's/^Path = META_reason=//p' | head -n1)
			[ -z "$_reason" ] &&
				_reason=$("$SEVEN_Z" e -so "$BACKUP_ROOT/$_name.7z" MANIFEST 2>/dev/null |
					sed -n 's/^reason=//p' | head -n1)
		elif [ -z "$_reason" ] && [ "$_kind" = "tar" ] && [ -f "$BACKUP_ROOT/$_name.tar.gz" ]; then
			# 2.4.0 stored members as ./name, 2.5.x as name: try both
			_reason=$( { tar -xzOf "$BACKUP_ROOT/$_name.tar.gz" ./MANIFEST 2>/dev/null ||
				tar -xzOf "$BACKUP_ROOT/$_name.tar.gz" MANIFEST 2>/dev/null; } |
				sed -n 's/^reason=//p' | head -n1)
		fi
		[ -n "$_reason" ] && printf '%s\t%s\n' "$_name" "$_reason" >> "$_newcache" 2>/dev/null
		printf '%s\t%s\t%s\t%s\n' "$_name" "${_bytes:-0}" "$_reason" "$_kind"
	done 3<<EOF
$_rows
EOF
)
	[ -s "$_newcache" ] && mv -f "$_newcache" "$_cache" 2>/dev/null
	rm -f "$_newcache" 2>/dev/null

	printf '{"status":' 
	printf '%s\n' "$_rows" | awk \
		-v keep="${_keep:-12}" -v maxage="${_maxage:-7}" -v maxmb="${_maxmb:-20}" \
		-v auto="${_auto:-1}" -v interval="${_interval:-1800}" -v minint="${_minint:-300}" \
		-v stage="$(boot_stage)" -v keepstate="$_keepstate" -v legacy="${_legacy:-0}" \
		-v root="$BACKUP_ROOT" -v backend="$_backend_now" '
		function esc(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); return s }
		function human(b) {
			# a 397-byte snapshot is not "0K"
			if (b < 1024) return sprintf("%dB", b)
			if (b >= 1048576) return sprintf("%.0fM", b / 1048576)
			return sprintf("%.0fK", b / 1024)
		}
		{
			if (NF == 0) next
			n++
			split($0, f, "\t")
			name[n] = f[1]; bytes[n] = f[2] + 0; reason[n] = f[3]; kind[n] = f[4]
			total += bytes[n]
		}
		END {
			latest = (n > 0) ? name[n] : ""
			lreason = (n > 0) ? reason[n] : ""
			printf "{\"count\":%d,\"used\":\"%s\",\"keep\":%s,\"max_age\":%s,\"max_mb\":%s,", n, human(total), keep, maxage, maxmb
			printf "\"auto\":%s,\"interval\":%s,\"min_interval\":%s,\"boot_stage\":\"%s\",", auto, interval, minint, stage
			printf "\"prop_keep\":\"%s\",\"legacy\":%s,\"latest\":\"%s\",\"latest_reason\":\"%s\",\"root\":\"%s\"},", \
				keepstate, legacy, esc(latest), esc(lreason), esc(root)
			printf "\"snapshots\":["
			for (i = 1; i <= n; i++) {
				if (i > 1) printf ","
				t = name[i]
				if (t ~ /^snap-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]/) {
					when = substr(t, 6, 4) "-" substr(t, 10, 2) "-" substr(t, 12, 2) " " \
					       substr(t, 15, 2) ":" substr(t, 17, 2) ":" substr(t, 19, 2)
				} else when = ""
				ok = (kind[i] == "7z" || backend == "tar") ? "true" : "false"
				printf "{\"name\":\"%s\",\"kind\":\"%s\",\"restorable\":%s,\"reason\":\"%s\",\"time\":\"%s\",\"size\":\"%s\"}", \
					esc(t), kind[i], ok, esc(reason[i]), when, human(bytes[i])
			}
			printf "]}\n"
		}'
}

list_backups_json() {
	backup_page_json | awk '{
		# the old two-flag interface, kept so nothing else has to change
		i = index($0, "\"snapshots\":")
		if (i) print substr($0, i + 12)
	}'
}

backup_status_json() {
	backup_page_json | awk '{
		i = index($0, "\"status\":")
		if (!i) exit
		s = substr($0, i + 9)
		# keep everything up to the matching close of the status object
		depth = 0; out = ""
		for (k = 1; k <= length(s); k++) {
			c = substr(s, k, 1)
			out = out c
			if (c == "{") depth++
			else if (c == "}") { depth--; if (depth == 0) break }
		}
		print out
	}'
}

extract_snapshot() {
	# extract_snapshot <path> <dir>
	_src="$1"
	_dst="$2"
	mkdir -p "$_dst" || return 1
	case "$_src" in
		*.7z)
			[ "$(_snap_backend)" = "7z" ] || return 1
			# -y: overwrite the staging dir 7zr creates; entries carry their own
			# names, there is no tar to strip
			"$SEVEN_Z" x -y -o"$_dst" "$_src" >/dev/null 2>&1 || return 1
			;;
		*.tar.gz)
			# only the tar fallback path can produce these
			if command -v busybox >/dev/null 2>&1; then
				busybox tar -xzf "$_src" -C "$_dst" >/dev/null 2>&1 || return 1
			else
				tar -xzf "$_src" -C "$_dst" >/dev/null 2>&1 || return 1
			fi
			;;
		*)
			return 1
			;;
	esac
	return 0
}

restore_backup() {
	backup_lock
	_restore_body "$@"
	_rc=$?
	backup_unlock
	return $_rc
}

_restore_body() {
	# restore_backup <base|latest>
	_want="${1:-latest}"
	if [ "$_want" = "latest" ]; then
		_base=$(latest_backup)
	else
		case "$_want" in
			*..*|/*) echo "[x] invalid snapshot name"; return 1 ;;
		esac
		_base="$_want"
	fi
	[ -n "$_base" ] || { echo "[x] no snapshot found"; return 1; }

	_path=$(snapshot_path "$_base")
	[ -n "$_path" ] || { echo "[x] snapshot not found: $_base"; return 1; }

	# safety net: a restore overwrites the config dir, so capture what is about
	# to be replaced. The lock is already held, so this does not deadlock.
	clean_backup_leftovers
	snapshot_configs "pre-restore:$_base" force >/dev/null 2>&1
	echo "[*] pre-restore snapshot taken"

	_tmp="$BACKUP_ROOT/.restore.$$"
	rm -rf "$_tmp"
	extract_snapshot "$_path" "$_tmp" || { rm -rf "$_tmp"; echo "[x] cannot read $_base"; return 1; }

	echo "[*] restoring from $_base"
	# a script that exists in the snapshot but not on disk is about to come
	# back. it comes back with its approval, which is correct (both are from the
	# same moment) but nobody expects it, so it gets said out loud
	_revived=""
	if [ -d "$_tmp/scripts/user" ]; then
		for _s in "$_tmp/scripts/user"/*.lua; do
			[ -f "$_s" ] || continue
			[ -f "$PERSISTENT_DIR/scripts/user/$(basename "$_s")" ] ||
				_revived="$_revived $(basename "$_s")"
		done
	fi
	for _f in $SAFE_LIST; do
		[ -f "$_tmp/$_f" ] && { cp -f "$_tmp/$_f" "$PERSISTENT_DIR/$_f" 2>/dev/null && echo "[+] $_f"; }
	done
	[ -d "$_tmp/scripts" ] && { mkdir -p "$PERSISTENT_DIR/scripts"; cp -a "$_tmp/scripts/." "$PERSISTENT_DIR/scripts/" 2>/dev/null && echo "[+] scripts/"; }
	# older snapshots still contain the shell layout. Those files cannot run, and
	# keeping a copy of them (2.1.3 did) meant every restore reinvented the
	# "old scripts are back" complaint. They are dropped, and said out loud.
	_dropped=0
	for _dead in "$PERSISTENT_DIR"/scripts/*.sh "$PERSISTENT_DIR"/scripts/user/*.sh; do
		[ -f "$_dead" ] || continue
		rm -f "$_dead" 2>/dev/null && _dropped=$((_dropped + 1))
	done
	[ "$_dropped" -gt 0 ] &&
		echo "[*] skipped $_dropped shell script(s) from this snapshot: they cannot run"
	[ -d "$_tmp/meta" ] && { mkdir -p "$PERSISTENT_DIR/meta"; cp -a "$_tmp/meta/." "$PERSISTENT_DIR/meta/" 2>/dev/null && echo "[+] meta/"; }
	[ -d "$_tmp/crontabs" ] && { mkdir -p "$PERSISTENT_DIR/crontabs"; cp -a "$_tmp/crontabs/." "$PERSISTENT_DIR/crontabs/" 2>/dev/null && echo "[+] crontabs/"; }
	[ -f "$_tmp/.webui_config/custom.css" ] && {
		mkdir -p "$PERSISTENT_DIR/.webui_config"
		cp -f "$_tmp/.webui_config/custom.css" "$PERSISTENT_DIR/.webui_config/" && echo "[+] .webui_config/custom.css"
	}
	# approvals and capability switches are restored with the snapshot they were
	# taken in. both are bound to md5, so an entry can only ever apply to the
	# code that came out of the same archive
	if [ -d "$_tmp/.state" ]; then
		mkdir -p "$STATE_DIR" 2>/dev/null
		for _sf in $STATE_SNAPSHOT_LIST; do
			[ -f "$_tmp/.state/$_sf" ] || continue
			cp -f "$_tmp/.state/$_sf" "$STATE_DIR/$_sf" 2>/dev/null && echo "[+] .state/$_sf"
		done
	fi
	rm -rf "$_tmp"
	if [ -n "$_revived" ]; then
		echo "[!] came back from this snapshot:$_revived"
		echo "[!] their approvals came back with them - check them in UserHub"
	fi
	echo "[+] restore done - run 'nesusfsm --reload' to apply"
}

# crash recovery: a tracked file that vanished or got truncated comes back
self_heal_configs() {
	backup_lock
	_self_heal_body "$@"
	_rc=$?
	backup_unlock
	return $_rc
}

_self_heal_body() {
	# module.prop first: without it the module reports garbage in the manager
	heal_module_prop

	_base=$(latest_backup)
	[ -n "$_base" ] || { echo "[*] no snapshot to heal from"; return 0; }

	_path=$(snapshot_path "$_base")
	_tmp="$BACKUP_ROOT/.heal.$$"
	rm -rf "$_tmp"
	extract_snapshot "$_path" "$_tmp" || { rm -rf "$_tmp"; echo "[!] cannot read $_base"; return 1; }

	_restored=""
	for _f in $SAFE_LIST; do
		[ -s "$_tmp/$_f" ] || continue
		[ -s "$PERSISTENT_DIR/$_f" ] && continue
		cp -f "$_tmp/$_f" "$PERSISTENT_DIR/$_f" 2>/dev/null && _restored="$_restored $_f"
	done

	if [ -d "$_tmp/scripts" ]; then
		mkdir -p "$PERSISTENT_DIR/scripts"
		for _s in "$_tmp/scripts"/*; do
			[ -f "$_s" ] || continue
			_n=$(basename "$_s")
			[ -s "$PERSISTENT_DIR/scripts/$_n" ] || {
				cp -f "$_s" "$PERSISTENT_DIR/scripts/$_n" 2>/dev/null && _restored="$_restored scripts/$_n"
			}
		done
	fi

	rm -rf "$_tmp"

	if [ -n "$_restored" ]; then
		echo "[+] self-heal restored:$_restored"
		echo "[$(date 2>/dev/null)] self-heal restored:$_restored" >> "$PERSISTENT_DIR/backup.log" 2>/dev/null
	else
		echo "[*] self-heal: nothing to restore"
	fi
}

# EOF

# human_size <kilobytes> -> "12K" / "3.4M", without spawning du per call
human_size() {
	_k=${1:-0}
	case "$_k" in ''|*[!0-9]*) echo '?'; return 0 ;; esac
	if [ "$_k" -lt 1024 ]; then echo "${_k}K"; return 0; fi
	_m=$((_k / 1024))
	if [ "$_m" -lt 1024 ]; then echo "${_m}M"; return 0; fi
	echo "$((_m / 1024))G"
}
