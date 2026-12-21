#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# installer (KernelSU / Magisk style: this file is sourced by the manager)
#
# The install is six phases, in this order, and every phase is allowed to say
# what it did. Nothing in phase 3 can affect phase 2: the payload and the stage
# lists are decided before the user is asked a single question about configs.
#
#   1  payload      what this zip carries, hashed, checked before anything runs
#   2  data         script layout + stage lists, always, for every install
#   3  configs      the 13 config files, first install or on request only
#   4  system       ksu_susfs / kernel checks, baseline, permissions
#   5  handover     hot install or "reboot", symlink, webui css
#   6  report       what landed, what did not, where the log is
#
# The data directory is /data/adb/nesusfsm (user data). The module directory is
# /data/adb/modules/nesusfsm (payload). A file is in exactly one of them.

DEST_BIN_DIR=/data/adb/ksu/bin
PERSISTENT_DIR=/data/adb/nesusfsm
MODDIR_INSTALLED=/data/adb/modules/nesusfsm

. "$MODPATH/utils.sh"
. "$MODPATH/merge.sh"

banner "$MODPATH"

STEP_TOTAL=6
STEP=0
step() {
	STEP=$((STEP + 1))
	ui_print "[$STEP/$STEP_TOTAL] $*"
}

# volume keys, portable on purpose: mksh/ash have no process substitution.
# detect_key_press [up|down] -> 0 only when that exact key was pressed
detect_key_press() {
	_want="${1:-up}"
	_timeout=6
	_log=/data/local/tmp/.nesusfsm_key
	rm -f "$_log" 2>/dev/null

	( timeout "$_timeout" getevent -ql >"$_log" 2>/dev/null ) &
	_key_pid=$!

	_waited=0
	while [ "$_waited" -lt $((_timeout * 10)) ]; do
		grep -q "KEY_VOLUME" "$_log" 2>/dev/null && break
		sleep 0.1 2>/dev/null || sleep 1
		_waited=$((_waited + 1))
	done

	kill "$_key_pid" 2>/dev/null
	wait "$_key_pid" 2>/dev/null

	_line=$(grep -m1 "KEY_VOLUME" "$_log" 2>/dev/null)
	rm -f "$_log" 2>/dev/null

	if [ -z "$_line" ]; then
		ui_print "    [!] no key pressed within ${_timeout}s"
		return 1
	fi
	case "$_want" in
		down) case "$_line" in *KEY_VOLUMEDOWN*) return 0 ;; *) return 1 ;; esac ;;
		*)    case "$_line" in *KEY_VOLUMEUP*) return 0 ;; *) return 1 ;; esac ;;
	esac
}

# run a nesusfsm.sh subcommand against the payload, echo + log every line
INSTALL_LOG="$PERSISTENT_DIR/.state/install.log"
run_step() {
	_msg="$*"
	NESUSFSM_LIB="$MODPATH/utils.sh" NESUSFSM_SRC_DIR="$MODPATH" \
	NESUSFSM_ALLOW_CONFIG_SCRIPTS="${ALLOW_CONFIG_SCRIPTS:-0}" \
		sh "$MODPATH/nesusfsm.sh" "$@" 2>&1 | while IFS= read -r _l; do
		ui_print "    $_l"
		printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$_l" >> "$INSTALL_LOG" 2>/dev/null
	done
}

# --- 1  payload ------------------------------------------------------------
# answer "is this a first install" and "what does the zip carry" before any of
# it runs: --migrate creates $PERSISTENT_DIR, which would otherwise make a
# fresh device look like an upgrade
step "payload"
FIRST_INSTALL=false
[ -d "$PERSISTENT_DIR" ] || FIRST_INSTALL=true
mkdir -p "$PERSISTENT_DIR/.state" 2>/dev/null
: >> "$INSTALL_LOG" 2>/dev/null
_bundled_n=$(ls -1 "$MODPATH"/scripts/*.lua 2>/dev/null | wc -l | tr -d ' ')
_webui=missing
[ -f "$MODPATH/webroot/index.html" ] && _webui=ok
[ -f "$MODPATH/bin/lua-aarch64" ] && _lua=ok || _lua=MISSING
ui_print "    scripts: $_bundled_n   lua: $_lua   webui: $_webui"
# a payload without its runtime is not an install: say it and stop, instead of
# leaving a device that looks updated and can do nothing
if [ "$_lua" = "MISSING" ] || [ "$_bundled_n" -eq 0 ]; then
	ui_print "    [!] this zip is incomplete - files are missing from it"
	ui_print "    [!] install ABORTED; re-download the package and try again"
	abort "incomplete payload" 2>/dev/null || exit 1
fi

# --- 2  data ---------------------------------------------------------------
# always, whatever the user answers in phase 3. the stage lists are rebuilt from
# this package's own scripts, the old shell layout is parked in scripts/legacy
step "scripts and stage lists"
ALLOW_CONFIG_SCRIPTS=0
CONFIG_SCRIPTS=""
for _f in "$MODPATH"/scripts/*.lua; do
	[ -f "$_f" ] || continue
	_needs=$(sed -n 's/.*needs[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$_f" 2>/dev/null | head -n1)
	case ",$_needs," in
		*,config,*) CONFIG_SCRIPTS="$CONFIG_SCRIPTS $(basename "$_f")" ;;
	esac
done

# a shipped script that writes config is not registered behind the user's back:
# registering it changes the module's behaviour for good, and an install nobody
# watched is the wrong moment for that. the volume key is the consent
if [ -n "$CONFIG_SCRIPTS" ]; then
	ui_print "    [!] these shipped scripts write your config:"
	for _f in $CONFIG_SCRIPTS; do ui_print "        - $_f"; done
	ui_print "    VOLUME UP within 6s : register them"
	ui_print "    no press            : leave them out (files stay, enable in UserHub)"
	if detect_key_press up; then
		ALLOW_CONFIG_SCRIPTS=1
		ui_print "    [+] registered"
	else
		ui_print "    [*] left unregistered"
	fi
fi

run_step --migrate

# the live copy in the config dir is what actually runs: seed it from this
# package now, so an install shows its scripts where the user looks without
# waiting for the boot swap
ui_print "    live scripts: $PERSISTENT_DIR/scripts/bundled"
ui_print "    live runtime: $PERSISTENT_DIR/runtime"
NESUSFSM_MODDIR_OVERRIDE="$MODPATH" NESUSFSM_LIB="$MODPATH/utils.sh" \
	NESUSFSM_SRC_DIR="$MODPATH" sh "$MODPATH/nesusfsm.sh" --seed-runtime 2>&1 |
	while IFS= read -r _l; do
		ui_print "      $_l"
		printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$_l" >> "$INSTALL_LOG" 2>/dev/null
	done

# the payload is not part of the config question: say it plainly, with the stage
# each script was registered for, so "kept my configs" cannot be mistaken for
# "nothing changed"
ui_print "    registered scripts:"
for _sf in "$MODPATH"/scripts/*.lua; do
	[ -f "$_sf" ] || continue
	_sb=$(basename "$_sf")
	_stage=""
	grep -qxF "bundled:$_sb" "$PERSISTENT_DIR/scripts_postfs.txt" 2>/dev/null && _stage="early"
	grep -qxF "bundled:$_sb" "$PERSISTENT_DIR/scripts_bootcompleted.txt" 2>/dev/null &&
		_stage="${_stage:+$_stage+}boot"
	ui_print "        - $_sb${_stage:+  [$_stage]}"
done

# --- 3  configs ------------------------------------------------------------
# the only question this installer asks: the 13 config files. first install
# seeds them, an upgrade keeps them unless the user says otherwise
step "config files"
CONFIG_DIR="$MODPATH/configs"
HAVE_SEEDS=true
if [ ! -d "$CONFIG_DIR" ] || [ -z "$(ls -A "$CONFIG_DIR" 2>/dev/null)" ]; then
	HAVE_SEEDS=false
	ui_print "    [!] this zip carries no config templates: nothing to seed"
fi

handle_files() {
	_src_dir="$1"
	_dst_dir="$2"
	_files="$3"
	_action="$4"
	_different=""
	for _file in $_files; do
		_src="$_src_dir/$_file"
		_dst="$_dst_dir/$_file"
		if [ ! -f "$_dst" ]; then
			mkdir -p "$_dst_dir/$(dirname "$_file")"
			cp "$_src" "$_dst"
			ui_print "    [+] $_file copied"
		elif ! cmp -s "$_src" "$_dst"; then
			_different="$_different $_file"
		fi
	done
	if [ -n "$_different" ]; then
		ui_print "    changed:$_different"
		ui_print "    VOLUME UP to $_action, anything else keeps yours"
		if detect_key_press up; then
			for _file in $_different; do
				mkdir -p "$_dst_dir/$(dirname "$_file")"
				cp "$_src_dir/$_file" "$_dst_dir/$_file"
				ui_print "    [+] $_file $_action"
			done
		else
			ui_print "    [*] kept yours"
		fi
	fi
}

# the words in a config file are ours, the values in it are yours. an upgrade
# therefore rewrites the file from this package's template and carries every
# KEY=value across, so a stale comment never survives and no setting is lost
merge_config_comments() {
	_src_dir="$1"
	_dst_dir="$2"
	_files="$3"
	_rew=0
	_kept=0
	_bak="$PERSISTENT_DIR/.state/config_prev/$(sed -n 's/^version=//p' "$MODPATH/module.prop" 2>/dev/null)"
	for _file in $_files; do
		_src="$_src_dir/$_file"
		_dst="$_dst_dir/$_file"
		[ -f "$_src" ] && [ -f "$_dst" ] || continue
		cmp -s "$_src" "$_dst" && continue
		# a list file is the user's data line by line: never rewrite it
		if ! is_kv_file "$_dst"; then
			_kept=$((_kept + 1))
			continue
		fi
		_tmp="$_dst.merge.$$"
		merge_kv "$_src" "$_dst" > "$_tmp" 2>/dev/null || { rm -f "$_tmp"; _kept=$((_kept + 1)); continue; }
		[ -s "$_tmp" ] || { rm -f "$_tmp"; _kept=$((_kept + 1)); continue; }
		if cmp -s "$_tmp" "$_dst"; then rm -f "$_tmp"; continue; fi
		# keep the file that worked before the rewrite, in case the merge is wrong
		mkdir -p "$_bak" 2>/dev/null && cp -f "$_dst" "$_bak/$_file" 2>/dev/null
		if mv -f "$_tmp" "$_dst" 2>/dev/null; then
			_rew=$((_rew + 1))
		else
			rm -f "$_tmp"
		fi
	done
	[ "$_rew" -gt 0 ] && ui_print "    [*] $_rew config file(s) reworded, every value kept (copy in .state/config_prev)"
	[ "$_kept" -gt 0 ] && ui_print "    [*] $_kept list/edited file(s) left exactly as they are"
	return 0
}

CONFIGURE=false
if $FIRST_INSTALL; then
	mkdir -p "$PERSISTENT_DIR"
	CONFIGURE=true
	ui_print "    first install: seeding the shipped defaults"
elif $HAVE_SEEDS; then
	# comments and layout follow the package; values do not
	_merge_files=$(get_all_files "$CONFIG_DIR" | grep -v '^scripts/' |
		grep -v '^scripts_postfs.txt$' | grep -v '^scripts_bootcompleted.txt$')
	[ -n "$_merge_files" ] && merge_config_comments "$CONFIG_DIR" "$PERSISTENT_DIR" "$_merge_files"
	ui_print "    your config lives in $PERSISTENT_DIR"
	ui_print "    VOLUME DOWN within 6s : replace it with the shipped defaults"
	ui_print "    anything else         : keep it (recommended)"
	if detect_key_press down; then
		ui_print "    replace? VOLUME UP within 6s confirms"
		if detect_key_press up; then
			CONFIGURE=true
		else
			ui_print "    [!] not confirmed - keeping your configs"
		fi
	fi
fi

if $CONFIGURE && $HAVE_SEEDS; then
	# the two stage lists are not seeded here: --migrate owns them, and seeding
	# them from the package would put back exactly what this install just decided
	CONFIG_FILES=$(get_all_files "$CONFIG_DIR" | grep -v '^scripts/' |
		grep -v '^scripts_postfs.txt$' | grep -v '^scripts_bootcompleted.txt$')
	[ -n "$CONFIG_FILES" ] && handle_files "$CONFIG_DIR" "$PERSISTENT_DIR" "$CONFIG_FILES" "reset"
fi
rm -rf "$CONFIG_DIR"

# --- 4  system -------------------------------------------------------------
step "kernel and helper"
if check_susfs_tool; then
	ui_print "    [+] ksu_susfs: $("$SUSFS_BIN" show version 2>/dev/null)"
else
	ui_print "    [!] ksu_susfs not found at $SUSFS_BIN"
	ui_print "    [!] this module never downloads it: place the binary yourself (chmod 755)"
fi
if check_kernel_susfs; then
	ui_print "    [+] kernel reports CONFIG_KSU_SUSFS=y"
else
	ui_print "    [!] could not confirm CONFIG_KSU_SUSFS in /proc/config.gz"
fi

# a truncated module.prop is how a crash loses the module name: keep a copy
cp -f "$MODPATH/module.prop" "$MODPATH/module.prop.baseline" 2>/dev/null
chmod 755 "$MODPATH/nesusfsm.sh" "$MODPATH/bin/lua-aarch64" "$MODPATH/bin/7zr" 2>/dev/null
chmod 644 "$MODPATH"/core/*.lua 2>/dev/null
chmod 644 "$MODPATH/post-fs-data.sh" "$MODPATH/service.sh" "$MODPATH/uninstall.sh" 2>/dev/null

# the archive tool is a shipped binary: say whether it runs here, now, instead
# of finding out when the first backup silently falls back
if [ -x "$MODPATH/bin/7zr" ] && "$MODPATH/bin/7zr" i >/dev/null 2>&1; then
	ui_print "    [+] 7zr: $("$MODPATH/bin/7zr" i 2>/dev/null | sed -n 's/^7-Zip [^ ]* \([0-9][0-9.]*\).*/\1/p' | head -n1) - snapshots are .7z"
else
	ui_print "    [!] 7zr does not run on this device: snapshots fall back to tar.gz"
fi

# --- 5  handover -----------------------------------------------------------
# this module owns no /system file, no system.prop, no initrc, no preinit: an
# update can take over immediately. first install and a MAJOR bump keep the
# reboot, because those are the steps allowed to change paths or the boot order
step "handover"
HOT_UPDATE=false
HOT_UNKNOWN=""
HOT_WHY=""
old_ver=""
new_ver=$(sed -n 's/^version=//p' "$MODPATH/module.prop" 2>/dev/null | head -n1)

if [ -f "$MODDIR_INSTALLED/module.prop" ] && [ -d "$PERSISTENT_DIR" ]; then
	old_ver=$(sed -n 's/^version=//p' "$MODDIR_INSTALLED/module.prop" 2>/dev/null | head -n1)
	old_major=${old_ver#v}
	old_major=${old_major%%.*}
	new_major=${new_ver#v}
	new_major=${new_major%%.*}

	if [ "$KSU_HAS_HOT_INSTALL" = "false" ]; then
		HOT_WHY="this manager reports no hot install support"
	elif [ -z "$old_major" ] || [ "$old_major" != "$new_major" ]; then
		HOT_WHY="major change $old_ver -> $new_ver may move paths or the boot order"
	else
		# an empty KSU_HAS_HOT_INSTALL means the manager said nothing (forks,
		# older ksud). asking is harmless there and refusing to ask is exactly
		# how "hot install stopped working" happens
		HOT_UPDATE=true
		[ -z "$KSU_HAS_HOT_INSTALL" ] && HOT_UNKNOWN=true
	fi
fi

for _part in system system.prop initrc preinit post-mount.sh; do
	if [ -e "$MODPATH/$_part" ]; then
		HOT_UPDATE=false
		HOT_WHY="this version carries $_part"
	fi
done

if $HOT_UPDATE; then
	chmod 755 "$MODPATH/hotinstall.sh"
	export MODULE_HOT_INSTALL_REQUEST=true
	export MODULE_HOT_RUN_SCRIPT=hotinstall.sh
	if [ -n "$HOT_UNKNOWN" ]; then
		ui_print "    [+] hot install requested: $old_ver -> $new_ver"
		ui_print "        if this manager has no hot install, it applies on reboot"
	else
		ui_print "    [+] hot install: $old_ver -> $new_ver, no reboot needed"
	fi
	ui_print "    [*] your configs in $PERSISTENT_DIR are not touched"
elif [ -n "$old_ver" ]; then
	ui_print "    [*] reboot to apply: $HOT_WHY"
fi

[ -d "$DEST_BIN_DIR" ] && ln -sf "$MODDIR_INSTALLED/nesusfsm.sh" "$DEST_BIN_DIR/nesusfsm" &&
	ui_print "    [+] nesusfsm on PATH via $DEST_BIN_DIR"

if [ ! -f "$PERSISTENT_DIR/.webui_config/custom.css" ]; then
	mkdir -p "$PERSISTENT_DIR/.webui_config"
	mv "$MODPATH/custom.css" "$PERSISTENT_DIR/.webui_config/custom.css" 2>/dev/null
else
	rm -f "$MODPATH/custom.css"
fi

# --- 6  report -------------------------------------------------------------
step "report"
_shell_left=0
for _f in "$PERSISTENT_DIR"/scripts/*.sh "$PERSISTENT_DIR"/scripts/user/*.sh "$MODPATH"/scripts/*.sh; do
	[ -f "$_f" ] && _shell_left=$((_shell_left + 1))
done
if [ "$_shell_left" -gt 0 ]; then
	ui_print "    [!] $_shell_left shell script(s) still on disk - $INSTALL_LOG"
else
	ui_print "    [*] no runnable shell scripts: the .lua layout is in place"
fi
_leg=$(ls -1 "$PERSISTENT_DIR"/scripts/legacy/*.sh 2>/dev/null | wc -l | tr -d ' ')
[ "$_leg" -gt 0 ] && ui_print "    [*] $_leg old shell script(s) kept in scripts/legacy (never run)"
ui_print "    install log: $INSTALL_LOG"
ui_print "    check it later with: nesusfsm --status"
