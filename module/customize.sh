#!/bin/sh

DEST_BIN_DIR=/data/adb/ksu/bin
PERSISTENT_DIR=/data/adb/nesusfsm

. "$MODPATH/utils.sh"

banner "$MODPATH"

ui_print "[%] customize.sh "

# volume-key prompt, portable on purpose (mksh/ash have no process substitution)
# detect_key_press [up|down] -> 0 only when that exact key was pressed
detect_key_press() {
	_want="${1:-up}"
	timeout_seconds=6
	key_log=/data/local/tmp/.nesusfsm_key
	rm -f "$key_log"

	( timeout "$timeout_seconds" getevent -ql >"$key_log" 2>/dev/null ) &
	key_pid=$!

	waited=0
	while [ "$waited" -lt $((timeout_seconds * 10)) ]; do
		grep -q "KEY_VOLUME" "$key_log" 2>/dev/null && break
		sleep 0.1 2>/dev/null || sleep 1
		waited=$((waited + 1))
	done

	kill "$key_pid" 2>/dev/null
	wait "$key_pid" 2>/dev/null

	key_line=$(grep -m1 "KEY_VOLUME" "$key_log" 2>/dev/null)
	rm -f "$key_log"

	if [ -z "$key_line" ]; then
		ui_print "[!] No key pressed within ${timeout_seconds}s"
		return 1
	fi

	case "$_want" in
		down) case "$key_line" in *KEY_VOLUMEDOWN*) return 0 ;; *) return 1 ;; esac ;;
		*)    case "$key_line" in *KEY_VOLUMEUP*) return 0 ;; *) return 1 ;; esac ;;
	esac
}

# --- scripts the installer will not register on its own --------------------
# a shipped script that declares needs = "config" writes config.txt or the
# suspend lists: registering it changes the module's behaviour for good, and an
# install nobody was watching is the wrong moment to make that choice. It stays
# on disk and can be enabled in the UserHub; the volume key is the consent.
# "is this a first install" has to be answered before --migrate runs, because
# migrate creates $PERSISTENT_DIR and would make a fresh device look upgraded.
FIRST_INSTALL=false
[ -d "$PERSISTENT_DIR" ] || FIRST_INSTALL=true

ALLOW_CONFIG_SCRIPTS=0
CONFIG_SCRIPTS=""
for _f in "$MODPATH"/scripts/*.lua; do
	[ -f "$_f" ] || continue
	_needs=$(sed -n 's/.*needs[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$_f" 2>/dev/null | head -n1)
	case ",$_needs," in
		*,config,*) CONFIG_SCRIPTS="$CONFIG_SCRIPTS $(basename "$_f")" ;;
	esac
done

if [ -n "$CONFIG_SCRIPTS" ]; then
	ui_print "[!] these shipped scripts write your config:"
	for _f in $CONFIG_SCRIPTS; do ui_print "    - $_f"; done
	ui_print "[*] VOLUME UP within 6s : register them as well"
	ui_print "[*] no press           : leave them out (the files stay, enable them in UserHub)"
	if detect_key_press up; then
		ALLOW_CONFIG_SCRIPTS=1
		ui_print "[+] they will be registered"
	else
		ui_print "[*] they stay unregistered"
	fi
fi

# Script layout comes FIRST, before a single file is seeded: whatever the old
# version left in /data/adb/nesusfsm/scripts has to be gone (or parked in
# legacy/) and the stage lists have to name the new files before the installer
# starts copying defaults around. The library is taken from the freshly
# unpacked module, not from the installed one, so this works on a clean device
# and on a half-broken install alike.
# the migration also lands in $PERSISTENT_DIR/.state/install.log: when a device
# comes back saying "the old .sh are still there", that file is the answer to
# what the installer actually did (and to what it did not)
mkdir -p "$PERSISTENT_DIR/.state" 2>/dev/null
INSTALL_LOG="$PERSISTENT_DIR/.state/install.log"
: >> "$INSTALL_LOG" 2>/dev/null
NESUSFSM_LIB="$MODPATH/utils.sh" NESUSFSM_SRC_DIR="$MODPATH" \
NESUSFSM_ALLOW_CONFIG_SCRIPTS="$ALLOW_CONFIG_SCRIPTS" \
	sh "$MODPATH/nesusfsm.sh" --migrate 2>&1 | while IFS= read -r l; do
		ui_print "    $l"
		printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$l" >> "$INSTALL_LOG" 2>/dev/null
	done

# scripts are not part of the config question: this package's scripts are
# installed and the stage lists are rebuilt from them whether the user kept the
# config files or not. Printed, because "I kept my configs" is exactly the case
# where someone expects nothing to have changed and cannot see the payload
_script_n=0
ui_print "[*] scripts in this package:"
for _sf in "$MODPATH"/scripts/*.lua; do
	[ -f "$_sf" ] || continue
	_script_n=$((_script_n + 1))
	_sb=$(basename "$_sf")
	_stage=""
	grep -qxF "bundled:$_sb" "$PERSISTENT_DIR/scripts_postfs.txt" 2>/dev/null && _stage="early"
	grep -qxF "bundled:$_sb" "$PERSISTENT_DIR/scripts_bootcompleted.txt" 2>/dev/null &&
		_stage="${_stage:+$_stage+}boot"
	ui_print "    - $_sb${_stage:+  [$_stage]}"
done
[ "$_script_n" -eq 0 ] && ui_print "[!] this package carries no scripts"

# default is the safe one: an update must never abort or silently replace the
# user's configs just because nobody was holding the phone
CONFIGURE=false
if $FIRST_INSTALL; then
	# first install: there is nothing of the user's to keep, so the shipped
	# defaults are seeded without asking
	mkdir -p "$PERSISTENT_DIR"
	CONFIGURE=true
	ui_print "[*] First install: seeding default configs"
elif [ -d "$PERSISTENT_DIR" ]; then
	ui_print "[*] Existing configuration found in $PERSISTENT_DIR"
	ui_print "[*] VOLUME DOWN within 6s : replace configs with the shipped defaults"
	ui_print "[*] VOLUME UP / no press  : keep your configs (recommended)"
	ui_print "[*] this question is about the config files only - the scripts in this"
	ui_print "[*] package are installed and registered either way"
	if detect_key_press down; then
		ui_print "[*] Replace configs. Already backed up?"
		ui_print "[*] VOLUME UP within 6s : yes, replace - anything else: keep"
		if detect_key_press up; then
			CONFIGURE=true
		else
			ui_print "[!] Not confirmed - keeping your configs"
		fi
	fi
fi

CONFIG_DIR="$MODPATH/configs"

# a package without templates must not take the rest of the install down with
# it: seeding is skipped, the symlink / hot-install / sepolicy steps still run
HAVE_SEEDS=true
if [ ! -d "$CONFIG_DIR" ] || [ -z "$(ls -A "$CONFIG_DIR" 2>/dev/null)" ]; then
	HAVE_SEEDS=false
	ui_print "[!] no config templates in this package: skipping config seeding"
fi

handle_files() {
	src_dir="$1"
	dst_dir="$2"
	files="$3"
	action="$4"
	DIFFERENT=""
	for file in $files; do
		src="$src_dir/$file"
		dst="$dst_dir/$file"
		if [ ! -f "$dst" ]; then
			mkdir -p "$dst_dir/$(dirname "$file")"
			cp "$src" "$dst"
			ui_print "[+] $file copied"
		elif ! cmp -s "$src" "$dst"; then
			DIFFERENT="$DIFFERENT $file"
		fi
	done
	if [ -n "$DIFFERENT" ]; then
		ui_print "[*] Changed files:"
		for file in $DIFFERENT; do
			ui_print "    - $file"
		done
		ui_print "[*] VOLUME UP to $action, DOWN to keep"
		if detect_key_press; then
			for file in $DIFFERENT; do
				mkdir -p "$dst_dir/$(dirname "$file")"
				cp "$src_dir/$file" "$dst_dir/$file"
				ui_print "[+] $file $action"
			done
		else
			ui_print "[+] Kept existing files"
		fi
	fi
}

if $CONFIGURE && $HAVE_SEEDS; then
	# the two stage lists are not seeded here: --migrate owns them, because it is
	# the only place that knows which bundled scripts this build still has and
	# which of them were left out by the volume-key gate. Seeding them from the
	# package would put back exactly what the merge just removed.
	CONFIG_FILES=$(get_all_files "$CONFIG_DIR" | grep -v '^scripts/' |
		grep -v '^scripts_postfs.txt$' | grep -v '^scripts_bootcompleted.txt$')
	[ -n "$CONFIG_FILES" ] && handle_files "$CONFIG_DIR" "$PERSISTENT_DIR" "$CONFIG_FILES" "reset"
fi

rm -rf "$CONFIG_DIR"

# no kernel-side work here, ever: this module only drives ksu_susfs
if check_susfs_tool; then
	ui_print "[+] ksu_susfs found: $("$SUSFS_BIN" show version 2>/dev/null)"
else
	ui_print "[!] ksu_susfs not found at $SUSFS_BIN"
	ui_print "[!] this module does not download it: get the file yourself from your"
	ui_print "[!] kernel / SUSFS build and place it at $SUSFS_BIN (chmod 755)"
fi

if check_kernel_susfs; then
	ui_print "[+] Kernel reports CONFIG_KSU_SUSFS=y"
else
	ui_print "[!] Could not confirm CONFIG_KSU_SUSFS in /proc/config.gz"
fi

# pristine module.prop kept for crash recovery: the live status line rewrites
# module.prop, so a truncated one gets restored from this baseline
cp -f "$MODPATH/module.prop" "$MODPATH/module.prop.baseline" 2>/dev/null

chmod 755 "$MODPATH/nesusfsm.sh" "$MODPATH/bin/lua-aarch64" 2>/dev/null
chmod 644 "$MODPATH"/core/*.lua 2>/dev/null
chmod 644 "$MODPATH/post-fs-data.sh" "$MODPATH/service.sh" "$MODPATH/uninstall.sh" 2>/dev/null

# --- hot install ---------------------------------------------------------
# This module owns no /system files, no system.prop, no initrc and no preinit:
# everything it does is runtime work driven by ksu_susfs. An update can
# therefore take over immediately instead of ending in a reboot. First install
# keeps the reboot (nothing is running yet) and so does a MAJOR bump, the one
# release step allowed to change configs, paths or the boot contract.
OLD_MODULE_DIR=/data/adb/modules/nesusfsm
HOT_UPDATE=false
HOT_UNKNOWN=""
HOT_WHY=""
old_ver=""
new_ver=$(sed -n 's/^version=//p' "$MODPATH/module.prop" 2>/dev/null | head -n1)

if [ -f "$OLD_MODULE_DIR/module.prop" ] && [ -d "$PERSISTENT_DIR" ]; then
	old_ver=$(sed -n 's/^version=//p' "$OLD_MODULE_DIR/module.prop" 2>/dev/null | head -n1)
	old_major=${old_ver#v}
	old_major=${old_major%%.*}
	new_major=${new_ver#v}
	new_major=${new_major%%.*}

	if [ "$KSU_HAS_HOT_INSTALL" = "false" ]; then
		HOT_WHY="this KernelSU has no hot install support"
	elif [ -z "$old_major" ] || [ "$old_major" != "$new_major" ]; then
		HOT_WHY="major change ($old_ver -> $new_ver) may touch configs or paths"
	else
		# empty KSU_HAS_HOT_INSTALL means the manager said nothing (forks, old
		# ksud). Asking is harmless there - an unsupported request is simply
		# ignored and the update lands on the next boot - while refusing to ask
		# is how "hot install stopped working" happens on those managers.
		HOT_UPDATE=true
		[ -z "$KSU_HAS_HOT_INSTALL" ] && HOT_UNKNOWN=true
	fi
fi

# anything that only a boot can apply disqualifies a hot install
for part in system system.prop initrc preinit post-mount.sh; do
	if [ -e "$MODPATH/$part" ]; then
		HOT_UPDATE=false
		HOT_WHY="the new version carries $part"
	fi
done

if $HOT_UPDATE; then
	chmod 755 "$MODPATH/hotinstall.sh"
	export MODULE_HOT_INSTALL_REQUEST=true
	export MODULE_HOT_RUN_SCRIPT=hotinstall.sh
	if [ -n "$HOT_UNKNOWN" ]; then
		ui_print "[+] hot install requested: $old_ver -> $new_ver"
		ui_print "[*] if this manager has no hot install, the update applies on reboot"
	else
		ui_print "[+] hot install: $old_ver -> $new_ver, no reboot needed"
	fi
	ui_print "[*] your configs in $PERSISTENT_DIR stay untouched"
elif [ -n "$old_ver" ]; then
	ui_print "[*] reboot to apply: $HOT_WHY"
fi
# --- end hot install ---

if [ -d "$DEST_BIN_DIR" ]; then
	ui_print "[+] creating symlink in $DEST_BIN_DIR"
	ln -sf "/data/adb/modules/nesusfsm/nesusfsm.sh" "$DEST_BIN_DIR/nesusfsm"
fi

# what a shell-layout device should see: nothing left to run. Say the count out
# loud instead of leaving it to be discovered in a file manager
_shell_left=0
for _f in "$PERSISTENT_DIR"/scripts/*.sh "$PERSISTENT_DIR"/scripts/user/*.sh "$MODPATH"/scripts/*.sh; do
	[ -f "$_f" ] && _shell_left=$((_shell_left + 1))
done
if [ "$_shell_left" -gt 0 ]; then
	ui_print "[!] $_shell_left shell script(s) still on disk - see $INSTALL_LOG"
else
	ui_print "[*] no shell scripts left: the .lua layout is in place"
fi

if [ ! -d "$PERSISTENT_DIR/.webui_config" ] || [ ! -f "$PERSISTENT_DIR/.webui_config/custom.css" ]; then
	mkdir -p "$PERSISTENT_DIR/.webui_config"
	mv "$MODPATH/custom.css" "$PERSISTENT_DIR/.webui_config/custom.css"
else
	rm -f "$MODPATH/custom.css"
fi

# EOF
