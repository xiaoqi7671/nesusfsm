#!/bin/sh
# NeSuSFSM - NewSuSFSManager
PATH=/data/adb/ksu/bin:/data/data/com.termux/files/usr/bin:$PATH
MODDIR="/data/adb/modules/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"
USER_SCRIPTS_DIR="$PERSISTENT_DIR/scripts"
POSTFS_SCRIPTS_FILE="$PERSISTENT_DIR/scripts_postfs.txt"
BOOTCOMPLETED_SCRIPTS_FILE="$PERSISTENT_DIR/scripts_bootcompleted.txt"
SUSFS_BIN=/data/adb/ksu/bin/ksu_susfs
SUSFS_MIN_VERSION="v2.2.0"

. "$MODDIR/utils.sh"

# busybox ships with KernelSU, but the list-merging helpers must keep working
# on a bare Android too (toybox awk exists everywhere since Android 9)
if command -v busybox >/dev/null 2>&1; then
	AWK="busybox awk"
else
	AWK="awk"
fi

versionCode=$(grep versionCode $MODDIR/module.prop | sed 's/versionCode=//g' )

# machine-readable modes must emit nothing but JSON on stdout
case "$1" in
	--backups-json|--backup-status-json) NO_BANNER=1 ;;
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
	[ -f "$stage_file" ] || return
	list=$(read_list "$stage_file") || return
	[ -z "$list" ] && return
	echo "$list" | while IFS= read -r name; do
		case "$name" in
			"!"*) continue ;;
		esac
		script="$USER_SCRIPTS_DIR/$name"
		if [ -f "$script" ]; then
			echo "[>] running $script"
			sh "$script"
		else
			echo "[!] script not found, skipping: $name"
		fi
	done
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
		[ -f "$USER_SCRIPTS_DIR/$name" ] || { echo "[!] cron script not found, skipping: $name"; continue; }
		echo "$schedule { echo \"[\$(date '+%Y-%m-%d %H:%M:%S')] START $name\"; sh $MODDIR/nesusfsm.sh --run-script $USER_SCRIPTS_DIR/$name; echo \"[\$(date '+%Y-%m-%d %H:%M:%S')] END $name exit=\$?\"; } >> $PERSISTENT_DIR/cron.log 2>&1" >> "$tmp"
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
	[ -z "$script" ] && { echo "[x] no script specified"; echo "[!] syntax: --run-script <path>"; exit 1; }
	case "$script" in
		*.sh) : ;;
		*) echo "[x] only .sh files allowed: $script"; exit 1 ;;
	esac
	[ -f "$script" ] || { echo "[x] script not found: $script"; exit 1; }
	[ -r "$script" ] || { echo "[x] script not readable: $script"; exit 1; }
	echo "[>] running $script"
	sh "$script"
	echo "[*] exit code: $?"
}

apply_list() {
	default="$1"; cmd="$2"; mode="$3"; file="${4:-$default}"

	# dedupe rewrites the list file: skip it during the early boot stage
	if [ -f "$file" ] && [ -z "$NESUSFSM_EARLY" ]; then
		tmp="${file}.tmp.$$"
		$AWK '
			/^[[:space:]]*#/ { print; next }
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
		/^[[:space:]]*#/ { print; next }
		!seen[$0]++
	' > "$tmp" || { rm -f "$tmp"; return 1; }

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

# rewrite only when the status line actually changed (service.sh polls this)
set_status() {
	new="description=$1"
	old=$(grep '^description=' "$MODDIR/module.prop" 2>/dev/null)
	[ "$old" = "$new" ] && return 0
	{ grep -v '^description=' "$MODDIR/module.prop" 2>/dev/null; echo "$new"; } > "$MODDIR/module.prop.tmp.$$" &&
		mv -f "$MODDIR/module.prop.tmp.$$" "$MODDIR/module.prop"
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
	apply_kstat_add
	apply_uname
	apply_open_redirect
	apply_cmdline_bootconfig
	apply_toggles early
}

stage_late() {
	echo "[+] stage: late (boot-completed)"
	apply_sus_paths
	apply_sus_paths_loop
	apply_sus_maps
	apply_kstat_update
	apply_toggles late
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

show_status() {
	echo "[*] kernel susfs : $(check_kernel_susfs && echo "CONFIG_KSU_SUSFS=y" || echo "not confirmed")"
	echo "[*] userspace    : ${SUSFS_BIN}"
	echo "[*] version      : $(susfs show version 2>/dev/null)"
	echo "[*] variant      : $(susfs show variant 2>/dev/null)"
	echo "[*] features     :"
	susfs show enabled_features 2>/dev/null
	echo "[*] backup root  : $BACKUP_ROOT ($(du -sh "$BACKUP_ROOT" 2>/dev/null | cut -f1))"
	echo "[*] auto backup  : $(cfg_get ENABLE_AUTO_BACKUP 1) (every $(cfg_get AUTO_BACKUP_INTERVAL 1800)s)"
	echo "[*] retention    : $(cfg_get KEEP_BACKUPS 12) snaps / $(cfg_get BACKUP_MAX_AGE_DAYS 7)d / $(cfg_get BACKUP_MAX_MB 20)MB"
	echo "[*] backups      : $(snapshot_bases | wc -l) snapshots"
	_latest=$(latest_backup)
	[ -n "$_latest" ] && echo "[*] latest       : $_latest ($(sed -n 's/^reason=//p' "$BACKUP_ROOT/$_latest.meta" 2>/dev/null))"
	_keepver=$(sed -n 's/^versionCode=//p' "$MODULE_PROP_KEEP" 2>/dev/null | head -n1)
	echo "[*] prop keep    : $(module_prop_intact "$MODULE_PROP_KEEP" && echo "intact (versionCode ${_keepver:-?})" || echo "missing")"
	echo "[*] boot stage   : $(boot_stage)"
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
	printf " --apply-sus-maps [file] \t\tadd_sus_map from list\n"
	printf " --apply-kstat-add [file] \t\tstage add_sus_kstat from list\n"
	printf " --apply-kstat-update [file] \t\tcommit update_sus_kstat from list\n"
	printf " --apply-open-redirect [file] \t\tadd_open_redirect from list\n"
	printf " --apply-uname [file] \t\t\tset_uname from config\n"
	printf " --apply-cmdline-bootconfig [file] \tset_cmdline_or_bootconfig from file\n"
	printf " --apply-toggles <early|late> [file] \tapply hide_sus_mnts/enable_log/avc_log_spoofing from config\n"
	printf " --run-script <file> \t\t\trun a user script from UserHub\n"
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
	--backup-status-json) backup_status_json; exit ;;
	--restore) restore_backup "${2:-latest}"; exit ;;
	--self-heal) self_heal_configs; exit ;;
	--apply-sus-paths) apply_sus_paths "$2"; exit ;;
	--apply-sus-paths-loop) apply_sus_paths_loop "$2"; exit ;;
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
	--help) show_help; exit 0 ;;
	*)
		echo "[x] unknown option: ${1:-<none>}"
		echo "[!] run 'nesusfsm --help' for the list"
		exit 1
		;;
esac

# EOF
